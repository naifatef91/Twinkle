import SwiftUI

struct ReceiveView: View {
    @StateObject private var model: ReceiveModel
    @State private var savedMessage: String?

    @MainActor
    init(model: ReceiveModel? = nil) {
        _model = StateObject(wrappedValue: model ?? ReceiveModel())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                switch model.phase {
                case .starting:
                    WaitingView(title: "receive.starting")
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
                    NoticeText(text: notice)
                }

                if !model.received.isEmpty {
                    receivedSection
                }

                KeepOpenNote()
                    .padding(.top, 8)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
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
        .twScreen()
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

    /// The code sits on a white plate so it scans in dark mode too; the device name under it
    /// is what the sender sees in its nearby list.
    @ViewBuilder
    private var qrSection: some View {
        if let text = model.qrText, let image = QRCode.image(for: text) {
            VStack(spacing: 18) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 264)
                    .padding(20)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Tw.line, lineWidth: 1))
                    .accessibilityHidden(true)

                VStack(spacing: 4) {
                    Text(verbatim: DeviceName.current)
                        .font(Tw.display(22, .bold, relativeTo: .title2))
                        .lineLimit(1)
                    Text("receive.name.caption")
                        .font(Tw.body(13, relativeTo: .footnote))
                        .foregroundStyle(Tw.muted)
                }

                Text("receive.qr.hint")
                    .font(Tw.body(16, relativeTo: .body))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Text("receive.nearby.hint")
                    .font(Tw.body(14, relativeTo: .footnote))
                    .foregroundStyle(Tw.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 12)
        }
    }

    private var receivedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "receive.done.title")
            VStack(spacing: 0) {
                ForEach(Array(model.received.enumerated()), id: \.element) { index, url in
                    if index > 0 { RowDivider() }
                    HStack(spacing: 0) {
                        FileRow(name: url.lastPathComponent, size: nil)
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Tw.accent)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(Text("receive.share"))
                    }
                }
            }
            .twSurface(padding: 12)

            Button {
                FilesApp.openReceivedFolder()
            } label: {
                IconLabel("receive.open.files", systemImage: "folder")
            }
            .buttonStyle(.twSecondary)
            if model.received.contains(where: PhotoSaver.canSave) {
                Button {
                    Task {
                        let saved = (try? await PhotoSaver.save(model.received)) ?? 0
                        savedMessage = saved > 0 ? NSLocalizedString("receive.saved", comment: "") : nil
                    }
                } label: {
                    IconLabel("receive.save.photos", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.twSecondary)
            }
            if let savedMessage {
                Label(savedMessage, systemImage: "checkmark")
                    .font(Tw.body(14, .medium, relativeTo: .footnote))
                    .foregroundStyle(Tw.ok)
            }
        }
    }
}
