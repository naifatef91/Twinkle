import SwiftUI

@main
struct TwinkleApp: App {
    var body: some Scene {
        WindowGroup {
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
    }
}
