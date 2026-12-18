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

    /// Measured from the GLB in the point pose (Companion3D `ready` message) at side 128; used
    /// until the page reports.
    static let fallbackAnchors: [Int: CGPoint] = [-1: CGPoint(x: 0.184, y: 0.596), 1: CGPoint(x: 0.812, y: 0.596)]

    /// Air between the hand's tip and the ink ring. The waiting "tap tap" pokes ~2.7 pt closer,
    /// so the mitten nearly touches on each tap but never covers the ring.
    static let clearance: CGFloat = 6

    /// Shoulder to hand tip while pointing, window-normalised (measured from the GLB).
    static let reach: CGFloat = 0.205

    /// Screen direction (y down, unit) from his shoulder to the middle of `ring` for a landing:
    /// level when he could stand beside it, tilted when a screen edge clamped the landing (e.g. a
    /// menu bar item above him). The page turns this into the arm aim.
    static func aim(frame: CGRect, side: Int, anchor: CGPoint, at ring: CGRect) -> CGVector {
        let tip = tip(of: frame, anchor: anchor)
        let dx = ring.midX - (tip.x - CGFloat(side) * reach * frame.width), dy = tip.y - ring.midY
        let n = hypot(dx, dy)
        return n > 0.001 ? CGVector(dx: dx / n, dy: dy / n) : CGVector(dx: CGFloat(side), dy: 0)
    }

    /// Steepest straight arm that still reads as a point (pose.js `ELEVATION` clamps at 42/-40°):
    /// steeper and the raised arm reads as a wave, the lowered one as a dangling arm.
    static let maxTilt: CGFloat = 38 * .pi / 180

    /// A screen edge kept him from standing level with `ring` (menu bar item, Dock icon): slide
    /// away sideways until his shoulder sees the ring at no more than `maxTilt`, so he points up
    /// or down from below/above-side with a straight arm instead of reaching past his head.
    static func tilted(_ frame: CGRect, side: Int, anchor: CGPoint, at ring: CGRect) -> CGRect {
        let s = CGFloat(side), hand = tip(of: frame, anchor: anchor)
        let shoulder = CGPoint(x: hand.x - s * reach * frame.width, y: hand.y)
        let need = abs(ring.midY - shoulder.y) / tan(maxTilt), have = s * (ring.midX - shoulder.x)
        guard have < need else { return frame }
        return frame.offsetBy(dx: -s * (need - have), dy: 0)
    }

    /// The part of his square window the character's body fills (window-normalised, y up): what
    /// would hide a neighbouring control. The rest is transparent and click-through.
    static func body(of frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + frame.width * 0.22, y: frame.minY + frame.height * 0.06,
               width: frame.width * 0.56, height: frame.height * 0.82)
    }

    /// AppKit frame that puts the pointing hand's visible tip `gap` pt outside `ring`, level with
    /// its middle. `anchors[side]` is that tip in window-normalised coordinates (y down) when the
    /// arm points toward `side` (-1 left, +1 right). `avoid` are other controls near the target
    /// (AppKit, e.g. AX neighbours): the side whose body covers the least of them wins, then the
    /// side that needs no clamping, then standing left of the target (pointing right).
    static func pointing(at ring: CGRect, anchors: [Int: CGPoint], in visible: CGRect,
                         gap: CGFloat = clearance, avoid: [CGRect] = []) -> (frame: CGRect, side: Int, tip: CGPoint) {
        var best: (frame: CGRect, side: Int, tip: CGPoint, cost: CGFloat)?
        for side in [1, -1] {
            let a = anchors[side] ?? fallbackAnchors[side]!
            let tip = CGPoint(x: side == 1 ? ring.minX - gap : ring.maxX + gap, y: ring.midY)
            let ideal = CGRect(x: tip.x - a.x * Self.side, y: tip.y - (1 - a.y) * Self.side, width: Self.side, height: Self.side)
            // Height first (screen edges), then the sideways slide that steep targets need.
            let want = tilted(ideal.offsetBy(dx: 0, dy: fit(ideal, in: visible).minY - ideal.minY), side: side, anchor: a, at: ring)
            let placed = fit(want, in: visible)
            let miss = hypot(placed.minX - want.minX, placed.minY - ideal.minY)
            let body = body(of: placed)
            let covered = avoid.reduce(CGFloat(0)) { sum, r in
                let i = body.intersection(r)
                return sum + (i.isNull ? 0 : i.width * i.height)
            }
            // A covered neighbour costs more than a short clamp; a big clamp (no room) costs most.
            let cost = covered + miss * 40
            if best == nil || cost < best!.cost - 0.01 { best = (placed, side, tip, cost) }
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
