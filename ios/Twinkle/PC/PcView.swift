import PhotosUI
import SwiftUI

struct PcView: View {
    @StateObject private var model: PcModel
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var copied: String?

    @MainActor
    init(model: PcModel? = nil) {
        _model = StateObject(wrappedValue: model ?? PcModel())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                if let failure = model.failure {
                    ErrorCard(message: failure, actionTitle: "receive.retry") {
                        Task { await model.start() }
                    }
                } else if !model.running {
                    WaitingView(title: "receive.starting")
                } else {
                    connectSection
                    sharedSection
                    if !model.snapshot.uploaded.isEmpty { uploadedSection }
                    KeepOpenNote()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .twScreen()
        .navigationTitle("pc.title")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.start() }
        .onDisappear { model.stop() }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addFiles(urls) }
        }
        .onChange(of: photoSelection) { selection in
            guard !selection.isEmpty else { return }
            Task {
                await model.addPhotos(selection)
                photoSelection = []
            }
        }
    }

    private var connectSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            statusLine

            if model.addresses.isEmpty {
                NoticeText(text: NSLocalizedString("pc.no.network", comment: ""))
            } else {
                Step(number: 1, text: "pc.step.network") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.addresses, id: \.self) { address in
                            addressRow(address)
                        }
                    }
                }
                Step(number: 2, text: "pc.step.open") {
                    VStack(alignment: .leading, spacing: 10) {
                        if let pin = model.snapshot.pin {
                            DigitTiles(code: pin, size: 34, grouped: pin.count == 6)
                        } else {
                            Text(verbatim: "— — —")
                                .font(Tw.display(34, .semibold, relativeTo: .largeTitle))
                                .foregroundStyle(Tw.muted)
                        }
                        Button {
                            model.renewPin()
                        } label: {
                            IconLabel("pc.pin.renew", systemImage: "arrow.clockwise")
                                .font(Tw.body(14, .medium, relativeTo: .footnote))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(Tw.accent)
                    }
                }
            }

            Text("pc.hotspot.hint")
                .font(Tw.body(13, relativeTo: .footnote))
                .foregroundStyle(Tw.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Green when a browser has opened the page, quiet grey while waiting.
    private var statusLine: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.connected ? Tw.ok : Tw.muted.opacity(0.5))
                .frame(width: 10, height: 10)
            if model.connected, let client = model.snapshot.lastClient {
                Text("pc.connected \(client)")
                    .font(Tw.body(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Tw.ok)
            } else {
                Text("pc.waiting")
                    .font(Tw.body(15, relativeTo: .subheadline))
                    .foregroundStyle(Tw.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(model.connected ? Tw.ok.opacity(0.12) : Tw.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(model.connected ? .clear : Tw.line, lineWidth: 1))
    }

    private func addressRow(_ address: PcServer.Address) -> some View {
        let link = model.link(for: address)
        return VStack(alignment: .leading, spacing: 4) {
            Text(address.kind == "hotspot" ? "pc.via.hotspot" : "pc.via.wifi")
                .font(Tw.body(12, .medium, relativeTo: .caption))
                .foregroundStyle(Tw.muted)
            HStack(spacing: 8) {
                Text(verbatim: link)
                    .font(Tw.display(19, .semibold, relativeTo: .title3))
                    .foregroundStyle(Tw.accent)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Button {
                    UIPasteboard.general.string = link
                    copied = link
                } label: {
                    Image(systemName: copied == link ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(copied == link ? Tw.ok : Tw.ink)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(Text("pc.copy"))
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .twSurface(padding: 14)
    }

    private var sharedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "pc.shared.title")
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
            if model.shared.isEmpty {
                Text("pc.shared.empty")
                    .font(Tw.body(14, relativeTo: .footnote))
                    .foregroundStyle(Tw.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.shared.enumerated()), id: \.element.id) { index, file in
                        if index > 0 { RowDivider() }
                        HStack(spacing: 0) {
                            FileRow(name: file.name, size: file.size)
                            RemoveButton { model.unshare(file) }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .twSurface(padding: 12)
            }
            if model.snapshot.bytesServed > 0 {
                Text("pc.served \(Format.bytes(model.snapshot.bytesServed))")
                    .font(Tw.body(13, relativeTo: .footnote))
                    .foregroundStyle(Tw.muted)
            }
        }
    }

    private var uploadedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "pc.uploaded.title")
            VStack(spacing: 0) {
                ForEach(Array(model.snapshot.uploaded.reversed().enumerated()), id: \.offset) { index, name in
                    if index > 0 { RowDivider() }
                    FileRow(name: name, size: nil)
                        .padding(.vertical, 2)
                }
            }
            .twSurface(padding: 12)
            Button {
                FilesApp.openReceivedFolder()
            } label: {
                IconLabel("receive.open.files", systemImage: "folder")
            }
            .buttonStyle(.twSecondary)
        }
    }
}

/// One numbered step of connecting a computer: a number badge, the instruction, then its content.
private struct Step<Content: View>: View {
    let number: Int
    let text: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number, format: .number)
                .font(Tw.display(15, .bold, relativeTo: .subheadline))
                .foregroundStyle(Tw.onAccent)
                .frame(width: 28, height: 28)
                .background(Tw.accent, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text(text)
                    .font(Tw.body(16, .medium, relativeTo: .body))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                content()
            }
        }
    }
}
