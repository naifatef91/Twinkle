import Foundation

/// A file to send: its manifest entry and where to read it.
struct SendItem: Sendable {
    let entry: FileEntry
    let url: URL

    /// Builds the entry from the file on disk. `path` is the folder path inside the transfer ("" for loose files).
    static func make(id: Int, url: URL, path: String = "", fingerprint: Bool = true) throws -> SendItem {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attrs[.modificationDate] as? Date).map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
        let fp: String? = try fingerprint ? QuickHash.of(url: url) : nil
        let entry = FileEntry(id: id, name: url.lastPathComponent, size: size, mime: nil, modified: modified,
                              path: path, fp: fp)
        return SendItem(entry: entry, url: url)
    }
}

struct SenderResult: Equatable {
    var bytesSent: Int64
    var skippedFiles: [Int]
    var incompleteFiles: [Int]
}

/// Sends one session: HELLO + MANIFEST on a control link, reads NEED, then pushes only the missing
/// chunks over N parallel data links, and finishes with DONE / ACK. Same exchange as the Android Sender.
final class Sender: @unchecked Sendable {
    private let dial: @Sendable () async throws -> Link
    private let token: String
    private let deviceName: String
    private let items: [SendItem]
    private let byId: [Int: SendItem]
    private let onPlanned: @Sendable (TransferStats, String) -> Void
    private let links = Locked<[ObjectIdentifier: Link]>([:])

    init(dial: @escaping @Sendable () async throws -> Link, token: String, deviceName: String,
         items: [SendItem], onPlanned: @escaping @Sendable (TransferStats, String) -> Void = { _, _ in }) {
        self.dial = dial
        self.token = token
        self.deviceName = deviceName
        self.items = items
        self.byId = Dictionary(uniqueKeysWithValues: items.map { ($0.entry.id, $0) })
        self.onPlanned = onPlanned
    }

    /// Cancelling the calling task closes every link, which ends the session promptly.
    func run() async throws -> SenderResult {
        try await withTaskCancellationHandler {
            try await self.session()
        } onCancel: {
            self.closeAll()
        }
    }

    private func session() async throws -> SenderResult {
        let manifest = TransferManifest(sessionId: UUID().uuidString, senderName: deviceName, files: items.map(\.entry))
        let control = try await open()
        defer { release(control) }

        try await control.writeJSON(.hello, Hello(token: token, role: WireProtocol.Role.control, deviceName: deviceName))
        try await control.writeJSON(.manifest, manifest)
        let need = try await control.readJSON(.need, as: NeedResponse.self)
        guard need.accepted else { throw TransferError.declined(need.reason ?? "declined by receiver") }

        // Never trust the receiver's indexes: unknown ids, out-of-range or repeated chunks are dropped.
        var missing: [Int: [Int]] = [:]
        for (key, chunks) in need.missing {
            guard let id = Int(key), let item = byId[id] else { continue }
            let n = WireProtocol.chunkCount(size: item.entry.size)
            missing[id] = Array(Set(chunks.filter { $0 >= 0 && $0 < n })).sorted()
        }
        let skipped = manifest.files.map(\.id).filter { missing[$0] == nil }
        var prefilled: [Int: Int64] = [:]
        for (id, chunks) in missing {
            let size = byId[id]!.entry.size
            prefilled[id] = size - chunks.reduce(Int64(0)) { $0 + Int64(ChunkMath.length(size: size, index: $1)) }
        }
        let stats = TransferStats(files: manifest.files, skipped: Set(skipped), prefilled: prefilled)
        let streams = min(max(need.streams, 1), WireProtocol.maxStreams)
        stats.streams = streams
        onPlanned(stats, NameSanitizer.displayLabel(need.receiverName))

        var jobs: [(Int, Int)] = []
        for entry in manifest.files {
            for index in missing[entry.id] ?? [] { jobs.append((entry.id, index)) }
        }
        let queue = JobQueue(jobs)
        let sent = Locked<Int64>(0)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<min(streams, jobs.count) {
                group.addTask { try await self.dataWorker(queue: queue, stats: stats, sent: sent) }
            }
            do {
                try await group.waitForAll()
            } catch {
                closeAll()
                throw error
            }
        }

        try await control.writeJSON(.done, DoneMessage(bytesSent: sent.current))
        let ack = try await control.readJSON(.ack, as: AckMessage.self)
        return SenderResult(bytesSent: sent.current, skippedFiles: skipped, incompleteFiles: ack.incomplete)
    }

    private func dataWorker(queue: JobQueue, stats: TransferStats, sent: Locked<Int64>) async throws {
        let link = try await open()
        defer { release(link) }
        var readers: [Int: FileReader] = [:]
        defer { readers.values.forEach { $0.close() } }

        try await link.writeJSON(.hello, Hello(token: token, role: WireProtocol.Role.data, deviceName: deviceName))
        while let job = queue.next() {
            try Task.checkCancellation()
            let (fileId, index) = job
            guard let item = byId[fileId] else { continue }
            let size = item.entry.size
            let offset = ChunkMath.offset(of: index)
            let length = ChunkMath.length(size: size, index: index)
            let reader: FileReader
            if let r = readers[fileId] {
                reader = r
            } else {
                reader = try FileReader(url: item.url)
                readers[fileId] = reader
            }
            let payload = try reader.read(offset: offset, length: length)
            let last = index == WireProtocol.chunkCount(size: size) - 1
            try await link.writeFrame(.data, flags: last ? WireProtocol.Flag.lastChunk : 0,
                                      fileId: Int32(fileId), offset: offset, payload: payload)
            stats.add(fileId: fileId, bytes: length)
            sent.withLock { $0 += Int64(length) }
        }
        await link.finishWriting()
    }

    private func open() async throws -> Link {
        let link = try await dial()
        links.withLock { $0[ObjectIdentifier(link)] = link }
        return link
    }

    private func release(_ link: Link) {
        links.withLock { _ = $0.removeValue(forKey: ObjectIdentifier(link)) }
        link.close()
    }

    private func closeAll() {
        let all = links.withLock { l -> [Link] in
            let v = Array(l.values)
            l.removeAll()
            return v
        }
        all.forEach { $0.close() }
    }
}

/// Chunks still to send, shared by the data workers; faster streams simply take more.
final class JobQueue: @unchecked Sendable {
    private let jobs: [(Int, Int)]
    private let cursor = Locked(0)

    init(_ jobs: [(Int, Int)]) { self.jobs = jobs }

    func next() -> (Int, Int)? {
        cursor.withLock { i -> (Int, Int)? in
            guard i < jobs.count else { return nil }
            defer { i += 1 }
            return jobs[i]
        }
    }
}

/// Positional reads from one file; several workers each keep their own.
final class FileReader {
    private let fd: Int32

    init(url: URL) throws {
        fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func read(offset: Int64, length: Int) throws -> Data {
        var data = Data(count: length)
        try data.withUnsafeMutableBytes { p in
            var got = 0
            while got < length {
                let n = pread(fd, p.baseAddress! + got, length - got, off_t(offset) + off_t(got))
                if n < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if n == 0 { throw TransferError.protocolViolation("file shrank while sending") }
                got += n
            }
        }
        return data
    }

    func close() { Darwin.close(fd) }
}
