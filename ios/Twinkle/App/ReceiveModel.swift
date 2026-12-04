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

    private var listener: TransferListener?
    private var receiver: Receiver?
    private var decision: CheckedContinuation<Bool, Never>?

    func start() async {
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
                await self?.ask(manifest, peer) ?? false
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
            qrText = try PairingInfo(service: service, key: secret.base64url, token: token, name: name).encoded()
            phase = .waiting
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func stop() {
        answer(false)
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
