import Network
import XCTest
@testable import Twinkle

/// End-to-end sessions over real TLS-PSK sockets on loopback: the same code path two iPhones use,
/// minus Bonjour discovery.
final class TransferTests: XCTestCase {
    private var dir: URL!
    private var listeners: [TransferListener] = []

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("twinkle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        listeners.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Rig

    private func makeFile(_ name: String, size: Int) throws -> URL {
        let url = dir.appendingPathComponent("src", isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ (i >> 9) &+ name.utf8.count) }
        try Data(bytes).write(to: url)
        return url
    }

    private var inbox: URL { dir.appendingPathComponent("inbox", isDirectory: true) }
    private var stateDir: URL { dir.appendingPathComponent("state", isDirectory: true) }

    private func newStore() throws -> FileReceiveStore { try FileReceiveStore(root: inbox, stateDir: stateDir) }

    private struct Rig {
        let port: NWEndpoint.Port
        let secret: SessionSecret
        let token: String
        let receiver: Receiver
        let results: Locked<[ReceiverResult]>
    }

    private func startReceiver(store: ChunkSink, streams: Int = 4, accept: Bool = true) async throws -> Rig {
        let secret = SessionSecret.random()
        let token = Net.randomToken()
        let results = Locked<[ReceiverResult]>([])
        var callbacks = Receiver.Callbacks()
        callbacks.onIncoming = { _, _ in accept }
        callbacks.onSessionDone = { r in results.withLock { $0.append(r) } }
        let receiver = Receiver(token: token, deviceName: "Receiver", store: store, streams: streams, callbacks: callbacks)
        let listener = try TransferListener(secret: secret, serviceName: nil)
        listeners.append(listener)
        let port = try await listener.start { link in await receiver.admit(link) }
        return Rig(port: port, secret: secret, token: token, receiver: receiver, results: results)
    }

    private func send(_ items: [SendItem], to rig: Rig, secret: SessionSecret? = nil, token: String? = nil) async throws -> SenderResult {
        let dial = Net.dialer(to: .hostPort(host: "127.0.0.1", port: rig.port), secret: secret ?? rig.secret, timeout: 8)
        return try await Sender(dial: dial, token: token ?? rig.token, deviceName: "Sender", items: items).run()
    }

    private func waitForSessions(_ rig: Rig, count: Int) async throws -> [ReceiverResult] {
        for _ in 0..<250 {
            let r = rig.results.current
            if r.count >= count { return r }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("receiver reported \(rig.results.current.count) sessions, expected \(count)")
        return rig.results.current
    }

    // MARK: - Tests

    func testSendsFilesWithFoldersAndEmptyFile() async throws {
        let big = try makeFile("big.bin", size: Int(WireProtocol.chunkSize) * 2 + 12_345)
        let empty = try makeFile("empty.txt", size: 0)
        let photo = try makeFile("صورة.jpg", size: 1_000)
        let items = [
            try SendItem.make(id: 1, url: big),
            try SendItem.make(id: 2, url: empty),
            try SendItem.make(id: 3, url: photo, path: "رحلة/يوم 1"),
        ]
        let rig = try await startReceiver(store: try newStore())

        let result = try await send(items, to: rig)

        XCTAssertEqual(result.bytesSent, items.reduce(0) { $0 + $1.entry.size })
        XCTAssertEqual(result.incompleteFiles, [])
        XCTAssertEqual(result.skippedFiles, [])
        let session = try await waitForSessions(rig, count: 1)[0]
        XCTAssertEqual(session.completed.count, 3)
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("big.bin")), try Data(contentsOf: big))
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("empty.txt")).count, 0)
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("رحلة/يوم 1/صورة.jpg")), try Data(contentsOf: photo))
    }

    func testResumesOnlyMissingChunks() async throws {
        let url = try makeFile("video.mov", size: Int(WireProtocol.chunkSize) * 2 + 5)
        let item = try SendItem.make(id: 1, url: url)

        // An earlier session got chunk 0 only, then the sender vanished.
        let earlier = try newStore()
        let missing = try earlier.prepare(TransferManifest(sessionId: "x", senderName: "Sender", files: [item.entry]))
        XCTAssertEqual(missing[1], [0, 1, 2])
        let chunk0 = try Data(contentsOf: url).prefix(Int(WireProtocol.chunkSize))
        try earlier.write(fileId: 1, offset: 0, data: Data(chunk0))
        XCTAssertEqual(earlier.finish().incomplete, [1])

        let rig = try await startReceiver(store: try newStore())
        let result = try await send([item], to: rig)

        XCTAssertEqual(result.bytesSent, item.entry.size - WireProtocol.chunkSize)
        _ = try await waitForSessions(rig, count: 1)
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("video.mov")), try Data(contentsOf: url))
    }

    func testSkipsFileReceiverAlreadyHas() async throws {
        let url = try makeFile("doc.pdf", size: 300_000)
        let rig = try await startReceiver(store: try newStore())

        _ = try await send([try SendItem.make(id: 1, url: url)], to: rig)
        _ = try await waitForSessions(rig, count: 1)
        let again = try await send([try SendItem.make(id: 1, url: url)], to: rig)

        XCTAssertEqual(again.bytesSent, 0)
        XCTAssertEqual(again.skippedFiles, [1])
        let names = try FileManager.default.contentsOfDirectory(atPath: inbox.path)
        XCTAssertEqual(names, ["doc.pdf"])
    }

    /// Many sessions back to back to one receiver, each well inside the dial timeout. A cached TLS
    /// session being resumed on the next connection used to stall here now and then.
    func testManySessionsInARowToSameReceiver() async throws {
        let rig = try await startReceiver(store: try newStore())
        for n in 1...8 {
            let url = try makeFile("batch-\(n).bin", size: 50_000 + n)
            let started = Date()
            let result = try await send([try SendItem.make(id: 1, url: url)], to: rig)
            XCTAssertEqual(result.bytesSent, Int64(50_000 + n))
            XCTAssertLessThan(Date().timeIntervalSince(started), 4, "session \(n) took too long")
            _ = try await waitForSessions(rig, count: n)
        }
    }

    func testSameNameDifferentContentGetsNewName() async throws {
        let rig = try await startReceiver(store: try newStore())
        let first = try makeFile("a/note.txt", size: 10)
        let second = try makeFile("b/note.txt", size: 20)
        _ = try await send([try SendItem.make(id: 1, url: first)], to: rig)
        _ = try await waitForSessions(rig, count: 1)
        _ = try await send([try SendItem.make(id: 1, url: second)], to: rig)
        _ = try await waitForSessions(rig, count: 2)

        let names = try FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted()
        XCTAssertEqual(names, ["note (1).txt", "note.txt"])
    }

    func testWrongSecretCannotConnect() async throws {
        let url = try makeFile("x.bin", size: 100)
        let rig = try await startReceiver(store: try newStore())
        let started = Date()
        do {
            _ = try await send([try SendItem.make(id: 1, url: url)], to: rig, secret: .random())
            XCTFail("a sender without the QR secret must not get through")
        } catch {
            // A wrong key fails the handshake right away with a TLS error, not after the dial timeout,
            // and the sender is told to scan the new code.
            guard let nw = error as? NWError, case .tls = nw else { return XCTFail("expected a TLS error, got \(error)") }
            let message = await SendModel.message(for: error)
            XCTAssertEqual(message, NSLocalizedString("send.error.code", comment: ""))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        XCTAssertTrue(rig.results.current.isEmpty)
    }

    func testWrongTokenIsRejected() async throws {
        let url = try makeFile("x.bin", size: 100)
        let rig = try await startReceiver(store: try newStore())
        do {
            _ = try await send([try SendItem.make(id: 1, url: url)], to: rig, token: "wrong")
            XCTFail("wrong token must be rejected")
        } catch {}
        XCTAssertTrue(rig.results.current.isEmpty)
    }

    func testDeclinedSessionThrowsDeclined() async throws {
        let url = try makeFile("x.bin", size: 100)
        let rig = try await startReceiver(store: try newStore(), accept: false)
        do {
            _ = try await send([try SendItem.make(id: 1, url: url)], to: rig)
            XCTFail("declined session must throw")
        } catch let error as TransferError {
            XCTAssertEqual(error, .declined("declined"))
        }
    }
}
