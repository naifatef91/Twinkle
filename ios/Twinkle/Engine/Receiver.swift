import Foundation

struct ReceiverResult: Equatable {
    var bytesReceived: Int64
    var completed: [URL]
    var incompleteFiles: [Int]
    var skippedFiles: [Int]
}

/// Serves every link a [TransferListener] accepts. One session at a time; after a session the
/// receiver keeps serving, so the same sender can send more without pairing again. A session whose
/// sender drops is closed cleanly (partial files kept for resume) and reported through `onDropped`.
final class Receiver: @unchecked Sendable {
    struct Callbacks: Sendable {
        /// Asked once per session with the manifest and the sender's display name.
        var onIncoming: @Sendable (TransferManifest, String) async -> Bool = { _, _ in true }
        var onPlanned: @Sendable (TransferStats, String) -> Void = { _, _ in }
        var onSessionDone: @Sendable (ReceiverResult) -> Void = { _ in }
        var onDropped: @Sendable (Error) -> Void = { _ in }
        /// Too many wrong tokens: the caller should stop listening and show a new code.
        var onAbuse: @Sendable () -> Void = {}
    }

    static let maxConnections = 32
    static let maxBadTokens = 20
    static let maxFiles = 20_000
    static let maxFileSize: Int64 = 8 << 40

    private let token: String
    private let deviceName: String
    private let store: ChunkSink
    private let streams: Int
    private let callbacks: Callbacks

    private struct State {
        var links: [ObjectIdentifier: Link] = [:]
        var sessionActive = false
        var activeData = 0
        var badTokens = 0
        var stats: TransferStats?
    }
    private let state = Locked(State())

    init(token: String, deviceName: String, store: ChunkSink, streams: Int = WireProtocol.defaultStreams, callbacks: Callbacks) {
        self.token = token
        self.deviceName = deviceName
        self.store = store
        self.streams = min(max(streams, 1), WireProtocol.maxStreams)
        self.callbacks = callbacks
    }

    /// Progress of the running session, if any.
    var currentStats: TransferStats? { state.current.stats }

    /// Closes every open link (the listener is stopped by its owner).
    func stop() {
        let all = state.withLock { s -> [Link] in
            let v = Array(s.links.values)
            s.links.removeAll()
            return v
        }
        all.forEach { $0.close() }
    }

    /// Serves one accepted link until it ends.
    func admit(_ link: Link) async {
        let admitted = state.withLock { s -> Bool in
            guard s.links.count < Self.maxConnections else { return false }
            s.links[ObjectIdentifier(link)] = link
            return true
        }
        guard admitted else { link.close(); return }
        defer {
            state.withLock { _ = $0.links.removeValue(forKey: ObjectIdentifier(link)) }
            link.close()
        }

        var isControl = false
        do {
            // The first frame must arrive quickly: a silent connection must not hold a slot.
            let hello = try await withDeadline(15, onTimeout: { link.close() }) {
                try await link.readJSON(.hello, as: Hello.self)
            }
            guard hello.magic == WireProtocol.magic, constantTimeEqual(hello.token, token) else {
                let n = state.withLock { s -> Int in s.badTokens += 1; return s.badTokens }
                if n > Self.maxBadTokens { callbacks.onAbuse(); return }
                if n > 3 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                try? await link.writeError("bad token")
                return
            }
            switch hello.role {
            case WireProtocol.Role.control:
                isControl = true
                try await control(link, hello: hello)
            case WireProtocol.Role.data:
                try await data(link)
            default:
                return
            }
        } catch {
            if isControl && state.current.sessionActive { await dropSession(error) }
            // A failing data link is noticed by the control handler when the sender tears down.
        }
    }

    private func control(_ link: Link, hello: Hello) async throws {
        guard !state.current.sessionActive else { throw TransferError.protocolViolation("another session is active") }
        let manifest = try await link.readJSON(.manifest, as: TransferManifest.self)
        try validate(manifest)
        let peer = NameSanitizer.displayLabel(hello.deviceName.isEmpty ? manifest.senderName : hello.deviceName)

        guard await callbacks.onIncoming(manifest, peer) else {
            try await link.writeJSON(.need, NeedResponse(accepted: false, reason: "declined"))
            return
        }
        let began = state.withLock { s -> Bool in
            if s.sessionActive { return false }
            s.sessionActive = true
            return true
        }
        guard began else { throw TransferError.protocolViolation("another session is active") }

        let missing = try store.prepare(manifest)
        let skipped = manifest.files.map(\.id).filter { missing[$0] == nil }
        var prefilled: [Int: Int64] = [:]
        for id in missing.keys { prefilled[id] = store.bytesAlready(fileId: id) }
        let stats = TransferStats(files: manifest.files, skipped: Set(skipped), prefilled: prefilled)
        stats.streams = streams
        state.withLock { $0.stats = stats }
        callbacks.onPlanned(stats, peer)

        let wire = Dictionary(uniqueKeysWithValues: missing.map { (String($0.key), $0.value) })
        try await link.writeJSON(.need, NeedResponse(accepted: true, streams: streams, receiverName: deviceName, missing: wire))

        // The sender sends DONE after its data links have written everything.
        let done = try await link.readJSON(.done, as: DoneMessage.self)
        await drain(waitForAll: !missing.isEmpty)

        let outcome = store.finish()
        try await link.writeJSON(.ack, AckMessage(ok: outcome.incomplete.isEmpty, incomplete: outcome.incomplete))
        state.withLock {
            $0.stats = nil
            $0.sessionActive = false
        }
        callbacks.onSessionDone(ReceiverResult(bytesReceived: done.bytesSent, completed: outcome.completed,
                                               incompleteFiles: outcome.incomplete, skippedFiles: skipped))
    }

    /// Data links may still be reading frames the sender already wrote. Wait until every chunk is in,
    /// or until no data link is left (after a short grace for links still being accepted), at most 30 s.
    private func drain(waitForAll: Bool) async {
        guard waitForAll else { return }
        let start = Date()
        while Date().timeIntervalSince(start) < 30 {
            if store.incompleteIds().isEmpty { return }
            if state.current.activeData == 0 && Date().timeIntervalSince(start) > 1 { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Sender vanished mid-session: persist what arrived, then keep serving.
    private func dropSession(_ cause: Error) async {
        let start = Date()
        while state.current.activeData > 0 && Date().timeIntervalSince(start) < 3 {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        _ = store.finish()
        state.withLock {
            $0.stats = nil
            $0.sessionActive = false
        }
        callbacks.onDropped(cause)
    }

    private func data(_ link: Link) async throws {
        state.withLock { $0.activeData += 1 }
        defer { state.withLock { $0.activeData -= 1 } }
        while let header = try await link.readHeader() {
            guard header.type == WireProtocol.FrameType.data.rawValue else {
                throw TransferError.protocolViolation("unexpected frame \(header.type) on data link")
            }
            guard header.length >= 0, Int64(header.length) <= WireProtocol.chunkSize else {
                throw TransferError.protocolViolation("bad chunk length \(header.length)")
            }
            let payload = try await link.read(exactly: Int(header.length)) ?? Data()
            guard payload.count == Int(header.length) else { throw TransferError.closed }
            try store.write(fileId: Int(header.fileId), offset: header.offset, data: payload)
            state.current.stats?.add(fileId: Int(header.fileId), bytes: payload.count)
        }
    }

    /// Rejects manifests that would exhaust the receiver before the user even sees the prompt.
    private func validate(_ m: TransferManifest) throws {
        guard !m.files.isEmpty, m.files.count <= Self.maxFiles else {
            throw TransferError.protocolViolation("bad file count \(m.files.count)")
        }
        guard m.senderName.count <= 64 else { throw TransferError.protocolViolation("sender name too long") }
        var ids = Set<Int>()
        for f in m.files {
            guard f.size >= 0, f.size <= Self.maxFileSize else { throw TransferError.protocolViolation("bad file size \(f.size)") }
            guard !f.name.isEmpty, f.name.count <= 255 else { throw TransferError.protocolViolation("bad file name length") }
            guard f.path.count <= 1024 else { throw TransferError.protocolViolation("bad path length") }
            guard ids.insert(f.id).inserted else { throw TransferError.protocolViolation("duplicate file id \(f.id)") }
        }
    }
}

func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<x.count { diff |= x[i] ^ y[i] }
    return diff == 0
}
