import Foundation

/// Small deterministic force-directed layout (spring + repulsion + gravity, cooling "alpha").
/// Fixed small steps; `isSettled` turns true once alpha cools or the step budget is spent, after
/// which `step()` is a no-op, so the view can stop its timer and use no CPU while idle.
struct ForceLayout {
    typealias Vec = SIMD2<Double>

    private(set) var positions: [Vec]
    private(set) var iterations = 0
    private var velocities: [Vec]
    private let masses: [Double]
    private let links: [(a: Int, b: Int, rest: Double, strength: Double)]
    private var alpha = 1.0

    static let alphaDecay = 0.02
    static let alphaMin = 0.002
    static let maxIterations = 400
    private static let velocityDecay = 0.55
    private static let repulsion = 1800.0
    private static let gravity = 0.012

    var isSettled: Bool { alpha < Self.alphaMin || iterations >= Self.maxIterations }
    var count: Int { positions.count }

    /// - Parameters:
    ///   - weights: node weight (read count), sets mass.
    ///   - edges: index pairs with weight; out of range or self edges are dropped.
    init(weights: [Double], edges: [(Int, Int, Double)]) {
        let n = weights.count
        masses = weights.map { 1 + min(max($0.isFinite ? $0 : 1, 0), 50).squareRoot() }
        // Golden-angle spiral: deterministic, no coincident points, no random generator needed.
        positions = (0..<n).map { i in
            let r = 18 * Double(i).squareRoot() + 6
            let theta = Double(i) * 2.399963229728653
            return Vec(r * cos(theta), r * sin(theta))
        }
        velocities = Array(repeating: .zero, count: n)
        links = edges.compactMap { a, b, w in
            guard a != b, (0..<n).contains(a), (0..<n).contains(b) else { return nil }
            let weight = min(max(w.isFinite ? w : 1, 0), 20)
            return (a, b, 46 / (1 + log(1 + weight)), min(0.35, 0.08 + 0.04 * weight))
        }
    }

    /// Advance up to `count` fixed steps. Returns false once settled.
    @discardableResult
    mutating func step(_ count: Int = 1) -> Bool {
        for _ in 0..<max(count, 1) {
            guard !isSettled else { return false }
            advance()
        }
        return !isSettled
    }

    mutating func settle() {
        while !isSettled { advance() }
    }

    private mutating func advance() {
        let n = positions.count
        iterations += 1
        alpha *= 1 - Self.alphaDecay
        guard n > 0 else { return }
        var force = Array(repeating: Vec.zero, count: n)

        if n > 1 {
            for i in 0..<(n - 1) {
                for j in (i + 1)..<n {
                    var d = positions[i] - positions[j]
                    var dist2 = d.x * d.x + d.y * d.y
                    if dist2 < 1 { d = Vec(-1, 0.5); dist2 = 1.25 }
                    // 1/d falls off slowly enough to separate clusters without exploding at short range.
                    let f = Self.repulsion / dist2
                    let push = d * f
                    force[i] += push * (masses[j] / masses[i]).squareRoot()
                    force[j] -= push * (masses[i] / masses[j]).squareRoot()
                }
            }
        }
        for link in links {
            let d = positions[link.b] - positions[link.a]
            let dist = max((d.x * d.x + d.y * d.y).squareRoot(), 0.001)
            let pull = d / dist * ((dist - link.rest) * link.strength)
            force[link.a] += pull
            force[link.b] -= pull
        }
        for i in 0..<n {
            force[i] -= positions[i] * Self.gravity
            var v = (velocities[i] + force[i] * alpha) * Self.velocityDecay
            let speed = (v.x * v.x + v.y * v.y).squareRoot()
            if speed > 40 { v *= 40 / speed }           // bounded step
            if !(v.x.isFinite && v.y.isFinite) { v = .zero }
            velocities[i] = v
            positions[i] += v
            if !(positions[i].x.isFinite && positions[i].y.isFinite) { positions[i] = .zero }
        }
    }

    /// Bounding box of all positions (empty graph -> a unit box).
    var bounds: (min: Vec, max: Vec) {
        guard let first = positions.first else { return (Vec(-1, -1), Vec(1, 1)) }
        var lo = first, hi = first
        for p in positions { lo = Vec(Swift.min(lo.x, p.x), Swift.min(lo.y, p.y)); hi = Vec(Swift.max(hi.x, p.x), Swift.max(hi.y, p.y)) }
        return (lo, hi)
    }

    /// Steps per timer tick so one tick stays near ~200k pair interactions.
    static func stepsPerTick(nodeCount: Int) -> Int { max(1, min(8, 200_000 / max(1, nodeCount * nodeCount))) }
}

extension ForceLayout: Sendable {}
