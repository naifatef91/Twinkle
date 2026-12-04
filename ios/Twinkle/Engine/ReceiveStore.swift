import CryptoKit
import Foundation

/// Where incoming chunks land. The engine only talks to this protocol, so tests can swap the store.
protocol ChunkSink: AnyObject, Sendable {
    /// Opens or resumes every file. Returns file id -> missing chunk indexes; complete or skipped files are omitted.
    func prepare(_ manifest: TransferManifest) throws -> [Int: [Int]]
    func write(fileId: Int, offset: Int64, data: Data) throws
    /// Bytes of `fileId` already on disk from an earlier, interrupted session.
    func bytesAlready(fileId: Int) -> Int64
    func incompleteIds() -> [Int]
    /// Publishes complete files, keeps resume state for incomplete ones, closes everything.
    func finish() -> ReceiveOutcome
}

struct ReceiveOutcome: Equatable {
    var completed: [URL]
    var incomplete: [Int]
}

/// Files go to `root` (the app's Documents folder, visible in the Files app) under the sender's folder
/// structure. While arriving they live as `.part` files in `stateDir` next to a small JSON state that
/// records which chunks arrived, so a later session with the same (path, name, size, modified) resumes.
final class FileReceiveStore: ChunkSink, @unchecked Sendable {
    private let root: URL
    private let stateDir: URL
    private let resume: Bool
    private let fm = FileManager.default

    private struct ResumeState: Codable {
        var name: String
        var size: Int64
        var modified: Int64
        var done: [Int]
    }

    private final class OpenFile {
        let entry: FileEntry
        let fd: Int32
        let partURL: URL
        let stateURL: URL
        let chunkCount: Int
        var done: [Bool]
        var doneCount: Int
        var dirty = 0
        let lock = NSLock()

        init(entry: FileEntry, fd: Int32, partURL: URL, stateURL: URL, done: Set<Int>) {
            self.entry = entry
            self.fd = fd
            self.partURL = partURL
            self.stateURL = stateURL
            chunkCount = WireProtocol.chunkCount(size: entry.size)
            var flags = [Bool](repeating: false, count: chunkCount)
            for i in done where i >= 0 && i < chunkCount { flags[i] = true }
            self.done = flags
            doneCount = flags.filter { $0 }.count
        }

        var isComplete: Bool { doneCount >= chunkCount }
    }

    private let open = Locked<[Int: OpenFile]>([:])

    init(root: URL, stateDir: URL, resume: Bool = true) throws {
        self.root = root
        self.stateDir = stateDir
        self.resume = resume
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    }

    /// Documents (shared with the Files app) and a hidden resume folder in Application Support.
    static func standard() throws -> FileReceiveStore {
        let fm = FileManager.default
        let docs = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try FileReceiveStore(root: docs, stateDir: support.appendingPathComponent("resume", isDirectory: true))
    }

    func prepare(_ manifest: TransferManifest) throws -> [Int: [Int]] {
        var missing: [Int: [Int]] = [:]
        for entry in manifest.files {
            if let fp = entry.fp, existsAlready(entry, fp: fp) { continue }
            let key = Self.key(for: entry)
            let stateURL = stateDir.appendingPathComponent(key + ".json")
            let partURL = stateDir.appendingPathComponent(key + ".part")
            let file = (resume ? tryResume(entry, stateURL: stateURL, partURL: partURL) : nil)
                ?? (try create(entry, stateURL: stateURL, partURL: partURL))
            open.withLock { $0[entry.id] = file }
            if !file.isComplete {
                missing[entry.id] = (0..<file.chunkCount).filter { !file.done[$0] }
            }
        }
        return missing
    }

    func write(fileId: Int, offset: Int64, data: Data) throws {
        guard let f = open.withLock({ $0[fileId] }) else {
            throw TransferError.protocolViolation("data for unknown file \(fileId)")
        }
        guard ChunkMath.writeAllowed(size: f.entry.size, offset: offset, length: data.count) else {
            throw TransferError.protocolViolation("write outside file bounds")
        }
        try data.withUnsafeBytes { p in
            var written = 0
            while written < data.count {
                let n = pwrite(f.fd, p.baseAddress! + written, data.count - written, off_t(offset) + off_t(written))
                if n < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                written += n
            }
        }
        let index = ChunkMath.index(of: offset)
        f.lock.lock()
        defer { f.lock.unlock() }
        if !f.done[index] {
            f.done[index] = true
            f.doneCount += 1
        }
        f.dirty += 1
        if f.dirty >= 8 { persist(f) }
    }

    func bytesAlready(fileId: Int) -> Int64 {
        guard let f = open.withLock({ $0[fileId] }) else { return 0 }
        f.lock.lock()
        defer { f.lock.unlock() }
        var total: Int64 = 0
        for i in 0..<f.chunkCount where f.done[i] { total += Int64(ChunkMath.length(size: f.entry.size, index: i)) }
        return total
    }

    func incompleteIds() -> [Int] {
        open.current.values.filter { (f: OpenFile) -> Bool in
            f.lock.lock()
            defer { f.lock.unlock() }
            return !f.isComplete
        }.map(\.entry.id).sorted()
    }

    func finish() -> ReceiveOutcome {
        let files = open.withLock { all -> [OpenFile] in
            let list = Array(all.values)
            all.removeAll()
            return list
        }
        var outcome = ReceiveOutcome(completed: [], incomplete: [])
        for f in files.sorted(by: { $0.entry.id < $1.entry.id }) {
            f.lock.lock()
            Darwin.close(f.fd)
            if f.isComplete {
                if let dest = try? publish(f) {
                    outcome.completed.append(dest)
                    try? fm.removeItem(at: f.stateURL)
                } else {
                    outcome.incomplete.append(f.entry.id)
                    persist(f)
                }
            } else {
                persist(f)
                outcome.incomplete.append(f.entry.id)
            }
            f.lock.unlock()
        }
        return outcome
    }

    /// Final location: root / sender's folders / name, with " (1)", " (2)"... if the name is taken.
    func destinationFolder(for entry: FileEntry) -> URL {
        let rel = NameSanitizer.relativePath(entry.path)
        return rel.isEmpty ? root : root.appendingPathComponent(rel, isDirectory: true)
    }

    private func publish(_ f: OpenFile) throws -> URL {
        let folder = destinationFolder(for: f.entry)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = NameSanitizer.fileName(f.entry.name)
        var dest = folder.appendingPathComponent(name)
        var n = 1
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        while fm.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        try fm.moveItem(at: f.partURL, to: dest)
        if f.entry.modified > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(f.entry.modified) / 1000)
            try? fm.setAttributes([.modificationDate: date], ofItemAtPath: dest.path)
        }
        return dest
    }

    private func tryResume(_ entry: FileEntry, stateURL: URL, partURL: URL) -> OpenFile? {
        guard let data = try? Data(contentsOf: stateURL),
              let st = try? wireDecoder.decode(ResumeState.self, from: data),
              st.size == entry.size, st.name == entry.name,
              let attrs = try? fm.attributesOfItem(atPath: partURL.path),
              (attrs[.size] as? NSNumber)?.int64Value == entry.size else {
            try? fm.removeItem(at: stateURL)
            return nil
        }
        let fd = Darwin.open(partURL.path, O_RDWR)
        guard fd >= 0 else { return nil }
        return OpenFile(entry: entry, fd: fd, partURL: partURL, stateURL: stateURL, done: Set(st.done))
    }

    private func create(_ entry: FileEntry, stateURL: URL, partURL: URL) throws -> OpenFile {
        let fd = Darwin.open(partURL.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if entry.size > 0, ftruncate(fd, off_t(entry.size)) != 0 {
            let code = POSIXErrorCode(rawValue: errno) ?? .ENOSPC
            Darwin.close(fd)
            throw POSIXError(code)
        }
        let f = OpenFile(entry: entry, fd: fd, partURL: partURL, stateURL: stateURL, done: [])
        persist(f)
        return f
    }

    /// Caller holds `f.lock` (or is the only one touching `f`).
    private func persist(_ f: OpenFile) {
        f.dirty = 0
        let st = ResumeState(name: f.entry.name, size: f.entry.size, modified: f.entry.modified,
                             done: (0..<f.chunkCount).filter { f.done[$0] })
        if let data = try? wireEncoder.encode(st) { try? data.write(to: f.stateURL, options: .atomic) }
    }

    /// A file with this name, size and fingerprint already sits where this one would land.
    private func existsAlready(_ entry: FileEntry, fp: String) -> Bool {
        let url = destinationFolder(for: entry).appendingPathComponent(NameSanitizer.fileName(entry.name))
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              (attrs[.size] as? NSNumber)?.int64Value == entry.size else { return false }
        return (try? QuickHash.of(url: url)) == fp
    }

    private static func key(for entry: FileEntry) -> String {
        let digest = SHA256.hash(data: Data("\(entry.path)|\(entry.name)|\(entry.size)|\(entry.modified)".utf8))
        return digest.prefix(20).map { String(format: "%02x", $0) }.joined()
    }
}
