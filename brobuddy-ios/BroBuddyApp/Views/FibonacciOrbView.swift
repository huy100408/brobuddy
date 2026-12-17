import SwiftUI
import simd

/// Hollow particle cloud: nearby connections, denser when speaking, electrons while thinking.
struct FibonacciOrbView: View {
    let state: OrbVoiceState
    /// Level sources polled once per frame. Deliberately NOT observed: a level tick must
    /// not invalidate the parent view, the timeline below already redraws the orb.
    var levels: [LevelMeter] = []
    var size: CGFloat = 480
    var minimized: Bool = false
    var voice: Bool = false

    @State private var radius: CGFloat = 1
    @State private var tumbleAt: TimeInterval = 0
    @State private var shockAt: TimeInterval = 0
    @ObservedObject private var visibility = AppVisibility.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Idle for `AmbientPacing.sleepAfter`: the orb freezes (one last frame) until the state
    /// changes or the app becomes visible again.
    @State private var asleep = false
    @State private var sleepTask: Task<Void, Never>?

    var body: some View {
        // nil = paused: asleep, window hidden/occluded, app inactive, or Reduce Motion.
        let interval = AmbientPacing.interval(state: state, live: visibility.isLive, reduceMotion: reduceMotion, asleep: asleep)
        TimelineView(.animation(minimumInterval: interval ?? 1 / AmbientPacing.idleFPS, paused: interval == nil)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            OrbCanvas(
                t: now,
                state: state,
                radius: radius,
                tumble: max(0, 1 - (now - tumbleAt) / 1.8),
                shock: max(0, 1 - (now - shockAt) / 0.9),
                audioLevel: loudest(levels),
                size: size,
                minimized: minimized,
                voice: voice
            )
        }
        .frame(width: size, height: size)
        .overlay {
            if voice {
                ZStack {
                    Circle()
                        .stroke(Color(red: 0.95, green: 0.55, blue: 0.18).opacity(0.55), lineWidth: 1.5)
                        .frame(width: size * 0.72, height: size * 0.72)
                    Circle()
                        .stroke(Color(red: 0.95, green: 0.45, blue: 0.12).opacity(0.35), lineWidth: 1)
                        .frame(width: size * 0.88, height: size * 0.88)
                }
                .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: state) { _ in
            armSleep()
            let now = Date().timeIntervalSinceReferenceDate
            shockAt = now
            tumbleAt = now
            withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
                radius = Self.targetRadius(state)
            }
        }
        .onChange(of: visibility.isLive) { _ in armSleep() }
        .onAppear {
            radius = Self.targetRadius(state)
            armSleep()
        }
        .onDisappear { sleepTask?.cancel() }
    }

    /// Wakes the orb now; if the agent is idle, schedules the freeze.
    private func armSleep() {
        sleepTask?.cancel()
        asleep = false
        guard state == .idle else { return }
        sleepTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(AmbientPacing.sleepAfter * 1_000_000_000))
            guard !Task.isCancelled else { return }
            asleep = true
        }
    }

    private static func targetRadius(_ state: OrbVoiceState) -> CGFloat {
        switch state {
        case .idle: return 1.00
        case .listening: return 0.94
        case .thinking: return 0.90
        case .speaking: return 0.92
        case .offline: return 1.00
        }
    }
}

private struct OrbCanvas: View {
    let t: TimeInterval
    let state: OrbVoiceState
    let radius: CGFloat
    let tumble: Double
    let shock: Double
    let audioLevel: Double
    let size: CGFloat
    let minimized: Bool
    let voice: Bool

    private static let cloud = ParticleCloud.build()
    private static let opacityBuckets = 12

    var body: some View {
                let lineAmount: Double = {
            switch state {
            case .idle: return 0.15
            case .listening: return 0.40
            case .thinking: return 0.80
            case .speaking: return 0.80
            case .offline: return 0.10
            }
        }()
        let bright: Double = {
            switch state {
            case .idle: return 0.72
            case .listening: return 0.85
            case .thinking: return 0.95
            case .speaking: return 0.95
            case .offline: return 0.45
            }
        }()
        let spin = t * (state == .idle ? 0.18 : state == .listening ? 0.22 : 0.34)
        let energy = min(1.0, max(0.0, audioLevel))
        // Thinking churns like speaking: restless sway instead of a frozen pulse.
        let sway = 0.5 + 0.5 * sin(t * 2.3)
        let restless: Double = (state == .thinking) ? (0.55 + 0.45 * sway) : 1.0
        let pulseDelta: Double = {
            if state == .speaking { return energy * 0.10 }
            if state == .thinking { return 0.05 * restless }
            return 0.02 * sin(t * 1.4)
        }()
        let pulse = 1.0 + pulseDelta
        let rScale = Double(radius) * pulse
        let wobble = state == .idle ? tumble : 1.0
        let tx = wobble * 6 * sin(t * 1.7)
        let ty = 6 * sin(t * 0.95) * wobble
        let tz = wobble * 4 * cos(t * 1.3)
        // Assistant stays cyan. Voice uses a copper ring so the two orbs don't match.
        let stateTint: Color = {
            if voice {
                switch state {
                case .idle: return Color(red: 0.95, green: 0.55, blue: 0.18)
                case .listening: return Color(red: 1.0, green: 0.72, blue: 0.28)
                case .thinking: return Color(red: 0.72, green: 0.45, blue: 1.0)
                case .speaking: return Color(red: 1.0, green: 0.45, blue: 0.25)
                case .offline: return Color(red: 0.55, green: 0.28, blue: 0.18)
                }
            }
            switch state {
            case .idle: return Color(red: 0.10, green: 0.82, blue: 0.98)
            case .listening: return Color(red: 0.72, green: 0.90, blue: 1.0)
            case .thinking: return Color(red: 1.0, green: 0.82, blue: 0.22)
            case .speaking: return Color(red: 0.22, green: 0.95, blue: 0.48)
            case .offline: return Color(red: 1.0, green: 0.35, blue: 0.35)
            }
        }()

        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            stateTint.opacity(minimized ? 0.45 : 0.22 + 0.08 * lineAmount),
                            stateTint.opacity(minimized ? 0.20 : 0.06),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: size * (minimized ? 0.75 : 0.60)
                    )
                )
                .frame(width: size + (minimized ? 80 : 50), height: size + (minimized ? 80 : 50))

            Canvas(rendersAsynchronously: true) { context, canvasSize in
                let origin = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let scale = canvasSize.width / 480
                let persp = 900.0 * scale
                let sphereR = 150.0 * rScale * scale
                let pts = Self.cloud.points
                let projected = project(pts: pts, spin: spin, tx: tx, ty: ty, tz: tz, sphereR: sphereR, persp: persp, origin: origin)

                let lineColor = stateTint
                if lineAmount > 0.02 {
                    var line = Path()
                    for edge in Self.cloud.edges {
                        let a = projected[edge.0]
                        let b = projected[edge.1]
                        line.move(to: a.screen)
                        line.addLine(to: b.screen)
                    }
                    context.opacity = lineAmount * 0.16
                    context.stroke(line, with: .color(lineColor), lineWidth: 0.7 * scale)
                }

                // One fill per opacity bucket instead of one per dot: 360 draw calls become
                // `Self.opacityBuckets`, and the eye cannot tell 1/12 steps of opacity apart.
                let color = lineColor
                let buckets = Self.opacityBuckets
                var dotPaths = [Path](repeating: Path(), count: buckets)
                for (i, dot) in projected.enumerated() {
                    let tw = 0.55 + 0.45 * (0.5 - 0.5 * cos((t + Self.cloud.phase[i]) * 2.2))
                    let depth = 0.35 + 0.65 * dot.depth
                    let pr: CGFloat = (state == .thinking ? 2.2 : 2.5) * scale * CGFloat(tw) * CGFloat(0.6 + 0.4 * dot.depth)
                    let rect = CGRect(x: dot.screen.x - pr / 2, y: dot.screen.y - pr / 2, width: pr, height: pr)
                    let alpha = min(1, max(0, bright * tw * depth))
                    let bucket = min(buckets - 1, Int(alpha * Double(buckets)))
                    dotPaths[bucket].addEllipse(in: rect)
                }
                for (b, path) in dotPaths.enumerated() where !path.isEmpty {
                    context.opacity = (Double(b) + 0.5) / Double(buckets)
                    context.fill(path, with: .color(color))
                }

                if state != .idle, !Self.cloud.edges.isEmpty {
                    for e in 0..<3 {
                        let edge = Self.cloud.edges[(Int(t * 0.35) + e * 19) % Self.cloud.edges.count]
                        let prog = (t * (0.22 + Double(e) * 0.05) + Double(e) * 0.33).truncatingRemainder(dividingBy: 1)
                        let a = projected[edge.0].screen
                        let b = projected[edge.1].screen
                        let p = CGPoint(x: a.x + (b.x - a.x) * prog, y: a.y + (b.y - a.y) * prog)
                        let er: CGFloat = 3.2 * scale
                        context.opacity = 1
                        context.fill(
                            Path(ellipseIn: CGRect(x: p.x - er / 2, y: p.y - er / 2, width: er, height: er)),
                            with: .color(minimized ? Color(red: 0.10, green: 0.92, blue: 0.50) : stateTint)
                        )
                    }
                }
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
    }
}

private struct ProjectedDot {
    let screen: CGPoint
    let depth: Double
}

private struct ParticleCloud {
    let points: [SIMD3<Double>]
    let edges: [(Int, Int)]
    let phase: [Double]

    static func build() -> ParticleCloud {
        #if os(iOS)
        let n = 240
        #else
        let n = 360
        #endif
        var points: [SIMD3<Double>] = []
        points.reserveCapacity(n)
        var phase: [Double] = []
        phase.reserveCapacity(n)
        for i in 0..<n {
            let y = 1.0 - 2.0 * (Double(i) + 0.5) / Double(n)
            let r = sqrt(max(0, 1 - y * y))
            let theta = Double(i) * 2.399963229728653
            points.append(SIMD3(r * cos(theta), y, r * sin(theta)))
            let hashed = abs(sin(Double(i) * 12.9898) * 43758.5453)
            phase.append(hashed.truncatingRemainder(dividingBy: 1.0) * 6)
        }
        var edges: [(Int, Int)] = []
        let k = 2
        for i in 0..<n {
            var best: [(Double, Int)] = []
            for j in (i + 1)..<n {
                let d = simd_distance(points[i], points[j])
                if best.count < k {
                    best.append((d, j))
                    best.sort { $0.0 < $1.0 }
                } else if d < best[k - 1].0 {
                    best[k - 1] = (d, j)
                    best.sort { $0.0 < $1.0 }
                }
            }
            for item in best {
                edges.append((i, item.1))
            }
        }
        return ParticleCloud(points: points, edges: edges, phase: phase)
    }
}

private func project(
    pts: [SIMD3<Double>],
    spin: Double,
    tx: Double,
    ty: Double,
    tz: Double,
    sphereR: Double,
    persp: Double,
    origin: CGPoint
) -> [ProjectedDot] {
    var out: [ProjectedDot] = []
    out.reserveCapacity(pts.count)
    for p0 in pts {
        var p = p0 * sphereR
        p = rotY(p, spin * 180 / .pi + ty)
        p = rotX(p, -18 + tx)
        p = rotZ(p, tz)
        let ndc = persp / max(40, persp - p.z)
        let depth = min(1, max(0, (p.z / sphereR + 1) / 2))
        out.append(ProjectedDot(
            screen: CGPoint(x: origin.x + p.x * ndc, y: origin.y + p.y * ndc),
            depth: depth
        ))
    }
    return out
}

private func rotX(_ p: SIMD3<Double>, _ deg: Double) -> SIMD3<Double> {
    let t = deg * .pi / 180
    let c = cos(t), s = sin(t)
    return SIMD3(p.x, p.y * c - p.z * s, p.y * s + p.z * c)
}

private func rotY(_ p: SIMD3<Double>, _ deg: Double) -> SIMD3<Double> {
    let t = deg * .pi / 180
    let c = cos(t), s = sin(t)
    return SIMD3(p.x * c + p.z * s, p.y, -p.x * s + p.z * c)
}

private func rotZ(_ p: SIMD3<Double>, _ deg: Double) -> SIMD3<Double> {
    let t = deg * .pi / 180
    let c = cos(t), s = sin(t)
    return SIMD3(p.x * c - p.y * s, p.x * s + p.y * c, p.z)
}
