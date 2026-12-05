import PhotosUI
import SwiftUI
import UIKit

/// PC screen state: runs the server while the screen is open and mirrors its status once a second.
@MainActor
final class PcModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var failure: String?
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var addresses: [PcServer.Address] = []
    @Published private(set) var snapshot = PcServer.Snapshot()
    @Published private(set) var shared: [PcServer.SharedFile] = []
    @Published private(set) var importing = false

    private var server: PcServer?
    private var timer: Timer?
    private var scopedURLs: [URL] = []

    var connected: Bool {
        guard let seen = snapshot.lastSeen else { return false }
        return Date().timeIntervalSince(seen) < 6
    }

    /// Screenshot demo: shows prepared state and never starts the server.
    var isDemo = false

    func start() async {
        guard server == nil, !isDemo else { return }
        failure = nil
        do {
            let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let server = try PcServer(phoneName: DeviceName.current, uploadsDir: docs)
            server.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
            self.server = server
            port = try await server.start()
            running = true
            UIApplication.shared.isIdleTimerDisabled = true
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        } catch {
            server = nil
            failure = error.localizedDescription
        }
    }

    func stop() {
        if isDemo { return }
        timer?.invalidate()
        timer = nil
        server?.stop()
        server = nil
        running = false
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs = []
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func refresh() {
        guard let server else { return }
        let snap = server.snapshot
        if snap != snapshot { snapshot = snap }
        let files = server.sharedFiles
        if files != shared { shared = files }
        let addrs = PcServer.addresses()
        if addrs != addresses { addresses = addrs }
    }

    func renewPin() {
        server?.renewPin()
    }

    func addFiles(_ urls: [URL]) {
        var keep: [URL] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                if scoped { url.stopAccessingSecurityScopedResource() }
                continue
            }
            if scoped { scopedURLs.append(url) }
            keep.append(url)
        }
        server?.share(keep)
    }

    func addPhotos(_ selection: [PhotosPickerItem]) async {
        guard !selection.isEmpty else { return }
        importing = true
        defer { importing = false }
        var urls: [URL] = []
        for (n, item) in selection.enumerated() {
            if let url = await SendModel.export(item, index: n) { urls.append(url) }
        }
        server?.share(urls)
    }

    func unshare(_ file: PcServer.SharedFile) {
        server?.unshare(id: file.id)
    }

    /// "http://192.168.1.20:8080" for one address.
    func link(for address: PcServer.Address) -> String {
        port == 80 ? "http://\(address.ip)" : "http://\(address.ip):\(port)"
    }
}

#if DEBUG
extension PcModel {
    /// PC mode with a computer signed in, as in the App Store screenshots.
    static func demoConnected(shared: [(String, Int64)], uploaded: [String]) -> PcModel {
        let model = PcModel()
        model.isDemo = true
        model.running = true
        model.port = PcServer.defaultPort
        model.addresses = [PcServer.Address(kind: "wifi", ip: "192.168.1.24")]
        model.shared = shared.enumerated().map { n, file in
            PcServer.SharedFile(id: n + 1, url: URL(fileURLWithPath: "/demo/\(file.0)"), name: file.0, size: file.1)
        }
        model.snapshot = PcServer.Snapshot(pin: "583014", bytesServed: 1_240_000_000, bytesReceived: 86_000_000,
                                           lastSeen: .distantFuture, lastClient: "192.168.1.31", uploaded: uploaded)
        return model
    }
}
#endif
