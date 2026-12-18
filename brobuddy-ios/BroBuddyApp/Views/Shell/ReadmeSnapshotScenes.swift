#if os(macOS) && DEBUG
import SwiftUI

/// README GIF parts for `--render-snapshots DIR readme-`: the real cards alone on a clear
/// background, in the states scripts/readme_media animates between. Never connects.
@MainActor
enum ReadmeSnapshotScenes {
    typealias Scene = (String, Bool, CGSize, () -> Void, AnyView)

    static func all() -> [Scene] {
        var scenes: [Scene] = []
        let lang = { (vi: Bool) in { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") } }
        let card = CGSize(width: 420, height: 260)
        for vi in [false, true] {
            let tag = vi ? "-vi" : ""
            // Walkthrough: step 1, step 2, finished.
            let steps = [(1, vi ? "Bấm “Export” ở góc trên bên phải." : "Click “Export” at the top right.", "Export"),
                         (2, vi ? "Chọn “PDF”, rồi bấm “Save”." : "Pick “PDF”, then click “Save”.", "PDF")]
            for (index, text, label) in steps {
                let step = WalkthroughStep(walkID: "readme", index: index, generation: index, instruction: text, target: nil,
                                           label: label, confidence: .confirmed, app: "Keynote", saved: false)
                scenes.append(("readme-walk-\(index)\(tag)", false, card, lang(vi),
                               AnyView(clear { WalkthroughBubble(session: session(mode: .guide, step: step), vi: vi, avatar: false) })))
            }
            let finish = WalkthroughFinish(walkID: "readme", steps: 2, canSave: true,
                                           summary: vi ? "Đã xuất bài trình chiếu ra PDF." : "Your slides are saved as a PDF.")
            scenes.append(("readme-walk-done\(tag)", false, card, lang(vi),
                           AnyView(clear { WalkthroughBubble(session: session(mode: .guide, finish: finish), vi: vi, avatar: false) })))
            // The three modes with BroBuddy's one-line explanation.
            for m in GuideMode.allCases {
                scenes.append(("readme-mode-\(m.rawValue)\(tag)", false, CGSize(width: 360, height: 90), lang(vi),
                               AnyView(clear { GuideModeRow(session: session(mode: m), vi: vi, stacked: true) })))
            }
            let due = ReminderDue(id: "rem-readme", text: vi ? "uống nước" : "drink water", line: "",
                                  language: vi ? "vi" : "en", timeLabel: vi ? "15:00" : "3:00 PM", missed: false)
            scenes.append(("readme-reminder\(tag)", false, CGSize(width: 400, height: 220), lang(vi),
                           AnyView(clear { ReminderBubbleView(due: due) { _ in } })))
        }
        // "Show me first": the hold ring running down, 0 = full, 10 = empty.
        let preview = ActionPreview(id: "readme", tool: "click_element", label: "Click “Send”", target: nil, holdMs: 2400)
        for k in 0...10 {
            scenes.append((String(format: "readme-preview-%02d", k), false, CGSize(width: 380, height: 140), lang(false), AnyView(clear {
                let s = session(mode: .preview, preview: preview)
                PreviewCard(session: s, vi: false, frozenAt: s.previewStarted + 2.4 * Double(k) / 10)
            })))
        }
        // Approval: the real modal (scrim included) over the sky.
        let approval = SecurityApprovalRequest(
            requestId: "readme-approval", toolName: "delete_file",
            toolArgsSummary: #"{"path":"~/Desktop/Volcano project.key"}"#, severity: .high,
            reason: "Deleting files needs your approval", matchedRule: "destructive")
        scenes.append(("readme-approval", false, CGSize(width: 640, height: 520), lang(false), AnyView(ZStack {
            BuddySkyBackground()
            SecurityApprovalModal(request: approval) { _, _, _ in }
        })))
        return scenes
    }

    private static func session(mode: GuideMode, step: WalkthroughStep? = nil, finish: WalkthroughFinish? = nil,
                                preview: ActionPreview? = nil) -> GuideSession {
        let s = GuideSession(defaults: UserDefaults(suiteName: "buddy.snapshots.readme") ?? .standard)
        s.snapshot(mode: mode, step: step, finish: finish, preview: preview)
        return s
    }

    /// The card centred on a transparent canvas (room for its shadow).
    private static func clear<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        ZStack { Color.clear; v() }
    }
}
#endif
