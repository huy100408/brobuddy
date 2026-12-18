#if os(macOS) && DEBUG
import SwiftUI

/// Wave 2 surfaces for `--render-snapshots`: mode picker, walkthrough bubble on a stand-in app,
/// preview card, Ask about this, paused island, saved walkthroughs. Never connects.
@MainActor
enum GuideSnapshotScenes {
    typealias Scene = (String, Bool, CGSize, () -> Void, AnyView)

    static func all() -> [Scene] {
        let bridge = DesktopVoiceBridge.shared
        UserInputWatcher.forceKeyboard = true // cards show their esc hints
        var scenes: [Scene] = []
        for dark in [false, true] {
            for vi in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                let lang = { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") }
                // Island: mode badge, compact picker (expanded), paused by mouse and keyboard.
                scenes.append(("wave2-island-mode-\(tag)", dark, CGSize(width: 520, height: 110), {
                    lang(); bridge.snapshotState(.idle); GuideSession.shared.snapshot(mode: .preview)
                }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: false) })))
                scenes.append(("wave2-island-expanded-\(tag)", dark, CGSize(width: 560, height: 400), {
                    lang()
                    bridge.snapshotState(.idle, lastReply: vi ? "Đây, từng bước một!" : "I'll show you each step!")
                    GuideSession.shared.snapshot(mode: .guide)
                }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: true) })))
                for kind in [PauseKind.mouse, .keyboard] {
                    scenes.append(("wave2-island-paused-\(kind.rawValue)-\(tag)", dark, CGSize(width: 520, height: 110), {
                        lang(); bridge.snapshotState(.thinking, paused: kind)
                    }, AnyView(BuddySnapshotScenes.desk(dark) { IslandSnapshot.view(expanded: false) })))
                }
                scenes.append(("wave2-menubar-\(tag)", dark, CGSize(width: 360, height: 500), {
                    lang(); bridge.snapshotState(.idle); GuideSession.shared.snapshot(mode: .guide)
                }, AnyView(BuddySnapshotScenes.desk(dark) { BuddySnapshotScenes.popover() })))
                scenes.append(("wave2-picker-\(tag)", dark, CGSize(width: 760, height: 250), { lang() }, AnyView(pickerSheet(vi: vi))))
                // Walkthrough on a stand-in app window: normal, best guess, finished.
                scenes.append(("wave2-walk-step-\(tag)", dark, stage, { lang() }, AnyView(walkScene(vi: vi, guess: false))))
                scenes.append(("wave2-walk-guess-\(tag)", dark, stage, { lang() }, AnyView(walkScene(vi: vi, guess: true))))
                scenes.append(("wave2-walk-done-\(tag)", dark, stage, { lang() }, AnyView(doneScene(vi: vi))))
                scenes.append(("wave2-preview-\(tag)", dark, stage, { lang() }, AnyView(previewScene(vi: vi))))
                scenes.append(("wave5-preview-loud-\(tag)", dark, stage, { lang() }, AnyView(previewScene(vi: vi, loud: true))))
                for phase in ["compose", "answer", "refused", "document"] {
                    scenes.append(("wave2-ask-\(phase)-\(tag)", dark, stage, { lang() }, AnyView(askScene(phase, vi: vi))))
                }
                scenes.append(("wave2-walkthroughs-\(tag)", dark, CGSize(width: 580, height: 330), { lang() },
                               AnyView(savedScene(vi: vi, empty: false))))
            }
        }
        scenes.append(("wave2-walkthroughs-empty-light", false, CGSize(width: 580, height: 190), {
            UserDefaults.standard.set("en", forKey: "jarvis.appLanguage")
        }, AnyView(savedScene(vi: false, empty: true))))
        return scenes
    }

    private static let stage = CGSize(width: 960, height: 600)
    private static var display: CompanionDisplay { CompanionDisplay(frame: CGRect(origin: .zero, size: stage), primaryTop: stage.height) }
    private static var visible: CGRect { CGRect(x: 0, y: 0, width: stage.width, height: stage.height - 24) }
    /// The stand-in window's "Export" button, Quartz points of the stage.
    private static let exportButton = CGRect(x: 748, y: 105, width: 78, height: 26)
    private static let sendButton = CGRect(x: 232, y: 482, width: 70, height: 28)
    /// Its other toolbar buttons (Play, Share): what AX reports next to Export.
    private static let toolbar = [CGRect(x: 600, y: 105, width: 66, height: 26), CGRect(x: 674, y: 105, width: 66, height: 26)]
    /// The sidebar's slide thumbnails (Quartz), what AX reports around Send.
    private static let thumbnails = (0..<4).map { CGRect(x: 132, y: 156 + CGFloat($0) * 70, width: 96, height: 60) }

    private static func pickerSheet(vi: Bool) -> some View {
        ZStack {
            BuddySkyBackground()
            VStack(alignment: .leading, spacing: 18) {
                ForEach(GuideMode.allCases) { m in
                    GuideModeRow(session: session(mode: m), vi: vi)
                }
                HStack(spacing: 14) {
                    ForEach(GuideMode.allCases) { m in GuideModePicker(mode: m, vi: vi, compact: true) { _ in } }
                }
            }
            .padding(28)
        }
    }

    private static func session(mode: GuideMode = .act, step: WalkthroughStep? = nil, finish: WalkthroughFinish? = nil,
                                preview: ActionPreview? = nil, saved: [SavedWalkthrough]? = nil) -> GuideSession {
        let s = GuideSession(defaults: UserDefaults(suiteName: "buddy.snapshots.guide") ?? .standard)
        s.snapshot(mode: mode, step: step, finish: finish, preview: preview, saved: saved)
        return s
    }

    /// The desk: wallpaper, a Keynote-ish window, the ink, the companion stand-in and the card.
    private static func composed<Card: View>(target: CGRect?, near: CGRect? = nil, soft: Bool = false, companion: Bool = true,
                                             mascot: BuddyPose = .normal, @ViewBuilder card: () -> Card) -> some View {
        let host = NSHostingView(rootView: card())
        let size = host.fittingSize
        let plan = target.map {
            WalkthroughLayout.plan(target: $0, panelSize: size, display: display, visible: visible,
                                   companion: companion ? { CompanionDisplay.pointing(at: $0, anchors: CompanionDisplay.fallbackAnchors, in: visible,
                                                                                      avoid: toolbar.map { display.appKit($0) }).frame } : nil,
                                   soft: soft, neighbours: (toolbar + thumbnails).map { display.appKit($0) })
        }
        let top = { (r: CGRect) in CGPoint(x: r.minX, y: stage.height - r.maxY) } // AppKit -> SwiftUI top-left
        // No target: like the app, the card sits beside wherever he is (here, his home corner).
        let home = CGRect(x: stage.width - 170, y: 102, width: 128, height: 128)
        let bubble = plan?.bubble ?? (companion ? WalkthroughLayout.bubble(size: size, target: home, companion: nil, visible: visible)
                                                : WalkthroughLayout.askCard(size: size, element: display.appKit(near ?? .zero), visible: visible))
        return ZStack(alignment: .topLeading) {
            BuddySnapshotScenes.desk(false) { Color.clear }
            fakeWindow
            if let plan {
                InkView(ink: plan.strokes.map { GuideInk(stroke: $0, display: display) }, progress: 1)
                    .frame(width: stage.width, height: stage.height)
                if let c = plan.companion {
                    // Stand-in for the 3D companion (WebGL does not render offscreen), at his real landing frame.
                    // The still raises his left arm; standing right of the target he faces it mirrored.
                    BuddyMascot(pose: mascot, size: c.width, animated: false)
                        .scaleEffect(x: plan.companion.map { $0.midX > display.appKit(target ?? .zero).midX } == true ? -1 : 1, y: 1)
                        .frame(width: c.width, height: c.height)
                        .offset(x: top(c).x, y: top(c).y)
                }
            } else if companion {
                BuddyMascot(pose: mascot, size: 128, animated: false).frame(width: 128, height: 128)
                    .offset(x: top(home).x, y: top(home).y)
            }
            card().offset(x: top(bubble).x, y: top(bubble).y)
        }
        .frame(width: stage.width, height: stage.height, alignment: .topLeading)
    }

    private static var fakeWindow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 12, height: 12) }
                Text("Science project.key").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black.opacity(0.7)).padding(.leading, 12)
                Spacer()
                ForEach(["Play", "Share"], id: \.self) { label in
                    Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.black.opacity(0.75))
                        .frame(width: 66, height: 26).background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.06)))
                }
                Text("Export").font(.system(size: 12, weight: .medium)).foregroundStyle(.black.opacity(0.75))
                    .frame(width: exportButton.width, height: exportButton.height)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.06)))
            }
            .padding(.horizontal, 14).frame(height: 52).background(Color(white: 0.95))
            HStack(spacing: 0) {
                VStack(spacing: 10) {
                    ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 4).fill(Color.white).frame(width: 96, height: 60).shadow(radius: 1) }
                    Spacer()
                }
                .padding(12).frame(width: 120).background(Color(white: 0.9))
                ZStack {
                    Color(white: 0.82)
                    RoundedRectangle(cornerRadius: 4).fill(Color.white).frame(width: 420, height: 250)
                        .overlay(Text("Volcanoes!").font(.system(size: 34, weight: .heavy)).foregroundStyle(.orange))
                }
            }
            HStack {
                Text("Send").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: sendButton.width, height: sendButton.height)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.blue))
                    .padding(.leading, 232 - 120)
                Spacer()
            }
            .frame(height: 52).background(Color(white: 0.95))
        }
        .frame(width: 720, height: 430)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
        .offset(x: 120, y: 92) // Export lands at exportButton; Send at sendButton
        .environment(\.colorScheme, .light)
    }

    private static func walkScene(vi: Bool, guess: Bool) -> some View {
        let step = WalkthroughStep(walkID: "demo", index: 2, generation: 3,
                                   instruction: vi ? "Bấm “Export” ở góc trên bên phải." : "Click “Export” at the top right.",
                                   target: exportButton, label: "Export", confidence: guess ? .bestGuess : .confirmed,
                                   app: "Keynote", saved: false)
        let s = session(mode: .guide, step: step)
        return composed(target: exportButton, soft: guess) { WalkthroughBubble(session: s, vi: vi, avatar: false) }
    }

    private static func doneScene(vi: Bool) -> some View {
        let s = session(mode: .guide, finish: WalkthroughFinish(walkID: "demo", steps: 4, canSave: true,
                                                                 summary: vi ? "Đã xuất bài trình chiếu ra PDF." : "Your slides are saved as a PDF."))
        return composed(target: nil, mascot: .success) { WalkthroughBubble(session: s, vi: vi, avatar: false) }
    }

    private static func previewScene(vi: Bool, loud: Bool = false) -> some View {
        let s = session(mode: .preview, preview: ActionPreview(id: "p1", tool: "click_element", label: "Click “Send”",
                                                                target: sendButton, holdMs: loud ? 3000 : 2400, loud: loud))
        return composed(target: sendButton) { PreviewCard(session: s, vi: vi, frozenAt: ProcessInfo.processInfo.systemUptime) }
    }

    private static func askScene(_ phase: String, vi: Bool) -> some View {
        let model = AskModel()
        model.element = PointedElement(role: "AXButton", title: "Export", roleDescription: vi ? "nút" : "button", app: "Keynote",
                                       frame: exportButton)
        switch phase {
        case "answer":
            model.question = vi ? "Nút này để làm gì?" : "What does this do?"
            model.phase = .answer(vi ? "**Export** lưu bài trình chiếu thành tệp khác, như PDF, PowerPoint hay video, để bạn gửi cho người không có Keynote."
                                     : "**Export** saves your slides as another kind of file, like a PDF, PowerPoint or a movie, so people without Keynote can open them.")
        case "refused":
            model.element = PointedElement(role: "AXSecureTextField", title: "Password", app: "Safari", frame: exportButton)
            model.phase = .refused(.sensitive)
        case "document":  // wave 3: the pointed app shows a saved document
            model.document = URL(fileURLWithPath: vi ? "/Users/me/Documents/Bài luận Sinh học.pdf" : "/Users/me/Documents/Biology essay.pdf")
        default:
            model.question = vi ? "Nút này để làm g" : "What does this d"
        }
        return composed(target: nil, near: exportButton, companion: false) { AskComposerView(model: model, vi: vi) }
    }

    private static func savedScene(vi: Bool, empty: Bool) -> some View {
        let day: TimeInterval = 86_400
        let list = empty ? [] : [
            SavedWalkthrough(id: "wt-1", name: vi ? "Bật chế độ tối" : "Dark mode", app: "System Settings",
                             bundleID: "com.apple.systempreferences", steps: 4, created: Date().addingTimeInterval(-2 * day)),
            SavedWalkthrough(id: "wt-2", name: vi ? "Xuất slide ra PDF" : "Export slides as PDF", app: "Keynote",
                             bundleID: "com.apple.iWork.Keynote", steps: 5, created: Date().addingTimeInterval(-3600)),
            SavedWalkthrough(id: "wt-3", name: vi ? "Chia sẻ thư mục" : "Share a folder", app: "Finder",
                             bundleID: "com.apple.finder", steps: 3, created: Date().addingTimeInterval(-9 * day)),
        ]
        return ZStack(alignment: .top) {
            BuddySkyBackground()
            WalkthroughsSection(session: session(saved: list), vi: vi).padding(24)
        }
    }
}
#endif
