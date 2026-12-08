import SwiftUI

extension Locale {
    /// The user's locale with Western digits. The app already writes sizes, speeds, codes and the version
    /// with them; under Arabic, counts in localized text came out in Arabic-Indic digits next to them
    /// ("١ ملف" beside "1"). Language and right-to-left layout stay as they are.
    static var latinDigits: Locale {
        var components = Locale.Components(locale: .current)
        components.numberingSystem = "latn"
        return Locale(components: components)
    }
}

@main
struct TwinkleApp: App {
    init() {
        Tw.styleNavigationBars()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let screen = UserDefaults.standard.string(forKey: "demoScreen") {
                    DemoRoot(screen: screen)
                } else {
                    HomeView()
                }
                #else
                HomeView()
                #endif
            }
            .tint(Tw.accent)
            .environment(\.locale, .latinDigits)
        }
    }
}
