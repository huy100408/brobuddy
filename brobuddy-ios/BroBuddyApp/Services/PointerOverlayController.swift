#if os(macOS)
import AppKit
import SwiftUI

struct PointerGeometry {
    /// Screenshot origin is top-left; AppKit origin is bottom-left. Full display
    /// bounds include the menu bar, so adding a menu-bar offset would be wrong.
    static func point(x: Double, y: Double, imageWidth: Double, imageHeight: Double, screen: CGRect) -> CGPoint? {
        guard [x, y, imageWidth, imageHeight, screen.width, screen.height].allSatisfy({ $0.isFinite }),
              imageWidth > 0, imageHeight > 0, screen.width > 0, screen.height > 0,
              x >= 0, y >= 0, x < imageWidth, y < imageHeight else { return nil }
        return CGPoint(x: screen.minX + x / imageWidth * screen.width,
                       y: screen.maxY - y / imageHeight * screen.height)
    }
}

@MainActor
final class PointerOverlayController {
    static let shared = PointerOverlayController()
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?
    /// Where the last pointer landed (global AppKit point, display, when): steps in a row glide on
    /// from there, so the agent's cursor leaves one continuous trail instead of starting at the orb.
    private var lastTip: (point: CGPoint, display: UInt32, at: Date)?

    /// Stop everything: the pointer disappears at once.
    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
        lastTip = nil
    }

    func show(payload: [String: Any]) {
        // Never point into a password, card or code field, whatever the server asked.
        guard !SensitiveFields.isSensitive(payload: payload) else { return }
        guard let display = payload["display_id"] as? UInt32,
              let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display }),
              let x = payload["x"] as? Double, let y = payload["y"] as? Double,
              let width = payload["image_width"] as? Double, let height = payload["image_height"] as? Double,
              let duration = payload["duration"] as? Double, duration.isFinite, (0.2...10).contains(duration),
              let label = payload["label"] as? String, label.count <= 160,
              let point = PointerGeometry.point(x: x, y: y, imageWidth: width, imageHeight: height, screen: screen.frame)
        else { return }
        // Optional: JSON may deliver the flag as Bool or NSNumber 1/0.
        let click = (payload["click"] as? Bool) ?? ((payload["click"] as? NSNumber)?.boolValue ?? false)
        dismissal?.cancel()
        panel?.orderOut(nil)
        panel = nil

        // AppKit global (bottom-left) -> overlay view (top-left, relative to the screen frame).
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - screen.frame.minX, y: screen.frame.maxY - p.y) }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let timing = PointerTiming(hold: duration, reduceMotion: reduceMotion)

        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.sharingType = .none // never in BroBuddy's own screenshots
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // The view is clocked by a TimelineView from this start date, so it animates
        // from the first frame without relying on onAppear timing in the hosting view.
        panel.contentView = NSHostingView(rootView: PointerOverlayView(
            origin: local(PointerTrail.origin(last: lastTip, display: display, now: Date()) ?? OrbLayout.center(on: screen)), target: local(point),
            label: label, click: click, size: screen.frame.size, timing: timing, start: Date()))
        panel.orderFrontRegardless()
        self.panel = panel
        lastTip = (point, display, Date())

        dismissal = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(timing.total * 1_000_000_000)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.panel?.orderOut(nil)
            self?.panel = nil
        }
    }
}

/// Pure, unit-tested: glide on from the previous step's landing point when it was moments ago on the same display.
enum PointerTrail {
    static let window: TimeInterval = 4
    static func origin(last: (point: CGPoint, display: UInt32, at: Date)?, display: UInt32, now: Date) -> CGPoint? {
        guard let last, last.display == display, now.timeIntervalSince(last.at) >= 0, now.timeIntervalSince(last.at) <= window else { return nil }
        return last.point
    }
}

struct PointerTiming {
    static let fadeIn = 0.14, fadeOut = 0.3
    let glide: Double
    let hold: Double
    var total: Double { glide + hold + Self.fadeOut }
    init(hold: Double, reduceMotion: Bool) {
        self.hold = hold
        self.glide = reduceMotion ? 0 : 0.75
    }
}

enum PointerMath {
    static func ease(_ p: Double) -> Double { p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2 }

    /// Underdamped spring settling 0 -> 1 (response 0.4s, damping ratio 0.8).
    static func spring(_ t: Double) -> Double {
        guard t > 0 else { return 0 }
        let zeta = 0.8, omega = 2 * Double.pi / 0.4
        let wd = omega * (1 - zeta * zeta).squareRoot()
        return 1 - exp(-zeta * omega * t) * (cos(wd * t) + zeta * omega / wd * sin(wd * t))
    }

    static func control(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let dist = max((dx * dx + dy * dy).squareRoot(), 1)
        let offset = min(dist * 0.2, 140)
        // Perpendicular, bowed upward (toward smaller y) so the arc reads as a gentle swoop.
        var nx = -dy / dist, ny = dx / dist
        if ny > 0 { nx = -nx; ny = -ny }
        return CGPoint(x: (a.x + b.x) / 2 + nx * offset, y: (a.y + b.y) / 2 + ny * offset)
    }

    static func bezier(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                       y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    static func tangent(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: Double) -> Double {
        let dx = 2 * (1 - t) * (c.x - a.x) + 2 * t * (b.x - c.x)
        let dy = 2 * (1 - t) * (c.y - a.y) + 2 * t * (b.y - c.y)
        return atan2(dy, dx)
    }

    static func labelSize(_ text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let maxText: CGFloat = 236
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: maxText, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return CGSize(width: ceil(rect.width) + 28, height: max(30, ceil(rect.height) + 14)) // 2pt slack: SwiftUI can lay text a hair wider
    }
}

/// macOS-style arrow with the tip at (0, 0), ~20pt tall (0.7x of the original 28pt).
private struct CursorArrow: Shape {
    func path(in rect: CGRect) -> Path {
        let s: CGFloat = 0.98
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: 0, y: 17 * s))
        p.addLine(to: CGPoint(x: 4.2 * s, y: 13.2 * s))
        p.addLine(to: CGPoint(x: 7.2 * s, y: 20 * s))
        p.addLine(to: CGPoint(x: 9.8 * s, y: 18.9 * s))
        p.addLine(to: CGPoint(x: 6.9 * s, y: 12.4 * s))
        p.addLine(to: CGPoint(x: 12 * s, y: 12.4 * s))
        p.closeSubpath()
        return p
    }
}

private enum PointerMetrics {
    static let cursorWidth: CGFloat = 13, cursorHeight: CGFloat = 20
    static let pressDuration = 0.18, rippleDuration = 0.4
}

private struct CursorView: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            CursorArrow().fill(BroBuddyHUD.electric)
            CursorArrow().stroke(Color.white, style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
        }
        .frame(width: PointerMetrics.cursorWidth, height: PointerMetrics.cursorHeight, alignment: .topLeading)
        .shadow(color: BroBuddyHUD.electric.opacity(0.4), radius: 5)
        .shadow(color: .black.opacity(0.3), radius: 2.5, x: 0, y: 1.5)
    }
}

private struct PointerOverlayView: View {
    let origin: CGPoint
    let target: CGPoint
    let label: String
    let click: Bool
    let size: CGSize
    let timing: PointerTiming
    let start: Date
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    var body: some View {
        TimelineView(.animation) { context in
            frame(t: context.date.timeIntervalSince(start))
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .environment(\.colorScheme, .dark)
    }

    private func frame(t: Double) -> some View {
        let reduce = timing.glide == 0 || envReduceMotion
        let glideP = timing.glide > 0 ? min(max(t / timing.glide, 0), 1) : 1
        let e = PointerMath.ease(glideP)
        let ctrl = PointerMath.control(from: origin, to: target)
        let tip = reduce ? target : PointerMath.bezier(origin, ctrl, target, e)
        let lineAngle = atan2(target.y - origin.y, target.x - origin.x)
        let wobble = reduce ? 0 : (PointerMath.tangent(origin, ctrl, target, e) - lineAngle) * sin(Double.pi * glideP) * 0.5
        let arrived = t - timing.glide
        let fadeStart = timing.glide + timing.hold
        let fadeIn = min(max(t / (reduce ? 0.2 : PointerTiming.fadeIn), 0), 1)
        let fadeOut = 1 - min(max((t - fadeStart) / PointerTiming.fadeOut, 0), 1)
        let master = fadeIn * fadeOut

        return ZStack(alignment: .topLeading) {
            Color.clear
            if !reduce, glideP < 1 {
                ForEach(1..<5, id: \.self) { i in
                    let pe = PointerMath.ease(max(glideP - Double(i) * 0.04, 0))
                    CursorView()
                        .opacity(0.22 * (1 - Double(i) / 5) * (1 - glideP))
                        .modifier(PlaceTip(point: PointerMath.bezier(origin, ctrl, target, pe), angle: wobble))
                }
            }
            rings(arrived: arrived, reduce: reduce)
            if click { clickRipple(arrived: arrived, reduce: reduce) }
            // Grows ~25% mid-flight so the eye can track it, back to normal on landing; tip stays fixed.
            // In click mode it also dips to 0.8 and springs back right after landing (anchored at the tip).
            CursorView().scaleEffect((reduce ? 1 : 1 + 0.25 * sin(Double.pi * glideP)) * pressScale(arrived: arrived, reduce: reduce), anchor: .topLeading)
                .modifier(PlaceTip(point: tip, angle: wobble))
            if !label.isEmpty { pill(arrived: arrived, reduce: reduce) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .opacity(master)
    }

    @ViewBuilder
    private func rings(arrived: Double, reduce: Bool) -> some View {
        if arrived >= 0 {
            if reduce {
                Circle().stroke(BroBuddyHUD.electric.opacity(0.55), lineWidth: 1.5)
                    .frame(width: 22, height: 22).position(target)
            } else {
                ForEach(0..<2, id: \.self) { i in
                    let phase = ((arrived - Double(i) * 0.5) / 1.4).truncatingRemainder(dividingBy: 1)
                    if arrived >= Double(i) * 0.5 {
                        let p = phase < 0 ? phase + 1 : phase
                        let d = 10 + 22 * PointerMath.ease(p) // tight pulse: 10 -> 32 pt
                        Circle().stroke(BroBuddyHUD.electric.opacity(0.6 * (1 - p)), lineWidth: 1.5)
                            .frame(width: d, height: d).position(target)
                    }
                }
            }
        }
    }

    private func pressScale(arrived: Double, reduce: Bool) -> Double {
        guard click, !reduce, arrived >= 0, arrived < PointerMetrics.pressDuration else { return 1 }
        return 1 - 0.2 * sin(Double.pi * arrived / PointerMetrics.pressDuration)
    }

    /// One quick ring burst from the tip; reduce motion gets a static flash instead.
    @ViewBuilder
    private func clickRipple(arrived: Double, reduce: Bool) -> some View {
        let p = arrived / PointerMetrics.rippleDuration
        if arrived >= 0, p < 1 {
            if reduce {
                Circle().stroke(BroBuddyHUD.electric.opacity(0.9 * (1 - p)), lineWidth: 2)
                    .frame(width: 20, height: 20).position(target)
            } else {
                let d = 6 + 22 * PointerMath.ease(p)
                Circle().stroke(BroBuddyHUD.electric.opacity(0.85 * (1 - p)), lineWidth: 1.5 * (1 - p) + 0.5)
                    .frame(width: d, height: d).position(target)
            }
        }
    }

    @ViewBuilder
    private func pill(arrived: Double, reduce: Bool) -> some View {
        let margin: CGFloat = 8
        let s = PointerMath.labelSize(label)
        let flipLeft = target.x + 26 + s.width + margin > size.width
        let flipUp = target.y + 10 + s.height + margin > size.height
        let cx = flipLeft ? max(target.x - 8 - s.width / 2, margin + s.width / 2) : target.x + 26 + s.width / 2
        let cy = flipUp ? max(target.y - 10 - s.height / 2, margin + s.height / 2) : target.y + 10 + s.height / 2
        let local = max(arrived - 0.05, 0)
        let k = reduce ? min(local / 0.2, 1) : PointerMath.spring(local)
        let anchor = UnitPoint(x: flipLeft ? 1 : 0, y: flipUp ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Text(label)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 13)
            .frame(width: s.width, height: s.height)
            .background(.ultraThinMaterial, in: shape)
            .background(shape.fill(Color.black.opacity(0.28)))
            .overlay(shape.stroke(Color.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            .scaleEffect(reduce ? 1 : 0.85 + 0.15 * k, anchor: anchor)
            .opacity(min(max(k, 0), 1))
            .position(x: cx, y: cy)
            .accessibilityLabel(label)
    }
}

/// Places a cursor view so its top-left tip lands exactly on `point`, rotating about the tip.
/// `.position` centers the frame, so the offset is half the 13x20 frame (was 9,14 for 18x28).
private struct PlaceTip: ViewModifier {
    let point: CGPoint
    let angle: Double
    func body(content: Content) -> some View {
        content
            .rotationEffect(.radians(angle), anchor: .topLeading)
            .position(x: point.x + PointerMetrics.cursorWidth / 2, y: point.y + PointerMetrics.cursorHeight / 2)
    }
}
#endif
