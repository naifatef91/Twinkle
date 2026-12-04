import SwiftUI

/// Live progress of a session, refreshed a few times a second from the engine's stats.
struct ProgressCard: View {
    let stats: TransferStats
    let title: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.3)) { _ in
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)
                ProgressView(value: stats.fraction)
                    .progressViewStyle(.linear)
                HStack {
                    Text(verbatim: "\(Int(stats.fraction * 100))%")
                        .font(.title2.monospacedDigit().bold())
                    Spacer()
                    Text("progress.detail \(Format.bytes(stats.doneBytes)) \(Format.bytes(stats.totalBytes)) \(Format.speed(stats.bytesPerSecond))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

struct KeepOpenNote: View {
    var body: some View {
        Label("common.keep.open", systemImage: "iphone")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

struct ErrorCard: View {
    let message: String
    let actionTitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

struct FileRow: View {
    let name: String
    let size: Int64?

    var body: some View {
        HStack {
            Image(systemName: "doc")
                .foregroundStyle(.secondary)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let size {
                Text(Format.bytes(size))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
