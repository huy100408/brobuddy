#if os(macOS) && DEBUG
import SwiftUI

/// iPhone screens drawn offscreen on the Mac (393 x 852 pt, rendered @2x by the harness):
/// `--render-snapshots <dir> phone-` (the simulator is not needed). `PhoneLook.on` switches the
/// shared screens (terms, setup, startup, settings) to their iPhone layout for these scenes only.
enum PhoneSnapshotScenes {
    static let size = CGSize(width: 393, height: 852)

    @MainActor private static let audio = AudioPlayerService()
    @MainActor private static let agent = AgentWebSocketClient(audioPlayer: audio)
    @MainActor private static let screen = ScreenWebSocketClient()

    /// Builds the view at render time, after `pose` set the language for it.
    private struct Lazy: View {
        let make: () -> AnyView
        var body: some View { make() }
    }

    @MainActor
    static func all() -> [(String, Bool, CGSize, () -> Void, AnyView)] {
        var out: [(String, Bool, CGSize, () -> Void, AnyView)] = []
        for vi in [false, true] {
            for dark in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                let pose = {
                    PhoneLook.on = true
                    SettingsView.startCategory = .general
                    UserCustomizationStore.shared.themeAccent = .cyan // Porcelain Sky, the default
                    OnboardingPermissionService.frozen = true
                    UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage")
                    UserDefaults.standard.set(true, forKey: "jarvis.languageChosen")
                    UserDefaults.standard.set("Huy", forKey: ProfilePreferences.userNameKey)
                    UserDefaults.standard.set("Anh", forKey: ProfilePreferences.viAddressPrefixKey)
                }
                for (name, make) in scenes(vi: vi, dark: dark) {
                    out.append(("phone-\(name)-\(tag)", dark, size, pose, AnyView(Lazy(make: make))))
                }
            }
        }
        return out
    }

    @MainActor
    private static func scenes(vi: Bool, dark: Bool) -> [(String, () -> AnyView)] {
        let settings = ServerConnectionSettings(port: 9, appearance: dark ? "dark" : "light")
        return [
            ("launch", { phone(BroBuddyStartupView(audioPlayer: audio, serverManager: ServerProcessManager(), settings: settings,
                                                   honorific: "Huy") {}) }),
            ("terms", { phone(TermsGateView(terms: phoneTerms) {}) }),
            ("onboarding", { phone(OnboardingView(settings: settings, language: LanguageManager(language: vi ? "vi" : "en")) {}) }),
            ("signin", { phone(PhoneSignInContent(vi: vi, busy: false, message: "", appleButton: { appleLookalike(dark: dark, vi: vi) },
                                                  footer: { termsLink(vi: vi) })) }),
            ("home-empty", { tabbed(.chat, vi: vi, home(items: [], mood: .idle, vi: vi)) }),
            ("home-chat", { tabbed(.chat, vi: vi, home(items: conversation(vi: vi), mood: .thinking, vi: vi)) }),
            ("history", { phone(PhoneChatHistory(rows: [.init(id: "1", title: vi ? "Thời tiết Hà Nội" : "Weather in Hanoi"),
                                                        .init(id: "2", title: vi ? "Viết lời chúc sinh nhật" : "Birthday message for Linh"),
                                                        .init(id: "3", title: vi ? "Giải thích quang hợp" : "Explain photosynthesis")],
                                                 activeID: "1", vi: vi)) }),
            ("computer", { tabbed(.computer, vi: vi, PhoneComputerView(status: .phone, vi: vi) { EmptyView() }) }),
            ("computer-offline", { tabbed(.computer, vi: vi, PhoneComputerView(status: .computerOffline, vi: vi) { EmptyView() }) }),
            ("pairing", { phone(PairingView(settings: .constant(ServerConnectionSettings(host: "", port: 20129)), onClose: {})) }),
            ("settings", { tabbed(.settings, vi: vi, SettingsView(settings: .constant(settings), screenClient: screen, agentClient: agent,
                                                                  audioPlayer: audio, language: LanguageManager(language: vi ? "vi" : "en"),
                                                                  onSaveAndReconnect: {})
                                                        .environmentObject(AppUpdateService())) }),
            ("account", { tabbed(.account, vi: vi, PhoneAccountContent(
                vi: vi, name: "Huy", email: "you@icloud.com", busy: false, message: "",
                deleteTitle: AccountDeletionText.deleteButton(vi: vi), deleteFooter: AccountDeletionText.footer(vi: vi),
                avatar: { BroBuddyUserAvatarView(size: 60) }, signIn: { EmptyView() }, terms: { termsLink(vi: vi) })) }),
        ]
    }

    // MARK: Pieces

    /// Status-bar and home-indicator space, like a real iPhone 16/17 screen.
    private static func phone<V: View>(_ view: V) -> AnyView {
        AnyView(VStack(spacing: 0) {
            Color.clear.frame(height: 54)
            view.frame(maxWidth: .infinity, maxHeight: .infinity)
            Color.clear.frame(height: 24)
        }
        .background(BuddySkyBackground())
        .overlay(alignment: .top) {
            HStack(spacing: 6) {
                Text("9:41").font(.system(size: 17, weight: .semibold)); Spacer()
                Image(systemName: "cellularbars"); Image(systemName: "wifi"); Image(systemName: "battery.100")
            }
                .foregroundStyle(Buddy.ink).padding(.horizontal, 36).padding(.top, 18)
        })
    }

    private static func tabbed<V: View>(_ tab: PhoneTab, vi: Bool, _ view: V) -> AnyView {
        phone(view.frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 16) { PhoneTabBar(selection: .constant(tab), vi: vi) })
    }

    private static func home(items: [HUDFeedItem], mood: BuddyMood, vi: Bool) -> some View {
        PhoneHomeView(items: items, mood: mood, vi: vi, status: .phone, showTools: false, listening: false, handsFree: false,
                      suggestions: PhoneSuggestions.list(vi: vi, paired: false), hour: 16,
                      draft: .constant(""), attachments: .constant([]), onHistory: {})
    }

    private static func conversation(vi: Bool) -> [HUDFeedItem] {
        let ask = ScreenshotDemo.exchange(for: vi ? 2 : 1)
        return [
            HUDFeedItem(kind: .userCommand, title: "You", detail: ask.ask),
            HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: ask.reply),
            HUDFeedItem(kind: .userCommand, title: "You", detail: vi ? "Còn cuối tuần thì sao?" : "And this weekend?"),
        ]
    }

    /// The system Sign in with Apple button only draws on iOS; this stands in for it offscreen.
    private static func appleLookalike(dark: Bool, vi: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "apple.logo").font(.system(size: 18, weight: .semibold))
            Text(vi ? "Tiếp tục với Apple" : "Continue with Apple").font(.system(size: 19, weight: .semibold))
        }
        .foregroundStyle(dark ? Color.black : Color.white)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(dark ? Color.white : Color.black)
    }

    private static func termsLink(vi: Bool) -> some View {
        Text(vi ? "Điều khoản dịch vụ và Chính sách quyền riêng tư" : "Terms of Service & Privacy Policy")
            .font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.accentInk)
            .multilineTextAlignment(.center).frame(minHeight: 44)
    }

    /// The iPhone's own terms (iOSOnly/terms.md), read from the source tree.
    private static var phoneTerms: TermsDocument {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("iOSOnly/terms.md").path
        var lines = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "Version: ?").components(separatedBy: "\n")
        let version = lines.removeFirst().replacingOccurrences(of: "Version:", with: "").trimmingCharacters(in: .whitespaces)
        return TermsDocument(version: version, lines: lines)
    }
}
#endif
