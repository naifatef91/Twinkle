import SwiftUI

struct HomeView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "sparkles")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.tint)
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
                Button {} label: {
                    BigActionLabel(title: "home.pc", systemImage: "desktopcomputer")
                }
                .buttonStyle(.bordered)
                .disabled(true)
                Text("home.pc.soon")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("home.version \(Bundle.main.shortVersion)")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding(24)
        }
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
