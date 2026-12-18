#if os(macOS)
import AppKit
import SwiftUI

// Wave 5: approval modes (Auto / Safe / Full Control) and BroBuddy's windows out of its own way.
// Contract: docs/SETTINGS_CONTRACT.md, "Wave 5".

/// How often BroBuddy asks before it acts. Wire values: "auto" | "safe" | "full".
enum ApprovalMode: String, CaseIterable, Identifiable {
    case auto, safe, full
    var id: String { rawValue }

    func title(vi: Bool) -> String {
        switch self {
        case .auto: return vi ? "Tự động" : "Auto"
        case .safe: return vi ? "An toàn" : "Safe"
        case .full: return vi ? "Toàn quyền" : "Full Control"
        }
    }

    func blurb(vi: Bool) -> String {
        switch self {
        case .auto: return vi ? "Việc nhỏ BroBuddy tự làm, việc lớn thì hỏi bạn trước." : "I do the small stuff and ask before anything big."
        case .safe: return vi ? "BroBuddy hỏi trước mọi cú bấm, mỗi lần gõ phím." : "I ask before every click, key and command."
        case .full: return vi ? "Không hỏi nữa: mỗi bước hiện 3\u{00A0}giây để bạn kịp Hủy." : "No asking: each step shows for 3\u{00A0}seconds so you can cancel."
        }
    }

    var icon: String {
        switch self {
        case .auto: return "shield.lefthalf.filled"
        case .safe: return "checkmark.shield.fill"
        case .full: return "bolt.shield.fill"
        }
    }

    var tint: Color { self == .full ? Buddy.coral : self == .safe ? Buddy.mint : Buddy.accent }
    /// Coral deep enough for white text in both themes (Buddy.coral lifts to pink at night).
    static let coralFill = Buddy.adaptive(0xE5484D, 0xD9363C)
}

@MainActor
final class ApprovalModeStore: ObservableObject {
    static let shared = ApprovalModeStore()
    @Published private(set) var mode: ApprovalMode = .auto
    /// The Full Control confirm is showing (Settings, island, menu bar all ask first).
    @Published var confirmingFull = false
    var send: (([String: Any]) -> Void)?
    private var confirmWindow: NSWindow?

    /// From `connected`, `status` or `approval_mode` frames; unknown values are ignored.
    func receive(_ wire: Any?) {
        guard let raw = wire as? String, let m = ApprovalMode(rawValue: raw), m != mode else { return }
        mode = m
    }

    /// Full Control always asks first; the others switch at once.
    func pick(_ m: ApprovalMode) {
        guard m != mode else { return }
        if m == .full { presentConfirm(); return }
        apply(m)
    }

    func confirmFull(_ yes: Bool) {
        confirmingFull = false
        confirmWindow?.orderOut(nil)
        confirmWindow = nil
        if yes { apply(.full) }
    }

    private func apply(_ m: ApprovalMode) {
        mode = m
        send?(["type": "set_approval_mode", "mode": m.rawValue])
    }

    private func presentConfirm() {
        confirmingFull = true
        guard confirmWindow == nil, NSApp != nil else { return }
        let vi = (UserDefaults.standard.string(forKey: "jarvis.appLanguage") ?? "en").hasPrefix("vi")
        let host = NSHostingView(rootView: FullControlConfirmCard(vi: vi) { [weak self] in self?.confirmFull($0) })
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.sharingType = .none
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        confirmWindow = window
    }
}

/// Every BroBuddy window stays out of the agent's screenshots and out of its clicks.
@MainActor
enum BroBuddyWindows {
    private static var saved: [ObjectIdentifier: (alpha: CGFloat, ignores: Bool)] = [:]
    private static var restoreTask: Task<Void, Never>?
    private static var observers: [Any] = []

    /// Windows SwiftUI or the system makes (main window, menu bar card) get `.none` when they appear.
    static func install() {
        guard observers.isEmpty else { return }
        let hide: (Notification) -> Void = { note in
            MainActor.assumeIsolatedIfPossible { (note.object as? NSWindow)?.sharingType = .none }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: hide))
        }
        NSApp.windows.forEach { $0.sharingType = .none }
    }

    /// `self_aside`: step aside (transparent, click-through) for at most `ttl`, or come back.
    static func stepAside(_ hidden: Bool, ttlMs: Int) {
        restoreTask?.cancel()
        if hidden {
            for w in NSApp.windows where w.isVisible && w.level < .screenSaver && saved[ObjectIdentifier(w)] == nil {
                saved[ObjectIdentifier(w)] = (w.alphaValue, w.ignoresMouseEvents)
                w.alphaValue = 0
                w.ignoresMouseEvents = true
            }
            let ttl = UInt64(max(500, min(ttlMs, 10_000)))
            restoreTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: ttl * 1_000_000)
                if !Task.isCancelled { stepAside(false, ttlMs: 0) }
            }
        } else {
            for w in NSApp.windows {
                guard let s = saved[ObjectIdentifier(w)] else { continue }
                w.alphaValue = s.alpha
                w.ignoresMouseEvents = s.ignores
            }
            saved.removeAll()
        }
    }

    /// `focus_behind`: give keyboard focus to the app whose window is frontmost behind BroBuddy.
    static func yieldFocus() {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let pid = list.first(where: {
            ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? Int32).map { $0 != me } == true
        })?[kCGWindowOwnerPID as String] as? Int32,
              let app = NSRunningApplication(processIdentifier: pid_t(pid)) else { NSApp.deactivate(); return }
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: app)
            app.activate()
        } else {
            app.activate(options: .activateIgnoringOtherApps)
        }
    }
}

private extension MainActor {
    static func assumeIsolatedIfPossible(_ body: @MainActor () -> Void) {
        if #available(macOS 14.0, *) { MainActor.assumeIsolated(body) } else {
            withoutActuallyEscaping(body) { b in unsafeBitCast(b, to: (() -> Void).self)() }
        }
    }
}

// MARK: - Views

/// Three cute tiles: Auto, Safe, Full Control (coral). Settings > Safety.
struct ApprovalModePicker: View {
    let mode: ApprovalMode
    let vi: Bool
    let pick: (ApprovalMode) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ApprovalMode.allCases) { m in
                let on = m == mode
                Button { pick(m) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: m.icon).font(.system(size: 13, weight: .heavy)).foregroundStyle(m.tint)
                                .frame(width: 26, height: 26).background(Circle().fill(m.tint.opacity(0.14)))
                            Text(m.title(vi: vi)).font(Buddy.text(13.5, .heavy)).foregroundStyle(Buddy.ink).lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                            if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, m.tint) }
                        }
                        Text(m.blurb(vi: vi)).font(Buddy.text(11.5, .medium)).foregroundStyle(Buddy.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                        if m == .auto {
                            Text(vi ? "Khuyên dùng" : "Recommended").font(Buddy.text(10, .heavy)).foregroundStyle(Buddy.accentInk)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Buddy.accentSoft))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? m.tint.opacity(0.10) : Buddy.surfaceSoft.opacity(0.6)))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(on ? m.tint : Buddy.line, lineWidth: on ? 2 : 1))
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityLabel(m.title(vi: vi))
                .accessibilityHint(m.blurb(vi: vi))
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(vi ? "Khi nào BroBuddy hỏi bạn" : "When BroBuddy asks you")
    }
}

/// Settings > Safety: the tiles plus what stays true in every mode.
struct ApprovalModeSettings: View {
    @ObservedObject var store: ApprovalModeStore = .shared
    let vi: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ApprovalModePicker(mode: store.mode, vi: vi) { store.pick($0) }
            Label(vi ? "Mọi chế độ: Esc dừng tất cả, mật khẩu thì BroBuddy không bao giờ gõ."
                     : "Every mode: Esc stops everything, and I never type passwords.", systemImage: "hand.raised.fill")
                .font(Buddy.text(11.5, .medium)).foregroundStyle(Buddy.inkSoft)
        }
    }
}

/// Small caption above each mode switch, so the two switches never read as one control.
struct ModeCaption: View {
    let text: String
    let icon: String
    var body: some View {
        Label(text, systemImage: icon).labelStyle(.titleAndIcon)
            .font(Buddy.text(10.5, .bold)).foregroundStyle(Buddy.inkFaint).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
    static func help(vi: Bool) -> ModeCaption { ModeCaption(text: vi ? "BroBuddy giúp thế nào" : "How BroBuddy helps", icon: "hand.wave.fill") }
    static func ask(vi: Bool) -> ModeCaption { ModeCaption(text: vi ? "Khi nào hỏi bạn" : "When to ask you", icon: "shield.fill") }
}

/// Small three-way switch for the island and the menu bar card. Squarer track and shield icons
/// so it never looks like the round action-mode pill above it.
struct ApprovalModeRow: View {
    @ObservedObject var store: ApprovalModeStore = .shared
    let vi: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ApprovalMode.allCases) { m in
                let on = m == store.mode
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                Button { store.pick(m) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: m.icon).font(.system(size: 10, weight: .bold)).foregroundStyle(on ? (m == .full ? Color.white : m.tint) : Buddy.inkSoft)
                        Text(m.title(vi: vi)).font(Buddy.text(11, .bold)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(on ? (m == .full ? Color.white : Buddy.ink) : Buddy.inkSoft)
                    .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 26)
                    .background { if on { shape.fill(m == .full ? ApprovalMode.coralFill : GuideModePicker.knob).shadow(color: Buddy.shadow, radius: 3, y: 1.5) } }
                    .overlay { if on && m != .full { shape.strokeBorder(m.tint.opacity(0.7), lineWidth: 1.5) } }
                    .contentShape(shape)
                }
                .buttonStyle(BuddyPressStyle())
                .help(m.blurb(vi: vi))
                .accessibilityLabel(m.title(vi: vi))
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Buddy.ink.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Buddy.line.opacity(0.8), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(vi ? "Khi nào BroBuddy hỏi bạn" : "When BroBuddy asks you")
    }
}

/// Shown on the island while Full Control is on: reads as the approval setting, not the action.
struct FullControlBadge: View {
    let vi: Bool
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "bolt.shield.fill").font(.system(size: 9, weight: .heavy))
            Text(ApprovalMode.full.title(vi: vi)).font(Buddy.text(10, .heavy)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7).frame(height: 18)
        .background(Capsule().fill(ApprovalMode.coralFill))
        .help((vi ? "Khi nào hỏi bạn: " : "When to ask you: ") + ApprovalMode.full.blurb(vi: vi))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vi ? "Đang bật Toàn quyền" : "Full Control is on")
    }
}

/// The one confirm before Full Control turns on.
struct FullControlConfirmCard: View {
    let vi: Bool
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                BuddyMascot(pose: .normal, size: 56, animated: false).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(vi ? "Bật Toàn quyền?" : "Turn on Full Control?").font(Buddy.display(19, .heavy)).foregroundStyle(Buddy.ink)
                    Text(vi ? "BroBuddy sẽ làm mà không hỏi nữa." : "I'll act without asking first.").font(Buddy.text(13, .medium)).foregroundStyle(Buddy.inkSoft)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                line("timer", vi ? "Mỗi bước hiện 3 giây trước. Bấm Hủy hoặc Esc để dừng." : "Every step shows for 3 seconds first. Cancel or Esc stops it.")
                line("exclamationmark.triangle.fill", vi ? "Việc không hoàn tác được (xóa, gửi tin, đăng xuất) báo đỏ." : "Things you can't undo (deleting for good, sending, logging out) show in red.", tint: Buddy.coral)
                line("lock.fill", vi ? "Mật khẩu thì BroBuddy không bao giờ gõ." : "I never type passwords, in any mode.")
                line("iphone.slash", vi ? "Chỉ bật được trên máy Mac này, không bật từ iPhone." : "Only this Mac can turn it on, never the iPhone.")
            }
            HStack(spacing: 10) {
                Spacer()
                Button { answer(false) } label: {
                    Text(vi ? "Để sau" : "Not now").font(Buddy.text(13, .bold)).foregroundStyle(Buddy.ink)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(Capsule().fill(Buddy.ink.opacity(0.08)))
                        .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
                }
                .buttonStyle(BuddyPressStyle())
                .keyboardShortcut(.cancelAction)
                Button { answer(true) } label: {
                    Label(vi ? "Bật Toàn quyền" : "Turn on Full Control", systemImage: "bolt.fill").font(Buddy.text(13, .heavy))
                        .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 32)
                        .background(Capsule().fill(ApprovalMode.coralFill))
                }
                .buttonStyle(BuddyPressStyle())
            }
        }
        .padding(22)
        .frame(width: 440) // VI bullets stay on one line each
        .background(Buddy.surface)
    }

    private func line(_ icon: String, _ text: String, tint: Color = Buddy.accent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(tint).frame(width: 18)
            Text(text).font(Buddy.text(13)).foregroundStyle(Buddy.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
