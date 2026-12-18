#if os(macOS)
import AppKit
import SwiftUI

/// All companion surfaces start inert. Only the sprite and suggestion can opt in.
final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        sharingType = .none // never in BroBuddy's own screenshots
    }
}

struct GuideInk {
    let path: Path
    let anchor: CGPoint
    let stroke: GuideStroke

    /// Ink weights: a 2 pt blue core on a thin white keyline, legible on light and dark.
    static let core: CGFloat = 2, keyline: CGFloat = 3.6
    /// Squircle exponent: still reads as a hand-drawn loop, hugs rectangles far tighter than an ellipse.
    static let roundness: CGFloat = 4.5

    /// The ring's outline for a target rect (any space): may clip the rect's very corners by 4 pt
    /// (control frames carry rounded bezels and padding) but stays 3 pt off every edge; 20 pt minimum.
    static func ring(around r: CGRect) -> CGRect {
        let k = pow(2, 1 / roundness) // a corner at (hw, hh) lies on the curve at k * half-size
        let w = r.width / 2, h = r.height / 2
        let hw = max(k * max(w - 4, 0) + 2, w + 3, 10), hh = max(k * max(h - 4, 0) + 2, h + 3, 10)
        return CGRect(x: r.midX - hw, y: r.midY - hh, width: hw * 2, height: hh * 2)
    }

    /// Pencil tip on `nib`: a short diagonal pencil drawn toward the upper right.
    static func pencil(at nib: CGPoint) -> (body: Path, tip: Path) {
        let d = CGPoint(x: 0.707, y: -0.707), n = CGPoint(x: 0.707, y: 0.707)
        func p(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: nib.x + d.x * along + n.x * across, y: nib.y + d.y * along + n.y * across)
        }
        var tip = Path(), body = Path()
        tip.addLines([p(0, 0), p(4.5, -2.1), p(4.5, 2.1)]); tip.closeSubpath()
        body.addLines([p(4.5, -2.1), p(14, -2.1), p(14, 2.1), p(4.5, 2.1)]); body.closeSubpath()
        return (body, tip)
    }

    init(stroke: GuideStroke, display: CompanionDisplay) {
        self.stroke = stroke
        let p = stroke.points.map(display.local)
        let box = stroke.bounds.offsetBy(dx: -display.quartz.minX, dy: -display.quartz.minY)
        anchor = stroke.kind == .arrow ? p[1] : CGPoint(x: box.midX, y: box.midY)
        var line = Path()
        switch stroke.kind {
        case .circle:
            // Hand-inked squircle centred on the target: the pen runs ~25° past where it started,
            // drifting 1.5 pt outward so the seam reads as one overlapping stroke. Deterministic
            // wobble, so nothing shimmers between frames.
            let ring = Self.ring(around: box), e = 2 / Self.roundness
            for i in 0...97 {
                let t = CGFloat(i) / 90, a = t * 2 * .pi - 2.2
                let c = cos(a), s = sin(a)
                let drift = 1.5 * max(t - 0.85, 0) / 0.23
                let wobble = 1 + 0.015 * sin(3 * a + 1) + 0.008 * sin(5 * a) + drift / max(ring.width, ring.height) * 2
                let x = ring.width / 2 * wobble * copysign(pow(abs(c), e), c)
                let y = ring.height / 2 * wobble * copysign(pow(abs(s), e), s)
                let pt = CGPoint(x: box.midX + x, y: box.midY + y)
                if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
            }
        case .box:
            line.addRoundedRect(in: box.insetBy(dx: -3, dy: -3), cornerSize: CGSize(width: 5, height: 5))
        case .arrow, .underline:
            line.move(to: p[0])
            line.addQuadCurve(to: p[1], control: CGPoint(x: box.midX, y: box.midY + 3))
            if stroke.kind == .arrow {
                let angle = atan2(p[1].y - p[0].y, p[1].x - p[0].x)
                for a in [angle - 0.48, angle + 0.48] {
                    line.move(to: p[1])
                    line.addLine(to: CGPoint(x: p[1].x - 9 * cos(a), y: p[1].y - 9 * sin(a)))
                }
            }
        case .numbered_pin:
            line.addEllipse(in: box.insetBy(dx: -9, dy: -9))
        case .freehand, .lasso:
            line.addLines(p)
            if stroke.kind == .lasso { line.closeSubpath() }
        }
        path = line
    }
}

private struct GuideBatch: Identifiable {
    let id: String
    let ink: [GuideInk]
    let animate: Bool
    var fading = false
}

struct InkView: View, Animatable {
    let ink: [GuideInk]
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let blue = Color(red: 31/255, green: 133/255, blue: 1)
            let area = CGRect(origin: .zero, size: size)
            for (index, item) in ink.enumerated() {
                let partial = item.path.trimmedPath(from: 0, to: progress)
                for (width, color) in [(GuideInk.keyline, Color.white.opacity(0.9)), (GuideInk.core, blue)] {
                    context.stroke(partial, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round,
                                                                                    dash: item.stroke.soft ? [6, 6] : []))
                }
                if index == 0, progress < 1, let nib = partial.currentPoint {
                    // The pencil's graphite point sits exactly on the ink's leading end.
                    let pen = GuideInk.pencil(at: nib)
                    context.fill(pen.body, with: .color(blue))
                    context.fill(pen.tip, with: .color(Color(white: 0.2)))
                    context.stroke(pen.body, with: .color(.white.opacity(0.9)), lineWidth: 0.8)
                }
                guard progress > 0.85, area.contains(item.anchor) else { continue }
                if item.stroke.kind == .numbered_pin {
                    context.fill(item.path, with: .color(blue))
                    context.draw(Text(String(item.stroke.step ?? index + 1)).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(.white), at: item.anchor)
                }
                guard !item.stroke.caption.isEmpty else { continue }
                let label = context.resolve(Text(verbatim: String(item.stroke.caption.prefix(42)))
                    .font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundColor(.white))
                let textSize = label.measure(in: CGSize(width: 240, height: 52))
                let bounds = item.path.boundingRect
                let y = bounds.minY > textSize.height + 24 ? bounds.minY - textSize.height - 18 : bounds.maxY + 8
                let rect = CompanionDisplay.fit(CGRect(x: item.anchor.x - textSize.width / 2 - 9, y: y,
                                                       width: textSize.width + 18, height: textSize.height + 10), in: area.insetBy(dx: 6, dy: 6))
                context.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous), with: .color(Buddy.accentStrong))
                context.draw(label, in: rect.insetBy(dx: 9, dy: 5))
            }
        }
    }
}

private struct GuideLayer: View {
    let batch: GuideBatch
    @State private var traced = false
    var body: some View {
        InkView(ink: batch.ink, progress: traced || !batch.animate ? 1 : 0)
            .onAppear { if batch.animate { withAnimation(.easeInOut(duration: 0.35)) { traced = true } } }
            .opacity(batch.fading ? 0 : 1)
            .animation(.easeOut(duration: GuideOverlay.fade), value: batch.fading)
    }
}

/// At most one transparent window per intersected display, even for overlapping drawings.
@MainActor
final class GuideOverlay {
    nonisolated static let fade = 0.2
    private final class Sheet: ObservableObject {
        @Published var batches: [GuideBatch] = []
        let panel: CompanionPanel
        @MainActor init(_ frame: CGRect) {
            panel = CompanionPanel(frame: frame)
            let host = NSHostingView(rootView: Layers(sheet: self))
            host.sizingOptions = []
            panel.contentView = host
            panel.setFrame(frame, display: false)
        }
    }
    private struct Layers: View {
        @ObservedObject var sheet: Sheet
        var body: some View {
            ZStack { ForEach(sheet.batches) { GuideLayer(batch: $0) } }.allowsHitTesting(false)
        }
    }

    private var sheets: [Sheet] = []
    private var lifetimes: [String: Task<Void, Never>] = [:]
    private let present: @MainActor (NSPanel) -> Void
    var panelCount: Int { sheets.count }
    var onEmpty: (() -> Void)?

    init(present: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }) { self.present = present }

    func show(_ drawing: CompanionDrawing, displays: [CompanionDisplay], after arrival: Task<Void, Never>? = nil, reduceMotion: Bool) {
        let id = drawing.id
        remove(id)
        if arrival == nil { paint(drawing, on: displays, animate: !reduceMotion) }
        lifetimes[id] = Task { [weak self] in
            do {
                if let arrival {
                    // The final spring frame may be later than its nominal duration.
                    await arrival.value
                    try Task.checkCancellation()
                    self?.paint(drawing, on: displays, animate: !reduceMotion)
                }
                try await Task.sleep(for: .seconds(drawing.autoFadeSeconds))
                for sheet in self?.sheets ?? [] {
                    if let index = sheet.batches.firstIndex(where: { $0.id == id }) { sheet.batches[index].fading = true }
                }
                try await Task.sleep(for: .seconds(Self.fade))
                self?.clear(id)
            } catch { return } // draw_clear, display change or disabling the companion
        }
    }

    private func paint(_ d: CompanionDrawing, on displays: [CompanionDisplay], animate: Bool) {
        for display in displays {
            let strokes = d.strokes.filter { display.quartz.intersects($0.bounds.insetBy(dx: -14, dy: -14)) }
            guard !strokes.isEmpty else { continue }
            let sheet: Sheet
            if let existing = sheets.first(where: { $0.panel.frame == display.frame }) { sheet = existing }
            else {
                sheet = Sheet(display.frame)
                sheets.append(sheet)
                present(sheet.panel)
            }
            sheet.batches.append(GuideBatch(id: d.id, ink: strokes.map { GuideInk(stroke: $0, display: display) }, animate: animate))
        }
    }

    func clear(_ id: String) {
        let wasActive = !lifetimes.isEmpty
        remove(id)
        if wasActive && lifetimes.isEmpty { onEmpty?() }
    }

    private func remove(_ id: String) {
        if id.isEmpty { lifetimes.values.forEach { $0.cancel() }; lifetimes.removeAll() }
        else { lifetimes.removeValue(forKey: id)?.cancel() }
        sheets.removeAll { sheet in
            sheet.batches.removeAll { id.isEmpty || $0.id == id }
            guard sheet.batches.isEmpty else { return false }
            sheet.panel.orderOut(nil)
            sheet.panel.contentView = nil // break Sheet -> panel -> host -> Sheet
            return true
        }
    }
}
#endif
