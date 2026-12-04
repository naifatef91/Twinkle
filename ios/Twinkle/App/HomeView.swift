import SwiftUI

/// First screen. The three actions are placeholders until the engine and the PC server land.
struct HomeView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("home.title")
                    .font(.largeTitle.bold())
                Text("home.subtitle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer().frame(height: 24)
                action("home.send", systemImage: "arrow.up.circle.fill")
                action("home.receive", systemImage: "arrow.down.circle.fill")
                action("home.pc", systemImage: "desktopcomputer")
                Spacer()
                Text("home.version \(Bundle.main.shortVersion)")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding(24)
        }
    }

    private func action(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Button {} label: {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .disabled(true)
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
