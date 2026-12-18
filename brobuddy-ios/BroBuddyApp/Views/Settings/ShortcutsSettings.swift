#if os(macOS)
import AppKit
import SwiftUI

/// Little keyboard keys: one cap per modifier and one for the key.
struct KeyCaps: View {
    let combo: KeyCombo
    var small = false
    var tint: Color = Buddy.ink

    var body: some View {
        HStack(spacing: small ? 3 : 4) {
            ForEach(Array(combo.caps.enumerated()), id: \.offset) { _, cap in
                let symbol = cap.label
                Text(symbol)
                    .font(small ? Buddy.text(11, .bold) : Buddy.text(13, .bold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, symbol.count > 1 ? (small ? 6 : 8) : 0)
                    .frame(minWidth: small ? 20 : 26, minHeight: small ? 20 : 26)
                    .background(
                        // A soft bottom lip so each cap reads as a key you could press.
                        ZStack {
                            RoundedRectangle(cornerRadius: small ? 6 : 7, style: .continuous).fill(Buddy.line)
                                .offset(y: small ? 1.5 : 2)
                            RoundedRectangle(cornerRadius: small ? 6 : 7, style: .continuous).fill(Buddy.surface)
                        }
                    )
                    .overlay(RoundedRectangle(cornerRadius: small ? 6 : 7, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
                    .help(cap.help)
            }
        }
        .fixedSize() // a cap never squeezes or wraps ("op/t")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combo.spoken)
    }
}

/// Settings › General › Shortcuts.
struct ShortcutsSettingsCard: View {
    @ObservedObject var shortcuts: DesktopShortcuts = .shared
    let vi: Bool
    @State var recordingAction: ShortcutAction?
    @State private var shakes: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Warm amber, light and dark: friendly, never alarm red.
    private static let amberFill = Buddy.adaptive(0xFFF4DC, 0x5A3610)
    private static let amberEdge = Buddy.adaptive(0xF5C56B, 0xE0A03A)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(ShortcutAction.allCases, id: \.self) { action in
                if let notice = shortcuts.notice, notice.action == action {
                    // The refused row lights up amber and the note sits right under it.
                    VStack(alignment: .leading, spacing: 10) {
                        row(action)
                        noticeBanner(notice)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Self.amberFill))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Self.amberEdge, lineWidth: 1.5))
                    .padding(.horizontal, -10)
                    .modifier(Shake(amount: shakes))
                } else {
                    row(action)
                    if let clash = shortcuts.clashes[action] {
                        // Talk to BroBuddy on a Mac that uses ctrl Space for keyboards: say what happens instead.
                        let note = action == .talkSession && clash.kind == .system
                            ? TalkSessionKey.fallbackNote(vi: vi, talkKey: shortcuts.binding(.pushToTalk).display) : nil
                        ShortcutClashChip(action: action, clash: clash, vi: vi, note: note) { shortcuts.useSuggestion(for: action) }
                    }
                }
                // The amber box draws its own edge; a line right under it would double it.
                if shortcuts.notice?.action != action { Divider().overlay(Buddy.line) }
            }
            InputMonitoringHint(vi: vi)
            HStack {
                Text(vi ? "Bấm vào một phím tắt rồi nhấn tổ hợp mới. Esc để hủy."
                        : "Click a shortcut, then press the new keys. Esc cancels.")
                    .font(Buddy.text(12)).foregroundStyle(Buddy.inkFaint)
                Spacer()
                Button(vi ? "Khôi phục mặc định" : "Reset to defaults") {
                    recordingAction = nil
                    shortcuts.resetToDefaults()
                }
                .buttonStyle(BuddySoftButtonStyle())
                .disabled(recordingAction != nil)
                .opacity(recordingAction != nil ? 0.45 : 1)
            }
        }
        .task(id: shortcuts.bindings) { await shortcuts.refreshClashes() }
        .onChange(of: shortcuts.refusals) { _ in
            // Reduce Motion: the amber highlight alone says it.
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.45)) { shakes += 1 }
        }
        .onChange(of: recordingAction) { shortcuts.recording = $0 != nil }
        .onDisappear { recordingAction = nil; shortcuts.recording = false }
    }

    private func row(_ action: ShortcutAction) -> some View {
        HStack(spacing: 12) {
            if action == .toggleCompanion {
                // A tiny standing figure didn't read; BroBuddy's own face says "show or hide BroBuddy".
                BuddyMascot(pose: .normal, size: 26, animated: false, portrait: true)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 10.2, style: .continuous).fill(Buddy.accent.opacity(0.14)))
                    .clipShape(RoundedRectangle(cornerRadius: 10.2, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                BuddyIconBadge(icon: action.icon, tint: action == .stopAll ? Buddy.coral : Buddy.accent, size: 30)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title(vi: vi)).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink)
                Text(action.detail(vi: vi)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if shortcuts.unavailable.contains(action) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Buddy.sun)
                    .help(vi ? "Một ứng dụng khác đang dùng phím này." : "Another app is using this shortcut.")
                    .accessibilityLabel(vi ? "Một ứng dụng khác đang dùng phím này." : "Another app is using this shortcut.")
            }
            ShortcutRecorder(combo: shortcuts.binding(action), title: action.title(vi: vi), vi: vi,
                             recording: Binding(get: { recordingAction == action },
                                                set: { recordingAction = $0 ? action : nil })) { combo in
                shortcuts.rebind(action, to: combo)
            }
        }
    }

    private func noticeBanner(_ notice: DesktopShortcuts.Notice) -> some View {
        // Mascot in the icon column, words under the row's title.
        HStack(alignment: .top, spacing: 12) {
            BuddyMascot(pose: .sad, size: 30, animated: false, portrait: true).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    KeyCaps(combo: notice.attempted, small: true)
                    Text(notice.reason(vi: vi)).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Text(notice.keeping(vi: vi)).fixedSize(horizontal: false, vertical: true)
                    KeyCaps(combo: notice.kept, small: true)
                }
                Text(DesktopShortcuts.Notice.nextStep(vi: vi))
                    .font(Buddy.text(12.5, .bold)).foregroundStyle(Buddy.ink)
            }
            .font(Buddy.text(12.5, .medium)).foregroundStyle(Buddy.ink)
            Spacer(minLength: 0)
            Button { shortcuts.notice = nil } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Buddy.inkSoft)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(vi ? "Đóng" : "Dismiss")
            .accessibilityLabel(vi ? "Đóng" : "Dismiss")
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(notice.message(vi: vi))
        .onAppear { buddyAnnounce(notice.message(vi: vi)) }
        .id(notice.message(vi: vi))
    }
}

/// "Option Space is also Raycast's. Try ctrl opt J": amber, friendly, one tap to switch.
struct ShortcutClashChip: View {
    let action: ShortcutAction
    let clash: ShortcutClash.Clash
    let vi: Bool
    var note: String? = nil
    var pick: () -> Void = {}

    static func message(_ clash: ShortcutClash.Clash, vi: Bool) -> String {
        switch clash.kind {
        case .system: return vi ? "macOS đã dùng phím này cho \(clash.owner)." : "macOS already uses this for \(clash.owner)."
        case .app: return vi ? "\(clash.owner) cũng dùng phím này." : "\(clash.owner) also uses this."
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.sun)
                .accessibilityHidden(true)
            Text(note ?? Self.message(clash, vi: vi)).font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let s = clash.suggestion, let label = ShortcutClash.letters[s.keyCode] {
                Text(vi ? "Chọn phím khác:" : "Pick another:").font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.ink)
                Button(action: pick) {
                    KeyCaps(combo: KeyCombo(keyCode: s.keyCode, modifiers: s.modifiers, key: label), small: true)
                }
                .buttonStyle(.plain)
                .help(vi ? "Dùng phím này" : "Use this one")
                .accessibilityLabel(vi ? "Dùng \(KeyCombo(keyCode: s.keyCode, modifiers: s.modifiers, key: label).spoken)"
                                       : "Use \(KeyCombo(keyCode: s.keyCode, modifiers: s.modifiers, key: label).spoken)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Buddy.adaptive(0xFFF4DC, 0x5A3610)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Buddy.adaptive(0xF5C56B, 0xE0A03A), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// Click, then press the new combination. Esc (alone) cancels; while it listens every global
/// hotkey is released so the keys reach it.
struct ShortcutRecorder: View {
    let combo: KeyCombo
    let title: String
    let vi: Bool
    @Binding var recording: Bool
    let onRecord: (KeyCombo) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var monitor: Any?
    @State private var hovering = false

    var body: some View {
        Button { recording.toggle() } label: {
            Group {
                if recording {
                    HStack(spacing: 6) {
                        PulseDot(still: reduceMotion)
                        Text(vi ? "Nhấn phím…" : "Type keys…").font(Buddy.text(12.5, .bold)).foregroundStyle(Buddy.accentInk)
                    }
                    .frame(minWidth: 96, minHeight: 26)
                } else {
                    KeyCaps(combo: combo)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(recording ? Buddy.accentSoft : (hovering ? Buddy.surfaceSoft : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(recording ? Buddy.accent : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(BuddyPressStyle())
        .padding(.trailing, recording ? 0 : -6) // keys line up with the card's right edge; the hover pad sits outside
        .onHover { hovering = $0 }
        .accessibilityLabel(vi ? "Phím tắt \(title)" : "\(title) shortcut")
        .accessibilityValue(recording ? (vi ? "Đang chờ phím mới" : "Waiting for new keys") : combo.spoken)
        .accessibilityHint(vi ? "Bấm để đổi phím tắt" : "Press to record a new shortcut")
        .onChange(of: recording) { listen($0) }
        .onAppear { if recording { listen(true) } }
        .onDisappear { listen(false) }
    }

    private func listen(_ on: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard on else { return }
        buddyAnnounce(vi ? "Nhấn tổ hợp phím mới, hoặc Esc để hủy" : "Press the new keys, or Escape to cancel")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let bare = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            if event.keyCode == 53 && bare {
                recording = false
            } else if let combo = KeyCombo(event: event) {
                recording = false
                onRecord(combo)
            }
            return nil
        }
    }
}

/// "Esc twice stops everything" and "pause when you type" need Input Monitoring; ask kindly, once visible.
struct InputMonitoringHint: View {
    let vi: Bool
    @State private var allowed = UserInputWatcher.keyboardAllowed

    var body: some View {
        if !allowed {
            HStack(alignment: .top, spacing: 12) {
                BuddyMascot(pose: .normal, size: 30, animated: false, portrait: true).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(vi ? "Bấm esc hai lần để dừng mọi thứ" : "Press esc twice to stop everything")
                        .font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                    Text(vi ? "Để BroBuddy nghe được phím esc và biết khi bạn đang gõ, hãy bật BroBuddy trong Cài đặt › Quyền riêng tư › Theo dõi đầu vào. BroBuddy không lưu phím bạn gõ."
                            : "So I can hear esc and notice when you're typing, turn BroBuddy on in Settings › Privacy › Input Monitoring. I never keep what you type.")
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(vi ? "Cho phép" : "Allow") {
                    UserInputWatcher.requestKeyboard()
                    NSWorkspace.shared.open(UserInputWatcher.inputMonitoringPane)
                }
                .buttonStyle(BuddySoftButtonStyle())
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.accentSoft))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                allowed = UserInputWatcher.keyboardAllowed
            }
        }
    }
}

/// A quick side-to-side wobble: "nope, try again".
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(amount * .pi * 6), y: 0))
    }
}

private struct PulseDot: View {
    let still: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: still)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Circle().fill(Buddy.coral).frame(width: 8, height: 8)
                .opacity(still ? 1 : 0.6 + 0.4 * (0.5 + 0.5 * sin(t * 5)))
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}
#endif
