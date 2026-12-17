#if os(macOS)
import SwiftUI

/// First run on the Mac: language → name → pick your AI → permissions → done. No account step:
/// the desktop app is fully local. (The iPhone keeps `OnboardingView`.)
struct MacOnboardingView: View {
    var settings: ServerConnectionSettings
    @ObservedObject var language: LanguageManager
    var onComplete: () -> Void

    enum Step: Int, CaseIterable { case language, name, ai, permissions, done }

    @State var step: Step = .language
    @State private var name = UserDefaults.standard.string(forKey: ProfilePreferences.userNameKey) ?? ""
    @State private var address = UserDefaults.standard.string(forKey: ProfilePreferences.addressChoiceKey) ?? "Name only"
    @StateObject private var permissions = OnboardingPermissionService()
    @ObservedObject private var ai = AIProviderStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var vi: Bool { language.isVietnamese }
    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.38, dampingFraction: 0.85) }

    var body: some View {
        VStack(spacing: 0) {
            topBar.padding(.horizontal, 32).padding(.top, 22)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    Group {
                        switch step {
                        case .language: languageStep
                        case .name: nameStep
                        case .ai: AIProviderPicker(settings: settings, vi: vi, compact: true)
                        case .permissions: permissionStep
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
            }
            bottomBar.padding(.horizontal, 32).padding(.bottom, 20).padding(.top, 12)
                .background(Buddy.surface.opacity(0.55))
                .overlay(alignment: .top) { Rectangle().fill(Buddy.line).frame(height: 1) }
        }
        .background(BuddySkyBackground())
        .foregroundStyle(Buddy.ink)
        .tint(Buddy.accent)
        .toggleStyle(BuddySwitchStyle())
        .task {
            if vi && ["Sir", "Ma'am"].contains(address) { address = "Name only" }
            guard !ai.frozen else { return } // snapshots: no system permission checks
            await permissions.refresh(settings: settings)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active && !ai.frozen { Task { await permissions.refresh(settings: settings) } }
        }
        .onChange(of: language.appLanguage) { _ in address = "Name only" }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            BuddyLogo(size: 30)
            Text("BroBuddy").font(Buddy.display(18)).foregroundStyle(Buddy.ink)
            Spacer()
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule().fill(s.rawValue <= step.rawValue ? Buddy.accent : Buddy.inkFaint.opacity(0.35))
                        .frame(width: s == step ? 26 : 8, height: 8)
                }
            }
            .animation(motion, value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("Step \(step.rawValue + 1) of \(Step.allCases.count)", "Bước \(step.rawValue + 1)/\(Step.allCases.count)"))
        }
    }

    private var pose: BuddyPose {
        switch step {
        case .language: return .normal
        case .name: return .typing
        case .ai: return .working
        case .permissions: return .coffee
        case .done: return .success
        }
    }

    private var title: String {
        switch step {
        case .language: return t("Hi! I'm BroBuddy.", "Chào! Mình là BroBuddy.")
        case .name: return t("What should I call you?", "Mình gọi bạn là gì nhé?")
        case .ai: return t("Pick a brain for me", "Chọn bộ não cho mình nhé")
        case .permissions: return t("What can I help with?", "Mình được giúp những gì?")
        case .done: return t("All set, \(cleanName.isEmpty ? "friend" : cleanName)!", "Xong rồi, \(cleanName.isEmpty ? "bạn ơi" : cleanName)!")
        }
    }

    private var subtitle: String {
        switch step {
        case .language: return t("I live on this Mac. No account, no sign-in. Which language do you like?",
                                  "Mình sống ngay trên máy Mac này. Không tài khoản, không đăng nhập. Bạn thích nói tiếng nào?")
        case .name: return t("I'll use it every time I greet you.", "Mình sẽ dùng tên này mỗi lần chào bạn.")
        case .ai: return t("I can think with AI you already have. Pick one, or let me choose. You can change it any time in Settings → AI.",
                            "Mình có thể nghĩ bằng AI bạn đã có. Chọn một cái, hoặc để mình tự chọn. Đổi lúc nào cũng được trong Cài đặt → AI.")
        case .permissions: return t("Every permission is optional. Anything risky still waits for your OK.",
                                     "Quyền nào cũng tuỳ bạn. Việc gì nhạy cảm vẫn chờ bạn đồng ý.")
        case .done: return t("Talk to me any time. Want me on your phone too? Pair your iPhone in Settings → Connection.",
                              "Cứ nói chuyện với mình bất cứ lúc nào. Muốn mình trên điện thoại nữa? Ghép iPhone trong Cài đặt → Kết nối.")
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
            if step == .ai && ai.router?.chosenKind == nil {
                Button(t("Decide later", "Để sau")) { go(1) }.buttonStyle(.plain).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.inkSoft)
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
            Text(t("How should I address you?", "Mình xưng hô với bạn thế nào?")).font(Buddy.text(13, .semibold))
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

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(OnboardingPermissionService.permissions, id: \.id) { item in
                let status = permissions.statuses[item.id] ?? t("Checking…", "Đang kiểm tra…")
                let granted = status.lowercased().hasPrefix("granted") || status.lowercased().hasPrefix("authorized")
                HStack(spacing: 12) {
                    BuddyIconBadge(icon: icon(item.id), tint: granted ? Buddy.mint : Buddy.accent, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(Buddy.text(13.5, .bold))
                        Text(item.reason).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                    }
                    Spacer()
                    if granted {
                        Label(t("Allowed", "Đã cho phép"), systemImage: "checkmark.circle.fill").font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.mint)
                    } else {
                        Text(status).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint)
                        Button(t("Allow", "Cho phép")) { Task { await permissions.grant(item.id, settings: settings) } }
                            .buttonStyle(BuddySoftButtonStyle())
                            .accessibilityLabel(t("Allow \(item.title)", "Cho phép \(item.title)"))
                    }
                }
                .padding(.vertical, 4)
            }
            if let path = permissions.server.status?.grantPath {
                Text(t("For Accessibility and Screen Recording, add the BroBuddy server: \(path)",
                       "Với Trợ năng và Ghi màn hình, hãy thêm máy chủ BroBuddy: \(path)"))
                    .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint).textSelection(.enabled)
                HStack {
                    Button(t("Show server in Finder", "Hiện máy chủ trong Finder")) { permissions.server.revealProcess() }
                    if permissions.server.canRestartServer {
                        Button(t("Restart server after allowing", "Khởi động lại máy chủ sau khi cho phép")) { permissions.server.restartServer() }
                    }
                }
                .buttonStyle(BuddySoftButtonStyle())
            }
        }
    }

    private var doneStep: some View {
        let kind = ai.router?.chosenKind
        let brain = kind == "auto" ? t("whichever AI is best right then", "AI tốt nhất lúc đó")
                                   : kind.flatMap { AIProviderKind(rawValue: $0)?.title } ?? t("not picked yet", "chưa chọn")
        return VStack(alignment: .leading, spacing: 10) {
            summary("sparkles", t("Brain", "Bộ não"), brain)
            summary("person.fill", t("Name", "Tên"), cleanName)
            summary("globe", t("Language", "Ngôn ngữ"), vi ? "Tiếng Việt" : "English")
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
        guard let s = Step(rawValue: step.rawValue + delta) else { return }
        withAnimation(motion) { step = s }
    }

    private func next() {
        switch step {
        case .name:
            guard OnboardingState.validName(name) else { return }
            saveProfile()
            go(1)
        case .done:
            UserDefaults.standard.set(true, forKey: "jarvis.honorificOnboarded")
            UserDefaults.standard.set(true, forKey: "jarvis.onboardingCompleted")
            onComplete()
        default:
            go(1)
        }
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
#endif
