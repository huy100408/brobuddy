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
                }
                // The amber box draws its own edge; a line right under it would double it.
                if shortcuts.notice?.action != action { Divider().overlay(Buddy.line) }
            }
            comingSoonRow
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
            BuddyIconBadge(icon: action.icon, tint: action == .stopAll ? Buddy.coral : Buddy.accent, size: 30)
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

    private var comingSoonRow: some View {
        HStack(spacing: 12) {
            Group {
                BuddyIconBadge(icon: "text.viewfinder", tint: Buddy.lilac, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vi ? "Hỏi về thứ này" : "Ask about this").font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink)
                    Text(vi ? "Hỏi BroBuddy về thứ đang nằm dưới con trỏ." : "Ask BroBuddy about whatever is under your pointer.")
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                }
            }
            .opacity(0.6) // dimmed, not the pill: its words must stay readable
            Spacer(minLength: 12)
            // Contrast ≥ 6:1 in light and dark (lilac tint behind, deep/pale lilac ink).
            Text(vi ? "Sắp có" : "Coming soon")
                .font(Buddy.text(11.5, .bold)).foregroundStyle(Buddy.adaptive(0x5B2FC9, 0xE4DAFF))
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(Buddy.adaptive(0xEDE5FE, 0x463D80)))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityHint(vi ? "Chưa dùng được" : "Not available yet")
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
