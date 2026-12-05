import CryptoKit
import Foundation
import Network
import Security

/// The per-session secret the receiver shows in its QR code. Both sides turn it into the TLS pre-shared
/// key, so only a device that scanned the code can complete the handshake, and every byte is encrypted.
struct SessionSecret: Equatable, Sendable {
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }

    static func random() -> SessionSecret {
        SessionSecret(bytes: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    init?(base64url: String) {
        guard let d = Data(base64url: base64url), d.count == 32 else { return nil }
        bytes = d
    }

    var base64url: String { bytes.base64urlEncoded }

    /// The pre-shared key is derived, never the raw secret, so the QR value is not itself a TLS key.
    var pskKey: Data {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("twinkle-psk-v1".utf8), using: SymmetricKey(data: bytes))
        return Data(mac)
    }
}

/// What the receiving iPhone shows as a QR code (iPhone-to-iPhone). Kept separate from the Android
/// `QrPayload` because there is no Wi-Fi network to join: the sender finds the Bonjour service instead.
struct PairingInfo: Codable, Equatable {
    var v: Int = 1
    /// "ios" marks this payload so a future Android build can tell it from its own.
    var kind: String = "ios"
    /// Bonjour service name the receiver advertises (type `_twinkle._tcp`).
    var service: String
    /// Base64url session secret (32 bytes).
    var key: String
    var token: String
    var name: String

    func encoded() throws -> String { String(decoding: try wireEncoder.encode(self), as: UTF8.self) }

    static func decode(_ text: String) -> PairingInfo? {
        guard let info = try? wireDecoder.decode(PairingInfo.self, from: Data(text.utf8)),
              info.v == 1, info.kind == "ios", SessionSecret(base64url: info.key) != nil,
              !info.service.isEmpty, info.service.count <= 63, !info.token.isEmpty else { return nil }
        return info
    }
}

enum Net {
    /// TCP + TLS 1.2 with a pre-shared key (no certificates to generate or pin), with
    /// peer-to-peer Wi-Fi (AWDL) allowed so two iPhones connect with no router at all.
    static func parameters(secret: SessionSecret) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let psk = secret.pskKey.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("twinkle".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, psk as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        // Every link does a full PSK handshake. Network.framework otherwise caches the TLS session per
        // address and tries to resume it on the next connection to the same receiver, and that resumed
        // handshake could stall until the dial timed out (seen when sending twice in a row).
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10

        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        params.serviceClass = .responsiveData
        return params
    }

    /// Opens one more link to the receiver each time it is called (control first, then one per stream).
    static func dialer(to endpoint: NWEndpoint, secret: SessionSecret, timeout: TimeInterval = 15) -> @Sendable () async throws -> Link {
        return {
            let link = NWLink(connection: NWConnection(to: endpoint, using: parameters(secret: secret)))
            try await link.start(timeout: timeout)
            return link
        }
    }

    static func bonjourEndpoint(service: String) -> NWEndpoint {
        .service(name: service, type: WireProtocol.bonjourType, domain: "local.", interface: nil)
    }

    static func randomToken() -> String {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }.base64urlEncoded
    }
}

/// Accepts links for a [Receiver] and, when given a service name, advertises it over Bonjour.
final class TransferListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.twinkle.listener")

    init(secret: SessionSecret, serviceName: String?, port: NWEndpoint.Port = .any) throws {
        listener = try NWListener(using: Net.parameters(secret: secret), on: port)
        if let serviceName {
            listener.service = NWListener.Service(name: serviceName, type: WireProtocol.bonjourType)
        }
    }

    /// Starts listening; returns the bound port once ready. Each accepted link is passed to `onLink`.
    func start(onLink: @escaping @Sendable (Link) async -> Void) async throws -> NWEndpoint.Port {
        listener.newConnectionHandler = { connection in
            let link = NWLink(connection: connection)
            Task {
                do {
                    try await link.start(timeout: 15)
                } catch {
                    link.close()
                    return
                }
                await onLink(link)
            }
        }
        let once = Locked(false)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NWEndpoint.Port, Error>) in
            let finish: @Sendable (Result<NWEndpoint.Port, Error>) -> Void = { result in
                let first = once.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if first { cont.resume(with: result) }
            }
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if let port = listener.port { finish(.success(port)) }
                case .failed(let error):
                    finish(.failure(error))
                case .cancelled:
                    finish(.failure(TransferError.closed))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }
}

extension Data {
    init?(base64url: String) {
        var s = base64url.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }

    var base64urlEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
