#if os(macOS)
import AppKit

extension CompanionPose {
    /// The BroBuddy.glb clip for this pose. A plain `normal` follows the live voice/agent state.
    func clip(state: BroBuddyExecutionState = .idle) -> String {
        switch self {
        case .normal, .artist:
            switch state {
            case .listening: return "02_listening"
            case .thinking: return "03_thinking"
            default: return "01_idle_normal"
            }
        case .listening: return "02_listening"
        case .thinking: return "03_thinking"
        case .typing: return "04_typing_laptop"
        case .working: return "05_working_hard"
        case .coffee: return "06_drinking_coffee"
        case .sleeping: return "07_sleeping"
        case .success: return "08_celebrating"
        case .angry, .shield: return "09_angry" // arms crossed: standing guard
        case .sad: return "10_sad"
        case .tired: return "11_tired"
        }
    }
}

struct CompanionDisplay {
    /// Square companion window. The ortho framing (±2.45 units) keeps every prop layout in frame,
    /// so the standing character is about 0.68 of this tall.
    static let side: CGFloat = 128
    let frame: CGRect
    let primaryTop: CGFloat

    // NSScreen.screens.first owns the menu bar; .main can instead follow key focus.
    // Quartz and AppKit both use points. Only flip the global Y axis once.
    var quartz: CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }
    func appKit(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryTop - p.y) }
    /// Quartz rect (origin = top-left corner) to an AppKit rect (origin = bottom-left corner).
    func appKit(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryTop - r.maxY, width: r.width, height: r.height)
    }
    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - quartz.minX, y: p.y - quartz.minY) }

    /// Frame rate budget. The clips are authored at 24 fps: full rate while he flies or points.
    /// Long work loops and an active app run at 20; idle in the background plays "on twos" (12);
    /// a long quiet spell or sleep at 8. Measured on an M-series Mac (app + WebContent + GPU):
    /// ~10-14% of one core at 24, ~6-8% at 12, 0.1-0.4% paused (varies with system load).
    static func fps(clip: String, moving: Bool, active: Bool, dozing: Bool) -> Int {
        if moving { return 24 }
        if active { return 20 }
        if dozing || clip == "07_sleeping" { return 8 }
        return clip == "01_idle_normal" ? 12 : 20
    }

    static func fit(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: max(bounds.minX, min(rect.minX, bounds.maxX - rect.width)),
               y: max(bounds.minY, min(rect.minY, bounds.maxY - rect.height)),
               width: rect.width, height: rect.height)
    }

    /// Measured from the GLB (Companion3D `ready` message) at side 128; used until the page reports.
    static let fallbackAnchors: [Int: CGPoint] = [-1: CGPoint(x: 0.239, y: 0.58), 1: CGPoint(x: 0.765, y: 0.58)]

    /// AppKit frame that puts the pointing hand's visible tip `gap` pt outside `ring`, level with
    /// its middle. `anchors[side]` is that tip in window-normalised coordinates (y down) when the
    /// arm points toward `side` (-1 left, +1 right). Prefers standing left of the target (pointing
    /// right); takes whichever side needs no clamping, else the one that misses least.
    static func pointing(at ring: CGRect, anchors: [Int: CGPoint], in visible: CGRect,
                         gap: CGFloat = 4) -> (frame: CGRect, side: Int, tip: CGPoint) {
        var best: (frame: CGRect, side: Int, tip: CGPoint, miss: CGFloat)?
        for side in [1, -1] {
            let a = anchors[side] ?? fallbackAnchors[side]!
            let tip = CGPoint(x: side == 1 ? ring.minX - gap : ring.maxX + gap, y: ring.midY)
            let ideal = CGRect(x: tip.x - a.x * Self.side, y: tip.y - (1 - a.y) * Self.side, width: Self.side, height: Self.side)
            let placed = fit(ideal, in: visible)
            let miss = hypot(placed.minX - ideal.minX, placed.minY - ideal.minY)
            if best == nil || miss < best!.miss - 0.01 { best = (placed, side, tip, miss) }
            if miss < 0.01 { break }
        }
        return (best!.frame, best!.side, best!.tip)
    }

    /// Where the hand tip actually is for a window frame (AppKit), e.g. after edge clamping.
    static func tip(of frame: CGRect, anchor: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + anchor.x * frame.width, y: frame.maxY - anchor.y * frame.height)
    }
}

/// Coarse silhouette of the rendered character, posted by the page about once a second.
/// Points are window-normalised with y down. Keeps click-through exact without per-move IPC.
struct CompanionHitMask: Equatable {
    let n: Int
    let bits: [Bool]

    init?(n: Int, grid: String) {
        guard (4...64).contains(n), grid.utf8.count == n * n, grid.utf8.allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
        self.n = n
        bits = grid.utf8.map { $0 == 49 }
    }

    private init(n: Int, bits: [Bool]) { self.n = n; self.bits = bits }

    func contains(_ p: CGPoint) -> Bool {
        guard p.x >= 0, p.y >= 0, p.x < 1, p.y < 1 else { return false }
        return bits[Int(p.y * CGFloat(n)) * n + Int(p.x * CGFloat(n))]
    }

    /// Before the first frame: an upright oval where the standing character is.
    static let standing: CompanionHitMask = {
        let n = 32
        return CompanionHitMask(n: n, bits: (0..<n * n).map { i in
            let size = CGFloat(n)
            let x: CGFloat = (CGFloat(i % n) + 0.5) / size - 0.5
            let y: CGFloat = (CGFloat(i / n) + 0.5) / size - 0.52
            let dx: CGFloat = x / 0.2, dy: CGFloat = y / 0.34
            return dx * dx + dy * dy <= 1
        })
    }()
}

extension GuideStroke {
    var bounds: CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
    /// What the companion points at, in Quartz points: the drawn marker's own outline.
    var target: CGRect {
        if kind == .arrow { return CGRect(origin: points[1], size: .zero).insetBy(dx: -4, dy: -4) }
        return GuideInk.ring(around: bounds)
    }
}

struct CompanionPositions {
    let defaults: UserDefaults
    private let prefix = "brobuddy.companion.display."
    var preferred: String? { defaults.string(forKey: prefix + "preferred") }

    func save(origin: CGPoint, display: String, visible: CGRect) {
        defaults.set(display, forKey: prefix + "preferred")
        defaults.set([Double(origin.x - visible.minX), Double(origin.y - visible.minY)], forKey: prefix + display)
    }

    func home(display: String, visible: CGRect) -> CGRect {
        let side = CompanionDisplay.side
        var rect = CGRect(x: visible.maxX - side - 12, y: visible.minY + 96, width: side, height: side)
        if let offset = defaults.array(forKey: prefix + display) as? [Double], offset.count == 2 {
            rect.origin = CGPoint(x: visible.minX + offset[0], y: visible.minY + offset[1])
        }
        return CompanionDisplay.fit(rect, in: visible)
    }
}

enum CompanionFlight {
    static let duration = 0.5
    static func point(from a: CGPoint, to b: CGPoint, elapsed: TimeInterval) -> CGPoint {
        guard elapsed < duration else { return b }
        // Reuse the pointer spring and arc in y-down space, then flip back to AppKit.
        let control = PointerMath.control(from: CGPoint(x: a.x, y: -a.y), to: CGPoint(x: b.x, y: -b.y))
        return PointerMath.bezier(a, CGPoint(x: control.x, y: -control.y), b, PointerMath.spring(elapsed))
    }
}
#endif
