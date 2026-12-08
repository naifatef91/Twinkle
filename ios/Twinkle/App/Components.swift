import SwiftUI

/// Live progress of a session, refreshed a few times a second from the engine's stats.
/// The percentage is the screen: large, in the display face, over a thin bar.
struct ProgressCard: View {
    let stats: TransferStats
    let title: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.3)) { _ in
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(Tw.body(16, .medium, relativeTo: .headline))
                    .foregroundStyle(Tw.muted)
                    .lineLimit(2)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(verbatim: "\(Int(stats.fraction * 100))")
                        .font(Tw.display(96, .bold, relativeTo: .largeTitle).monospacedDigit())
                    Text(verbatim: "%")
                        .font(Tw.display(36, .medium, relativeTo: .title))
                        .foregroundStyle(Tw.muted)
                }
                .foregroundStyle(Tw.accent)
                .environment(\.layoutDirection, .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(Int(stats.fraction * 100))%"))

                ThinBar(fraction: stats.fraction)
                    .padding(.top, 8)

                Text("progress.detail \(Format.bytes(stats.doneBytes)) \(Format.bytes(stats.totalBytes)) \(Format.speed(stats.bytesPerSecond))")
                    .font(Tw.body(14, relativeTo: .footnote).monospacedDigit())
                    .foregroundStyle(Tw.muted)
                    .padding(.top, 14)
            }
            .padding(.top, 24)
        }
    }
}

/// A 6-point track with the accent fill, rounded at both ends.
struct ThinBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Tw.line)
                Capsule()
                    .fill(Tw.accent)
                    .frame(width: max(6, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

struct KeepOpenNote: View {
    var body: some View {
        IconLabel("common.keep.open", systemImage: "iphone")
            .font(Tw.body(13, relativeTo: .footnote))
            .foregroundStyle(Tw.muted)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }
}

/// A notice in the warning colour, for problems the user can act on.
struct NoticeText: View {
    let text: String
    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
        }
        .font(Tw.body(14, .medium, relativeTo: .callout))
        .foregroundStyle(Tw.warn)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorCard: View {
    let message: String
    let actionTitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Tw.warn)
                .frame(width: 64, height: 64)
                .background(Tw.surface, in: Circle())
                .overlay(Circle().strokeBorder(Tw.line, lineWidth: 1))
            Text(message)
                .font(Tw.body(16, relativeTo: .body))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(actionTitle, action: action)
                .buttonStyle(.twPrimary)
        }
        .padding(.top, 48)
    }
}

/// A centred spinner with a line of text, for the short waits between steps.
struct WaitingView: View {
    let title: LocalizedStringKey
    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(Tw.accent)
            Text(title)
                .font(Tw.body(15, relativeTo: .body))
                .foregroundStyle(Tw.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }
}

/// The done state of a session: a check in the ok colour, a title and what happened.
struct DoneMark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 30, weight: .bold))
            .foregroundStyle(Tw.ok)
            .frame(width: 72, height: 72)
            .background(Tw.ok.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

struct FileRow: View {
    let name: String
    let size: Int64?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: FileKind.symbol(for: name))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Tw.muted)
                .frame(width: 32, height: 32)
                .background(Tw.line.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(name)
                .font(Tw.body(15, relativeTo: .body))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let size {
                Text(Format.bytes(size))
                    .font(Tw.body(13, relativeTo: .footnote).monospacedDigit())
                    .foregroundStyle(Tw.muted)
            }
        }
        .frame(minHeight: 44)
    }
}

/// A trailing remove button for list rows.
struct RemoveButton: View {
    let action: () -> Void
    var body: some View {
        Button(role: .destructive, action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Tw.muted)
                .frame(width: 28, height: 28)
                .background(Tw.line.opacity(0.6), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("common.remove"))
    }
}

/// Rows separated by hairlines inside one surface.
struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Tw.line).frame(height: 1)
    }
}

/// The two pickers shared by send and PC mode.
struct PickerButtons<Photos: View>: View {
    @ViewBuilder let photos: () -> Photos
    let files: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Stacked at the accessibility text sizes: side by side, the labels broke letter by letter.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            photos()
            Button(action: files) {
                IconLabel("send.pick.files", systemImage: "folder")
            }
            .buttonStyle(.twSecondary)
        }
    }
}

enum FileKind {
    /// A symbol for the file's type, from its extension.
    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "heic", "heif", "jpg", "jpeg", "png", "gif", "webp", "dng", "raw": return "photo"
        case "mov", "mp4", "m4v", "avi", "mkv", "3gp": return "film"
        case "mp3", "m4a", "wav", "aac", "flac", "ogg": return "waveform"
        case "pdf": return "doc.richtext"
        case "zip", "rar", "7z", "tar", "gz": return "doc.zipper"
        case "xls", "xlsx", "csv", "numbers": return "tablecells"
        default: return "doc"
        }
    }
}

/// A Label whose symbol stays out of VoiceOver: the title already says it, and some symbols were read
/// out by their raw name ("photo.on.rectangle", "Scan Qr Code") in place of the title.
/// The whole label is one element named by its title, so the symbol isn't in the accessibility tree at
/// all; hiding only the image still left it there for some readers.
struct IconLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
    }
}
