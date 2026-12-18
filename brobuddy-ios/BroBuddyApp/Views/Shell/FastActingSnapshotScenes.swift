#if os(macOS) && DEBUG
import SwiftUI

/// Wave 5 surfaces for `--render-snapshots`: island step ticker, first-run take-over hint, Speed
/// card, Talk to BroBuddy hotkey row (ctrl Space taken by macOS → push to talk). Never connects.
@MainActor
enum FastActingSnapshotScenes {
    typealias Scene = (String, Bool, CGSize, () -> Void, AnyView)

    static func all() -> [Scene] {
        let bridge = DesktopVoiceBridge.shared
        let ask = HUDFeedItem(kind: .userCommand, title: "You", detail: "Open Safari and search for cats")
        let call = HUDFeedItem(kind: .toolCall, title: "TOOL // PRESS_KEY", detail: "{}")
        let steps = [ActionStep(runID: "r", index: 1, state: .done, labelEN: "Opening Safari", labelVI: "Mở Safari"),
                     ActionStep(runID: "r", index: 2, state: .done, labelEN: "Typing “cats”", labelVI: "Gõ “cats”"),
                     ActionStep(runID: "r", index: 3, state: .doing, labelEN: "Pressing Return", labelVI: "Nhấn Return")]
        var scenes: [Scene] = []
        for dark in [false, true] {
            for vi in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                let lang = { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") }
                scenes.append(("wave5-island-ticker-\(tag)", dark, CGSize(width: 520, height: 110), {
                    lang(); bridge.snapshotState(.thinking, items: [ask, call]); FastSession.shared.snapshot(steps: steps)
                }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: false) })))
                scenes.append(("wave5-island-takeover-\(tag)", dark, CGSize(width: 520, height: 110), {
                    lang(); bridge.snapshotState(.thinking, items: [ask, call]); FastSession.shared.snapshot(steps: Array(steps.prefix(1)), hint: true)
                }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: false) })))
                scenes.append(("wave5-speed-\(tag)", dark, CGSize(width: 820, height: 340), {
                    lang(); FastSession.shared.snapshot(steps: [], speed: .fastest)
                }, AnyView(ZStack {
                    BuddySkyBackground()
                    SettingsCard(title: vi ? "Tốc độ làm việc" : "Speed", icon: "hare.fill") { ActSpeedCard(vi: vi) }.padding(24)
                })))
                scenes.append(("wave5-hotkey-\(tag)", dark, CGSize(width: 820, height: 700), { lang() }, AnyView(ZStack {
                    BuddySkyBackground()
                    SettingsCard(title: vi ? "Phím tắt" : "Shortcuts", icon: "keyboard") {
                        ShortcutsSettingsCard(shortcuts: inputSourcesShortcuts(), vi: vi)
                    }.padding(24)
                })))
            }
        }
        return scenes
    }

    /// ctrl Space belongs to macOS input sources here, as on most Macs.
    private static func inputSourcesShortcuts() -> DesktopShortcuts {
        let defaults = UserDefaults(suiteName: "buddy.snapshots.wave5") ?? .standard
        defaults.removeObject(forKey: DesktopShortcuts.storageKey)
        let shortcuts = DesktopShortcuts(defaults: defaults, register: { _, _ in true }, unregister: { _ in })
        let clash = [ShortcutClash.Clash(bindingID: ShortcutAction.talkSession.rawValue, owner: "Input Sources", kind: .system,
                                         suggestion: .init(id: ShortcutAction.talkSession.rawValue, keyCode: 37,
                                                           modifiers: ShortcutClash.control | ShortcutClash.option))]
        shortcuts.clashCheck = { _ in clash }
        shortcuts.preset(clashes: clash)
        return shortcuts
    }
}
#endif
