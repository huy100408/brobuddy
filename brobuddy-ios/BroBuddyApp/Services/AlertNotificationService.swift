import Combine
import Foundation
import UserNotifications

/// Turns server briefings and alerts into local notifications.
///
/// The server sends them as `tool_result` cards named `jarvis_briefing` / `jarvis_alert`,
/// so this only watches `AgentWebSocketClient.feedItems`; the client itself is unchanged.
/// Delivery needs the app alive (foreground or recently backgrounded): there is no APNs,
/// so a suspended phone app gets nothing; the Discord channel covers that case.
@MainActor
public final class AlertNotificationService: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = AlertNotificationService()

    static let notifyTitles: Set<String> = [
        "OK // JARVIS_BRIEFING", "OK // JARVIS_ALERT",
        "OK // BROBUDDY_BRIEFING", "OK // BROBUDDY_ALERT"
    ]

    private var cancellable: AnyCancellable?
    private var seen = Set<UUID>()

    public func attach(to client: AgentWebSocketClient) {
        // UNUserNotificationCenter traps in a bare `swift build` executable with no bundle id.
        guard Bundle.main.bundleIdentifier != nil, cancellable == nil else { return }
        seen = Set(client.feedItems.map(\.id))
        // Without a delegate the system hides banners while the app is in front,
        // which is exactly when the socket is alive to receive them.
        UNUserNotificationCenter.current().delegate = self
        // Permission is requested only by the user's Grant action during setup.
        cancellable = client.$feedItems
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items in self?.handle(items) }
    }

    private func handle(_ items: [HUDFeedItem]) {
        for item in items where !seen.contains(item.id) {
            seen.insert(item.id)
            guard let content = Self.content(for: item) else { continue }
            let request = UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
        if seen.count > 500 { seen = Set(items.map(\.id)) }
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// The card body is "title\nmessage".
    static func content(for item: HUDFeedItem) -> UNMutableNotificationContent? {
        guard notifyTitles.contains(item.title) else { return nil }
        let parts = item.detail.split(separator: "\n", maxSplits: 1).map(String.init)
        let content = UNMutableNotificationContent()
        content.title = parts.first ?? "BroBuddy"
        content.body = parts.count > 1 ? parts[1] : ""
        content.sound = .default
        return content
    }
}
