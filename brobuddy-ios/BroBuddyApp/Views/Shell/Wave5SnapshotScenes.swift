#if os(macOS) && DEBUG
import SwiftUI

/// Wave 5 surfaces for `--render-snapshots`: Settings > Safety picker, island Full Control badge,
/// the Full Control confirm, menu bar switch. (The loud preview card is in GuideSnapshotScenes.) Never connects.
@MainActor
enum Wave5SnapshotScenes {
    typealias Scene = (String, Bool, CGSize, () -> Void, AnyView)

    static func all() -> [Scene] {
        let bridge = DesktopVoiceBridge.shared
        let store = ApprovalModeStore.shared
        var scenes: [Scene] = []
        for dark in [false, true] {
            for vi in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                let lang = { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") }
                for mode in [ApprovalMode.auto, .full] {
                    scenes.append(("wave5-safety-\(mode.rawValue)-\(tag)", dark, CGSize(width: 760, height: 300), {
                        lang(); store.receive(mode.rawValue)
                    }, AnyView(safety(vi: vi))))
                }
                scenes.append(("wave5-island-full-\(tag)", dark, CGSize(width: 520, height: 110), {
                    lang(); bridge.snapshotState(.idle); GuideSession.shared.snapshot(mode: .act); store.receive("full")
                }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: false) })))
                scenes.append(("wave5-island-expanded-\(tag)", dark, CGSize(width: 560, height: 480), {
                    lang(); bridge.snapshotState(.idle); GuideSession.shared.snapshot(mode: .act); store.receive("safe")
                }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: true) })))
                // Fast loop ticker + Full Control badge together: must not crowd, collapsed or expanded.
                let ask = HUDFeedItem(kind: .userCommand, title: "You", detail: "Open Safari and search for cats")
                let steps = [ActionStep(runID: "r", index: 1, state: .done, labelEN: "Opening Safari", labelVI: "Mở Safari"),
                             ActionStep(runID: "r", index: 2, state: .doing, labelEN: "Typing “cats”", labelVI: "Gõ “cats”")]
                for open in [false, true] {
                    scenes.append(("wave5-island-ticker-full\(open ? "-expanded" : "")-\(tag)", dark, CGSize(width: 560, height: open ? 480 : 110), {
                        lang(); bridge.snapshotState(.thinking, items: [ask]); GuideSession.shared.snapshot(mode: .act)
                        FastSession.shared.snapshot(steps: steps); store.receive("full")
                    }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: open) })))
                }
                scenes.append(("wave5-confirm-full-\(tag)", dark, CGSize(width: 520, height: 420), { lang() },
                               AnyView(ZStack { BuddySkyBackground(); FullControlConfirmCard(vi: vi) { _ in }
                                   .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).shadow(radius: 12) })))
                scenes.append(("wave5-menubar-\(tag)", dark, CGSize(width: 360, height: 600), {
                    lang(); bridge.snapshotState(.idle); GuideSession.shared.snapshot(mode: .act); store.receive("auto")
                }, AnyView(BuddySnapshotScenes.desk(dark) { BuddySnapshotScenes.popover() })))
            }
        }
        return scenes
    }

    private static func safety(vi: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            BuddySkyBackground()
            SettingsCard(title: vi ? "An toàn: khi nào BroBuddy hỏi bạn" : "Safety: when BroBuddy asks you", icon: "checkmark.shield.fill") {
                ApprovalModeSettings(vi: vi)
            }
            .padding(24)
        }
    }
}
#endif
