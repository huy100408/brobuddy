#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Combine

/// One global key combination. `key` is the label of the key alone, captured when recorded,
/// so the display follows the user's keyboard layout without a translation table.
struct KeyCombo: Codable, Hashable {
    let keyCode: UInt32
    /// Carbon flags: cmdKey, shiftKey, optionKey, controlKey.
    let modifiers: UInt32
    let key: String

    static func == (a: KeyCombo, b: KeyCombo) -> Bool { a.keyCode == b.keyCode && a.modifiers == b.modifiers }
    func hash(into h: inout Hasher) { h.combine(keyCode); h.combine(modifiers) }

    static let control = UInt32(controlKey), option = UInt32(optionKey), shift = UInt32(shiftKey), command = UInt32(cmdKey)

    /// One cap per key in macOS order (⌃⌥⇧⌘, then the key). Modifiers show as short words,
    /// since a bare ⌃ reads as a caret to most kids; the tooltip keeps the symbol and full name.
    var caps: [(label: String, help: String)] {
        [(Self.control, "ctrl", "⌃ Control"), (Self.option, "opt", "⌥ Option"),
         (Self.shift, "shift", "⇧ Shift"), (Self.command, "cmd", "⌘ Command")]
            .filter { modifiers & $0.0 != 0 }.map { ($0.1, $0.2) }
            + [(key, Self.spokenKeys[key].map { key == "esc" ? $0 : "\(key) \($0)" } ?? key)]
    }
    /// "ctrl opt esc": the caps as plain words, for sentences and menus.
    var display: String { caps.map(\.label).joined(separator: " ") }

    /// VoiceOver reads names, not glyphs.
    var spoken: String {
        let names = [(Self.control, "Control"), (Self.option, "Option"), (Self.shift, "Shift"), (Self.command, "Command")]
            .filter { modifiers & $0.0 != 0 }.map(\.1)
        return (names + [Self.spokenKeys[key] ?? key]).joined(separator: " ")
    }

    var isFunctionKey: Bool { Self.functionKeys[keyCode] != nil }

    /// From a recorder key-down. Nil for keys without a printable name.
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= Self.control }
        if flags.contains(.option) { mods |= Self.option }
        if flags.contains(.shift) { mods |= Self.shift }
        if flags.contains(.command) { mods |= Self.command }
        let code = UInt32(event.keyCode)
        let typed = (event.characters(byApplyingModifiers: []) ?? "").uppercased()
        guard let label = Self.specialKeys[code] ?? Self.functionKeys[code] ?? (typed.isEmpty ? nil : typed),
              label.count <= 4, !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        self.init(keyCode: code, modifiers: mods, key: label)
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    private static let specialKeys: [UInt32: String] = [
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_ANSI_KeypadEnter): "⌤", UInt32(kVK_Tab): "⇥",
        UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦", UInt32(kVK_Escape): "esc", // ⎋ reads as "reload" to kids
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→", UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘", UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟",
    ]
    private static let spokenKeys = ["↩": "Return", "⌤": "Enter", "⇥": "Tab", "⌫": "Delete", "⌦": "Forward Delete",
                                     "esc": "Escape", "←": "Left Arrow", "→": "Right Arrow", "↑": "Up Arrow",
                                     "↓": "Down Arrow", "↖": "Home", "↘": "End", "⇞": "Page Up", "⇟": "Page Down"]
    private static let functionKeys: [UInt32: String] = {
        let codes = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                     kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        return Dictionary(uniqueKeysWithValues: codes.enumerated().map { (UInt32($0.element), "F\($0.offset + 1)") })
    }()
}

enum ShortcutAction: String, CaseIterable, Codable {
    case pushToTalk, stopAll, toggleCompanion, askAboutThis, talkSession

    var hotkeyID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }

    var defaultCombo: KeyCombo {
        switch self {
        case .pushToTalk: return KeyCombo(keyCode: UInt32(kVK_Space), modifiers: KeyCombo.option, key: "Space")
        case .stopAll: return KeyCombo(keyCode: UInt32(kVK_Escape), modifiers: KeyCombo.control | KeyCombo.option, key: "esc")
        case .toggleCompanion: return KeyCombo(keyCode: UInt32(kVK_ANSI_B), modifiers: KeyCombo.control | KeyCombo.option, key: "B")
        case .askAboutThis: return KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: KeyCombo.control | KeyCombo.option, key: "A")
        case .talkSession: return TalkSessionKey.preferred // registers only when macOS doesn't use it
        }
    }

    func title(vi: Bool) -> String {
        switch self {
        case .pushToTalk: return vi ? "Giữ để nói" : "Push to talk"
        case .stopAll: return vi ? "Dừng tất cả" : "Stop everything"
        case .toggleCompanion: return vi ? "Ẩn/hiện BroBuddy" : "Show or hide BroBuddy"
        case .askAboutThis: return vi ? "Hỏi về thứ này" : "Ask about this"
        case .talkSession: return vi ? "Nói với BroBuddy" : "Talk to BroBuddy"
        }
    }

    func detail(vi: Bool) -> String {
        switch self {
        case .pushToTalk: return vi ? "Giữ phím khi nói, thả ra là gửi." : "Hold while you talk, let go to send."
        case .stopAll: return vi ? "Dừng nghe, dừng nói, dừng chỉ vào màn hình và mọi việc đang chạy."
                                 : "Stops listening, talking, pointing and any task right away."
        case .toggleCompanion: return vi ? "Cất BroBuddy khỏi màn hình, hoặc gọi BroBuddy quay lại."
                                         : "Tucks BroBuddy off your desktop, or calls BroBuddy back."
        case .askAboutThis: return vi ? "Chỉ chuột vào thứ gì đó rồi hỏi BroBuddy. Chỉ gửi một ảnh nhỏ quanh chỗ đó."
                                      : "Point at something and ask BroBuddy. Only a small picture around it is sent."
        case .talkSession: return vi ? "Nhấn để nói, nhấn lần nữa để gửi. Nhấn khi BroBuddy đang làm là dừng."
                                     : "Press to talk, press again to send. Press while BroBuddy works to stop it."
        }
    }

    var icon: String {
        switch self {
        case .pushToTalk: return "mic.fill"
        case .stopAll: return "hand.raised.fill"
        case .toggleCompanion: return "eye.slash.fill" // Settings draws BroBuddy's face instead
        case .askAboutThis: return "text.viewfinder"
        case .talkSession: return "waveform.circle.fill"
        }
    }
}

enum ShortcutProblem: Equatable {
    case needsModifier, reserved, conflict(ShortcutAction), unavailable
}

/// Owns the bindings: validation, persistence, registration and rollback.
@MainActor
final class DesktopShortcuts: ObservableObject {
    struct Notice: Equatable {
        let action: ShortcutAction
        let attempted: KeyCombo
        let problem: ShortcutProblem
        let kept: KeyCombo

        /// What went wrong, read after the attempted keys' caps.
        func reason(vi: Bool) -> String {
            switch problem {
            case .needsModifier:
                return vi ? "cần thêm ctrl, opt hoặc cmd để vẫn gõ chữ bình thường được," : "needs ctrl, opt or cmd so normal typing still works,"
            case .reserved:
                return vi ? "là phím của macOS hoặc của nhiều ứng dụng khác," : "belongs to macOS or lots of other apps,"
            case .conflict(let other):
                return vi ? "đã dùng cho “\(other.title(vi: true))”," : "already belongs to “\(other.title(vi: false))”,"
            case .unavailable:
                return vi ? "đang bị một ứng dụng khác giữ," : "is taken by another app,"
            }
        }
        /// Read before the kept keys' caps.
        func keeping(vi: Bool) -> String {
            vi ? "nên “\(action.title(vi: true))” vẫn là" : "so “\(action.title(vi: false))” stays"
        }
        static func nextStep(vi: Bool) -> String { vi ? "Thử tổ hợp khác nhé." : "Try another combo." }

        /// The whole notice as one sentence, for VoiceOver.
        func message(vi: Bool) -> String {
            "\(attempted.display) \(reason(vi: vi)) \(keeping(vi: vi)) \(kept.display). \(Self.nextStep(vi: vi))"
        }
    }

    static let storageKey = "brobuddy.shortcuts.v1"
    static let shared: DesktopShortcuts = {
        let manager = GlobalHotkeyManager.shared
        let shortcuts = DesktopShortcuts(
            register: { manager.register(id: $0.hotkeyID, keyCode: $1.keyCode, modifiers: $1.modifiers) == noErr },
            unregister: { manager.unregister($0.hotkeyID) })
        manager.onEvent = { [weak shortcuts] id, pressed in shortcuts?.fire(id: id, pressed: pressed) }
        return shortcuts
    }()

    /// System and everyday app shortcuts a global hotkey must never steal.
    static let reserved: Set<KeyCombo> = {
        let c = KeyCombo.command, s = KeyCombo.shift, o = KeyCombo.option, k = KeyCombo.control
        let commandKeys = [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M, kVK_Tab, kVK_Space, kVK_Return, kVK_ANSI_C,
                           kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_N, kVK_ANSI_Grave]
        var set = Set(commandKeys.map { KeyCombo(keyCode: UInt32($0), modifiers: c, key: "") })
        let extra: [(Int, UInt32)] = [(kVK_Space, c | s), (kVK_ANSI_Z, c | s), (kVK_Space, k), (kVK_Space, k | o),
                                      (kVK_Escape, c | o), (kVK_ANSI_Q, c | k), (kVK_ANSI_3, c | s),
                                      (kVK_ANSI_4, c | s), (kVK_ANSI_5, c | s)]
        extra.forEach { set.insert(KeyCombo(keyCode: UInt32($0.0), modifiers: $0.1, key: "")) }
        return set
    }()

    static func problem(_ combo: KeyCombo, for action: ShortcutAction,
                                    in bindings: [ShortcutAction: KeyCombo]) -> ShortcutProblem? {
        // Shift alone still types capitals, so it does not count.
        if combo.modifiers & (KeyCombo.command | KeyCombo.control | KeyCombo.option) == 0 && !combo.isFunctionKey {
            return .needsModifier
        }
        // ctrl Space is reserved for everyone except Talk to BroBuddy, which only goes live when macOS doesn't use it.
        if reserved.contains(combo) && !(action == .talkSession && combo == TalkSessionKey.preferred) { return .reserved }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && bindings[$0] == combo }) { return .conflict(other) }
        return nil
    }

    @Published private(set) var bindings: [ShortcutAction: KeyCombo]
    /// Live actions whose combination another app holds.
    @Published private(set) var unavailable: Set<ShortcutAction> = []
    @Published var notice: Notice?
    /// Combinations macOS or an installed app also uses: a warning, never a refusal (the hotkey may still work).
    @Published private(set) var clashes: [ShortcutAction: ShortcutClash.Clash] = [:]
    /// True once the clash check has run: ctrl Space must not register before macOS was asked.
    @Published private(set) var clashesChecked = false
    /// Swapped in tests; the default reads the system's symbolic hotkeys and the installed apps.
    var clashCheck: ([ShortcutClash.Binding]) -> [ShortcutClash.Clash] = { ShortcutClash.check($0) }
    /// Bumps on every refused combo, even a repeat of the same one, so the row can shake again.
    @Published private(set) var refusals = 0
    /// While the recorder listens, every hotkey is released so the keys reach it.
    @Published var recording = false { didSet { if recording != oldValue { suspend(recording) } } }

    var handlers: [ShortcutAction: (press: () -> Void, release: () -> Void)] = [:]
    private(set) var live: Set<ShortcutAction> = []
    private let defaults: UserDefaults
    private let register: (ShortcutAction, KeyCombo) -> Bool
    private let unregister: (ShortcutAction) -> Void

    init(defaults: UserDefaults = .standard,
         register: @escaping (ShortcutAction, KeyCombo) -> Bool,
         unregister: @escaping (ShortcutAction) -> Void) {
        self.defaults = defaults
        self.register = register
        self.unregister = unregister
        let saved = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([String: KeyCombo].self, from: $0) } ?? [:]
        var loaded: [ShortcutAction: KeyCombo] = [:]
        for action in ShortcutAction.allCases {
            let combo = saved[action.rawValue].flatMap { Self.problem($0, for: action, in: [:]) == nil ? $0 : nil }
            loaded[action] = combo ?? action.defaultCombo
        }
        // A hand-edited file with duplicates falls back to the defaults.
        bindings = Set(loaded.values).count == loaded.count ? loaded : Dictionary(uniqueKeysWithValues:
            ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
    }

    /// What the clash check sees: one plain binding per action.
    var clashBindings: [ShortcutClash.Binding] {
        ShortcutAction.allCases.map { .init(id: $0.rawValue, keyCode: binding($0).keyCode, modifiers: binding($0).modifiers) }
    }

    /// Re-reads the system shortcuts off the main thread and publishes the clashes.
    func refreshClashes() async {
        let bindings = clashBindings, check = clashCheck
        let found = await Task.detached { check(bindings) }.value
        clashes = Dictionary(uniqueKeysWithValues: found.compactMap { c in
            ShortcutAction(rawValue: c.bindingID).map { ($0, c) } })
        clashesChecked = true
    }

    /// Snapshots and tests: show clashes without reading the real system.
    func preset(clashes found: [ShortcutClash.Clash]) {
        clashes = Dictionary(uniqueKeysWithValues: found.compactMap { c in ShortcutAction(rawValue: c.bindingID).map { ($0, c) } })
        clashesChecked = true
    }

    /// Talk to BroBuddy is live only after the clash check found no macOS use of its keys.
    var talkSessionUsable: Bool { clashesChecked && TalkSessionKey.usable(Array(clashes.values)) }

    /// "Pick another": moves the action to the clash's suggested free combination.
    @discardableResult
    func useSuggestion(for action: ShortcutAction) -> Bool {
        guard let s = clashes[action]?.suggestion, let label = ShortcutClash.letters[s.keyCode] else { return false }
        return rebind(action, to: KeyCombo(keyCode: s.keyCode, modifiers: s.modifiers, key: label)) == nil
    }

    func binding(_ action: ShortcutAction) -> KeyCombo { bindings[action] ?? action.defaultCombo }

    func fire(id: UInt32, pressed: Bool) {
        guard let action = ShortcutAction.allCases.first(where: { $0.hotkeyID == id }), let h = handlers[action] else { return }
        pressed ? h.press() : h.release()
    }

    /// Turns an action's hotkey on or off. False when another app owns the combination.
    @discardableResult
    func setLive(_ action: ShortcutAction, _ on: Bool) -> Bool {
        guard on else {
            if live.remove(action) != nil { unregister(action) }
            unavailable.remove(action)
            return true
        }
        if live.contains(action) && !unavailable.contains(action) { return true }
        live.insert(action)
        guard !recording else { return true }
        return apply(action)
    }

    /// Validates, then swaps the registration. On any failure the previous binding stays live.
    @discardableResult
    func rebind(_ action: ShortcutAction, to combo: KeyCombo) -> ShortcutProblem? {
        let old = binding(action)
        if combo == old { notice = nil; return nil }
        if let problem = Self.problem(combo, for: action, in: bindings) { return fail(action, combo, problem) }
        let active = live.contains(action) && !recording
        if active { unregister(action) }
        // Probe even while inactive (paused push-to-talk), so a taken combo is caught now.
        guard register(action, combo) else {
            if active { apply(action) }
            return fail(action, combo, .unavailable)
        }
        if !active { unregister(action) } else { unavailable.remove(action) }
        bindings[action] = combo
        save()
        notice = nil
        return nil
    }

    func resetToDefaults() {
        let active = recording ? [] : live
        active.forEach(unregister)
        bindings = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        defaults.removeObject(forKey: Self.storageKey)
        notice = nil
        active.forEach { apply($0) }
    }

    @discardableResult
    private func apply(_ action: ShortcutAction) -> Bool {
        let ok = register(action, binding(action))
        if ok { unavailable.remove(action) } else { unavailable.insert(action) }
        return ok
    }

    private func suspend(_ on: Bool) {
        if on { live.forEach(unregister) } else { live.forEach { apply($0) } }
    }

    private func fail(_ action: ShortcutAction, _ combo: KeyCombo, _ problem: ShortcutProblem) -> ShortcutProblem {
        notice = Notice(action: action, attempted: combo, problem: problem, kept: binding(action))
        refusals += 1
        return problem
    }

    private func save() {
        let raw = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(raw), forKey: Self.storageKey)
    }
}
#endif
