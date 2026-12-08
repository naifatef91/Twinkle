import AVFoundation
import CoreImage.CIFilterBuiltins
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Format {
    static func bytes(_ count: Int64) -> String {
        // Western digits, like every other number in the app (ByteCountFormatter follows the device's digits).
        count.formatted(.byteCount(style: .file).locale(.latinDigits))
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        bytes(Int64(bytesPerSecond))
    }
}

enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

enum PhotoSaver {
    static func canSave(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }

    /// Adds the photos and videos among `urls` to the library; returns how many were saved.
    static func save(_ urls: [URL]) async throws -> Int {
        let media = urls.filter(canSave)
        guard !media.isEmpty else { return 0 }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CocoaError(.userCancelled) }
        try await PHPhotoLibrary.shared().performChanges {
            for url in media {
                let isVideo = UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
                PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            }
        }
        return media.count
    }
}

/// Opens the Files app at Twinkle's folder (On My iPhone › Twinkle).
enum FilesApp {
    @MainActor static func openReceivedFolder() {
        guard let docs = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true),
              let url = URL(string: "shareddocuments://" + docs.path) else { return }
        UIApplication.shared.open(url)
    }
}

/// Camera QR scanner. Calls `onCode` once with the first code `accept` approves.
struct QRScannerView: UIViewControllerRepresentable {
    var accept: (String) -> Bool
    /// Called when there is no camera to scan with (access denied, or no camera), so the sheet can hide its aiming hint.
    var onBlocked: () -> Void = {}
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.accept = accept
        controller.onCode = onCode
        controller.onBlocked = onBlocked
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var accept: ((String) -> Bool)?
    var onCode: ((String) -> Void)?
    var onBlocked: (() -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                if granted { self.configure() } else { self.showMessage(NSLocalizedString("scan.denied", comment: ""), openSettings: true) }
            }
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            showMessage(NSLocalizedString("scan.unavailable", comment: ""))
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered,
              let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
              accept?(code) ?? true else { return }
        delivered = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCode?(code)
    }

    /// The message in place of the camera. When access was denied, a button opens Twinkle's page in Settings,
    /// so the user isn't left on a black screen with Cancel as the only way out.
    private func showMessage(_ text: String, openSettings: Bool = false) {
        onBlocked?()
        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [label])
        stack.axis = .vertical
        stack.spacing = 20
        stack.alignment = .center
        if openSettings {
            var config = UIButton.Configuration.filled()
            config.title = NSLocalizedString("scan.open.settings", comment: "")
            config.cornerStyle = .large
            config.baseBackgroundColor = UIColor(Tw.accent)
            config.baseForegroundColor = UIColor(Tw.onAccent)
            config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 24, bottom: 14, trailing: 24)
            let button = UIButton(configuration: config, primaryAction: UIAction { _ in
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            })
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            stack.addArrangedSubview(button)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
    }
}
