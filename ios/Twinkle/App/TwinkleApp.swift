import SwiftUI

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
        }
    }
}
