import SwiftUI
import UIKit

/// Receive screen state: advertises this iPhone over Bonjour, shows the pairing QR code,
/// asks the user about each incoming session and tracks what arrived.
@MainActor
final class ReceiveModel: ObservableObject {
    enum Phase: Equatable {
        case starting
        case waiting
        case transferring
        case failed(String)
    }

    struct Incoming: Identifiable {
        let id = UUID()
        let peer: String
        let count: Int
        let bytes: Int64
    }

    @Published private(set) var phase: Phase = .starting
    @Published private(set) var qrText: String?
    @Published private(set) var stats: TransferStats?
    @Published private(set) var peer = ""
    @Published private(set) var received: [URL] = []
    @Published private(set) var notice: String?
    @Published var incoming: Incoming?
    /// A nearby iPhone asking to pair (no QR code): its name and the code both screens show.
    @Published var pairRequest: PairRequest?

    struct PairRequest: Identifiable {
        let id = UUID()
        let peer: String
        let code: String
    }

    private var listener: TransferListener?
    private var receiver: Receiver?
    private var decision: CheckedContinuation<Bool, Never>?
    private var pairDecision: CheckedContinuation<Bool, Never>?
    private var pairing: PairingListener?
    /// Set when the user approved a nearby pairing, so the files that follow are not asked about twice.
    private var approvedAt: Date?

    /// Screenshot demo: shows prepared state and never opens a listener.
    var isDemo = false

    func start() async {
        if isDemo { return }
        stop()
        phase = .starting
        notice = nil
        let secret = SessionSecret.random()
        let token = Net.randomToken()
        let service = "Twinkle-\(Int.random(in: 1000...9999))"
        let name = DeviceName.current
        do {
            let store = try FileReceiveStore.standard()
            var callbacks = Receiver.Callbacks()
            callbacks.onIncoming = { [weak self] manifest, peer in
                guard let self else { return false }
                if await self.consumeApproval() { return true }
                return await self.ask(manifest, peer)
            }
            callbacks.onPlanned = { [weak self] stats, peer in
                Task { @MainActor in self?.planned(stats, peer) }
            }
            callbacks.onSessionDone = { [weak self] result in
                Task { @MainActor in self?.finished(result) }
            }
            callbacks.onDropped = { [weak self] _ in
                Task { @MainActor in self?.dropped() }
            }
            callbacks.onAbuse = { [weak self] in
                Task { @MainActor in await self?.start() }
            }
            let receiver = Receiver(token: token, deviceName: name, store: store, callbacks: callbacks)
            let listener = try TransferListener(secret: secret, serviceName: service)
            self.receiver = receiver
            self.listener = listener
            _ = try await listener.start { link in await receiver.admit(link) }
            let info = PairingInfo(service: service, key: secret.base64url, token: token, name: name)
            qrText = try info.encoded()
            phase = .waiting
            // Nearby list: a failure here only loses the QR-free path, so the QR code keeps working.
            if let pairing = try? PairingListener(info: info, serviceName: service, displayName: name, ask: { [weak self] peer, code in
                await self?.askPair(peer, code) ?? false
            }) {
                self.pairing = pairing
                _ = try? await pairing.start()
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func stop() {
        if isDemo { return }
        answer(false)
        answerPair(false)
        pairing?.stop()
        pairing = nil
        approvedAt = nil
        receiver?.stop()
        listener?.stop()
        receiver = nil
        listener = nil
        qrText = nil
        stats = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func answer(_ accept: Bool) {
        let pending = decision
        decision = nil
        incoming = nil
        pending?.resume(returning: accept)
    }

    func answerPair(_ accept: Bool) {
        let pending = pairDecision
        pairDecision = nil
        pairRequest = nil
        if accept { approvedAt = Date() }
        pending?.resume(returning: accept)
    }

    private func askPair(_ peer: String, _ code: String) async -> Bool {
        guard pairDecision == nil else { return false }
        pairRequest = PairRequest(peer: peer, code: code)
        return await withCheckedContinuation { pairDecision = $0 }
    }

    private func consumeApproval() -> Bool {
        guard let at = approvedAt, Date().timeIntervalSince(at) < 120 else { return false }
        approvedAt = nil
        return true
    }

    private func ask(_ manifest: TransferManifest, _ peer: String) async -> Bool {
        guard decision == nil else { return false }
        incoming = Incoming(peer: peer, count: manifest.files.count, bytes: manifest.totalBytes)
        return await withCheckedContinuation { decision = $0 }
    }

    private func planned(_ stats: TransferStats, _ peer: String) {
        self.stats = stats
        self.peer = peer
        notice = nil
        phase = .transferring
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func finished(_ result: ReceiverResult) {
        received.insert(contentsOf: result.completed, at: 0)
        stats = nil
        if !result.incompleteFiles.isEmpty {
            notice = String(format: NSLocalizedString("receive.incomplete %lld", comment: ""), result.incompleteFiles.count)
        }
        if phase == .transferring { phase = .waiting }
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func dropped() {
        stats = nil
        notice = NSLocalizedString("receive.dropped", comment: "")
        if phase == .transferring { phase = .waiting }
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

enum DeviceName {
    @MainActor static var current: String { NameSanitizer.displayLabel(UIDevice.current.name) }
}

#if DEBUG
extension ReceiveModel {
    /// Receive screen waiting for a sender, as in the App Store screenshots.
    static func demoWaiting() -> ReceiveModel {
        let model = ReceiveModel()
        model.isDemo = true
        let info = PairingInfo(service: "Twinkle-4827", key: SessionSecret.random().base64url, token: Net.randomToken(), name: "iPhone")
        model.qrText = try? info.encoded()
        model.phase = .waiting
        return model
    }
}
#endif
