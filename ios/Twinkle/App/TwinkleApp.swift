import SwiftUI

extension Locale {
    /// The app's own language with Western digits. The app writes sizes, speeds, codes and the version with
    /// them; under Arabic, counts in localized text came out in Arabic-Indic digits next to them ("١ ملف"
    /// beside "1").
    ///
    /// The language is the one the app's strings resolve to (Bundle.main), not the device's: on a Swedish
    /// phone the app runs in Arabic, its development language, and a Swedish locale here made SwiftUI fall
    /// back to English text while UIKit kept the Arabic layout and back button.
    static let latinDigits: Locale = {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        var components = Locale.Components(identifier: language)
        components.region = Locale.current.region
        components.numberingSystem = "latn"
        return Locale(components: components)
    }()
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
