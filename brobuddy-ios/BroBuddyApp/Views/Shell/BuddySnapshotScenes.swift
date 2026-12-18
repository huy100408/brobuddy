#if os(macOS) && DEBUG
import SwiftUI

/// Scenes rendered by `--render-snapshots`.
enum BuddySnapshotScenes {
    @MainActor
    static func all() -> [(String, Bool, CGSize, AnyView)] {
        let size = CGSize(width: 1280, height: 800)
        var scenes: [(String, Bool, CGSize, AnyView)] = []
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            scenes.append(("mascot-poses-\(tag)", dark, CGSize(width: 1280, height: 520), AnyView(poseSheet)))
            scenes.append(("home-empty-\(tag)", dark, size, AnyView(shell(.home, items: [], dark: dark))))
            scenes.append(("home-chat-\(tag)", dark, size, AnyView(shell(.home, items: sampleConversation, mood: .thinking, dark: dark))))
        }
        scenes.append(("approval-light", false, size, AnyView(ZStack {
            shell(.home, items: sampleConversation, mood: .approval)
            SecurityApprovalModal(request: sampleApproval) { _, _, _ in }
        })))
        scenes.append(("approval-dark", true, size, AnyView(ZStack {
            shell(.home, items: sampleConversation, mood: .approval, dark: true)
            SecurityApprovalModal(request: sampleApproval) { _, _, _ in }
        })))
        // Chat-feed copy after the BroBuddy wording pass (no connect bubble, no HUD labels), EN and VI.
        for (vi, dark) in [(false, false), (false, true), (true, false)] {
            let feed: [HUDFeedItem] = [
                HUDFeedItem(kind: .userCommand, title: "You", detail: vi ? "Lên kế hoạch thứ Bảy" : "Plan my Saturday"),
                HUDFeedItem(kind: .systemStatus, title: "Stopped", detail: vi ? "Đã hủy tin nhắn." : "Message cancelled."),
                HUDFeedItem(kind: .userCommand, title: "You", detail: vi ? "Dọn thư mục Tải về giúp" : "Clean up my Downloads folder"),
                HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: vi ? "Đang nói…" : "Speaking…"),
                HUDFeedItem(kind: .securityAlert, title: "Needs your OK",
                            detail: vi ? "Đang chờ bạn đồng ý: Xóa 214 tệp trong ~/Downloads" : "Waiting for your OK: Deletes 214 files in ~/Downloads"),
                // What AgentWebSocketClient.appendStopped leaves after decline + task cancelled: one line.
                HUDFeedItem(kind: .securityAlert, title: "Answered",
                            detail: vi ? "Đã từ chối nên BroBuddy dừng lại." : "Declined, so BroBuddy stopped."),
            ]
            let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
            scenes.append(("chat-feed-\(tag)", dark, size, AnyView(shell(.home, items: feed, dark: dark, vi: vi))))
        }
        scenes.append(("settings-light", false, size, AnyView(shell(.settings, items: nil))))
        scenes.append(("settings-dark", true, size, AnyView(shell(.settings, items: nil, dark: true))))
        scenes.append(("voice-light", false, size, AnyView(shell(.voice, items: nil))))
        // Local-first desktop: AI picker in onboarding and Settings, iPhone pairing. No account anywhere.
        seedLocalAI()
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            scenes.append(("onboarding-ai-\(tag)", dark, size, AnyView(
                MacOnboardingView(settings: offline(dark), language: language, onComplete: {}, step: .ai))))
            scenes.append(("settings-ai-\(tag)", dark, CGSize(width: 1280, height: 1100), AnyView(shell(.settings, items: nil, dark: dark))))
            scenes.append(("pair-iphone-\(tag)", dark, CGSize(width: 820, height: 380), AnyView(ZStack {
                BuddySkyBackground()
                SettingsCard(title: "Pair your iPhone", icon: "iphone") { PairIPhoneCard(settings: offline(dark), vi: false) }
                    .padding(24)
            })))
        }
        for step in [MacOnboardingView.Step.language, .name, .permissions, .done] {
            scenes.append(("onboarding-\(step)-light", false, size, AnyView(
                MacOnboardingView(settings: offline(false), language: language, onComplete: {}, step: step))))
        }
        // The stage alone: the real view would run its server checks on appear.
        // Wave 1 safety: Shortcuts card with a conflict, and while recording.
        for (name, dark, vi, recording) in [("shortcuts-light", false, false, false), ("shortcuts-dark", true, false, false),
                                            ("shortcuts-vi-light", false, true, false), ("shortcuts-vi-dark", true, true, false),
                                            ("shortcuts-recording-dark", true, false, true)] {
            scenes.append((name, dark, CGSize(width: 820, height: 520), AnyView(ZStack {
                BuddySkyBackground()
                SettingsCard(title: vi ? "Phím tắt" : "Shortcuts", icon: "keyboard") {
                    ShortcutsSettingsCard(shortcuts: snapshotShortcuts(conflict: !recording), vi: vi,
                                          recordingAction: recording ? .toggleCompanion : nil)
                }
                .padding(24)
            })))
        }
        // Wave 4: clash chips (Raycast on push to talk, macOS on ask-about-this).
        for (name, dark, vi) in [("shortcut-clash-light", false, false), ("shortcut-clash-dark", true, false),
                                 ("shortcut-clash-vi-light", false, true), ("shortcut-clash-vi-dark", true, true)] {
            scenes.append((name, dark, CGSize(width: 820, height: 640), AnyView(ZStack {
                BuddySkyBackground()
                SettingsCard(title: vi ? "Phím tắt" : "Shortcuts", icon: "keyboard") {
                    ShortcutsSettingsCard(shortcuts: snapshotShortcuts(conflict: false, clashes: true), vi: vi)
                }
                .padding(24)
            })))
        }
        // Speech model picker: an existing Medium user sees the nudge; a download in progress; Turbo in use.
        for (name, dark, vi) in [("speech-model-light", false, false), ("speech-model-dark", true, false),
                                 ("speech-model-vi-light", false, true), ("speech-model-vi-dark", true, true)] {
            let picker = SpeechModelPicker(store: WhisperModelStore(base: URL(fileURLWithPath: "/nonexistent"), legacyBase: nil))
            picker.snapshot(selected: .medium, active: .medium, installed: [.medium], saved: false)
            scenes.append((name, dark, CGSize(width: 820, height: 560), AnyView(ZStack(alignment: .top) {
                BuddySkyBackground()
                SettingsCard(title: vi ? "Giọng nói & âm thanh" : "Speech & audio", icon: "waveform") { SpeechModelCard(picker: picker, vi: vi) }
                    .padding(24)
            })))
        }
        for (name, downloading) in [("speech-model-downloading-light", true), ("speech-model-turbo-light", false)] {
            let picker = SpeechModelPicker(store: WhisperModelStore(base: URL(fileURLWithPath: "/nonexistent"), legacyBase: nil))
            if downloading {
                picker.snapshot(selected: .turbo, active: .medium, installed: [.medium], downloading: .turbo, done: 241_000_000)
            } else {
                picker.snapshot(selected: .turbo, active: .turbo, installed: [.medium, .turbo])
            }
            scenes.append((name, false, CGSize(width: 820, height: 560), AnyView(ZStack(alignment: .top) {
                BuddySkyBackground()
                SettingsCard(title: "Speech & audio", icon: "waveform") { SpeechModelCard(picker: picker, vi: false) }
                    .padding(24)
            })))
        }
        // Wave 4: the honest privacy page (live facts, here a fixed picture): Whisper installed + Fish key saved.
        for (name, dark, vi) in [("privacy-light", false, false), ("privacy-dark", true, false),
                                 ("privacy-vi-light", false, true), ("privacy-vi-dark", true, true)] {
            scenes.append((name, dark, CGSize(width: 820, height: 1300), AnyView(ZStack(alignment: .top) {
                BuddySkyBackground()
                PrivacyPanel(picture: PrivacyPicture.sample, vi: vi, chatCount: 4, deleted: ["reminders"]).padding(24)
            })))
        }
        scenes.append(("privacy-offline-light", false, CGSize(width: 820, height: 320), AnyView(ZStack(alignment: .top) {
            BuddySkyBackground()
            PrivacyPanel(picture: nil, vi: false, failed: true).padding(24)
        })))
        let startup = BroBuddyStartupView(audioPlayer: audio, serverManager: ServerProcessManager(), honorific: "Huy") {}
        scenes.append(("startup-light", false, size, AnyView(ZStack { startup.buddyStage })))
        scenes.append(("startup-dark", true, size, AnyView(ZStack { startup.buddyStage })))
        GuideSession.shared.snapshot(mode: .preview) // Home's picker; surface poses reset it
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            scenes.append(("wave2-home-\(tag)", dark, size, AnyView(shell(.home, items: [], dark: dark))))
            // Wave 3: a dropped PDF, its reading card and an answer with page citations.
            scenes.append(("wave3-home-document-\(tag)", dark, size, AnyView(shell(.home, items: documentConversation, dark: dark))))
            scenes.append(("wave3-home-document-vi-\(tag)", dark, size,
                           AnyView(shell(.home, items: documentConversationVI, dark: dark, vi: true))))
        }
        return scenes
    }

    /// Island, menu bar popover and speaking orb over a stand-in desktop, in every state.
    @MainActor
    static func surfaces() -> [(String, Bool, CGSize, () -> Void, AnyView)] {
        let bridge = DesktopVoiceBridge.shared
        let ask = HUDFeedItem(kind: .userCommand, title: "You", detail: "What's on my calendar today?")
        let call = HUDFeedItem(kind: .toolCall, title: "TOOL // GET_CALENDAR_EVENTS", detail: "{}")
        let done = HUDFeedItem(kind: .toolResult, title: "OK // GET_CALENDAR_EVENTS", detail: "3 events")
        let failed = HUDFeedItem(kind: .error, title: "ERR // GET_CALENDAR_EVENTS", detail: "Calendar access denied")
        let reply = HUDFeedItem(kind: .brobuddyVoice, title: "BROBUDDY VOICE SYNTHESIS",
                                detail: "You've got maths at 9, football at 4 and Linh's birthday dinner at 7!")
        let states: [(String, () -> Void)] = [
            ("idle", { bridge.snapshotState(.idle) }),
            ("thinking", { bridge.snapshotState(.thinking, items: [ask]) }),
            ("tool-running", { bridge.snapshotState(.thinking, items: [ask, call]) }),
            ("tool-done", { bridge.snapshotState(.thinking, items: [ask, call, done]) }),
            ("tool-error", { bridge.snapshotState(.thinking, items: [ask, call, failed]) }),
            ("listening", { bridge.snapshotState(.listening, caption: "What's on my calendar") }),
            ("speaking", { bridge.snapshotState(.speaking, caption: reply.detail, items: [ask, call, done, reply]) }),
            ("replied", { bridge.snapshotState(.idle, lastReply: reply.detail, items: [ask, call, done, reply]) }),
            ("offline", { bridge.snapshotState(.offline) }),
            ("stopped", { bridge.snapshotState(.idle, items: [ask, call], stopped: true) }),
            ("looking", { bridge.snapshotState(.thinking, items: [ask, HUDFeedItem(kind: .toolCall, title: "TOOL // TAKE_SCREENSHOT", detail: "{}")], looking: true) }),
            ("looking-idle", { bridge.snapshotState(.idle, looking: true) }),
        ]
        var scenes: [(String, Bool, CGSize, () -> Void, AnyView)] = []
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            for (state, pose) in states {
                scenes.append(("island-\(state)-\(tag)", dark, CGSize(width: 520, height: 110), pose,
                               AnyView(desk(dark) { IslandSnapshot.view(expanded: false) })))
            }
            scenes.append(("island-expanded-\(tag)", dark, CGSize(width: 560, height: 400), states[7].1,
                           AnyView(desk(dark) { IslandSnapshot.view(expanded: true) })))
            scenes.append(("menubar-\(tag)", dark, CGSize(width: 360, height: 420), states[7].1,
                           AnyView(desk(dark) { popover() })))
            scenes.append(("menubar-stopped-\(tag)", dark, CGSize(width: 360, height: 420), states[9].1,
                           AnyView(desk(dark) { popover() })))
            scenes.append(("menubar-looking-\(tag)", dark, CGSize(width: 360, height: 420), states[10].1,
                           AnyView(desk(dark) { popover() })))
            scenes.append(("menubar-stop-states-\(tag)", dark, CGSize(width: 440, height: 260), states[0].1, AnyView(desk(dark) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(["normal", "hover", "pressed", "keyboard focus"].enumerated()), id: \.offset) { i, label in
                        HStack(spacing: 10) {
                            Button {} label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "hand.raised.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Buddy.coral).frame(width: 18)
                                    Text("Stop everything").font(Buddy.text(13, .bold)).foregroundStyle(Buddy.ink).lineLimit(1).minimumScaleFactor(0.85)
                                    Spacer(minLength: 4)
                                    KeyCaps(combo: ShortcutAction.stopAll.defaultCombo, small: true)
                                }
                            }
                            .buttonStyle(StopRowStyle(stopped: false, hovering: i == 1, focused: i == 3, forcePressed: i == 2))
                            .frame(width: 268) // the menu card's content width
                            Text(label).font(Buddy.mono(10)).foregroundStyle(dark ? .white : .black)
                        }
                    }
                }
                .padding(.top, 20)
            })))
            scenes.append(("menubar-icon-looking-\(tag)", dark, CGSize(width: 300, height: 60), states[10].1,
                           AnyView(menuBarStrip(dark))))
            scenes.append(("orb-speaking-\(tag)", dark, CGSize(width: 480, height: 160), states[6].1,
                           AnyView(desk(dark, top: false) { SpeakingOrbSnapshot.view() })))
        }
        return scenes
    }

    /// A stand-in menu bar at 3x: the plain head next to the looking head, as the status item draws them.
    @MainActor
    private static func menuBarStrip(_ dark: Bool) -> some View {
        ZStack {
            (dark ? Color(white: 0.16) : Color(white: 0.93))
            HStack(spacing: 18) {
                Image(systemName: "wifi")
                if let head = BuddyArt.menuBarGlyph { Image(nsImage: head).renderingMode(.template) }
                MenuBarStatusIcon(bridge: .shared)
                Text("Mon 10:41").font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(dark ? Color.white : Color.black)
            .scaleEffect(2)
        }
    }

    /// The menu bar card as its window shows it: MenuBarExtra(.window) is a system panel with
    /// rounded corners, which a bare view render lacks, so the harness clips the same way.
    @MainActor
    static func popover() -> some View {
        MenuBarView(bridge: .shared)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
    }

    @MainActor
    private static func snapshotShortcuts(conflict: Bool, clashes: Bool = false) -> DesktopShortcuts {
        let defaults = UserDefaults(suiteName: "buddy.snapshots.shortcuts") ?? .standard
        defaults.removeObject(forKey: DesktopShortcuts.storageKey)
        let shortcuts = DesktopShortcuts(defaults: defaults, register: { _, _ in true }, unregister: { _ in })
        if conflict { shortcuts.rebind(.stopAll, to: ShortcutAction.pushToTalk.defaultCombo) }
        if clashes {
            let free = ShortcutClash.Binding(id: "", keyCode: 38, modifiers: ShortcutClash.control | ShortcutClash.option)
            let fake = [ShortcutClash.Clash(bindingID: ShortcutAction.pushToTalk.rawValue, owner: "Raycast", kind: .app,
                                            suggestion: .init(id: ShortcutAction.pushToTalk.rawValue, keyCode: free.keyCode, modifiers: free.modifiers)),
                        ShortcutClash.Clash(bindingID: ShortcutAction.askAboutThis.rawValue, owner: "Spotlight", kind: .system,
                                            suggestion: .init(id: ShortcutAction.askAboutThis.rawValue, keyCode: 40, modifiers: free.modifiers))]
            shortcuts.clashCheck = { _ in fake }
            shortcuts.preset(clashes: fake)
        }
        return shortcuts
    }

    /// A plain wallpaper so translucent surfaces have something to sit on.
    static func desk<V: View>(_ dark: Bool, top: Bool = true, @ViewBuilder _ content: () -> V) -> some View {
        ZStack(alignment: top ? .top : .center) {
            LinearGradient(colors: dark ? [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.22, green: 0.16, blue: 0.30)]
                                        : [Color(red: 0.62, green: 0.78, blue: 0.93), Color(red: 0.93, green: 0.80, blue: 0.74)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content().padding(.top, top ? 14 : 0)
        }
    }

    // One shared service graph; nothing connects.
    @MainActor private static let audio = AudioPlayerService()
    @MainActor private static let agent = AgentWebSocketClient(audioPlayer: audio)
    @MainActor private static let speech = SpeechRecognizerService()
    @MainActor private static let screen = ScreenWebSocketClient()
    @MainActor private static let language = LanguageManager(language: "en", defaults: UserDefaults(suiteName: "buddy.snapshots") ?? .standard)
    @MainActor private static let languageVI = LanguageManager(language: "vi", defaults: UserDefaults(suiteName: "buddy.snapshots.vi") ?? .standard)
    @MainActor private static let updates = AppUpdateService()
    @MainActor private static var seeded = false

    @MainActor
    private static func shell(_ route: BuddyRoute, items: [HUDFeedItem]?, mood: BuddyMood? = nil, dark: Bool = false, vi: Bool = false) -> some View {
        if !seeded {
            seeded = true
            UserDefaults.standard.set("Huy", forKey: ProfilePreferences.honorificKey)
            UserDefaults.standard.set("Huy", forKey: ProfilePreferences.userNameKey)
            UserDefaults.standard.set("Anh", forKey: ProfilePreferences.viAddressPrefixKey)
            for (title, reply) in [("Plan my Saturday in Hanoi", "Sure!"), ("Fix the build warning", "Done."),
                                   ("What's on my screen right now?", "Xcode.")] {
                agent.startNewChat()
                agent.persistChatMessage(role: "user", text: title)
                agent.persistChatMessage(role: "assistant", text: reply)
            }
        }
        return BuddyShellView(
            agentClient: agent, audioPlayer: audio, speechRecognizer: speech,
            screenClient: screen, language: vi ? languageVI : language, settings: .constant(offline(dark)),
            reconnect: {}, previewItems: items, previewMood: mood, route: route
        )
        .environmentObject(updates)
        .environmentObject(DesktopSessionServices.shared)
        .background(BuddySkyBackground())
    }

    /// Port 9 (discard): nothing answers, so snapshots never talk to a running BroBuddy server.
    private static func offline(_ dark: Bool) -> ServerConnectionSettings {
        ServerConnectionSettings(port: 9, appearance: dark ? "dark" : "light")
    }

    /// Detection as the contract's example describes it: Claude Code ready, Codex needs a sign-in,
    /// Ollama ready with two models, the rest waiting for a key.
    @MainActor
    static func seedLocalAI() {
        let store = AIProviderStore.shared
        store.frozen = true
        let claude = AIProviderStatus(kind: "claude_cli", label: "Claude Code", group: "subscription", installed: true, version: "2.1.335",
                                      signedIn: true, models: [.init(id: "haiku"), .init(id: "sonnet"), .init(id: "opus")],
                                      status: "ready", available: true, message: "Ready.")
        let codex = AIProviderStatus(kind: "codex_cli", label: "Codex", group: "subscription", installed: true, version: "0.173.0",
                                     signedIn: false, status: "not_signed_in", message: "Codex isn't signed in.",
                                     fix: "Open Terminal and run `codex login` once, then press Check again.")
        let ollama = AIProviderStatus(kind: "ollama", label: "Ollama", group: "local", installed: true, running: true,
                                      baseURL: "http://127.0.0.1:11434/v1", models: [.init(id: "qwen3:8b"), .init(id: "llama3.2:3b")],
                                      status: "ready", available: true, message: "Ready.")
        let lmstudio = AIProviderStatus(kind: "lmstudio", label: "LM Studio", group: "local", installed: false, running: false,
                                        baseURL: "http://127.0.0.1:1234/v1", status: "not_installed", message: "LM Studio isn't installed.",
                                        fix: "Install LM Studio, load a model, then start its local server.",
                                        installURL: "https://lmstudio.ai")
        let keyed = ["anthropic_api", "openai_api", "gemini_api", "openrouter_api"].map {
            $0 == "openai_api"
                ? AIProviderStatus(kind: $0, label: $0, group: "api_key", keyConfigured: true, status: "ready", available: true, message: "Ready.")
                : AIProviderStatus(kind: $0, label: $0, group: "api_key", status: "needs_key", message: "Add your API key to use this.")
        }
        let other = AIProviderStatus(kind: "openai_compatible", label: "Other", group: "api_key", status: "needs_url", message: "Add an address.")
        var tiers: [String: RouterTierPublic] = [:]
        for (tier, model) in [("light", "haiku"), ("normal", "sonnet"), ("hard", "opus"), ("very_hard_frontend", "opus")] {
            tiers[tier] = RouterTierPublic(provider: "claude_cli", model: model, resolved: RouterResolved(provider: "claude_cli", model: model))
        }
        tiers["light"] = RouterTierPublic(provider: "ollama", model: "llama3.2:3b", resolved: RouterResolved(provider: "ollama", model: "llama3.2:3b"))
        store.router = RouterPublic(enabled: true, tiers: tiers, providers: [claude, codex, ollama, lmstudio] + keyed + [other],
                                    recommended: RouterRecommendation(provider: "claude_cli", reason: "Claude Code is installed and signed in."))
        SettingsView.startCategory = .intelligence
        PairIPhoneCard.preview = try? JSONDecoder().decode(BroBuddyAPIClient.PairingCodeResponse.self, from: Data(
            #"{"code":"428613","expires_at":\#(Date().timeIntervalSince1970 + 540),"pairing_uri":"jarvis://pair?host=192.168.1.20&port=20129&code=428613"}"#.utf8))
    }

    static let sampleConversation: [HUDFeedItem] = [
        HUDFeedItem(kind: .userCommand, title: "You", detail: "What's on my screen right now? Then remind me what I still have to ship today."),
        HUDFeedItem(kind: .toolCall, title: "TOOL // SCREEN_CAPTURE", detail: "{\"display\":\"main\"}"),
        HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: """
        You're in **Xcode** with `BuddyShellView.swift` open, and the build just finished.

        ### Still to ship today
        - Snapshot the new Home screen
        - Send build 16 notes to App Review
        - Reply to Linh about the *Saturday* plan

        Want me to run the tests?
        ```bash
        swift test --parallel
        ```
        """),
        HUDFeedItem(kind: .userCommand, title: "You", detail: "Yes please, and tell me when it's green."),
    ]

    static let documentConversation: [HUDFeedItem] = [
        HUDFeedItem(kind: .userCommand, title: "You", detail: "What's the main argument? 📎 [Biology essay.pdf]"),
        HUDFeedItem(kind: .systemStatus, title: DocumentCard.feedTitle, detail: "Biology essay.pdf",
                    hudPayload: #"{"type":"document_reading","status":"reading","name":"Biology essay.pdf","kind":"pdf","pages":12,"paginated":true,"chars":31877}"#),
        HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: """
        The essay argues that **coral reefs recover faster when fishing is limited nearby** (p. 2).

        - Reefs in protected zones regrew about twice as fast after bleaching (p. 5)
        - Parrotfish keep algae down so young coral can settle (p. 7)
        - The conclusion asks for more no-fishing zones near schools' field-trip sites (p. 11)
        """),
    ]

    static let documentConversationVI: [HUDFeedItem] = [
        HUDFeedItem(kind: .userCommand, title: "You", detail: "Luận điểm chính là gì? 📎 [Bài luận Sinh học.pdf]"),
        HUDFeedItem(kind: .systemStatus, title: DocumentCard.feedTitle, detail: "Bài luận Sinh học.pdf",
                    hudPayload: #"{"type":"document_reading","status":"reading","name":"Bài luận Sinh học.pdf","kind":"pdf","pages":12,"paginated":true,"chars":31877}"#),
        HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: """
        Bài luận cho rằng **rạn san hô phục hồi nhanh hơn khi hạn chế đánh bắt cá gần đó** (tr. 2).

        - San hô trong khu bảo tồn mọc lại nhanh gấp đôi sau khi bị tẩy trắng (tr. 5)
        - Cá vẹt ăn bớt tảo nên san hô non có chỗ bám (tr. 7)
        - Phần kết đề xuất thêm khu cấm đánh bắt gần nơi học sinh đi thực tế (tr. 11)
        """),
    ]

    static let sampleApproval = SecurityApprovalRequest(
        requestId: "demo-approval-1", toolName: "execute_shell",
        toolArgsSummary: #"{"command":"swift test --parallel"}"#, severity: .medium,
        reason: "Running terminal commands needs your approval", matchedRule: "shell")

    @MainActor
    static var poseSheet: some View {
        ZStack {
            BuddySkyBackground()
            VStack(spacing: 18) {
                HStack(spacing: 18) {
                    ForEach(BuddyPose.allCases, id: \.self) { pose in
                        VStack(spacing: 6) {
                            BuddyMascot(pose: pose, size: 120, animated: false)
                            Text(pose.rawValue).font(Buddy.mono(11)).foregroundStyle(Buddy.inkSoft)
                        }
                    }
                }
                HStack(spacing: 30) {
                    BuddyMascot(pose: .normal, size: 260, listening: true, animated: false)
                    BuddyMascot(pose: .success, size: 200, animated: false)
                    VStack(spacing: 10) {
                        BuddyMascot(pose: .normal, size: 28, animated: false)
                        BuddyMascot(pose: .normal, size: 40, animated: false)
                    }
                }
            }
        }
    }
}
#endif
