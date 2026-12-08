import PhotosUI
import SwiftUI

struct SendView: View {
    @StateObject private var model: SendModel
    @StateObject private var nearby: NearbyBrowser
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var showScanner = false

    @MainActor
    init(model: SendModel? = nil, nearby: NearbyBrowser? = nil) {
        _model = StateObject(wrappedValue: model ?? SendModel())
        _nearby = StateObject(wrappedValue: nearby ?? NearbyBrowser())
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
                    WaitingView(title: "send.preparing")
                case .connecting:
                    WaitingView(title: "send.connecting")
                case .transferring:
                    if let stats = model.stats {
                        ProgressCard(stats: stats, title: String(format: NSLocalizedString("progress.sending %@", comment: ""), model.peer))
                    }
                    KeepOpenNote()
                        .padding(.top, 24)
                case .done:
                    doneSection
                case .failed(let message):
                    ErrorCard(message: message, actionTitle: "send.retry") {
                        model.backToPicking()
                        showScanner = true
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .twScreen()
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

    private var canSend: Bool { !model.items.isEmpty && !model.importing }

    private var pickingSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            PickerButtons {
                PhotosPicker(selection: $photoSelection, matching: .any(of: [.images, .videos]), photoLibrary: .shared()) {
                    IconLabel("send.pick.photos", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.twSecondary)
            } files: {
                showFiles = true
            }

            if model.importing {
                HStack(spacing: 10) {
                    ProgressView().tint(Tw.accent)
                    Text("send.importing")
                        .font(Tw.body(14, relativeTo: .callout))
                        .foregroundStyle(Tw.muted)
                }
            }

            if let notice = model.notice {
                NoticeText(text: notice)
            }

            if model.items.isEmpty {
                emptyState
            } else {
                selectionList
            }

            // Says why the button below is greyed out: it waits for something to send. Above it, not under:
            // at the largest text sizes a line under the button scrolled out of view.
            if model.items.isEmpty && !model.importing {
                Text("send.scan.needs.files")
                    .font(Tw.body(14, relativeTo: .footnote))
                    .foregroundStyle(Tw.muted)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .accessibilityHidden(true)
            }

            Button {
                showScanner = true
            } label: {
                IconLabel("send.scan", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.twPrimary)
            .disabled(!canSend)
            .accessibilityHint(canSend ? Text("") : Text("send.scan.needs.files"))

            nearbySection
                .padding(.top, 8)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.up.on.square")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Tw.muted)
                .accessibilityHidden(true)
            Text("send.empty")
                .font(Tw.body(15, relativeTo: .body))
                .foregroundStyle(Tw.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("send.empty"))
        .overlay(
            RoundedRectangle(cornerRadius: Tw.radius, style: .continuous)
                .strokeBorder(Tw.line, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        )
    }

    private var selectionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("send.summary \(model.items.count) \(Format.bytes(model.totalBytes))")
                    .font(Tw.display(17, .semibold, relativeTo: .headline))
                Spacer()
            }
            VStack(spacing: 0) {
                let folders = model.folders
                let loose = model.looseItems
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    if index > 0 { RowDivider() }
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Tw.accent)
                            .frame(width: 32, height: 32)
                            .background(Tw.line.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(folder.name)
                                .font(Tw.body(15, .medium, relativeTo: .body))
                                .lineLimit(1)
                            Text("send.folder.detail \(folder.count) \(Format.bytes(folder.size))")
                                .font(Tw.body(13, relativeTo: .footnote))
                                .foregroundStyle(Tw.muted)
                        }
                        Spacer(minLength: 8)
                        RemoveButton { model.removeFolder(folder) }
                    }
                    .padding(.vertical, 6)
                }
                ForEach(Array(loose.enumerated()), id: \.element.id) { index, item in
                    if index > 0 || !folders.isEmpty { RowDivider() }
                    HStack(spacing: 0) {
                        FileRow(name: item.name, size: item.size)
                        RemoveButton { model.remove(item) }
                    }
                    .padding(.vertical, 2)
                }
            }
            .twSurface(padding: 12)
        }
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionHeading(title: "send.nearby.title")
                ProgressView()
                    .controlSize(.small)
                    .tint(Tw.muted)
                    .accessibilityLabel(Text("send.nearby.searching"))
            }
            VStack(spacing: 0) {
                if nearby.peers.isEmpty {
                    Text("send.nearby.empty")
                        .font(Tw.body(14, relativeTo: .footnote))
                        .foregroundStyle(Tw.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                }
                ForEach(Array(nearby.peers.enumerated()), id: \.element.id) { index, peer in
                    if index > 0 { RowDivider() }
                    Button {
                        model.send(to: peer)
                    } label: {
                        HStack(spacing: 12) {
                            IconBadge(systemImage: "iphone")
                            Text(peer.name)
                                .font(Tw.body(16, .medium, relativeTo: .body))
                                .foregroundStyle(Tw.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Tw.muted)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .opacity(canSend ? 1 : 0.45)
                }
            }
            .twSurface(padding: 12)
        }
    }

    private func pairingSection(_ code: String?) -> some View {
        VStack(spacing: 20) {
            if let code {
                Text("send.pair.code")
                    .font(Tw.display(22, .bold, relativeTo: .title2))
                DigitTiles(code: code, size: 48)
                Text("send.pair.hint")
                    .font(Tw.body(15, relativeTo: .body))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Tw.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                WaitingView(title: "send.connecting")
            }
            Button("common.cancel", role: .cancel) { model.cancel() }
                .buttonStyle(.twSecondary)
                .padding(.top, 8)
        }
        .padding(.top, 48)
    }

    private var doneSection: some View {
        VStack(spacing: 14) {
            DoneMark()
            Text("send.done.title")
                .font(Tw.display(28, .bold, relativeTo: .title))
            if let result = model.result {
                Text("send.done.detail \(Format.bytes(result.bytesSent))")
                    .font(Tw.body(16, relativeTo: .body))
                    .foregroundStyle(Tw.muted)
                if !result.skippedFiles.isEmpty {
                    Text("send.done.skipped \(result.skippedFiles.count)")
                        .font(Tw.body(14, relativeTo: .footnote))
                        .foregroundStyle(Tw.muted)
                        .multilineTextAlignment(.center)
                }
                if !result.incompleteFiles.isEmpty {
                    Text("send.done.incomplete \(result.incompleteFiles.count)")
                        .font(Tw.body(14, .medium, relativeTo: .footnote))
                        .foregroundStyle(Tw.warn)
                        .multilineTextAlignment(.center)
                }
            }
            Button {
                model.reset()
            } label: {
                IconLabel("send.again", systemImage: "plus")
            }
            .buttonStyle(.twPrimary)
            .padding(.top, 12)
        }
        .padding(.top, 48)
    }
}

/// Full-screen camera that accepts only Twinkle iPhone pairing codes.
struct ScannerSheet: View {
    let onPaired: (PairingInfo) -> Void
    @Environment(\.dismiss) private var dismiss
    /// No camera to scan with: the "point the camera" hint would contradict the message on screen.
    @State private var blocked = false

    var body: some View {
        NavigationStack {
            QRScannerView(accept: { PairingInfo.decode($0) != nil }, onBlocked: { blocked = true }) { code in
                if let info = PairingInfo.decode(code) { onPaired(info) }
            }
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                if !blocked { scanHint }
            }
            .navigationTitle("scan.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
        }
    }

    private var scanHint: some View {
        Text("scan.hint")
            .font(Tw.body(15, .medium, relativeTo: .callout))
            .foregroundStyle(Tw.indigo)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Tw.star, in: Capsule())
            .padding(.bottom, 40)
    }
}
