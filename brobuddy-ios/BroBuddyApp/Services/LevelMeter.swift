import Foundation
import Combine

/// One audio level (0...1) kept OUT of the owning service's `@Published` set.
///
/// Mic level ticks ~47 Hz and playback level 20 Hz. If those were `@Published` on the
/// speech/audio services, every view observing the service (HUD shell, workspace, tab
/// container) would re-run its body at that rate. Here only views that observe the meter
/// itself (a small meter subview) invalidate, and animated views simply poll `level` once
/// per frame from inside their own `TimelineView`.
@MainActor
public final class LevelMeter: ObservableObject {
    /// Changes smaller than this are not published (invisible on a meter, saves renders).
    static let publishStep = 0.02

    @Published public private(set) var level: Double = 0

    public init() {}

    public func set(_ value: Double) {
        let v = min(1, max(0, value))
        // Always publish the move to/from silence so meters settle exactly at rest.
        if abs(v - level) >= Self.publishStep || (v == 0) != (level == 0) {
            level = v
        }
    }

    public func reset() { set(0) }
}

/// Reads the loudest of several meters. Not observed: call it from a per-frame closure.
@MainActor
func loudest(_ meters: [LevelMeter]) -> Double {
    meters.reduce(0) { max($0, $1.level) }
}
