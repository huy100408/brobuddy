#if os(macOS)
import AppKit
import SwiftUI

/// Content of the menu bar item: BroBuddy's face and mood, last reply, and quick controls.
struct MenuBarView: View {
    @ObservedObject var bridge: DesktopVoiceBridge
    @ObservedObject var shortcuts = DesktopShortcuts.shared
    @ObservedObject var look = ScreenLookIndicator.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("jarvis.appLanguage") private var language = "en"

    private var vi: Bool { language.hasPrefix("vi") }
    private var talkKey: String { shortcuts.binding(.pushToTalk).display }
    private var state: (mood: IslandMood, text: String, tool: String?) {
        IslandMood.resolve(status: bridge.status, caption: bridge.caption, step: bridge.toolStep, lastReply: "", vi: vi,
                           talkKey: talkKey)
    }

    var body: some View {
        let state = state
        VStack(alignment: .leading, spacing: 12) {
            StopEverythingRow(stopped: bridge.stopped, key: shortcuts.binding(.stopAll), vi: vi) {
                DesktopSessionServices.shared.stopEverything()
            }
            HStack(spacing: 12) {
                BuddyMascot(pose: state.mood.pose, size: 40, listening: state.mood == .listening, animated: false, portrait: true)
                    .shadow(color: Buddy.shadow, radius: 4, y: 2)
                    .overlay(alignment: .topTrailing) {
                        if look.isLooking { LookingBadge(reduceMotion: reduceMotion, size: 15).offset(x: 0, y: -6) }
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("BroBuddy").font(Buddy.display(17)).foregroundStyle(Buddy.ink)
                    HStack(spacing: 6) {
                        Circle().fill(look.isLooking ? Buddy.accent : bridge.isAttached ? MenuBarStatusIcon.tint(bridge.status) : Buddy.sun)
                            .frame(width: 7, height: 7)
                        Text(look.isLooking ? (vi ? "Đang xem màn hình của bạn" : "Looking at your screen")
                             : !bridge.isAttached ? (vi ? "Đang khởi động…" : "Warming up…")
                             : bridge.status == .idle ? MenuBarStatusIcon.label(bridge.status, vi: vi) : state.text)
                            .font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.inkSoft).lineLimit(1)
                        if bridge.status == .thinking && !look.isLooking { BuddyBouncingDots(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
                    }
                    .help(state.tool ?? "")
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
            }

            if !bridge.lastReply.isEmpty {
                Text(bridge.lastReply)
                    .font(Buddy.text(13))
                    .foregroundStyle(Buddy.ink)
                    .lineLimit(4)
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Buddy.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
            }

            hint

            Button { bridge.toggleTalk() } label: {
                // Not ready yet: the status line above already says so; the button just stays dim.
                Label(bridge.isTalking ? (vi ? "Dừng và gửi" : "Stop and send") : (vi ? "Nói chuyện" : "Talk"),
                      systemImage: bridge.isTalking ? "paperplane.fill" : "mic.fill")
                    .font(Buddy.text(13.5, .bold)).foregroundStyle(bridge.isAttached ? Color.white : Buddy.accentInk)
                    .frame(maxWidth: .infinity).frame(height: 38)
                    // Not ready yet: a calm outlined pill with readable words, not white on washed-out blue.
                    .background(Capsule().fill(bridge.isAttached ? AnyShapeStyle(Buddy.accentStrong) : AnyShapeStyle(Buddy.accentSoft))
                        .shadow(color: bridge.isAttached ? Buddy.accent.opacity(0.3) : .clear, radius: 8, y: 3))
                    .overlay(Capsule().strokeBorder(bridge.isAttached ? Color.clear : Buddy.line, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(BuddyPressStyle())
            .disabled(!bridge.isAttached)

            // Two separate settings: captions + a divider so they never read as one stacked control.
            VStack(alignment: .leading, spacing: 6) {
                ModeCaption.help(vi: vi)
                GuideModeRow(vi: vi, stacked: true)
            }
            Rectangle().fill(Buddy.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                ModeCaption.ask(vi: vi)
                ApprovalModeRow(vi: vi)
            }

            VStack(spacing: 2) {
                MenuRow(title: vi ? "Mở BroBuddy" : "Open BroBuddy", icon: "macwindow") {
                    if NSApplication.shared.windows.contains(where: { $0.canBecomeMain }) {
                        bridge.openMainWindow()
                    } else {
                        openWindow(id: BroBuddyApp.mainWindowID)
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    }
                }
                HStack(spacing: 10) {
                    Image(systemName: "keyboard").font(.system(size: 12, weight: .semibold)).foregroundStyle(Buddy.accent).frame(width: 18)
                    Text(vi ? "Tạm tắt phím nói chuyện" : "Pause talk hotkey").font(Buddy.text(13, .medium)).foregroundStyle(Buddy.ink)
                    Spacer()
                    BuddySwitch(isOn: $bridge.hotkeyPaused).accessibilityLabel(vi ? "Tạm tắt phím nói chuyện" : "Pause talk hotkey")
                }
                .padding(.horizontal, 10).frame(height: 34)
                Rectangle().fill(Buddy.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 10)
                MenuRow(title: vi ? "Thoát BroBuddy" : "Quit BroBuddy", icon: "power", tint: Buddy.inkSoft) { NSApplication.shared.terminate(nil) }
            }
            .padding(.horizontal, -10) // row hover pads inward; icons still line up with the column above
        }
        .padding(16)
        .frame(width: 300)
        .background(BuddySkyBackground())
        .onAppear { bridge.detachIfServicesGone() }
    }

    @ViewBuilder private var hint: some View {
        let (text, warn): (String, Bool) = {
            // Status line above already says it's warming up; the hint only adds what's new.
            if !bridge.isAttached { return (vi ? "Phím tắt vẫn chạy khi đóng cửa sổ." : "The hotkey works with the window closed.", false) }
            if bridge.hotkeyPaused { return (vi ? "Phím nói chuyện đang tạm tắt." : "Talk hotkey is paused.", false) }
            if shortcuts.unavailable.contains(.pushToTalk) { return (vi ? "Một ứng dụng khác đang dùng \(talkKey)." : "Another app is using \(talkKey).", true) }
            return (vi ? "Giữ \(talkKey) ở bất kỳ đâu để nói chuyện." : "Hold \(talkKey) in any app to talk.", false)
        }()
        Label { Text(text) } icon: { Image(systemName: warn ? "exclamationmark.circle.fill" : bridge.isAttached ? "mic" : "keyboard") }
            .font(Buddy.text(11.5, .medium))
            .foregroundStyle(warn ? Buddy.sun : Buddy.inkSoft)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
}

/// Always first in the menu bar card: one click stops everything; then it confirms in mint.
struct StopEverythingRow: View {
    let stopped: Bool
    let key: KeyCombo
    let vi: Bool
    let action: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: stopped ? "checkmark.circle.fill" : "hand.raised.fill")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(stopped ? Buddy.mint : Buddy.coral).frame(width: 18)
                Text(stopped ? StopEverything.confirmation(vi: vi) : ShortcutAction.stopAll.title(vi: vi))
                    .font(Buddy.text(13, .bold)).foregroundStyle(Buddy.ink).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if !stopped { KeyCaps(combo: key, small: true) }
            }
        }
        .buttonStyle(StopRowStyle(stopped: stopped, hovering: hovering, focused: focused))
        .focused($focused)
        .modifier(NoSystemFocusRing())
        .onHover { inside in
            hovering = inside
            inside ? NSCursor.pointingHand.push() : NSCursor.pop()
        }
        .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
        .accessibilityLabel(stopped ? StopEverything.confirmation(vi: vi) : ShortcutAction.stopAll.title(vi: vi))
        .accessibilityHint(key.spoken)
    }
}

/// Reads as a real button: tint deepens on hover, deeper and squished when pressed,
/// brand-blue ring when focused from the keyboard.
struct StopRowStyle: ButtonStyle {
    let stopped: Bool
    var hovering = false
    var focused = false
    var forcePressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let tint = stopped ? Buddy.mint : Buddy.coral
        let pressed = configuration.isPressed || forcePressed
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return configuration.label
            .padding(.horizontal, 12).frame(height: 36)
            // A clean card with a coral edge: a tint wash over the sky gradient turned muddy mauve.
            .background(ZStack {
                shape.fill(stopped ? Buddy.surface : Buddy.adaptive(0xFFF1F1, 0x2A3760))
                shape.fill(tint.opacity(pressed ? 0.22 : hovering || stopped ? 0.12 : 0))
            })
            .overlay(shape.strokeBorder(tint.opacity(pressed ? 0.9 : hovering ? 0.75 : 0.55), lineWidth: hovering || pressed ? 1.5 : 1))
            .shadow(color: tint.opacity(hovering && !pressed ? 0.25 : 0), radius: 6, y: 2)
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Buddy.accent, lineWidth: 2.5).padding(-3).opacity(focused ? 1 : 0))
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: pressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Our own ring replaces the square system one where macOS lets us.
private struct NoSystemFocusRing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) { content.focusEffectDisabled() } else { content }
    }
}

/// Hover-highlighted row in the menu bar card.
private struct MenuRow: View {
    let title: String
    let icon: String
    var tint: Color = Buddy.accent
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint).frame(width: 18)
                Text(title).font(Buddy.text(13, .medium)).foregroundStyle(Buddy.ink)
                Spacer()
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Buddy.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Settings card for the hotkey and dock / menu bar mode.
struct DesktopAccessSettingsCard: View {
    @ObservedObject var bridge: DesktopVoiceBridge = .shared

    @ObservedObject var shortcuts: DesktopShortcuts = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { !bridge.hotkeyPaused }, set: { bridge.hotkeyPaused = !$0 })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hold \(shortcuts.binding(.pushToTalk).display) to talk")
                    Text("Works from any app without bringing BroBuddy forward. Release to send.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            Toggle(isOn: $bridge.menuBarOnly) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Menu bar only")
                    Text("Hide BroBuddy from the Dock and keep it in the menu bar.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Non-blocking banner listing missing macOS permissions for the server process.
struct PermissionBanner: View {
    @ObservedObject var checker: PermissionCheckService
    var onRecheck: () -> Void

    var body: some View {
        let missing = checker.missing
        if !missing.isEmpty && !checker.dismissed, let process = checker.status?.process {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "lock.shield")
                        .foregroundColor(.orange)
                    Text("BroBuddy needs permission")
                        .font(.headline)
                    Spacer()
                    Button {
                        checker.dismissed = true
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss")
                }
                Text("Grant these to \(process) in System Settings, then press Re-check.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let path = checker.status?.grantPath {
                    HStack(alignment: .firstTextBaseline) {
                        Text(path)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Show in Finder") { checker.revealProcess() }
                    }
                    Text("If it isn't listed, press + in Settings, or drag it there from Finder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(missing) { kind in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.title).font(.subheadline.weight(.semibold))
                            Text(kind.purpose).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open Settings") { checker.open(kind) }
                    }
                }
                if missing.contains(.screenRecording) {
                    Text("Screen Recording takes effect only after the BroBuddy server restarts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if missing.contains(.screenRecording) && checker.canRestartServer {
                        Button("Restart Server") { checker.restartServer() }
                    }
                    Button("Re-check", action: onRecheck)
                }
            }
            .padding(12)
            .frame(maxWidth: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.5), lineWidth: 1)
            )
        }
    }
}
#endif

#if os(macOS)
/// Menu bar glyph that follows BroBuddy's state.
struct MenuBarStatusIcon: View {
    @ObservedObject var bridge: DesktopVoiceBridge
    @ObservedObject var look = ScreenLookIndicator.shared
    @AppStorage("jarvis.appLanguage") private var language = "en"

    /// The head in the menu bar's own ink plus a sky-blue eye badge with a soft glow. Not a template
    /// (that would strip the blue); the drawing handler runs per draw, so the head still follows
    /// a light or dark menu bar.
    static let lookingGlyph: NSImage? = {
        guard let head = BuddyArt.menuBarGlyph,
              let eye = NSImage(systemSymbolName: "eye.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 6.5, weight: .heavy).applying(.init(paletteColors: [.white])))
        else { return nil }
        let image = NSImage(size: NSSize(width: 24, height: 18), flipped: false) { _ in
            let headRect = NSRect(x: 0, y: 0, width: 18, height: 18)
            let tinted = NSImage(size: headRect.size, flipped: false) { r in
                head.draw(in: r)
                NSColor.labelColor.withAlphaComponent(1).set() // opaque, or sourceAtop greys the head
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: headRect)
            let badge = NSRect(x: 12.5, y: 1, width: 10.5, height: 10.5)
            let blue = NSColor(srgbRed: 0x1F / 255, green: 0x85 / 255, blue: 0xFF / 255, alpha: 1)
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow()
            glow.shadowColor = blue.withAlphaComponent(0.9)
            glow.shadowBlurRadius = 3
            glow.set()
            blue.setFill()
            NSBezierPath(ovalIn: badge).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: badge.insetBy(dx: 0.4, dy: 0.4))
            ring.lineWidth = 0.8
            ring.stroke()
            let s = eye.size
            eye.draw(in: NSRect(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2, width: s.width, height: s.height))
            return true
        }
        image.isTemplate = false
        return image
    }()

    static func label(_ status: DesktopVoiceBridge.Status, vi: Bool) -> String {
        switch status {
        case .offline: return vi ? "Chưa kết nối" : "Offline"
        case .idle: return vi ? "Sẵn sàng" : "Ready"
        case .listening: return vi ? "Đang nghe…" : "Listening…"
        case .thinking: return vi ? "Đang làm…" : "Working on it…"
        case .speaking: return vi ? "Đang nói…" : "Talking…"
        }
    }

    static func tint(_ status: DesktopVoiceBridge.Status) -> Color {
        switch status {
        case .offline: return Buddy.inkFaint
        case .idle: return Buddy.mint
        case .listening: return Buddy.coral
        case .thinking, .speaking: return Buddy.accent
        }
    }

    /// BroBuddy's head while idle or busy; the mic while listening, so recording is always obvious.
    var body: some View {
        let vi = language.hasPrefix("vi")
        let label = "BroBuddy, " + (look.isLooking ? ScreenLookIndicator.announcement(vi: vi) : Self.label(bridge.status, vi: vi))
        if look.isLooking, let glyph = Self.lookingGlyph {
            Image(nsImage: glyph).accessibilityLabel(label)
        } else if bridge.status != .listening, let glyph = BuddyArt.menuBarGlyph {
            Image(nsImage: glyph).accessibilityLabel(label)
        } else {
            Image(systemName: bridge.status.symbol).accessibilityLabel(label)
        }
    }
}
#endif
