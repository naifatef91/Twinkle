import SwiftUI
import UIKit

/// Twinkle brand tokens (twinkle-brand/HANDOFF.md), the same values the Android theme uses.
/// Dark mode is the indigo night with the yellow star as the accent; light mode leads with indigo.
enum Tw {
    // MARK: Colour

    static let bg = adaptive(light: 0xF4F3FB, dark: 0x0B0A1F)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x16143A)
    static let line = adaptive(light: 0xDDDBEF, dark: 0x2B2860)
    static let ink = adaptive(light: 0x1E1B4B, dark: 0xF4F3FB)
    static let muted = adaptive(light: 0x55527A, dark: 0xC9C7E8)
    /// Buttons, links, the progress fill: indigo on light, yellow on dark.
    static let accent = adaptive(light: 0x1E1B4B, dark: 0xFFD23F)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x1E1B4B)
    static let ok = adaptive(light: 0x1E7A4C, dark: 0x6FCF9B)
    static let warn = adaptive(light: 0xA55A00, dark: 0xF0B260)

    /// The star yellow, the same in both modes. Only the send tile wears it.
    static let star = Color(hex: 0xFFD23F)
    static let indigo = Color(hex: 0x1E1B4B)

    static let radius: CGFloat = 18

    // MARK: Type

    /// Readex Pro, for titles and numbers.
    static func display(_ size: CGFloat, _ weight: DisplayWeight = .bold, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }

    /// IBM Plex Sans Arabic, for running text and labels.
    static func body(_ size: CGFloat = 16, _ weight: BodyWeight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }

    enum DisplayWeight: String {
        case medium = "ReadexPro-Medium"
        case semibold = "ReadexPro-SemiBold"
        case bold = "ReadexPro-Bold"
    }

    enum BodyWeight: String {
        case regular = "IBMPlexSansArabic-Regular"
        case medium = "IBMPlexSansArabic-Medium"
        case semibold = "IBMPlexSansArabic-SemiBold"
        case bold = "IBMPlexSansArabic-Bold"
    }

    /// Navigation bar titles in the brand face; called once at launch.
    static func styleNavigationBars() {
        let titleColor = UIColor(Tw.ink)
        let title = UIFont(name: DisplayWeight.medium.rawValue, size: 17) ?? .systemFont(ofSize: 17, weight: .semibold)
        let large = UIFont(name: DisplayWeight.bold.rawValue, size: 32) ?? .systemFont(ofSize: 32, weight: .bold)
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = UIColor(Tw.bg)
        appearance.titleTextAttributes = [.font: title, .foregroundColor: titleColor]
        appearance.largeTitleTextAttributes = [.font: large, .foregroundColor: titleColor]
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(UIColor(hex: hex)) }
}

// MARK: - Surfaces and screens

extension View {
    /// The one surface style: flat fill, hairline edge, no shadow. Used only to group a list.
    func twSurface(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tw.surface, in: RoundedRectangle(cornerRadius: Tw.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tw.radius, style: .continuous).strokeBorder(Tw.line, lineWidth: 1))
    }

    /// Brand background behind a pushed screen and its navigation bar.
    func twScreen() -> some View {
        self
            .background(Tw.bg.ignoresSafeArea())
            .foregroundStyle(Tw.ink)
            .font(Tw.body())
    }
}

/// A small heading above a group, in the body face so it doesn't compete with the screen title.
struct SectionHeading: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title)
            .font(Tw.body(15, .semibold, relativeTo: .subheadline))
            .foregroundStyle(Tw.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Buttons

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        // Disabled: a neutral fill with readable muted text, not the faded yellow that looked
        // broken in dark mode (dark text on a dim olive fill, too little contrast).
        configuration.label
            .font(Tw.body(17, .semibold, relativeTo: .headline))
            .foregroundStyle(isEnabled ? Tw.onAccent : Tw.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(isEnabled ? Tw.accent : Tw.line, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled && configuration.isPressed ? 0.8 : 1)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Tw.body(15, .medium, relativeTo: .callout))
            .foregroundStyle(Tw.ink)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(configuration.isPressed ? Tw.line : Tw.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tw.line, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var twPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var twSecondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

// MARK: - Codes

/// A short code shown one digit per tile, read left to right in every language:
/// the confirmation code on the sender and the PC-mode PIN.
struct DigitTiles: View {
    let code: String
    var size: CGFloat = 44
    /// Splits a 6-digit code into two groups of three, easier to read across a desk.
    var grouped = false

    var body: some View {
        HStack(spacing: size * 0.18) {
            ForEach(Array(code.enumerated()), id: \.offset) { index, digit in
                if grouped && index == 3 { Spacer().frame(width: size * 0.2) }
                Text(String(digit))
                    .font(Tw.display(size, .semibold, relativeTo: .largeTitle).monospacedDigit())
                    .foregroundStyle(Tw.accent)
                    .frame(minWidth: size * 1.05, minHeight: size * 1.45)
                    .background(Tw.surface, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).strokeBorder(Tw.line, lineWidth: 1))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
    }
}
