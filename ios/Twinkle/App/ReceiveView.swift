import SwiftUI

struct ReceiveView: View {
    @StateObject private var model: ReceiveModel
    @State private var savedMessage: String?

    init(model: @autoclosure @escaping () -> ReceiveModel = ReceiveModel()) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                switch model.phase {
                case .starting:
                    ProgressView("receive.starting")
                        .padding(.top, 60)
                case .waiting:
                    qrSection
                case .transferring:
                    if let stats = model.stats {
                        ProgressCard(stats: stats, title: String(format: NSLocalizedString("progress.receiving %@", comment: ""), model.peer))
                    }
                case .failed(let message):
                    ErrorCard(message: message, actionTitle: "receive.retry") {
                        Task { await model.start() }
                    }
                }

                if let notice = model.notice {
                    Text(notice)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                if !model.received.isEmpty {
                    receivedSection
                }

                KeepOpenNote()
            }
            .padding()
            .alert(
                Text("receive.pair.title"),
                isPresented: Binding(get: { model.pairRequest != nil }, set: { _ in }),
                presenting: model.pairRequest
            ) { _ in
                Button("receive.accept") { model.answerPair(true) }
                Button("receive.decline", role: .cancel) { model.answerPair(false) }
            } message: { request in
                Text("receive.pair.message \(request.peer) \(request.code)")
            }
        }
        .navigationTitle("receive.title")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.start() }
        .onDisappear { model.stop() }
        .alert(
            Text("receive.incoming.title"),
            isPresented: Binding(get: { model.incoming != nil }, set: { _ in }),
            presenting: model.incoming
        ) { _ in
            Button("receive.accept") { model.answer(true) }
            Button("receive.decline", role: .cancel) { model.answer(false) }
        } message: { incoming in
            Text("receive.incoming.message \(incoming.peer) \(incoming.count) \(Format.bytes(incoming.bytes))")
        }
    }

    @ViewBuilder
    private var qrSection: some View {
        if let text = model.qrText, let image = QRCode.image(for: text) {
            VStack(spacing: 16) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 280)
                    .padding(16)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
                Text("receive.qr.hint")
                    .multilineTextAlignment(.center)
                Text("receive.nearby.hint")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("receive.name \(DeviceName.current)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var receivedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("receive.done.title")
                .font(.headline)
            ForEach(model.received, id: \.self) { url in
                HStack {
                    FileRow(name: url.lastPathComponent, size: nil)
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            Button {
                FilesApp.openReceivedFolder()
            } label: {
                Label("receive.open.files", systemImage: "folder")
            }
            if model.received.contains(where: PhotoSaver.canSave) {
                Button {
                    Task {
                        let saved = (try? await PhotoSaver.save(model.received)) ?? 0
                        savedMessage = saved > 0 ? NSLocalizedString("receive.saved", comment: "") : nil
                    }
                } label: {
                    Label("receive.save.photos", systemImage: "photo.on.rectangle")
                }
            }
            if let savedMessage {
                Text(savedMessage)
                    .font(.footnote)
                    .foregroundStyle(.green)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
