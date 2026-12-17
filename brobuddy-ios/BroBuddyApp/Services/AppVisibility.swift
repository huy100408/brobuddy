import SwiftUI
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Whether the app is frontmost AND at least one window can be seen.
/// Drives every "stop doing work nobody can see" decision: orb, status bars, globe, screen stream.
@MainActor
public final class AppVisibility: ObservableObject {
    public static let shared = AppVisibility(observeSystem: true)

    @Published public private(set) var isActive: Bool
    @Published public private(set) var isVisible: Bool
    /// Published separately so observers only re-render when the combined answer flips.
    @Published public private(set) var isLive: Bool

    private var observers: [NSObjectProtocol] = []

    public init(observeSystem: Bool, active: Bool = true, visible: Bool = true) {
        isActive = active
        isVisible = visible
        isLive = active && visible
        guard observeSystem else { return }
        #if os(macOS)
        isActive = NSApplication.shared.isActive
        isVisible = NSApplication.shared.occlusionState.contains(.visible)
        isLive = isActive && isVisible
        let nc = NotificationCenter.default
        let hooks: [(Notification.Name, (AppVisibility) -> Void)] = [
            (NSApplication.didBecomeActiveNotification, { $0.update(active: true) }),
            (NSApplication.didResignActiveNotification, { $0.update(active: false) }),
            (NSApplication.didChangeOcclusionStateNotification, {
                $0.update(visible: NSApplication.shared.occlusionState.contains(.visible))
            })
        ]
        for (name, apply) in hooks {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { apply(self) } }
            })
        }
        #else
        let nc = NotificationCenter.default
        let hooks: [(Notification.Name, Bool)] = [
            (UIApplication.didBecomeActiveNotification, true),
            (UIApplication.willResignActiveNotification, false),
            (UIApplication.didEnterBackgroundNotification, false)
        ]
        for (name, value) in hooks {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update(active: value) }
            })
        }
        #endif
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    public func update(active: Bool? = nil, visible: Bool? = nil) {
        if let active, active != isActive { isActive = active }
        if let visible, visible != isVisible { isVisible = visible }
        let live = isActive && isVisible
        if live != isLive { isLive = live }
    }
}

/// How fast ambient animation may run. nil = paused (draw once, then stop).
/// Pure so it is unit-testable; the orb and status bars only call this.
enum AmbientPacing {
    static let activeFPS = 30.0
    static let idleFPS = 10.0

    /// After this long idle (no state change, app visible) the orb freezes until something happens.
    static let sleepAfter: TimeInterval = 20

    static func interval(state: OrbVoiceState, live: Bool, reduceMotion: Bool, asleep: Bool = false) -> TimeInterval? {
        guard live, !reduceMotion else { return nil }
        switch state {
        case .offline:
            return nil                    // sleeping: nothing to animate
        case .idle:
            return asleep ? nil : 1 / idleFPS   // ambient drift only, and not forever
        case .listening, .thinking, .speaking:
            return 1 / activeFPS
        }
    }
}
