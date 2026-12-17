#if os(macOS)
import AppKit
import Combine

/// "Stop everything": every local step runs first and never waits on the network; the server
/// hears about it last. A stop that came from the server (e.g. the phone) is not sent back.
@MainActor
struct StopEverything {
    var stopMic: () -> Void
    var stopSpeech: () -> Void
    var hideOverlays: () -> Void
    var idleCompanion: () -> Void
    var denyApprovals: () -> Void
    var notifyServer: () -> Void
    var confirm: () -> Void

    func run(fromServer: Bool) {
        stopMic()
        stopSpeech()
        hideOverlays()
        idleCompanion()
        denyApprovals()
        if !fromServer { notifyServer() }
        confirm()
    }

    nonisolated static func confirmation(vi: Bool) -> String {
        vi ? "Bình tĩnh, đã dừng hết rồi." : "Stopped. Nothing else will happen."
    }
}

/// "Looking at your screen" badge. Shown on screen_capture start; captures may overlap, so it
/// counts open captures per source and hides when the last one ends, after at least
/// `minimumVisible` so a quick capture is still noticed. If an end never arrives it clears
/// `safetyTimeout` after the latest start. Nothing but `start()` can show it.
@MainActor
final class ScreenLookIndicator: ObservableObject {
    typealias Schedule = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
    static let minimumVisible: TimeInterval = 0.6
    static let safetyTimeout: TimeInterval = 15
    static let shared = ScreenLookIndicator()

    @Published private(set) var isLooking = false
    var onChange: ((Bool) -> Void)?
    private var shownAt: TimeInterval = 0
    private var open: [String: Int] = [:]
    private var cancelPending: (() -> Void)?
    private let now: () -> TimeInterval
    private let schedule: Schedule

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping Schedule = ScreenLookIndicator.afterDelay) {
        self.now = now
        self.schedule = schedule
    }

    func start(_ source: String = "") {
        cancelPending?()
        open[source, default: 0] += 1
        if !isLooking {
            isLooking = true
            shownAt = now()
            onChange?(true)
        }
        cancelPending = schedule(Self.safetyTimeout) { [weak self] in self?.hide() }
    }

    func end(_ source: String = "") {
        guard isLooking, let count = open[source] else { return }
        open[source] = count > 1 ? count - 1 : nil
        guard open.isEmpty else { return }
        cancelPending?()
        let remaining = Self.minimumVisible - (now() - shownAt)
        if remaining <= 0 { hide() } else { cancelPending = schedule(remaining) { [weak self] in self?.hide() } }
    }

    private func hide() {
        cancelPending = nil
        open.removeAll()
        guard isLooking else { return }
        isLooking = false
        onChange?(false)
    }

    #if DEBUG
    /// Snapshot harness only.
    func snapshot(_ looking: Bool) { isLooking = looking }
    #endif

    nonisolated static func afterDelay(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
            if !Task.isCancelled { action() }
        }
        return { task.cancel() }
    }

    nonisolated static func announcement(vi: Bool) -> String {
        vi ? "BroBuddy đang xem màn hình của bạn" : "BroBuddy is looking at your screen"
    }
}

/// VoiceOver speaks `text` without moving focus.
@MainActor
func buddyAnnounce(_ text: String) {
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}
#endif
