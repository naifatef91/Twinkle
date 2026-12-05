import PhotosUI
import SwiftUI

struct SendView: View {
    @StateObject private var model: SendModel
    @StateObject private var nearby: NearbyBrowser
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var showScanner = false

    init(model: @autoclosure @escaping () -> SendModel = SendModel(),
         nearby: @autoclosure @escaping () -> NearbyBrowser = NearbyBrowser()) {
        _model = StateObject(wrappedValue: model())
        _nearby = StateObject(wrappedValue: nearby())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                switch model.phase {
                case .picking:
                    pickingSection
                case .pairing(let code):
                    pairingSection(code)
                case .preparing:
                    ProgressView("send.preparing").padding(.top, 60)
                case .connecting:
                    ProgressView("send.connecting").padding(.top, 60)
                case .transferring:
                    if let stats = model.stats {
                        ProgressCard(stats: stats, title: String(format: NSLocalizedString("progress.sending %@", comment: ""), model.peer))
                    }
                    KeepOpenNote()
                case .done:
                    doneSection
                case .failed(let message):
                    ErrorCard(message: message, actionTitle: "send.retry") {
                        model.backToPicking()
                        showScanner = true
                    }
                }
            }
            .padding()
        }
        .navigationTitle("send.title")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addFiles(urls) }
        }
        .onChange(of: photoSelection) { selection in
            guard !selection.isEmpty else { return }
            Task {
                await model.addPhotos(selection)
                photoSelection = []
            }
        }
        .sheet(isPresented: $showScanner) {
            ScannerSheet { info in
                showScanner = false
                model.send(to: info)
            }
        }
        .onAppear { nearby.start() }
        .onDisappear {
            model.cancel()
            nearby.stop()
        }
    }

    private var pickingSection: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                PhotosPicker(selection: $photoSelection, matching: .any(of: [.images, .videos]), photoLibrary: .shared()) {
                    Label("send.pick.photos", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                Button {
                    showFiles = true
                } label: {
                    Label("send.pick.files", systemImage: "folder")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }

            if model.importing {
                ProgressView("send.importing")
            }

            if let notice = model.notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if model.items.isEmpty {
                Text("send.empty")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 40)
            } else {
                VStack(spacing: 10) {
                    ForEach(model.folders) { folder in
                        HStack {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading) {
                                Text(folder.name).lineLimit(1)
                                Text("send.folder.detail \(folder.count) \(Format.bytes(folder.size))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                model.removeFolder(folder)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel(Text("common.remove"))
                        }
                    }
                    ForEach(model.looseItems) { item in
                        HStack {
                            FileRow(name: item.name, size: item.size)
                            Button(role: .destructive) {
                                model.remove(item)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel(Text("common.remove"))
                        }
                    }
                }
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

                Text("send.summary \(model.items.count) \(Format.bytes(model.totalBytes))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button {
                showScanner = true
            } label: {
                BigActionLabel(title: "send.scan", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.items.isEmpty || model.importing)

            nearbySection
        }
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("send.nearby.title")
                    .font(.headline)
                Spacer()
                ProgressView()
            }
            if nearby.peers.isEmpty {
                Text("send.nearby.empty")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(nearby.peers) { peer in
                Button {
                    model.send(to: peer)
                } label: {
                    HStack {
                        Image(systemName: "iphone")
                        Text(peer.name)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                }
                .disabled(model.items.isEmpty || model.importing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func pairingSection(_ code: String?) -> some View {
        VStack(spacing: 16) {
            if let code {
                Text("send.pair.code")
                    .font(.headline)
                Text(verbatim: code)
                    .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                    .environment(\.layoutDirection, .leftToRight)
                Text("send.pair.hint")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("send.connecting")
            }
            Button("common.cancel", role: .cancel) { model.cancel() }
                .buttonStyle(.bordered)
        }
        .padding(.top, 40)
    }

    private var doneSection: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
            Text("send.done.title")
                .font(.title2.bold())
            if let result = model.result {
                Text("send.done.detail \(Format.bytes(result.bytesSent))")
                if !result.skippedFiles.isEmpty {
                    Text("send.done.skipped \(result.skippedFiles.count)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !result.incompleteFiles.isEmpty {
                    Text("send.done.incomplete \(result.incompleteFiles.count)")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            Button {
                model.reset()
            } label: {
                BigActionLabel(title: "send.again", systemImage: "plus.circle")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 40)
    }
}

/// Full-screen camera that accepts only Twinkle iPhone pairing codes.
struct ScannerSheet: View {
    let onPaired: (PairingInfo) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QRScannerView(accept: { PairingInfo.decode($0) != nil }) { code in
                if let info = PairingInfo.decode(code) { onPaired(info) }
            }
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                Text("scan.hint")
                    .padding()
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 40)
            }
            .navigationTitle("scan.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                }
            }
        }
    }
}
