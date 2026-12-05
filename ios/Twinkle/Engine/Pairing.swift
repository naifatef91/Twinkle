import CryptoKit
import Foundation
import Network

/// Pairing without a QR code, for iPhones that see each other in the nearby list.
///
/// The receiver advertises `_twinkle-pair._tcp`. The sender connects and both sides exchange one-time
/// P-256 keys. From the shared secret each side derives the same 4-digit confirmation code and shows it;
/// the receiver's user checks it matches the sender's screen and taps Accept. Only then does the receiver
/// send its session details (the same `PairingInfo` a QR code carries), sealed with AES-GCM under a key
/// from the same secret. Someone on the network who swaps the keys gets a different code on each screen.
enum PairingProtocol {
    static let bonjourType = "_twinkle-pair._tcp"
    static let version = 1
    static let maxFrame = 4096

    struct Request: Codable {
        var v: Int
        /// Sender's display name.
        var n: String
        /// Sender's one-time public key, X9.63, base64url.
        var k: String
    }

    struct KeyReply: Codable {
        var k: String
    }

    struct Status: Codable {
        /// "approved", "declined" or "busy".
        var s: String
        var box: String?
    }
}

/// Keys and confirmation code both sides derive from the exchange.
struct PairingKeys {
    let code: String
    let box: SymmetricKey
    let aad: Data

    init(mine: P256.KeyAgreement.PrivateKey, theirs: P256.KeyAgreement.PublicKey, sender: Data, receiver: Data) throws {
        let shared = try mine.sharedSecretFromKeyAgreement(with: theirs)
        aad = sender + receiver
        box = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: aad, sharedInfo: Data("twinkle-pair-box-v1".utf8), outputByteCount: 32)
        let sas = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: aad, sharedInfo: Data("twinkle-pair-code-v1".utf8), outputByteCount: 4)
        let n = sas.withUnsafeBytes { UInt32(bigEndianBytes: $0) } % 10_000
        code = String(format: "%04u", n)
    }
}

extension Link {
    func writeBlob<T: Encodable>(_ value: T) async throws {
        let data = try wireEncoder.encode(value)
        var length = UInt32(data.count).bigEndian
        enqueue(Data(bytes: &length, count: 4))
        try await write(data)
    }

    func readBlob() async throws -> Data {
        guard let head = try await read(exactly: 4) else { throw TransferError.closed }
        let n = Int(UInt32(bigEndianBytes: head))
        guard n > 0, n <= PairingProtocol.maxFrame else { throw TransferError.protocolViolation("pairing frame of \(n) bytes") }
        guard let body = try await read(exactly: n) else { throw TransferError.closed }
        return body
    }
}

/// Receiver side: answers pairing requests while the Receive screen is open.
final class PairingListener: @unchecked Sendable {
    typealias Ask = @Sendable (_ senderName: String, _ code: String) async -> Bool

    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.twinkle.pairing")
    private let busy = Locked(false)
    private let info: PairingInfo
    private let ask: Ask

    /// `serviceName` nil = no Bonjour advertising (tests dial the port directly).
    init(info: PairingInfo, serviceName: String?, displayName: String, ask: @escaping Ask) throws {
        self.info = info
        self.ask = ask
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        listener = try NWListener(using: params)
        if let serviceName {
            let txt = NWTXTRecord(["n": String(displayName.prefix(40))])
            listener.service = NWListener.Service(name: serviceName, type: PairingProtocol.bonjourType, domain: nil, txtRecord: txt.data)
        }
    }

    func start() async throws -> NWEndpoint.Port {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let link = NWLink(connection: connection)
            Task {
                do { try await link.start(timeout: 15) } catch { link.close(); return }
                await self.handle(link)
            }
        }
        let once = Locked(false)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWEndpoint.Port, Error>) in
            let finish: @Sendable (Result<NWEndpoint.Port, Error>) -> Void = { r in
                if once.withLock({ done -> Bool in defer { done = true }; return !done }) { cont.resume(with: r) }
            }
            listener.stateUpdateHandler = { [listener] st in
                switch st {
                case .ready: if let p = listener.port { finish(.success(p)) }
                case .failed(let e): finish(.failure(e))
                case .cancelled: finish(.failure(TransferError.closed))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ link: Link) async {
        defer { link.close() }
        let claimed = busy.withLock { b -> Bool in
            if b { return false }
            b = true
            return true
        }
        guard claimed else {
            try? await link.writeBlob(PairingProtocol.Status(s: "busy", box: nil))
            await link.finishWriting()
            return
        }
        defer { busy.withLock { $0 = false } }
        do {
            let raw = try await withDeadline(15, onTimeout: { link.close() }) { try await link.readBlob() }
            let request = try wireDecoder.decode(PairingProtocol.Request.self, from: raw)
            guard request.v == PairingProtocol.version, let theirData = Data(base64url: request.k),
                  let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: theirData) else { return }
            let mine = P256.KeyAgreement.PrivateKey()
            let mineData = mine.publicKey.x963Representation
            let keys = try PairingKeys(mine: mine, theirs: theirs, sender: theirData, receiver: mineData)
            try await link.writeBlob(PairingProtocol.KeyReply(k: mineData.base64urlEncoded))

            let label = NameSanitizer.displayLabel(request.n)
            let approved = await ask(label.isEmpty ? "iPhone" : label, keys.code)
            if approved {
                let sealed = try AES.GCM.seal(try wireEncoder.encode(info), using: keys.box, authenticating: keys.aad)
                guard let combined = sealed.combined else { return }
                try await link.writeBlob(PairingProtocol.Status(s: "approved", box: combined.base64urlEncoded))
            } else {
                try await link.writeBlob(PairingProtocol.Status(s: "declined", box: nil))
            }
            await link.finishWriting()
        } catch {
            // Sender went away or sent garbage: nothing to tell anyone.
        }
    }
}

/// Sender side.
enum PairingClient {
    /// Pairs with the receiver at `endpoint`. `onCode` gets the confirmation code to show while the
    /// receiver's user decides. Returns the session details once approved.
    static func pair(endpoint: NWEndpoint, myName: String, timeout: TimeInterval = 90,
                     onCode: @escaping @Sendable (String) -> Void) async throws -> PairingInfo {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        let link = NWLink(connection: NWConnection(to: endpoint, using: params))
        try await link.start(timeout: 20)
        defer { link.close() }
        return try await withDeadline(timeout, onTimeout: { link.close() }) {
            let mine = P256.KeyAgreement.PrivateKey()
            let mineData = mine.publicKey.x963Representation
            try await link.writeBlob(PairingProtocol.Request(v: PairingProtocol.version, n: myName, k: mineData.base64urlEncoded))

            let first = try await link.readBlob()
            guard let reply = try? wireDecoder.decode(PairingProtocol.KeyReply.self, from: first) else {
                let status = try? wireDecoder.decode(PairingProtocol.Status.self, from: first)
                throw TransferError.declined(status?.s ?? "declined")
            }
            guard let theirData = Data(base64url: reply.k),
                  let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: theirData) else {
                throw TransferError.protocolViolation("bad pairing key")
            }
            let keys = try PairingKeys(mine: mine, theirs: theirs, sender: mineData, receiver: theirData)
            onCode(keys.code)

            let status = try wireDecoder.decode(PairingProtocol.Status.self, from: try await link.readBlob())
            guard status.s == "approved" else { throw TransferError.declined(status.s) }
            guard let combined = status.box.flatMap({ Data(base64url: $0) }),
                  let plain = try? AES.GCM.open(try AES.GCM.SealedBox(combined: combined), using: keys.box, authenticating: keys.aad),
                  let info = PairingInfo.decode(String(decoding: plain, as: UTF8.self)) else {
                throw TransferError.protocolViolation("bad pairing reply")
            }
            return info
        }
    }
}

/// Nearby iPhones with the Receive screen open, found over Bonjour (Wi-Fi or peer-to-peer).
@MainActor
final class NearbyBrowser: ObservableObject {
    struct Peer: Identifiable, Hashable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    @Published private(set) var peers: [Peer] = []
    private var browser: NWBrowser?

    /// Screenshot demo: shows prepared peers and never browses.
    var isDemo = false

    func start() {
        guard browser == nil, !isDemo else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: PairingProtocol.bonjourType, domain: nil), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> Peer? in
                guard case .service(let service, _, _, _) = result.endpoint else { return nil }
                var name = service
                if case .bonjour(let txt) = result.metadata, let n = txt["n"], !n.isEmpty {
                    name = NameSanitizer.displayLabel(n)
                }
                return Peer(id: service, name: name, endpoint: result.endpoint)
            }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            Task { @MainActor in self?.peers = found }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        peers = []
    }
}

#if DEBUG
extension NearbyBrowser {
    static func demo(_ names: [String]) -> NearbyBrowser {
        let browser = NearbyBrowser()
        browser.isDemo = true
        browser.peers = names.enumerated().map { n, name in
            Peer(id: "demo-\(n)", name: name, endpoint: .hostPort(host: "127.0.0.1", port: 9))
        }
        return browser
    }
}
#endif
