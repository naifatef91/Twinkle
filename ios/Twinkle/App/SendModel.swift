import Network
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A file picked for sending. Files from the Files app stay where they are (security-scoped);
/// photos and videos are exported to a temporary folder first. Files that came from a picked
/// folder share a `group` and carry the folder path they land in on the receiver.
struct PickedItem: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let size: Int64
    let scoped: Bool
    var path: String = ""
    var group: UUID?

    var name: String { url.lastPathComponent }
}

/// One picked folder, shown as a single row.
struct PickedFolder: Identifiable {
    let id: UUID
    let name: String
    let count: Int
    let size: Int64
}

/// Send screen state: the picked files, then one session to the chosen receiver.
@MainActor
final class SendModel: ObservableObject {
    enum Phase: Equatable {
        case picking
        /// Waiting for the receiver to approve; the confirmation code once both keys are exchanged.
        case pairing(String?)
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
    @Published private(set) var notice: String?

    private var task: Task<Void, Never>?
    /// Security-scoped folders, released when their files are removed.
    private var folderScopes: [UUID: URL] = [:]

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    /// Loose files, one row each.
    var looseItems: [PickedItem] { items.filter { $0.group == nil } }

    /// Picked folders, one row each.
    var folders: [PickedFolder] {
        var order: [UUID] = []
        var byGroup: [UUID: (name: String, count: Int, size: Int64)] = [:]
        for item in items {
            guard let g = item.group else { continue }
            if byGroup[g] == nil {
                order.append(g)
                byGroup[g] = (item.path.split(separator: "/").first.map(String.init) ?? item.path, 0, 0)
            }
            byGroup[g]!.count += 1
            byGroup[g]!.size += item.size
        }
        return order.map { PickedFolder(id: $0, name: byGroup[$0]!.name, count: byGroup[$0]!.count, size: byGroup[$0]!.size) }
    }

    func addFiles(_ urls: [URL]) {
        notice = nil
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                addFolder(url, scoped: scoped)
                continue
            }
            items.append(PickedItem(url: url, size: Int64(values?.fileSize ?? 0), scoped: scoped))
        }
    }

    private func addFolder(_ url: URL, scoped: Bool) {
        let room = Receiver.maxFiles - items.count
        do {
            let entries = try FolderScan.files(in: url, limit: max(room, 0))
            guard !entries.isEmpty else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                notice = NSLocalizedString("send.folder.empty", comment: "")
                return
            }
            let group = UUID()
            if scoped { folderScopes[group] = url }
            for e in entries {
                items.append(PickedItem(url: e.url, size: e.size, scoped: false, path: e.path, group: group))
            }
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            notice = String(format: NSLocalizedString("send.folder.too.many %lld", comment: ""), Receiver.maxFiles)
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

    func removeFolder(_ folder: PickedFolder) {
        items.removeAll { $0.group == folder.id }
        folderScopes.removeValue(forKey: folder.id)?.stopAccessingSecurityScopedResource()
    }

    /// Back to an empty list after a finished session.
    func reset() {
        items.forEach(release)
        items = []
        folderScopes.values.forEach { $0.stopAccessingSecurityScopedResource() }
        folderScopes = [:]
        stats = nil
        result = nil
        notice = nil
        phase = .picking
    }

    /// Sends to a receiver whose QR code was scanned.
    func send(to info: PairingInfo) {
        guard !items.isEmpty else { return }
        task?.cancel()
        task = Task { await run(info: info) }
    }

    /// Sends to a nearby iPhone picked from the list: pair first (the receiver approves), then send.
    func send(to nearby: NearbyBrowser.Peer) {
        guard !items.isEmpty else { return }
        task?.cancel()
        phase = .pairing(nil)
        let name = DeviceName.current
        task = Task {
            do {
                let info = try await PairingClient.pair(endpoint: nearby.endpoint, myName: name) { [weak self] code in
                    Task { @MainActor in
                        if case .pairing = self?.phase { self?.phase = .pairing(code) }
                    }
                }
                await run(info: info)
            } catch {
                phase = Task.isCancelled ? .picking : .failed(Self.message(for: error))
            }
        }
    }

    private func run(info: PairingInfo) async {
        guard let secret = SessionSecret(base64url: info.key) else { return }
        phase = .preparing
        result = nil
        let picked = items
        let name = DeviceName.current
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        do {
            let sendItems = try await Task.detached(priority: .userInitiated) {
                try picked.enumerated().map { try SendItem.make(id: $0.offset + 1, url: $0.element.url, path: $0.element.path) }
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

    func cancel() {
        task?.cancel()
        task = nil
        if case .pairing = phase { phase = .picking }
    }

    func backToPicking() {
        if case .failed = phase { phase = .picking }
    }

    private func release(_ item: PickedItem) {
        if item.scoped { item.url.stopAccessingSecurityScopedResource() }
    }

    static func message(for error: Error) -> String {
        switch error as? TransferError {
        case .declined(let reason):
            return NSLocalizedString(reason == "busy" ? "send.error.busy" : "send.error.declined", comment: "")
        case .peer:
            return NSLocalizedString("send.error.code", comment: "")
        case .timeout, .closed:
            return NSLocalizedString("send.error.unreachable", comment: "")
        default:
            // The handshake failed: the receiver's key changed (it reopened its Receive screen).
            if let nw = error as? NWError, case .tls = nw { return NSLocalizedString("send.error.code", comment: "") }
            if error is NWError { return NSLocalizedString("send.error.unreachable", comment: "") }
            return error.localizedDescription
        }
    }

    /// Writes one picked photo or video to a temporary file the sender can read.
    static func export(_ item: PhotosPickerItem, index: Int) async -> URL? {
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

#if DEBUG
extension SendModel {
    /// Send screen in a given phase with sample files, as in the App Store screenshots.
    /// Files: (name, size, folder path); files sharing a folder path show as one folder row.
    static func demo(files: [(String, Int64, String)], phase: Phase = .picking, peer: String = "",
                     progress: Double = 0, speed: Double = 0) -> SendModel {
        let model = SendModel()
        var groups: [String: UUID] = [:]
        model.items = files.map { name, size, path in
            var item = PickedItem(url: URL(fileURLWithPath: "/demo/\(name)"), size: size, scoped: false, path: path)
            if !path.isEmpty {
                let root = String(path.split(separator: "/").first ?? "")
                item.group = groups[root] ?? { let g = UUID(); groups[root] = g; return g }()
            }
            return item
        }
        model.phase = phase
        model.peer = peer
        if phase == .transferring {
            let entries = model.items.enumerated().map { FileEntry(id: $0.offset + 1, name: $0.element.name, size: $0.element.size) }
            let total = entries.reduce(0) { $0 + $1.size }
            let done = Int64(Double(total) * progress)
            let elapsed = speed > 0 ? Double(done) / speed : 1
            let stats = TransferStats(files: entries, skipped: [], prefilled: [1: done], startedAt: Date().addingTimeInterval(-elapsed))
            model.stats = stats
        }
        return model
    }
}
#endif
