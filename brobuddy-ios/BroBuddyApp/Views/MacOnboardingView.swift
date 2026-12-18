#if os(macOS)
import SwiftUI

/// First run on the Mac: a try-before-setup demo, then language → name → AI (with a real "say hi")
/// → permissions → voice → shortcuts → done. No account step: the desktop app is fully local.
/// Progress is saved after every step (`SetupProgress`), so quitting, restarting or updating
/// resumes at the first unfinished step. (The iPhone keeps `OnboardingView`.)
struct MacOnboardingView: View {
    var settings: ServerConnectionSettings
    @ObservedObject var language: LanguageManager
    var onComplete: () -> Void

    typealias Step = SetupStep

    @State var step: Step
    @State private var progress: SetupProgress
    @State private var showDemo: Bool
    @State private var hi: RouterTestResult?
    @State private var sayingHi = false
    @StateObject private var voice = VoiceModelDownload.shared
    @ObservedObject private var shortcuts = DesktopShortcuts.shared
    @State private var name = UserDefaults.standard.string(forKey: ProfilePreferences.userNameKey) ?? ""
    @State private var address = UserDefaults.standard.string(forKey: ProfilePreferences.addressChoiceKey) ?? "Name only"
    @StateObject private var permissions: OnboardingPermissionService
    @ObservedObject private var ai = AIProviderStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `step` pins a screen (snapshots); nil resumes from saved progress. `demo` forces the demo on or off.
    init(settings: ServerConnectionSettings, language: LanguageManager, onComplete: @escaping () -> Void,
         step: Step? = nil, demo: Bool? = nil, progress: SetupProgress? = nil, sayHi: RouterTestResult? = nil,
         permissionSeed: [String: String]? = nil) {
        self.settings = settings
        self.language = language
        self.onComplete = onComplete
        let saved = progress ?? SetupProgress.load()
        _progress = State(initialValue: saved)
        _step = State(initialValue: step ?? saved.resumeStep)
        _showDemo = State(initialValue: demo ?? (step == nil && !saved.demoSeen))
        _hi = State(initialValue: sayHi)
        let service = OnboardingPermissionService()
        #if DEBUG
        if let permissionSeed { service.seed(permissionSeed) }
        #endif
        _permissions = StateObject(wrappedValue: service)
    }

    private var vi: Bool { language.isVietnamese }
    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.38, dampingFraction: 0.85) }

    var body: some View {
        if showDemo {
            BuddyDemoView(vi: vi) {
                progress.demoSeen = true
                persist()
                withAnimation(motion) { showDemo = false }
            }
        } else {
            setup
        }
    }

    private var setup: some View {
        VStack(spacing: 0) {
            topBar.padding(.horizontal, 32).padding(.top, 22)
            GeometryReader { viewport in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    Group {
                        switch step {
                        case .language: languageStep
                        case .name: nameStep
                        case .ai: VStack(alignment: .leading, spacing: 16) {
                            sayHiCard
                            AIProviderPicker(settings: settings, vi: vi, compact: true)
                        }
                        case .permissions: permissionStep
                        case .voice: voiceStep
                        case .shortcuts: shortcutsStep
                        case .done: doneStep
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .buddySurface(radius: Buddy.radiusLarge)
                }
                .id(step)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                .padding(.horizontal, 32).padding(.vertical, 18)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
                // Short steps sit in the middle instead of hugging the top.
                .frame(minHeight: viewport.size.height)
            }
            }
            bottomBar.padding(.horizontal, 32).padding(.bottom, 20).padding(.top, 12)
                .background(Buddy.surface.opacity(0.55))
                .overlay(alignment: .top) { Rectangle().fill(Buddy.line).frame(height: 1) }
                // Content scrolling under the footer fades out instead of being cut mid-card.
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Buddy.canvasBottom.opacity(0), Buddy.canvasBottom.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 28).offset(y: -28).allowsHitTesting(false).accessibilityHidden(true)
                }
        }
        .background(BuddySkyBackground())
        .foregroundStyle(Buddy.ink)
        .tint(Buddy.accent)
        .toggleStyle(BuddySwitchStyle())
        .task {
            if vi && ["Sir", "Ma'am"].contains(address) { address = "Name only" }
            guard !ai.frozen else { return } // snapshots: no system permission checks
            await recheckPermissions()
            progress.voiceReady(WhisperEngine.isInstalled)
            persist()
        }
        .onChange(of: scenePhase) { phase in
            // macOS can revoke access while BroBuddy is in the background: check again on return.
            if phase == .active && !ai.frozen { Task { await recheckPermissions() } }
        }
        .onChange(of: ai.router?.chosenKind) { kind in
            guard !ai.frozen else { return }
            progress.aiChanged(to: kind)
            if progress.aiTestedProvider == nil { hi = nil }
            persist()
        }
        .onChange(of: voice.installed) { done in
            if done { progress.voiceReady(true); persist() }
        }
        .onChange(of: language.appLanguage) { _ in address = "Name only" }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            BuddyLogo(size: 30)
            Text("BroBuddy").font(Buddy.display(18)).foregroundStyle(Buddy.ink)
            Spacer()
            SetupProgressStrip(current: step, completed: progress.completed, vi: vi)
                .animation(motion, value: step)
        }
    }

    private var pose: BuddyPose {
        switch step {
        case .language: return .normal
        case .name: return .typing
        case .ai: return .working
        case .permissions: return .coffee
        case .voice: return .normal
        case .shortcuts: return .typing
        case .done: return .success
        }
    }

    private var title: String {
        switch step {
        case .language: return t("Hi! I'm BroBuddy.", "Chào! Đây là BroBuddy.")
        case .name: return t("What should I call you?", "Gọi bạn là gì đây?")
        case .ai: return t("Pick a brain for me", "Chọn bộ não cho BroBuddy")
        case .permissions: return t("What can I help with?", "BroBuddy được phép giúp gì?")
        case .voice: return t("Want to talk to me?", "Muốn nói chuyện bằng giọng?")
        case .shortcuts: return t("Your magic keys", "Phím tắt thần kỳ")
        case .done: return t("All set, \(cleanName.isEmpty ? "friend" : cleanName)!", "Xong rồi, \(cleanName.isEmpty ? "bạn ơi" : cleanName)!")
        }
    }

    private var subtitle: String {
        switch step {
        case .language: return t("I live on this Mac. No account, no sign-in. Which language do you like?",
                                  "BroBuddy sống ngay trên máy Mac này. Không tài khoản, không đăng nhập. Bạn thích nói tiếng nào?")
        case .name: return t("I'll use it every time I greet you.", "Tên này dùng mỗi lần chào bạn.")
        case .ai: return t("I can think with AI you already have. Pick one, or let me choose. You can change it any time in Settings → AI.",
                            "BroBuddy có thể nghĩ bằng AI bạn đã có. Chọn một cái, hoặc để BroBuddy tự chọn. Đổi lúc nào cũng được trong Cài đặt → AI.")
        case .permissions: return t("Every permission is optional. Anything risky still waits for your OK.",
                                     "Quyền nào cũng tùy bạn. Việc gì nhạy cảm vẫn chờ bạn đồng ý.")
        case .voice: return t("I can understand your voice right on this Mac. Nothing you say leaves it.",
                              "BroBuddy hiểu giọng bạn ngay trên máy Mac này. Lời bạn nói không rời khỏi máy.")
        case .shortcuts: return t("Press these from any app. You can change them later in Settings → General.",
                                  "Bấm các phím này ở bất kỳ ứng dụng nào. Đổi sau trong Cài đặt → Chung.")
        case .done: return t("Talk to me any time. Want me on your phone too? Pair your iPhone in Settings → Connection.",
                              "Cứ nói chuyện bất cứ lúc nào. Muốn có BroBuddy trên điện thoại nữa? Ghép iPhone trong Cài đặt → Kết nối.")
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 6) {
            BuddyMascot(pose: pose, size: step == .ai ? 112 : 150)
            BuddySpeechBubble(tail: .leading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(Buddy.display(26)).foregroundStyle(Buddy.ink).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(Buddy.text(14)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
            Spacer(minLength: 0)
        }
    }

    private var canContinue: Bool {
        switch step {
        case .name: return OnboardingState.validName(name)
        default: return true
        }
    }

    private var bottomBar: some View {
        HStack {
            if step != .language {
                Button(t("Back", "Quay lại")) { go(-1) }.buttonStyle(BuddySoftButtonStyle())
            }
            Spacer()
            if (step == .ai && ai.router?.chosenKind == nil) || (step == .voice && !voice.installed) {
                Button(step == .voice ? t("Maybe later", "Để sau") : t("Decide later", "Để sau")) {
                    if step == .voice { progress.voiceSkipped = true; progress.complete(.voice); persist() }
                    go(1)
                }.buttonStyle(.plain).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.inkSoft)
                    .padding(.trailing, 8)
            }
            Button(step == .done ? t("Start chatting", "Bắt đầu trò chuyện") : t("Continue", "Tiếp tục")) { next() }
                .buttonStyle(BuddySoftButtonStyle(prominent: true))
                .disabled(!canContinue)
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Steps

    private var languageStep: some View {
        HStack(spacing: 14) {
            languageCard("en", "Hello!", "English")
            languageCard("vi", "Xin chào!", "Tiếng Việt")
        }
    }

    private func languageCard(_ code: String, _ hello: String, _ label: String) -> some View {
        let on = language.appLanguage == code
        return Button { language.setLanguage(code) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(code.uppercased()).font(Buddy.mono(11, .bold)).foregroundStyle(on ? .white : Buddy.accentInk)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(on ? Buddy.accentStrong : Buddy.accentSoft))
                    Spacer()
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(on ? Buddy.accent : Buddy.line)
                }
                Text(hello).font(Buddy.display(24)).foregroundStyle(Buddy.ink)
                Text(label).font(Buddy.text(13)).foregroundStyle(Buddy.inkSoft)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).fill(on ? Buddy.accentSoft : Buddy.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous)
                .strokeBorder(on ? Buddy.accent.opacity(0.7) : Buddy.line, lineWidth: on ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous))
        }
        .buttonStyle(BuddyPressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private var addressOptions: [(String, String)] {
        vi ? [("Name only", "Chỉ tên"), ("Anh", "Anh"), ("Chị", "Chị"), ("Bạn", "Bạn")]
           : [("Name only", "Just my name"), ("Sir", "Sir"), ("Ma'am", "Ma'am")]
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var greetingPreview: String {
        guard OnboardingState.validName(name) else { return "" }
        if vi {
            let prefix = ["Anh", "Chị", "Bạn"].contains(address) ? address : ""
            return ProfilePreferences.vietnameseAddress(name: cleanName, prefix: prefix).map { "Chào \($0)!" } ?? ""
        }
        return "Hey \(["Sir", "Ma'am"].contains(address) ? address : cleanName)!"
    }

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField(t("Your name", "Tên của bạn"), text: $name)
                .textFieldStyle(BuddyFieldStyle())
                .font(Buddy.text(16))
                .frame(maxWidth: 360)
                .onSubmit(next)
                .accessibilityLabel(t("Your name", "Tên của bạn"))
            if !name.isEmpty && !OnboardingState.validName(name) {
                Text(t("Use letters, spaces, apostrophes or hyphens (up to 28 characters).",
                       "Dùng chữ cái, dấu cách, dấu nháy hoặc gạch nối (tối đa 28 ký tự)."))
                    .font(Buddy.text(12)).foregroundStyle(Buddy.coral)
            }
            Text(t("How should I address you?", "Xưng hô với bạn thế nào?")).font(Buddy.text(13, .semibold))
            BuddyTabBar(selection: $address, items: addressOptions.map { ($0.0, $0.1, nil) }, compact: true)
            if !greetingPreview.isEmpty {
                HStack(spacing: 8) {
                    BuddyMascot(pose: .normal, size: 26, animated: false, portrait: true)
                    Text(greetingPreview).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.accentInk)
                }
            }
        }
    }

    private func icon(_ id: String) -> String {
        switch id {
        case "microphone": return "mic.fill"
        case "speech": return "waveform"
        case "accessibility": return "hand.point.up.left.fill"
        case "screen": return "macwindow"
        case "notifications": return "bell.fill"
        case "calendar": return "calendar"
        case "reminders": return "checklist"
        default: return "lock.fill"
        }
    }

    private var granted: [String: Bool] { SetupProgress.granted(permissions.statuses) }

    /// What each must-have is for, said specifically.
    private func needFor(_ id: String) -> String? {
        switch id {
        case "accessibility": return t("needed to click for you", "cần để bấm giúp bạn")
        case "screen": return t("needed to see your screen", "cần để nhìn màn hình")
        default: return nil
        }
    }

    /// Only what is still missing gets a button; granted ones fold into one happy line.
    /// "Allow" while macOS can still ask; "Open Settings" once it has asked (it never asks twice).
    private var permissionStep: some View {
        let all = OnboardingPermissionService.list(vi: vi)
        let allowed = all.filter { granted[$0.id] == true }
        let missing = all.filter { granted[$0.id] != true }
        return VStack(alignment: .leading, spacing: 10) {
            if !allowed.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Buddy.mint)
                    Text(t("Already allowed: ", "Đã cho phép: ") + allowed.map(\.title).joined(separator: ", "))
                        .font(Buddy.text(12.5, .semibold)).foregroundStyle(Buddy.ink)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Buddy.mint.opacity(0.14)))
            }
            if missing.isEmpty {
                Text(t("Everything is allowed. Nothing more to ask!", "Đã cho phép hết. Không cần hỏi thêm!"))
                    .font(Buddy.text(13.5, .semibold))
            }
            ForEach(missing, id: \.id) { item in
                let raw = permissions.statuses[item.id]
                let access = OnboardingPermissionService.access(raw)
                HStack(spacing: 12) {
                    BuddyIconBadge(icon: icon(item.id), tint: Buddy.accent, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.title).font(Buddy.text(13.5, .bold))
                            if let need = needFor(item.id) {
                                Text(need).font(Buddy.text(10.5, .bold)).foregroundStyle(Buddy.accentInk)
                                    .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Buddy.accentSoft))
                            }
                        }
                        Text(item.reason).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    permissionStatus(raw)
                    VStack(alignment: .trailing, spacing: 3) {
                        Button(access == .off ? t("Open Settings", "Mở Cài đặt") : t("Allow", "Cho phép")) {
                            Task { await permissions.grant(item.id, settings: settings); await recheckPermissions() }
                        }
                        .buttonStyle(BuddySoftButtonStyle())
                        .accessibilityLabel(access == .off ? t("Open Settings for \(item.title)", "Mở Cài đặt cho \(item.title)")
                                                           : t("Allow \(item.title)", "Cho phép \(item.title)"))
                        if access == .off {
                            Text(t("macOS already asked", "macOS đã hỏi rồi")).font(Buddy.text(10.5)).foregroundStyle(Buddy.inkSoft)
                        }
                    }
                    .frame(minWidth: 118, alignment: .trailing)
                }
                .padding(.vertical, 4)
            }
            if missing.contains(where: { OnboardingPermissionService.access(permissions.statuses[$0.id]) == .off }) {
                Label(t("macOS asks only once. If you said no before, the switch is in System Settings → Privacy & Security.",
                        "macOS chỉ hỏi một lần. Nếu trước đó bạn đã từ chối, công tắc nằm trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật."),
                      systemImage: "info.circle")
                    .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            if let path = permissions.server.status?.grantPath, missing.contains(where: { ["accessibility", "screen"].contains($0.id) }) {
                Text(t("For Accessibility and Screen Recording, turn on the BroBuddy helper: \(path)",
                       "Với Trợ năng và Ghi màn hình, hãy bật trình trợ giúp của BroBuddy: \(path)"))
                    .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft).textSelection(.enabled)
                HStack {
                    Button(t("Show helper in Finder", "Hiện trình trợ giúp trong Finder")) { permissions.server.revealProcess() }
                    if permissions.server.canRestartServer {
                        Button(t("Restart helper after allowing", "Khởi động lại trình trợ giúp sau khi cho phép")) { permissions.server.restartServer() }
                    }
                }
                .buttonStyle(BuddySoftButtonStyle())
            }
        }
    }

    /// Status chip: an icon plus words, ink text on a light tint so it passes AA in both themes.
    private func permissionStatus(_ raw: String?) -> some View {
        let access = OnboardingPermissionService.access(raw)
        let (icon, tint): (String, Color) = {
            switch access {
            case .granted: return ("checkmark.circle.fill", Buddy.mint)
            case .off: return ("xmark.circle.fill", Buddy.coral)
            case .notAsked: return ("circle.dashed", Buddy.sun)
            case .checking: return ("hourglass", Buddy.inkSoft)
            }
        }()
        return HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
            Text(OnboardingPermissionService.statusText(raw, vi: vi)).font(Buddy.text(11.5, .semibold)).foregroundStyle(Buddy.ink)
        }
        .padding(.horizontal, 9).frame(height: 24)
        .background(Capsule().fill(tint.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }

    // MARK: Say hi (AI step)

    private var sayHiCard: some View {
        // Tiers can be split between providers: say hi to the main one (never a disabled, faded button).
        let kind = ai.router.flatMap { $0.chosenKind ?? AIProviderPicker.primary($0) }
        let name = kind == "auto" ? t("Your AI", "AI của bạn") : kind.map { ProviderCopy.name($0, vi: vi) } ?? t("Your AI", "AI của bạn")
        return HStack(alignment: .center, spacing: 12) {
            BuddyMascot(pose: hi?.success == true ? .success : .normal, size: 54, animated: false, portrait: true)
            VStack(alignment: .leading, spacing: 4) {
                if let hi, hi.success {
                    let reply = hi.reply ?? t("Hi!", "Chào!")
                    Text("“\(reply)”").font(Buddy.display(17)).foregroundStyle(Buddy.ink)
                    let secs = Phase4.number((hi.latencyMs ?? 0) / 1000, digits: 1, vi: vi)
                    Text(t("\(name) said hi in \(secs) s. Your brain works!",
                           "\(name) đã chào sau \(secs) giây. Bộ não chạy ngon!"))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.mint)
                } else if let hi {
                    Text(t("No hello yet", "Chưa chào được")).font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.coral)
                    let failure = ProviderCopy.failure(hi, kind: hi.provider ?? kind ?? "", vi: vi)
                    Text(.init([failure.problem, failure.fix].compactMap { $0 }.joined(separator: " ")))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(t("Let's make sure it really answers", "Thử xem AI có trả lời thật không")).font(Buddy.text(13.5, .bold))
                    Text(kind == nil ? t("Pick a brain above, then say hi.", "Chọn bộ não ở trên rồi chào thử.")
                                     : t("I'll send one tiny message to \(name).", "BroBuddy sẽ gửi một tin nhắn nhỏ tới \(name)."))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                }
            }
            Spacer()
            Button {
                Task { await sayHi(kind ?? "auto") }
            } label: {
                HStack(spacing: 6) {
                    if sayingHi { ProgressView().controlSize(.mini) }
                    Text(hi?.success == true ? t("Say hi again", "Chào lại lần nữa") : t("Say hi 👋", "Chào thử 👋"))
                }
            }
            .buttonStyle(BuddySoftButtonStyle(prominent: hi?.success != true))
            .disabled(kind == nil || sayingHi)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous)
            .fill(hi?.success == true ? Buddy.mint.opacity(0.1) : Buddy.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }

    private func sayHi(_ kind: String) async {
        guard !ai.frozen else { return }
        sayingHi = true; defer { sayingHi = false }
        do { hi = try await LocalServerRedirectBlocker.client.sayHi(kind, using: settings) }
        catch { hi = RouterTestResult(success: false, error: Phase4.message(error, vi: vi)) }
        if hi?.success == true { progress.aiAnswered(kind); persist() }
    }

    // MARK: Voice

    private var voiceStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                BuddyIconBadge(icon: "waveform", tint: voice.installed ? Buddy.mint : Buddy.accent, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Offline speech model", "Mô hình giọng nói ngoại tuyến")).font(Buddy.text(14, .bold))
                    Text(t("\(WhisperEngine.modelSizeDescription), downloaded once. Checked with a fingerprint (SHA-256) before use.",
                           "\(WhisperEngine.modelSizeDescription), tải một lần. Được kiểm tra dấu vân tay (SHA-256) trước khi dùng."))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                }
                Spacer()
                if voice.installed {
                    Label(t("Ready", "Sẵn sàng"), systemImage: "checkmark.seal.fill").font(Buddy.text(12.5, .bold)).foregroundStyle(Buddy.mint)
                } else if !voice.running {
                    Button(voice.resumeBytes > 0 ? t("Resume download", "Tải tiếp") : t("Download", "Tải về")) { voice.start() }
                        .buttonStyle(BuddySoftButtonStyle(prominent: true))
                }
            }
            if voice.running || (!voice.installed && voice.resumeBytes > 0) {
                BuddyProgressBar(fraction: voice.fraction, indeterminate: voice.running && voice.total == nil).frame(height: 8)
                Text(voice.caption(vi: vi)).font(Buddy.mono(11.5)).foregroundStyle(Buddy.inkSoft)
            }
            if voice.failed {
                Text(t("The download stopped. Press Resume: it continues where it left off.",
                       "Tải bị dừng. Bấm Tải tiếp: sẽ tiếp tục từ chỗ dừng."))
                    .font(Buddy.text(12)).foregroundStyle(Buddy.coral)
            }
            Text(t("Keeps downloading while you continue. Quit any time: next time I pick up right where we stopped.",
                   "Vẫn tải tiếp khi bạn sang bước sau. Thoát lúc nào cũng được: lần sau BroBuddy tải tiếp đúng chỗ dừng."))
                .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint)
        }
    }

    // MARK: Shortcuts

    private var shortcutsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ShortcutAction.allCases, id: \.self) { action in
                let combo = shortcuts.binding(action)
                let clash = shortcuts.unavailable.contains(action)
                HStack(spacing: 12) {
                    BuddyIconBadge(icon: action.icon, tint: clash ? Buddy.sun : Buddy.accent, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title(vi: vi)).font(Buddy.text(13.5, .bold))
                        Text(clash ? t("Another app uses these keys. Pick new ones in Settings → General.",
                                       "Ứng dụng khác đang dùng phím này. Chọn phím mới trong Cài đặt → Chung.")
                                   : action.detail(vi: vi))
                            .font(Buddy.text(12)).foregroundStyle(clash ? Buddy.sun : Buddy.inkSoft)
                    }
                    Spacer()
                    KeyCaps(combo: combo)
                }
                .padding(.vertical, 3)
            }
        }
    }

    private var doneStep: some View {
        let kind = ai.router?.chosenKind
        let brain = kind == "auto" ? t("whichever AI is best right then", "AI tốt nhất lúc đó")
                                   : kind.map { ProviderCopy.name($0, vi: vi) } ?? t("not picked yet", "chưa chọn")
        return VStack(alignment: .leading, spacing: 10) {
            summary("sparkles", t("Brain", "Bộ não"), brain)
            summary("person.fill", t("Name", "Tên"), cleanName)
            summary("globe", t("Language", "Ngôn ngữ"), vi ? "Tiếng Việt" : "English")
            summary("waveform", t("Voice", "Giọng nói"), voice.installed ? t("Ready", "Sẵn sàng") : t("Later, in Settings → Voice", "Để sau, trong Cài đặt → Giọng nói"))
            summary("lock.shield.fill", t("Privacy", "Riêng tư"), t("Everything stays on this Mac.", "Mọi thứ ở lại trên máy này."))
        }
    }

    private func summary(_ icon: String, _ label: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            BuddyIconBadge(icon: icon, tint: Buddy.accent, size: 30)
            Text(label).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.inkSoft).frame(width: 90, alignment: .leading)
            Text(value).font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.ink)
        }
    }

    // MARK: Navigation

    private func go(_ delta: Int) {
        guard SetupStep.allCases.indices.contains(step.index + delta) else { return }
        let s = SetupStep.allCases[step.index + delta]
        withAnimation(motion) { step = s }
    }

    private func next() {
        switch step {
        case .name:
            guard OnboardingState.validName(name) else { return }
            saveProfile()
            progress.complete(.name)
        case .permissions:
            // Counts only once the must-haves are on; resume comes back here otherwise.
            if SetupProgress.requiredPermissions.allSatisfy({ granted[$0] == true }) { progress.complete(.permissions) }
        case .ai:
            progress.complete(.ai) // no-op until a real "say hi" answered
        case .done:
            progress.complete(.done)
            persist()
            UserDefaults.standard.set(true, forKey: "jarvis.honorificOnboarded")
            UserDefaults.standard.set(true, forKey: "jarvis.onboardingCompleted")
            onComplete()
            return
        default:
            progress.complete(step)
        }
        persist()
        go(1)
    }

    private func persist() {
        guard !ai.frozen else { return } // snapshots never write the user's progress
        progress.save()
    }

    /// Live TCC re-check: a revoked must-have reopens the permissions step.
    private func recheckPermissions() async {
        await permissions.refresh(settings: settings)
        progress.recheck(granted: granted)
        persist()
    }

    /// Saved on this Mac first, then synced to the local server's profile (an offline server never blocks setup).
    private func saveProfile() {
        let d = UserDefaults.standard
        let draft = ProfilePreferences.draft(
            name: name, isVietnamese: vi, addressChoice: address,
            pronouns: ProfilePreferences.pickerPronounLabel(d.string(forKey: ProfilePreferences.pronounsKey)),
            existingHonorific: d.string(forKey: ProfilePreferences.honorificKey),
            existingViPrefix: d.string(forKey: ProfilePreferences.viAddressPrefixKey))
        ProfilePreferences.store(draft, addressChoice: address, defaults: d)
        d.set(true, forKey: ProfilePreferences.pendingSyncKey)
        d.set(vi, forKey: ProfilePreferences.pendingSyncVietnameseKey)
        Task { await ProfilePreferences.syncPendingIfNeeded(settings: settings, defaults: d) }
    }
}

/// Friendly step names across the top of setup: done ones get a check, the current one glows.
struct SetupProgressStrip: View {
    let current: SetupStep
    let completed: Set<SetupStep>
    let vi: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SetupStep.allCases, id: \.self) { s in
                let done = completed.contains(s) && s != current
                let on = s == current
                HStack(spacing: 4) {
                    Image(systemName: done ? "checkmark" : s.icon).font(.system(size: 9.5, weight: .black))
                        .foregroundStyle(on ? Color.white : done ? Buddy.mint : Buddy.inkFaint)
                    Text(s.title(vi: vi)).font(Buddy.text(11.5, .semibold)).lineLimit(1).fixedSize()
                }
                .foregroundStyle(on ? Color.white : done ? Buddy.ink : Buddy.inkSoft)
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(on ? Buddy.accentStrong : done ? Buddy.mint.opacity(0.14) : Buddy.surface.opacity(0.7)))
                .overlay(Capsule().strokeBorder(on || done ? .clear : Buddy.line, lineWidth: 1))
                .help(s.title(vi: vi))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(vi ? "Bước \(current.index + 1)/\(SetupStep.allCases.count): \(current.title(vi: true)). Đã xong \(completed.subtracting([.done]).count)."
                               : "Step \(current.index + 1) of \(SetupStep.allCases.count): \(current.title(vi: false)). \(completed.subtracting([.done]).count) done.")
    }
}

/// The voice model download, shared so it keeps going while the user moves between steps.
@MainActor
final class VoiceModelDownload: ObservableObject {
    static let shared = VoiceModelDownload()
    @Published private(set) var running = false
    @Published private(set) var failed = false
    @Published private(set) var done: Int64 = 0
    @Published private(set) var total: Int64?
    @Published private(set) var installed = WhisperEngine.isInstalled
    @Published private(set) var resumeBytes: Int64 = WhisperEngine.partialBytes

    var fraction: Double { total.map { $0 > 0 ? Double(done) / Double($0) : 0 } ?? 0 }

    func caption(vi: Bool) -> String {
        // Binary units, like the "492 MB" on the card.
        let f = { (n: Int64) in Phase4.bytes(n, vi: vi, binary: true) }
        let have = running ? done : resumeBytes
        if let total, total > 0 {
            let pct = Int((Double(have) / Double(total) * 100).rounded())
            return vi ? "\(f(have)) / \(f(total)) · \(pct)%" : "\(f(have)) of \(f(total)) · \(pct)%"
        }
        return vi ? "Đã có \(f(have))" : "\(f(have)) so far"
    }

    func start() {
        guard !running, !installed else { return }
        running = true; failed = false
        Task {
            let ok = await WhisperEngine.downloadModel { done, total in
                Task { @MainActor in self.done = done; self.total = total }
            }
            running = false
            installed = ok || WhisperEngine.isInstalled
            failed = !installed
            resumeBytes = WhisperEngine.partialBytes
        }
    }

    #if DEBUG
    func snapshot(done: Int64, total: Int64?, running: Bool, installed: Bool = false) {
        self.done = done; self.total = total; self.running = running; self.installed = installed; resumeBytes = done
    }
    #endif
}
#endif
