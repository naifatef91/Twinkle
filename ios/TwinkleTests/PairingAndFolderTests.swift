import CryptoKit
import Network
import XCTest
@testable import Twinkle

final class NearbyPairingTests: XCTestCase {
    private var listener: PairingListener?

    override func tearDown() {
        listener?.stop()
    }

    private let info = PairingInfo(service: "Twinkle-4321", key: SessionSecret.random().base64url, token: Net.randomToken(), name: "Receiver")

    private func startListener(answer: Bool, codes: Locked<[String]>) async throws -> NWEndpoint {
        let listener = try PairingListener(info: info, serviceName: nil, displayName: "Receiver") { _, code in
            codes.withLock { $0.append(code) }
            return answer
        }
        self.listener = listener
        let port = try await listener.start()
        return .hostPort(host: "127.0.0.1", port: port)
    }

    func testApprovedPairingDeliversSessionAndSameCodeOnBothSides() async throws {
        let receiverCodes = Locked<[String]>([])
        let senderCodes = Locked<[String]>([])
        let endpoint = try await startListener(answer: true, codes: receiverCodes)

        let got = try await PairingClient.pair(endpoint: endpoint, myName: "Sender") { code in
            senderCodes.withLock { $0.append(code) }
        }

        XCTAssertEqual(got, info)
        XCTAssertEqual(receiverCodes.current.count, 1)
        XCTAssertEqual(senderCodes.current, receiverCodes.current)
        XCTAssertEqual(senderCodes.current.first?.count, 4)
    }

    func testDeclinedPairingThrowsDeclined() async throws {
        let endpoint = try await startListener(answer: false, codes: Locked([]))
        do {
            _ = try await PairingClient.pair(endpoint: endpoint, myName: "Sender") { _ in }
            XCTFail("declined pairing must throw")
        } catch let error as TransferError {
            XCTAssertEqual(error, .declined("declined"))
        }
    }

    func testCodesDifferWhenKeysDiffer() throws {
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey(), m = P256.KeyAgreement.PrivateKey()
        let ad = a.publicKey.x963Representation, bd = b.publicKey.x963Representation, md = m.publicKey.x963Representation
        let honest = try PairingKeys(mine: a, theirs: b.publicKey, sender: ad, receiver: bd)
        let mirror = try PairingKeys(mine: b, theirs: a.publicKey, sender: ad, receiver: bd)
        XCTAssertEqual(honest.code, mirror.code)
        // A man in the middle holds a different key towards each side, so each side derives its own code.
        let towardsSender = try PairingKeys(mine: a, theirs: m.publicKey, sender: ad, receiver: md)
        let towardsReceiver = try PairingKeys(mine: b, theirs: m.publicKey, sender: md, receiver: bd)
        XCTAssertNotEqual(towardsSender.box.withUnsafeBytes { Data($0) }, towardsReceiver.box.withUnsafeBytes { Data($0) })
    }
}

final class FolderScanTests: XCTestCase {
    func testKeepsStructureAndSkipsHiddenFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let trip = root.appendingPathComponent("رحلة", isDirectory: true)
        try FileManager.default.createDirectory(at: trip.appendingPathComponent("يوم 1"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: trip.appendingPathComponent("cover.jpg"))
        try Data("bb".utf8).write(to: trip.appendingPathComponent("يوم 1/1.jpg"))
        try Data("x".utf8).write(to: trip.appendingPathComponent(".DS_Store"))

        let entries = try FolderScan.files(in: trip)

        XCTAssertEqual(entries.map(\.path), ["رحلة", "رحلة/يوم 1"])
        XCTAssertEqual(entries.map { $0.url.lastPathComponent }, ["cover.jpg", "1.jpg"])
        XCTAssertEqual(entries.map(\.size), [1, 2])
    }

    func testRefusesMoreThanLimit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<3 { try Data([UInt8(i)]).write(to: root.appendingPathComponent("\(i).txt")) }
        XCTAssertThrowsError(try FolderScan.files(in: root, limit: 2))
    }

    /// A whole folder over a real session lands under the same structure on the receiver.
    func testFolderTransferRebuildsStructure() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ft-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("src/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("2024"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 5_000).write(to: folder.appendingPathComponent("a.jpg"))
        try Data(repeating: 9, count: 6_000).write(to: folder.appendingPathComponent("2024/b.jpg"))

        let entries = try FolderScan.files(in: folder)
        let items = try entries.enumerated().map { try SendItem.make(id: $0.offset + 1, url: $0.element.url, path: $0.element.path) }
        let inbox = base.appendingPathComponent("inbox", isDirectory: true)
        let store = try FileReceiveStore(root: inbox, stateDir: base.appendingPathComponent("state"))
        let secret = SessionSecret.random()
        let token = Net.randomToken()
        let receiver = Receiver(token: token, deviceName: "R", store: store, callbacks: Receiver.Callbacks())
        let listener = try TransferListener(secret: secret, serviceName: nil)
        defer { listener.stop() }
        let port = try await listener.start { link in await receiver.admit(link) }

        let dial = Net.dialer(to: .hostPort(host: "127.0.0.1", port: port), secret: secret, timeout: 8)
        let result = try await Sender(dial: dial, token: token, deviceName: "S", items: items).run()

        XCTAssertEqual(result.bytesSent, 11_000)
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("Album/a.jpg")).count, 5_000)
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("Album/2024/b.jpg")).count, 6_000)
    }
}
