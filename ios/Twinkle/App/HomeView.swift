import SwiftUI

struct HomeView: View {
    var body: some View {
        NavigationStack {
            HomeMenu()
        }
    }
}

/// The home screen, inside whatever navigation stack hosts it.
struct HomeMenu: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image("Logo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityHidden(true)
                    Text("home.title")
                        .font(Tw.display(20, .semibold, relativeTo: .title3))
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 8)

                Text("home.headline")
                    .font(Tw.display(40, .bold, relativeTo: .largeTitle))
                    .fixedSize(horizontal: false, vertical: true)
                    // Already 40 pt: past this size it fills the screen and hides Send and Receive below the fold.
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(.top, 36)
                Text("home.subtitle")
                    .font(Tw.body(16, relativeTo: .body))
                    .foregroundStyle(Tw.muted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)

                SectionHeading(title: "home.section.phones")
                    .padding(.top, 36)
                    .padding(.bottom, 12)
                // Side by side, or one above the other at the accessibility text sizes, where two
                // half-width tiles would break "إرسال" in the middle of the word.
                let tiles = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                tiles {
                    NavigationLink {
                        SendView()
                    } label: {
                        ActionTile(title: "home.send", hint: "home.send.hint", systemImage: "arrow.up.forward", prominent: true)
                    }
                    NavigationLink {
                        ReceiveView()
                    } label: {
                        ActionTile(title: "home.receive", hint: "home.receive.hint", systemImage: "arrow.down.backward", prominent: false)
                    }
                }
                .buttonStyle(TilePressStyle())

                SectionHeading(title: "home.section.pc")
                    .padding(.top, 28)
                    .padding(.bottom, 12)
                NavigationLink {
                    PcView()
                } label: {
                    HStack(spacing: 14) {
                        // At the accessibility sizes the badge and chevron leave too little width, and
                        // "الكمبيوتر" broke in the middle of the word: the title gets the whole row.
                        if !typeSize.isAccessibilitySize {
                            IconBadge(systemImage: "desktopcomputer")
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("home.pc")
                                .font(Tw.display(18, .semibold, relativeTo: .headline))
                            Text("home.pc.hint")
                                .font(Tw.body(14, relativeTo: .subheadline))
                                .foregroundStyle(Tw.muted)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 8)
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Tw.muted)
                                .accessibilityHidden(true)
                        }
                    }
                    .twSurface()
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("home.pc"))
                    .accessibilityHint(Text("home.pc.hint"))
                }
                .buttonStyle(TilePressStyle())

                Text("home.version \(Bundle.main.shortVersion)")
                    .font(Tw.body(13, relativeTo: .footnote))
                    .foregroundStyle(Tw.muted.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .twScreen()
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// One of the two phone-to-phone choices. The send tile carries the star yellow; receive stays quiet.
private struct ActionTile: View {
    let title: LocalizedStringKey
    let hint: LocalizedStringKey
    let systemImage: String
    let prominent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .bold))
                .flipsForRightToLeftLayoutDirection(true)
                .accessibilityHidden(true)
                .frame(width: 48, height: 48)
                .background(prominent ? Tw.indigo.opacity(0.12) : Tw.line.opacity(0.6),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Spacer(minLength: 28)
            Text(title)
                .font(Tw.display(24, .bold, relativeTo: .title2))
            Text(hint)
                .font(Tw.body(14, relativeTo: .subheadline))
                .opacity(prominent ? 0.75 : 1)
                .foregroundStyle(prominent ? Tw.indigo : Tw.muted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .foregroundStyle(prominent ? Tw.indigo : Tw.ink)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .leading)
        // One element, "Send, Pick and share instantly": no arrow symbol read out by its name.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(hint))
        .background(prominent ? Tw.star : Tw.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            if !prominent {
                RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Tw.line, lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
    }
}

struct IconBadge: View {
    let systemImage: String
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(Tw.accent)
            .frame(width: 48, height: 48)
            .background(Tw.line.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            // Decoration next to a label that says the same thing: VoiceOver would read the symbol's name.
            .accessibilityHidden(true)
    }
}

/// A press answers the touch with a slight dip; nothing moves on its own.
private struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension Bundle {
    var shortVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}

#Preview {
    HomeView()
}
