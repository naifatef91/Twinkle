import SwiftUI

struct HomeView: View {
    var body: some View {
        NavigationStack {
            HomeMenu()
        }
    }
}

/// The home buttons, inside whatever navigation stack hosts them.
struct HomeMenu: View {
    var body: some View {
        VStack(spacing: 16) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)
            Text("home.title")
                .font(.largeTitle.bold())
            Text("home.subtitle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer().frame(height: 16)
            NavigationLink {
                SendView()
            } label: {
                BigActionLabel(title: "home.send", systemImage: "arrow.up.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            NavigationLink {
                ReceiveView()
            } label: {
                BigActionLabel(title: "home.receive", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            NavigationLink {
                PcView()
            } label: {
                BigActionLabel(title: "home.pc", systemImage: "desktopcomputer")
            }
            .buttonStyle(.bordered)
            Spacer()
            Text("home.version \(Bundle.main.shortVersion)")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(24)
    }
}

struct BigActionLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 56)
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
