#if DEBUG
import SwiftUI

/// App Store screenshots: launched with `-demoScreen <name>` (Debug builds only), the app opens
/// that screen filled with sample data and starts no networking. CI captures each one.
struct DemoRoot: View {
    static let screens = ["home", "send", "pairing", "progress", "receive", "pc"]

    @State private var path: [String]

    init(screen: String) {
        _path = State(initialValue: screen == "home" ? [] : [screen])
    }

    var body: some View {
        NavigationStack(path: $path) {
            HomeMenu()
                .navigationDestination(for: String.self) { DemoScreen(name: $0) }
        }
    }
}

private struct DemoScreen: View {
    let name: String

    private var arabic: Bool { Locale.preferredLanguages.first?.hasPrefix("ar") ?? false }
    private var peer: String { arabic ? "آيفون سارة" : "Sarah’s iPhone" }

    private var files: [(String, Int64, String)] {
        let trip = arabic ? "رحلة الصيف" : "Summer trip"
        let album = (1...46).map { ("IMG_\(2100 + $0).HEIC", Int64(2_400_000 + $0 * 37_000), trip) }
        let videos = [("IMG_2201.MOV", Int64(412_000_000), "\(trip)/\(arabic ? "فيديو" : "Videos")"),
                      ("IMG_2202.MOV", Int64(268_000_000), "\(trip)/\(arabic ? "فيديو" : "Videos")")]
        let loose: [(String, Int64, String)] = [
            (arabic ? "عرض المشروع.pdf" : "Project deck.pdf", 18_400_000, ""),
            ("IMG_2318.HEIC", 3_100_000, ""),
            ("IMG_2319.MOV", 96_000_000, ""),
        ]
        return album + videos + loose
    }

    var body: some View {
        switch name {
        case "send":
            SendView(model: .demo(files: files),
                     nearby: .demo(arabic ? ["آيفون سارة", "آيفون عمر"] : ["Sarah’s iPhone", "Omar’s iPhone"]))
        case "pairing":
            SendView(model: .demo(files: files, phase: .pairing("4827")), nearby: .demo([]))
        case "progress":
            SendView(model: .demo(files: files, phase: .transferring, peer: peer, progress: 0.62, speed: 31_000_000),
                     nearby: .demo([]))
        case "receive":
            ReceiveView(model: .demoWaiting())
        case "pc":
            PcView(model: .demoConnected(
                shared: [("IMG_2318.HEIC", 3_100_000), ("IMG_2319.MOV", 96_000_000),
                         (arabic ? "عرض المشروع.pdf" : "Project deck.pdf", 18_400_000)],
                uploaded: [arabic ? "تقرير الربع الثالث.xlsx" : "Q3 report.xlsx", "scan-0412.pdf"]))
        default:
            EmptyView()
        }
    }
}
#endif
