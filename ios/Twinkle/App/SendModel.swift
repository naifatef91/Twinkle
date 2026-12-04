import Network
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A file picked for sending. Files from the Files app stay where they are (security-scoped);
/// photos and videos are exported to a temporary folder first.
struct PickedItem: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let size: Int64
    let scoped: Bool

    var name: String { url.lastPathComponent }
}

/// Send screen state: the picked files, then one session to the scanned receiver.
@MainActor
final class SendModel: ObservableObject {
    enum Phase: Equatable {
        case picking
        case preparing
        case connecting
        case transferring
        case done
        case failed(String)
    }

    @Published private(set) var items: [PickedItem] = []
    @Published private(set) var phase: Phase = .picking
    @Published private(set) var stats: TransferStats?
    @Published private(set) var peer = ""
    @Published private(set) var result: SenderResult?
    @Published private(set) var importing = false

    private var task: Task<Void, Never>?

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    func addFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                if scoped { url.stopAccessingSecurityScopedResource() }
                continue
            }
            items.append(PickedItem(url: url, size: Int64(values?.fileSize ?? 0), scoped: scoped))
        }
    }

    func addPhotos(_ selection: [PhotosPickerItem]) async {
        guard !selection.isEmpty else { return }
        importing = true
        defer { importing = false }
        for (n, item) in selection.enumerated() {
            if let url = await Self.export(item, index: n) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                items.append(PickedItem(url: url, size: Int64(size), scoped: false))
            }
        }
    }

    func remove(_ item: PickedItem) {
        items.removeAll { $0.id == item.id }
        release(item)
    }

    /// Back to an empty list after a finished session.
    func reset() {
        items.forEach(release)
        items = []
        stats = nil
        result = nil
        phase = .picking
    }

    func send(to info: PairingInfo) {
        guard let secret = SessionSecret(base64url: info.key), !items.isEmpty else { return }
        task?.cancel()
        phase = .preparing
        result = nil
        let picked = items
        let name = DeviceName.current
        task = Task {
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            do {
                let sendItems = try await Task.detached(priority: .userInitiated) {
                    try picked.enumerated().map { try SendItem.make(id: $0.offset + 1, url: $0.element.url) }
                }.value
                phase = .connecting
                let sender = Sender(
                    dial: Net.dialer(to: Net.bonjourEndpoint(service: info.service), secret: secret, timeout: 20),
                    token: info.token, deviceName: name, items: sendItems,
                    onPlanned: { [weak self] stats, peer in
                        Task { @MainActor in
                            self?.stats = stats
                            self?.peer = peer.isEmpty ? info.name : peer
                            self?.phase = .transferring
                        }
                    }
                )
                result = try await sender.run()
                phase = .done
            } catch {
                phase = Task.isCancelled ? .picking : .failed(Self.message(for: error))
            }
            stats = nil
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func backToPicking() {
        if case .failed = phase { phase = .picking }
    }

    private func release(_ item: PickedItem) {
        if item.scoped { item.url.stopAccessingSecurityScopedResource() }
    }

    static func message(for error: Error) -> String {
        switch error as? TransferError {
        case .declined:
            return NSLocalizedString("send.error.declined", comment: "")
        case .peer:
            return NSLocalizedString("send.error.code", comment: "")
        case .timeout, .closed:
            return NSLocalizedString("send.error.unreachable", comment: "")
        default:
            if error is NWError { return NSLocalizedString("send.error.unreachable", comment: "") }
            return error.localizedDescription
        }
    }

    /// Writes one picked photo or video to a temporary file the sender can read.
    private static func export(_ item: PhotosPickerItem, index: Int) async -> URL? {
        if let file = try? await item.loadTransferable(type: PickedFile.self) { return file.url }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "bin"
        let dir = PickedFile.newOutboxFolder()
        let url = dir.appendingPathComponent("Photo-\(index + 1).\(ext)")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

/// A photo or video exported by the Photos picker, keeping its original file name.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
        FileRepresentation(importedContentType: .item) { try copy($0) }
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedFile {
        let dest = newOutboxFolder().appendingPathComponent(received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: dest)
        return PickedFile(url: dest)
    }

    static func newOutboxFolder() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
