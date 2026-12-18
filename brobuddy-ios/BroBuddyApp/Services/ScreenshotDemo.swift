#if DEBUG
import Foundation

/// Debug-only demo used to take App Store screenshots in the Simulator, where no one can
/// sign in. Never compiled into Release builds. Launch with:
///   -BroBuddyScreenshotDemo 1|2|3|4   (1 = English chat, 2 = Vietnamese chat, 3 = sign-in screen, 4 = Account screen)
/// plus `-jarvis.termsAcceptedVersion <current terms version> -jarvis.onboardingCompleted YES` to skip the first-run screens.
enum ScreenshotDemo {
    static let signInScene = 3

    static var scene: Int? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-BroBuddyScreenshotDemo"), i + 1 < args.count else { return nil }
        return Int(args[i + 1])
    }

    /// `-BroBuddyDemoAppearance light|dark` renders either look without touching saved settings.
    static var appearance: String? { value(after: "-BroBuddyDemoAppearance") }
    /// `-BroBuddyDemoTab chat|computer|settings|account|pairing` opens that screen first.
    static var tab: String? { value(after: "-BroBuddyDemoTab") }

    private static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static let user = AccountUser(id: "demo", email: "you@icloud.com", name: "Huy", avatarUrl: "", quotaRemaining: nil)

    /// Only what the phone really does on its own (answer questions, search the web): no calendar,
    /// email or Mac actions, because the App Store screenshots must show the app as shipped.
    static func exchange(for scene: Int) -> (ask: String, reply: String) {
        switch scene {
        case 2:
            return ("Hà Nội hôm nay thời tiết thế nào?",
                    "Hà Nội hôm nay khoảng 24 độ, trời nhiều mây. Chiều tối có thể có mưa rào nhẹ, anh nên mang theo ô.")
        default:
            return ("What's the weather like in Hanoi today?",
                    "It's about 24°C and cloudy in Hanoi, with a light breeze. A short shower is possible this evening, so an umbrella could be useful.")
        }
    }
}
#endif
