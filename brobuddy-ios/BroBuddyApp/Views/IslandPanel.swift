#if os(macOS)
import AppKit
import Combine
import SwiftUI

private final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private enum IslandMetrics {
    static let collapsed = CGSize(width: 300, height: 50)
    static let expanded = CGSize(width: 460, height: 340)
    static let corner: CGFloat = 25
    static let autoHide: TimeInterval = 6
}

@MainActor
final class IslandPanelController: ObservableObject {
    @Published var expanded = false
    /// True while the panel is on screen. Hidden panels must not keep their animation timelines ticking.
    @Published var shown = false
    private let bridge: DesktopVoiceBridge
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var activity: AnyCancellable?
    private var hideTimer: Timer?

    init(bridge: DesktopVoiceBridge) { self.bridge = bridge }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func show() {
        if panel == nil {
            let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            // No forced appearance: porcelain by day, twilight in Dark Mode.
            let host = NSHostingView(rootView: IslandView(bridge: bridge, controller: self))
            host.sizingOptions = [] // else SwiftUI's min size (hidden transcript) stretches the pill past 50pt
            panel.contentView = host
            self.panel = panel
            monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                Task { @MainActor in
                    if event.type != .keyDown || event.keyCode == 53 { self?.collapse() }
                }
            } as Any)
            monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                if event.type == .keyDown && event.keyCode == 53 {
                    self?.collapse()
                    return nil
                }
                if event.type != .keyDown && event.window !== self?.panel { self?.collapse() }
                return event
            } as Any)
            // Any status, caption or reply change counts as activity and re-arms the idle timer.
            activity = Publishers.MergeMany(
                bridge.$status.map { _ in () }.eraseToAnyPublisher(),
                bridge.$caption.map { _ in () }.eraseToAnyPublisher(),
                bridge.$lastReply.map { _ in () }.eraseToAnyPublisher()
            ).sink { [weak self] in Task { @MainActor in self?.updateAutoHide() } }
        }
        cancelAutoHide()
        panel?.alphaValue = 1
        resize(animated: false)
        shown = true
        panel?.orderFrontRegardless()
        updateAutoHide()
    }

    func toggleExpanded() { expanded.toggle(); resize(animated: true); updateAutoHide() }

    func collapse() {
        if expanded { expanded = false; resize(animated: true); updateAutoHide() }
        else { hide() }
    }

    private func hide() {
        cancelAutoHide()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? 0.12 : 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                // A show() during the fade restores alpha; only hide if still faded.
                guard let panel = self?.panel, panel.alphaValue == 0 else { return }
                panel.orderOut(nil)
                panel.alphaValue = 1
                self?.shown = false
            }
        })
    }

    private func cancelAutoHide() { hideTimer?.invalidate(); hideTimer = nil }

    private func updateAutoHide() {
        cancelAutoHide()
        guard panel?.isVisible == true, !expanded, bridge.status == .idle || bridge.status == .offline else { return }
        panel?.alphaValue = 1
        hideTimer = Timer.scheduledTimer(withTimeInterval: IslandMetrics.autoHide, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    private func resize(animated: Bool) {
        guard let panel,
              let screen = (panel.isVisible ? panel.screen : nil)
                ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let size = expanded ? IslandMetrics.expanded : IslandMetrics.collapsed
        let width = min(size.width, screen.frame.width - 32)
        // Full frame includes the menu bar: no guessed menu-bar or notch offset.
        let frame = NSRect(x: screen.frame.midX - width / 2,
                           y: screen.frame.maxY - screen.safeAreaInsets.top - size.height,
                           width: width, height: size.height)
        if animated && panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0 : 0.38
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }
}

/// What the island says and which BroBuddy face it shows. Pure, so it is unit-tested.
enum IslandMood: Equatable {
    case idle, listening, thinking, working, success, error, speaking, offline, stopped

    var pose: BuddyPose {
        switch self {
        case .idle, .listening, .speaking, .stopped: return .normal
        case .thinking: return .working
        case .working: return .typing
        case .success: return .success
        case .error: return .sad
        case .offline: return .tired
        }
    }

    /// Second line while BroBuddy looks at the screen, with the user's current stop keys.
    static func stopHint(key: String, vi: Bool) -> String {
        vi ? "\(key) để dừng" : "\(key) to stop"
    }

    static func resolve(status: DesktopVoiceBridge.Status, caption: String, step: HUDFeedItem?,
                        lastReply: String, vi: Bool, stopped: Bool = false,
                        talkKey: String = ShortcutAction.pushToTalk.defaultCombo.display) -> (mood: IslandMood, text: String, tool: String?) {
        // Right after stop everything, the calm confirmation wins over whatever was going on.
        if stopped { return (.stopped, StopEverything.confirmation(vi: vi), nil) }
        switch status {
        case .listening:
            return (.listening, caption.isEmpty ? (vi ? "Đang nghe bạn nói…" : "I'm listening…") : caption, nil)
        case .speaking:
            return (.speaking, caption.isEmpty ? (vi ? "Đang trả lời…" : "Talking…") : caption, nil)
        case .idle:
            return (.idle, lastReply.isEmpty ? (vi ? "Giữ \(talkKey) để nói chuyện" : "Hold \(talkKey) to talk") : SpeechMarkup.strip(lastReply), nil)
        case .offline:
            return (.offline, vi ? "Chưa kết nối được BroBuddy" : "Can't reach BroBuddy right now", nil)
        case .thinking:
            guard let step, step.kind != .agentThought else { return (.thinking, vi ? "Đang suy nghĩ…" : "Let me think…", nil) }
            let tool = BuddyToolLabel.toolName(from: step.title)
            guard let phase = BuddyToolLabel.phase(of: step) else {
                return (.error, vi ? "Ối, có gì đó trục trặc" : "Oops, something went wrong", nil)
            }
            let mood: IslandMood = phase == .running ? .working : phase == .done ? .success : .error
            return (mood, BuddyToolLabel.text(for: tool, phase, vi: vi), tool.isEmpty ? nil : tool)
        }
    }
}

/// Behind-window blur under the porcelain wash; follows the system appearance.
private struct IslandBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Porcelain sky by day, twilight navy at night: the same skin as the main window's cards.
struct BuddyFloatingSurface: View {
    var corner: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let dark = scheme == .dark
        ZStack {
            IslandBlur()
            LinearGradient(colors: dark ? [Buddy.adaptive(0x2A3760, 0x2A3760), Buddy.adaptive(0x1B2648, 0x1B2648)]
                                        : [Buddy.porcelain, Buddy.adaptive(0xEAF3FF, 0xEAF3FF)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(dark ? 0.94 : 0.95)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.white, lineWidth: 1))
        .overlay(shape.inset(by: 0.5).strokeBorder(dark ? .clear : Buddy.line.opacity(0.7), lineWidth: 0.5))
    }
}

private struct IslandView: View {
    @ObservedObject var bridge: DesktopVoiceBridge
    @ObservedObject var controller: IslandPanelController
    @ObservedObject var look = ScreenLookIndicator.shared
    @ObservedObject var shortcuts = DesktopShortcuts.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("jarvis.appLanguage") private var language = "en"

    private var vi: Bool { language.hasPrefix("vi") }
    private var spring: Animation? { reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.4, dampingFraction: 0.8) }
    private var state: (mood: IslandMood, text: String, tool: String?) {
        IslandMood.resolve(status: bridge.status, caption: bridge.caption, step: bridge.toolStep, lastReply: bridge.lastReply,
                           vi: vi, stopped: bridge.stopped, talkKey: shortcuts.binding(.pushToTalk).display)
    }

    private var messages: [HUDFeedItem] {
        bridge.transcript.filter { ($0.kind == .userCommand || $0.kind == .brobuddyVoice) && !SpeechMarkup.strip($0.detail).isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            conversation
                // Zero minimum: collapsed, the hidden transcript must not push the header off-centre.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .opacity(controller.expanded ? 1 : 0)
                .allowsHitTesting(controller.expanded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BuddyFloatingSurface(corner: IslandMetrics.corner))
        .clipShape(RoundedRectangle(cornerRadius: IslandMetrics.corner, style: .continuous))
        .animation(spring, value: controller.expanded)
    }

    private var header: some View {
        let state = state
        // Grey only for the hint and offline; a real reply stays in full ink.
        let quiet = state.mood == .offline || (state.mood == .idle && bridge.lastReply.isEmpty)
        // Expanded, the last reply is already the bubble below; a cut-off copy above it reads broken.
        let title = controller.expanded && state.mood == .idle && !bridge.lastReply.isEmpty ? "BroBuddy" : state.text
        return Button { controller.toggleExpanded() } label: {
            HStack(spacing: 10) {
                IslandFace(mood: state.mood, meter: bridge.levelMeter, reduceMotion: reduceMotion, hidden: !controller.shown)
                    // Up on his headphone, clear of his mouth.
                    .overlay(alignment: .topTrailing) {
                        if look.isLooking { LookingBadge(reduceMotion: reduceMotion).offset(x: 1, y: -4).transition(.scale.combined(with: .opacity)) }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Buddy.text(13.5, quiet ? .medium : .semibold))
                        .foregroundStyle(quiet ? Buddy.inkSoft : Buddy.ink)
                        // The stop confirmation must be read whole, never cut off.
                        .lineLimit(state.mood == .stopped ? 2 : 1).minimumScaleFactor(state.mood == .stopped ? 0.85 : 1)
                        .truncationMode(.tail)
                        .id(title)
                        .transition(.opacity)
                    if look.isLooking && state.mood != .stopped {
                        Text(IslandMood.stopHint(key: shortcuts.binding(.stopAll).display, vi: vi))
                            .font(Buddy.text(11, .medium)).foregroundStyle(Buddy.inkFaint)
                            .lineLimit(1).truncationMode(.tail)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if bridge.status == .listening || bridge.status == .speaking {
                        // Coral mic while recording, brand blue while BroBuddy talks: shape and colour both differ.
                        if bridge.status == .listening {
                            Image(systemName: "mic.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.coral)
                        }
                        Waveform(meter: bridge.levelMeter, tint: bridge.status == .listening ? Buddy.coral : Buddy.accent)
                            .accessibilityLabel(vi ? "Âm thanh giọng nói" : "Voice activity")
                    } else if state.mood == .success {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white, Buddy.mint).accessibilityHidden(true)
                    } else if state.mood == .error {
                        Image(systemName: "exclamationmark.circle.fill").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white, Buddy.coral).accessibilityHidden(true)
                    } else if state.mood == .offline {
                        Image(systemName: "wifi.slash").font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Buddy.inkFaint).accessibilityHidden(true)
                    } else if bridge.status == .thinking {
                        BuddyBouncingDots(reduceMotion: reduceMotion, hidden: !controller.shown)
                            .accessibilityLabel(vi ? "Đang làm" : "Working on it")
                    }
                }
                .transition(.opacity)
            }
            // Expanded, line the face up with the divider and bubbles (16 pt margin).
            .padding(.leading, controller.expanded ? 16 : 9).padding(.trailing, 16)
            .frame(height: IslandMetrics.collapsed.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(state.tool ?? "")
        .animation(.easeInOut(duration: 0.2), value: state.text)
        .animation(.easeInOut(duration: 0.2), value: bridge.status)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.7), value: look.isLooking)
        .accessibilityLabel(controller.expanded ? (vi ? "Thu gọn cuộc trò chuyện" : "Collapse conversation")
                                                : (vi ? "Mở cuộc trò chuyện" : "Expand conversation"))
        .accessibilityValue(look.isLooking ? "\(ScreenLookIndicator.announcement(vi: vi)). \(state.text)" : state.text)
        .contextMenu { stopButton }
        .accessibilityAction(named: Text(ShortcutAction.stopAll.title(vi: vi))) { DesktopSessionServices.shared.stopEverything() }
    }

    private var stopButton: some View {
        Button { DesktopSessionServices.shared.stopEverything() } label: {
            Label("\(ShortcutAction.stopAll.title(vi: vi))  \(shortcuts.binding(.stopAll).display)", systemImage: "hand.raised.fill")
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Buddy.line.opacity(0.8)).frame(height: 1).padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(messages) { item in
                            let text = SpeechMarkup.strip(item.detail)
                            if item.kind == .userCommand {
                                Text(text).font(Buddy.text(13, .medium)).foregroundStyle(.white)
                                    .padding(.horizontal, 13).padding(.vertical, 8)
                                    .background(Buddy.accentStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .padding(.leading, 60)
                                    .id(item.id)
                            } else {
                                HStack(alignment: .bottom, spacing: 8) {
                                    BuddyMascot(pose: .normal, size: 24, animated: false, portrait: true).accessibilityHidden(true)
                                    Text(text).font(Buddy.text(13)).foregroundStyle(Buddy.ink)
                                        .padding(.horizontal, 13).padding(.vertical, 8)
                                        .background(Buddy.surfaceSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, 40)
                                .id(item.id)
                            }
                        }
                    }
                    .padding(16)
                }
                .onChange(of: messages.last?.id) { id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: controller.expanded) { open in
                    if open, let id = messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            HStack {
                Text(vi ? "Bấm esc để đóng" : "Press esc to close").font(Buddy.text(11, .medium)).foregroundStyle(Buddy.inkFaint)
                Spacer()
                Button { DesktopSessionServices.shared.stopEverything() } label: {
                    Label(ShortcutAction.stopAll.title(vi: vi), systemImage: "hand.raised.fill")
                        .font(Buddy.text(11.5, .bold)).foregroundStyle(Buddy.coral)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Buddy.coral.opacity(0.12)))
                        .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .help(shortcuts.binding(.stopAll).display)
                .accessibilityHint(shortcuts.binding(.stopAll).spoken)
            }
            .padding(.horizontal, 16).padding(.vertical, 7)
        }
    }
}

/// BroBuddy's rendered face: bobs while he works, swells with the voice while listening or talking.
private struct IslandFace: View {
    let mood: IslandMood
    /// Polled once per frame inside the timeline; deliberately not observed.
    let meter: LevelMeter
    let reduceMotion: Bool
    let hidden: Bool

    var body: some View {
        let live = mood == .listening || mood == .speaking
        let busy = mood == .thinking || mood == .working
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || hidden || !(live || busy))) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let bob = busy && !reduceMotion ? abs(sin(t * 3.2)) * -2 : 0
            let swell = live && !reduceMotion ? min(max(meter.level, 0), 1) * 0.1 : 0
            BuddyMascot(pose: mood.pose, size: 34, listening: mood == .listening, animated: false, portrait: true)
                .scaleEffect(1 + swell)
                .offset(y: bob)
        }
        .frame(width: 34, height: 34)
        .shadow(color: Buddy.shadow, radius: 3, y: 1.5)
        // A little sky glow behind his face; the capsule edge is the only clip.
        .background(Circle().fill(Buddy.accent.opacity(0.2)).frame(width: 46, height: 46).blur(radius: 9))
        .saturation(mood == .offline ? 0.4 : 1)
        .accessibilityHidden(true)
    }
}

private struct Waveform: View {
    @ObservedObject var meter: LevelMeter
    var tint: Color
    private static let shape: [Double] = [0.55, 0.85, 1, 0.75, 0.5]

    var body: some View {
        let level = meter.level
        return HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                // Shaped even when quiet, so it reads as sound rather than a row of dots.
                Capsule().fill(tint)
                    .frame(width: 3.5, height: (5 + 13 * min(max(level, 0), 1)) * Self.shape[i] + 3)
            }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

/// Tiny eye with a soft sky glow: BroBuddy is capturing the screen right now.
/// The glow breathes gently; with Reduce Motion it holds still.
struct LookingBadge: View {
    let reduceMotion: Bool
    var size: CGFloat = 14

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let breathe = reduceMotion ? 0.75 : 0.6 + 0.4 * (0.5 + 0.5 * sin(t * 3))
            ZStack {
                Circle().fill(Buddy.accent.opacity(0.5 * breathe)).frame(width: size * 1.45, height: size * 1.45).blur(radius: size * 0.2)
                Circle().fill(LinearGradient(colors: [Buddy.accent.opacity(0.85), Buddy.accentStrong], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.25))
                    .frame(width: size, height: size)
                Image(systemName: "eye.fill").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
        .accessibilityHidden(true) // the island's value and the announcement say it in words
    }
}

/// Three brand-blue dots hopping in turn; still (and evenly lit) with Reduce Motion.
struct BuddyBouncingDots: View {
    let reduceMotion: Bool
    var hidden = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || hidden)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    let hop = reduceMotion ? 0 : max(0, sin(t * 5 - Double(i) * 0.9))
                    Circle().fill(Buddy.accent).frame(width: 6, height: 6)
                        .opacity(0.5 + 0.5 * hop)
                        .offset(y: 2 - 4 * hop)
                }
            }
            .frame(height: 16)
        }
    }
}

#if DEBUG
/// Snapshot harness entry: the real island view at its real size.
@MainActor
enum IslandSnapshot {
    static func view(expanded: Bool) -> some View {
        let controller = IslandPanelController(bridge: .shared)
        controller.expanded = expanded
        controller.shown = true
        let size = expanded ? IslandMetrics.expanded : IslandMetrics.collapsed
        // clipped: the real panel's window bounds clip the hidden transcript the same way.
        return IslandView(bridge: .shared, controller: controller).frame(width: size.width, height: size.height).clipped()
    }
}
#endif
#endif
