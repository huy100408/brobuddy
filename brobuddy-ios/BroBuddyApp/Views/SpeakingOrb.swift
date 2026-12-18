#if os(macOS)
import AppKit
import SwiftUI

/// Presentation flag shared by the orb and caption views so pop-in/out animate in SwiftUI.
@MainActor
final class SpeakingOrbModel: ObservableObject {
    @Published var visible = false
    /// True from show() until the fade-out has finished and the panel is ordered out.
    /// While false nothing is on screen, so the 60 Hz canvas timeline must not tick.
    @Published var running = false
    /// Smoothed per frame, so a single final 0 still decays the orb to rest.
    let level = LevelSmoother()
}

final class LevelSmoother {
    private(set) var value = 0.0
    func step(toward target: Double) -> Double {
        value += (target - value) * (target > value ? 0.6 : 0.15) // fast attack, slow release
        return value
    }
    func reset() { value = 0 }
}

/// Borderless panel that never takes focus.
private final class OrbPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Owns the speaking orb (clickable, stops speech) and its caption bubble (click-through).
@MainActor
final class SpeakingOrbController {
    private let bridge: DesktopVoiceBridge
    private let onStop: () -> Void
    private let model = SpeakingOrbModel()
    private var orbPanel: NSPanel?
    private var captionPanel: NSPanel?
    private var hideTask: Task<Void, Never>?

    private static let captionSize = CGSize(width: 316, height: 120)
    private static let gap: CGFloat = 10

    init(bridge: DesktopVoiceBridge, onStop: @escaping () -> Void) {
        self.bridge = bridge
        self.onStop = onStop
    }

    func show() {
        let alreadyShown = model.visible && hideTask == nil && orbPanel?.isVisible == true
        hideTask?.cancel()
        hideTask = nil
        if alreadyShown { return } // no jumping screens mid-reply
        if orbPanel?.isVisible != true { model.level.reset() }
        guard let screen = OrbLayout.activeScreen else { return }
        let orb = OrbLayout.frame(on: screen)
        let orbPanel = orbPanel ?? makePanel(
            SpeakingOrbView(bridge: bridge, model: model) { [weak self] in self?.onStop() },
            ignoresMouse: false)
        let captionPanel = captionPanel ?? makePanel(
            SpeakingCaptionView(bridge: bridge, model: model), ignoresMouse: true)
        self.orbPanel = orbPanel
        self.captionPanel = captionPanel
        orbPanel.setFrame(orb, display: true)
        captionPanel.setFrame(NSRect(
            x: orb.minX - Self.gap - Self.captionSize.width,
            y: orb.midY - Self.captionSize.height / 2,
            width: Self.captionSize.width, height: Self.captionSize.height), display: true)
        model.running = true
        orbPanel.orderFrontRegardless()
        captionPanel.orderFrontRegardless()
        // Next runloop turn: the first frame must render at visible == false for the pop-in to play.
        DispatchQueue.main.async { [weak self] in self?.model.visible = true }
    }

    func hide() {
        hideTask?.cancel()
        model.visible = false
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            self?.orbPanel?.orderOut(nil)
            self?.captionPanel?.orderOut(nil)
            self?.model.running = false
        }
    }

    private func makePanel<Content: View>(_ content: Content, ignoresMouse: Bool) -> NSPanel {
        let panel = OrbPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.sharingType = .none // never in BroBuddy's own screenshots
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = ignoresMouse
        let host = NSHostingView(rootView: content)
        host.layer?.backgroundColor = .clear
        panel.contentView = host
        return panel
    }
}

/// BroBuddy's own face in a porcelain bubble; the sky halo swells with his voice. Click to stop.
private struct SpeakingOrbView: View {
    @ObservedObject var bridge: DesktopVoiceBridge
    @ObservedObject var model: SpeakingOrbModel
    let onTap: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("jarvis.appLanguage") private var language = "en"

    var body: some View {
        let vi = language.hasPrefix("vi")
        // 30 Hz is plenty for a breathing glow; paused entirely while the panel is hidden.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.running || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let smoothed = model.level.step(toward: bridge.audioLevel)
            let lvl = reduceMotion ? 0 : min(max(smoothed, 0), 1)
            let breathe = reduceMotion ? 0 : sin(t * 1.6) * 0.02
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Buddy.accent.opacity(0.32 + lvl * 0.3), Buddy.accent.opacity(0)],
                                         center: .center, startRadius: 22, endRadius: 34 + lvl * 4))
                Circle().fill(Buddy.surface).frame(width: 56, height: 56)
                    .overlay(Circle().strokeBorder(Buddy.accent.opacity(0.45), lineWidth: 2))
                    .shadow(color: Buddy.shadow, radius: 6, y: 3)
                BuddyMascot(pose: .normal, size: 50, animated: false, portrait: true)
                    .scaleEffect(1 + breathe + lvl * 0.06)
            }
        }
        .frame(width: OrbLayout.size, height: OrbLayout.size)
        .scaleEffect(model.visible ? 1 : (reduceMotion ? 1 : 0.3))
        .opacity(model.visible ? 1 : 0)
        .animation(reduceMotion ? .easeInOut(duration: 0.2)
                                : .spring(response: 0.4, dampingFraction: 0.7), value: model.visible)
        .contentShape(Circle())
        .onTapGesture(perform: onTap)
        .accessibilityElement()
        .accessibilityLabel(vi ? "BroBuddy đang nói" : "BroBuddy is speaking")
        .accessibilityHint(vi ? "Bấm để dừng" : "Click to stop")
        .accessibilityAddTraits(.isButton)
    }
}

private struct SpeakingCaptionView: View {
    @ObservedObject var bridge: DesktopVoiceBridge
    @ObservedObject var model: SpeakingOrbModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            if model.visible, !bridge.caption.isEmpty {
                BuddySpeechBubble(tail: .trailing, fill: Buddy.surface.opacity(0.97)) {
                    Text(bridge.caption)
                        .font(Buddy.text(14, .medium))
                        .foregroundStyle(Buddy.ink)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: 296, alignment: .trailing)
                .padding(.trailing, 4)
                .id(bridge.caption)
                .transition(.opacity)
            }
        }
        .frame(maxHeight: .infinity)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.8),
                   value: bridge.caption)
        .animation(.easeInOut(duration: 0.2), value: model.visible)
        .accessibilityHidden(true)
    }
}

#if DEBUG
/// Snapshot harness entry: caption bubble + orb as they sit at the screen corner.
@MainActor
enum SpeakingOrbSnapshot {
    static func view() -> some View {
        let model = SpeakingOrbModel()
        model.visible = true
        model.running = true
        return HStack(spacing: 10) {
            SpeakingCaptionView(bridge: .shared, model: model).frame(width: 316, height: 120)
            SpeakingOrbView(bridge: .shared, model: model) {}
        }
    }
}
#endif
#endif
