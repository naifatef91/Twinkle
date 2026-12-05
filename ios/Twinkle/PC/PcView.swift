import PhotosUI
import SwiftUI

struct PcView: View {
    @StateObject private var model: PcModel
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showFiles = false

    init(model: @autoclosure @escaping () -> PcModel = PcModel()) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let failure = model.failure {
                    ErrorCard(message: failure, actionTitle: "receive.retry") {
                        Task { await model.start() }
                    }
                } else if !model.running {
                    ProgressView("receive.starting").padding(.top, 60)
                } else {
                    connectSection
                    sharedSection
                    if !model.snapshot.uploaded.isEmpty { uploadedSection }
                    KeepOpenNote()
                }
            }
            .padding()
        }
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
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Circle()
                    .fill(model.connected ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 10, height: 10)
                if model.connected, let client = model.snapshot.lastClient {
                    Text("pc.connected \(client)")
                        .font(.subheadline.weight(.semibold))
                } else {
                    Text("pc.waiting")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if model.addresses.isEmpty {
                Text("pc.no.network")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                Text("pc.step.network")
                    .font(.callout)
                ForEach(model.addresses, id: \.self) { address in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(address.kind == "hotspot" ? "pc.via.hotspot" : "pc.via.wifi")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(verbatim: model.link(for: address))
                                .font(.title3.monospaced().weight(.semibold))
                                .textSelection(.enabled)
                                .environment(\.layoutDirection, .leftToRight)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = model.link(for: address)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .accessibilityLabel(Text("pc.copy"))
                        }
                    }
                }
                Text("pc.step.open")
                    .font(.callout)
            }

            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("pc.pin")
                    .font(.callout)
                Spacer()
                Text(verbatim: model.snapshot.pin.map(Self.spaced) ?? "— — —")
                    .font(.largeTitle.monospacedDigit().bold())
                    .environment(\.layoutDirection, .leftToRight)
            }
            Button("pc.pin.renew") { model.renewPin() }
                .font(.footnote)

            Text("pc.hotspot.hint")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var sharedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("pc.shared.title")
                .font(.headline)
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
            if model.importing { ProgressView("send.importing") }
            if model.shared.isEmpty {
                Text("pc.shared.empty")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.shared, id: \.id) { file in
                HStack {
                    FileRow(name: file.name, size: file.size)
                    Button(role: .destructive) {
                        model.unshare(file)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Text("common.remove"))
                }
            }
            if model.snapshot.bytesServed > 0 {
                Text("pc.served \(Format.bytes(model.snapshot.bytesServed))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var uploadedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("pc.uploaded.title")
                .font(.headline)
            ForEach(Array(model.snapshot.uploaded.reversed().enumerated()), id: \.offset) { _, name in
                FileRow(name: name, size: nil)
            }
            Button {
                FilesApp.openReceivedFolder()
            } label: {
                Label("receive.open.files", systemImage: "folder")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    /// "123456" -> "123 456", easier to read across a desk.
    private static func spaced(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return String(pin.prefix(3)) + " " + String(pin.suffix(3))
    }
}
