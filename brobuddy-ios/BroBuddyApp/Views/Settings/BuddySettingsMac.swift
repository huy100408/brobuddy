import SwiftUI

// Button / field styling hooks for the shared settings cards. The iPhone keeps the stock
// styles exactly; the desktop app swaps in the BroBuddy look.
extension View {
    @ViewBuilder func settingsButton() -> some View {
        #if os(macOS)
        buttonStyle(BuddySoftButtonStyle())
        #else
        buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder func settingsPrimaryButton() -> some View {
        #if os(macOS)
        buttonStyle(BuddySoftButtonStyle(prominent: true))
        #else
        buttonStyle(.borderedProminent)
        #endif
    }

    @ViewBuilder func settingsField() -> some View {
        #if os(macOS)
        textFieldStyle(BuddyFieldStyle())
        #else
        textFieldStyle(.roundedBorder)
        #endif
    }
}

#if os(macOS)
import AppKit

// MARK: - Styles

/// Capsule button: porcelain by default, accent-filled when prominent.
struct BuddySoftButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Buddy.text(13, .semibold))
            .foregroundStyle(prominent ? Color.white : Buddy.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(Capsule().fill(prominent ? Buddy.accentStrong : Buddy.surfaceSoft))
            .overlay(Capsule().strokeBorder(prominent ? .clear : Buddy.line, lineWidth: 1))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}

/// Single soft-bordered field (no double border).
struct BuddyFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(Buddy.text(13.5))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Buddy.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }
}

/// Label on the left, switch on the right, like a settings row.
struct BuddySwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            BuddySwitch(isOn: configuration.$isOn)
        }
    }
}

/// Label column left, control right; everything left-aligned to the card edge.
struct BuddyLabeledStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label.font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
            Spacer(minLength: 12)
            configuration.content.foregroundStyle(Buddy.inkSoft)
        }
    }
}

/// White card with a title, used for every settings group.
struct SettingsCard<Content: View>: View {
    var title: String
    var icon: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BuddyIconBadge(icon: icon, tint: Buddy.accent, size: 28)
                Text(title).font(Buddy.display(15.5, .bold)).foregroundStyle(Buddy.ink)
            }
            VStack(alignment: .leading, spacing: 12) { content() }
                .font(Buddy.text(13))
                .foregroundStyle(Buddy.ink)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .buddySurface()
    }
}

/// Capsule tab bar (replaces the stock segmented control on the Settings page).
struct BuddyTabBar<Value: Hashable>: View {
    @Binding var selection: Value
    let items: [(value: Value, title: String, icon: String?)]
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.value) { item in
                let on = item.value == selection
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = item.value } } label: {
                    HStack(spacing: 7) {
                        if let icon = item.icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                        Text(item.title).font(Buddy.text(13, .semibold))
                    }
                    .foregroundStyle(on ? Color.white : Buddy.inkSoft)
                    .padding(.horizontal, compact ? 12 : 16).frame(height: compact ? 28 : 34)
                    .background(Capsule().fill(on ? Buddy.accentStrong : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(Buddy.surface))
        .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
    }
}

// MARK: - Desktop settings layout

extension SettingsView.Category {
    func title(vi: Bool) -> String {
        switch self {
        case .general: return vi ? "Chung" : "General"
        case .intelligence: return "AI"
        case .voice: return vi ? "Giọng nói" : "Voice"
        case .connection: return vi ? "Kết nối" : "Connection"
        case .privacy: return vi ? "Quyền riêng tư" : "Privacy"
        }
    }
}

extension SettingsView {
    var macContent: some View {
        let vi = language.isVietnamese
        return VStack(alignment: .leading, spacing: 16) {
            BuddyTabBar(selection: $selectedCategory,
                        items: Category.allCases.map { ($0, $0.title(vi: vi), Optional($0 == .intelligence ? "sparkles" : $0.icon)) })
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    macSections(vi: vi)
                    SettingsCard(title: vi ? "Lưu & kiểm tra" : "Save & check", icon: "checkmark.seal") {
                        saveAndProbeCard
                        if !diagnosticMessage.isEmpty || healthStatus != nil || macSystemInfo != nil {
                            telemetryCard
                        }
                        if selectedCategory != .intelligence && !aiSettingsFeedback.isEmpty {
                            Text(aiSettingsFeedback).font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft)
                        }
                    }
                    if selectedCategory == .general { aboutThisMacRow(vi: vi) }
                }
                .padding(.bottom, 46)
                // Room for the cards' soft shadows; the scroll view clips at its edges.
                .padding(.horizontal, 22)
                .padding(.top, 4)
                .id(selectedCategory)
            }
            .padding(.horizontal, -22)
        }
        .toggleStyle(BuddySwitchStyle())
        .labeledContentStyle(BuddyLabeledStyle())
        .buttonStyle(BuddySoftButtonStyle())
        .textFieldStyle(BuddyFieldStyle())
        .pickerStyle(.menu)
        .tint(Buddy.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func macSections(vi: Bool) -> some View {
        switch selectedCategory {
        case .general:
            SettingsCard(title: vi ? "Bạn" : "You", icon: "person.fill") { BuddyNameCard(settings: settings, language: language) }
            SettingsCard(title: vi ? "Ảnh đại diện" : "Avatar", icon: "person.crop.circle.fill") { ProfileAvatarCard() }
            SettingsCard(title: vi ? "Chủ đề" : "Theme", icon: "paintpalette.fill") {
                ThemeAccentCard()
                PresentationCard(settings: $settings)
            }
            SettingsCard(title: vi ? "Trò chuyện" : "Chat", icon: "bubble.left.and.bubble.right.fill") {
                ChatBehaviourCard(settings: $settings, vi: vi)
            }
            SettingsCard(title: vi ? "Bạn đồng hành" : "Desktop buddy", icon: "macwindow") {
                Toggle(Phase4.tr(vi, "Show desktop companion", "Hiện bạn đồng hành trên màn hình"), isOn: $companionEnabled)
                    .onChange(of: companionEnabled) { DesktopSessionServices.shared.companion.setEnabled($0) }
                DesktopAccessSettingsCard()
            }
            SettingsCard(title: vi ? "Phím tắt" : "Shortcuts", icon: "keyboard") { ShortcutsSettingsCard(vi: vi) }
            SettingsCard(title: vi ? "Tốc độ làm việc" : "Speed", icon: "hare.fill") { ActSpeedCard(vi: vi) }
            SettingsCard(title: vi ? "Kiểm tra thiết lập" : "Check my setup", icon: "stethoscope") {
                CheckMySetupCard(settings: settings, vi: vi) { action in
                    switch action {
                    case "open_ai_settings": selectedCategory = .intelligence
                    case "open_remote_access": selectedCategory = .connection
                    default: break // shortcuts live on this page
                    }
                }
            }
            SettingsCard(title: vi ? "Thiết lập & tích hợp" : "Setup & integrations", icon: "puzzlepiece.extension.fill") {
                HStack {
                    Button(vi ? "Mở thiết lập và quyền" : "Open setup and permissions") { showSetup = true }
                    Button { showDemo = true } label: {
                        Label(vi ? "Xem lại bản thử 60 giây" : "Replay the 60-second demo", systemImage: "play.circle.fill")
                    }
                }
                OnboardingIntegrationCard(provider: "fish", settings: settings, model: localIntegrations)
                Divider().overlay(Buddy.line)
                OnboardingIntegrationCard(provider: "composio", settings: settings, model: localIntegrations)
            }
            SettingsCard(title: vi ? "Trí nhớ" : "Memory", icon: "brain.head.profile") { MemorySettingsCard(settings: settings) }
            SettingsCard(title: vi ? "Mức dùng AI" : "Usage", icon: "gauge.with.needle.fill") { UsageCard(settings: settings, vi: vi) }
            SettingsCard(title: vi ? "Cập nhật" : "Software updates", icon: "arrow.down.circle.fill") { AppUpdateView(service: appUpdates) }
        case .intelligence:
            SettingsCard(title: vi ? "Chọn AI của bạn" : "Pick your AI", icon: "sparkles") {
                AIProviderPicker(settings: settings, vi: vi)
            }
            SettingsCard(title: vi ? "Bộ định tuyến mô hình" : "Model router", icon: "arrow.triangle.branch") {
                RouterSettingsSection(settings: settings, vi: vi)
            }
            SettingsCard(title: vi ? "An toàn: khi nào BroBuddy hỏi bạn" : "Safety: when BroBuddy asks you", icon: "checkmark.shield.fill") {
                ApprovalModeSettings(vi: vi)
            }
            SettingsCard(title: vi ? "Tự điều khiển & an toàn" : "Autonomy & safety", icon: "hand.raised.fill") { autonomousModulesCard }
            Phase4IntelligenceSections(settings: settings, vi: vi, onOpenKnowledge: onOpenKnowledge)
        case .voice:
            SettingsCard(title: vi ? "Giọng nói & âm thanh" : "Speech & audio", icon: "waveform") { ttsVoiceCard }
        case .privacy:
            PrivacySettingsView(settings: settings, vi: vi, chatCount: agentClient.chatThreads.filter { !$0.messages.isEmpty }.count,
                                clearChats: { for id in agentClient.chatThreads.map(\.id) { agentClient.deleteThread(id) } })
        case .connection:
            SettingsCard(title: vi ? "Máy chủ trên Mac" : "Mac server", icon: "server.rack") { MacServerUplinkCard(settings: $settings) }
            SettingsCard(title: vi ? "Ghép iPhone của bạn" : "Pair your iPhone", icon: "iphone") { PairIPhoneCard(settings: settings, vi: vi) }
            SettingsCard(title: vi ? "Truy cập từ xa" : "Remote access", icon: "globe") { RemoteAccessSection(settings: settings) }
            SettingsCard(title: vi ? "Chủ sở hữu Discord" : "Discord owners", icon: "person.2.fill") { DiscordOwnersGuidance(vi: vi) }
            SettingsCard(title: vi ? "Điện thoại đã ghép" : "Paired phones", icon: "iphone.radiowaves.left.and.right") { PairedDevicesSection(settings: settings) }
            SettingsCard(title: vi ? "Truyền màn hình" : "Screen streaming", icon: "display") { DisplayStreamingCard(settings: $settings) }
        }
    }

    /// Quiet row that opens the old telemetry numbers ("About this Mac").
    private func aboutThisMacRow(vi: Bool) -> some View {
        Button { onOpenTelemetry?() } label: {
            HStack(spacing: 10) {
                Image(systemName: "info.circle").font(.system(size: 14, weight: .semibold)).foregroundStyle(Buddy.inkSoft)
                Text(vi ? "Về máy Mac này" : "About this Mac").font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                Text(vi ? "Kết nối, màn hình, giọng nói" : "Connection, screen and voice status")
                    .font(Buddy.text(12)).foregroundStyle(Buddy.inkFaint)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.inkFaint)
            }
            .padding(.horizontal, 18).frame(height: 46)
            .background(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).fill(Buddy.surface.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Name & form of address

/// One name for every greeting (Home, voice, Settings): saved through ProfilePreferences,
/// the same store onboarding writes, and synced to the computer's profile.
struct BuddyNameCard: View {
    let settings: ServerConnectionSettings
    @ObservedObject var language: LanguageManager
    @State private var name = ""
    @State private var prefix = ""
    @State private var saved = false
    @State private var saving = false

    private var vi: Bool { language.isVietnamese }
    private var valid: Bool { OnboardingState.validName(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(vi ? "BroBuddy gọi bạn bằng tên này ở mọi nơi." : "BroBuddy greets you with this name everywhere.")
                .font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft)
            HStack(spacing: 10) {
                TextField(vi ? "Tên thân mật" : "Friendly name", text: $name)
                    .frame(maxWidth: 260)
                    .onSubmit(save)
                BuddyTabBar(selection: $prefix, items: [
                    ("", vi ? "Chỉ tên" : "Just my name", nil),
                    ("Anh", "Anh", nil),
                    ("Chị", "Chị", nil),
                    ("Bạn", "Bạn", nil),
                ], compact: true)
                .help(vi ? "Cách xưng hô khi nói tiếng Việt" : "How BroBuddy addresses you in Vietnamese")
                Spacer(minLength: 8)
                if saved { Label(vi ? "Đã lưu" : "Saved", systemImage: "checkmark").font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.mint) }
                Button(vi ? "Lưu" : "Save", action: save)
                    .buttonStyle(BuddySoftButtonStyle(prominent: true))
                    .disabled(!valid || saving)
            }
            Text(preview).font(Buddy.text(12.5, .medium)).foregroundStyle(Buddy.inkFaint)
            if !name.isEmpty && !valid {
                Text("Use letters, spaces, apostrophes or hyphens (up to 28 characters).")
                    .font(Buddy.text(11.5)).foregroundStyle(Buddy.coral)
            }
        }
        .onAppear(perform: load)
    }

    private var preview: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let en = valid ? "Good \(hour < 12 ? "morning" : hour < 18 ? "afternoon" : "evening"), \(name.trimmingCharacters(in: .whitespaces))!" : ""
        let vn = ProfilePreferences.vietnameseAddress(name: name, prefix: prefix).map { "Chào \($0)!" } ?? ""
        return valid ? "\(en)  ·  \(vn)" : ""
    }

    private func load() {
        let d = UserDefaults.standard
        name = d.string(forKey: ProfilePreferences.userNameKey) ?? ""
        prefix = ProfilePreferences.normalizedViPrefix(d.string(forKey: ProfilePreferences.viAddressPrefixKey))
    }

    private func save() {
        guard valid else { return }
        let d = UserDefaults.standard
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = ProfilePreferences.Draft(userName: clean, englishAddress: clean,
                                             viPrefix: ProfilePreferences.normalizedViPrefix(prefix),
                                             pronouns: ProfilePreferences.normalizedPronouns(d.string(forKey: ProfilePreferences.pronounsKey)))
        ProfilePreferences.store(draft, addressChoice: prefix.isEmpty ? "Name only" : prefix, defaults: d)
        saving = true
        Task {
            // Both languages: the English address is the name; the Vietnamese one adds the prefix.
            for vietnamese in [false, true] {
                d.set(true, forKey: ProfilePreferences.pendingSyncKey)
                d.set(vietnamese, forKey: ProfilePreferences.pendingSyncVietnameseKey)
                await ProfilePreferences.syncPendingIfNeeded(settings: settings, defaults: d)
            }
            saving = false
            saved = true
        }
    }
}
#endif
