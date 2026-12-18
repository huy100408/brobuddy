import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

/// Settings shell: category tabs, shared draft state and the Form layout.
/// The cards live next to it in `Views/Settings/` (provider, voice, general, connection,
/// remote access, paired devices, phone link).
public struct SettingsView: View {
    @Binding public var settings: ServerConnectionSettings
    public let screenClient: ScreenWebSocketClient
    @ObservedObject public var agentClient: AgentWebSocketClient
    @ObservedObject public var audioPlayer: AudioPlayerService
    @ObservedObject public var language: LanguageManager
    #if os(iOS)
    /// Used on iPhone/iPad to sign in directly and show the on-phone / computer mode.
    var account: AccountSession? = nil
    #endif
    public let onSaveAndReconnect: () -> Void
    public var onClose: (() -> Void)? = nil
    public var onOpenMacScreen: (() -> Void)? = nil
    public var onOpenComms: (() -> Void)? = nil
    public var onOpenTelemetry: (() -> Void)? = nil
    public var onOpenKnowledge: (() -> Void)? = nil

    enum Category: String, CaseIterable, Identifiable {
        case general = "General"
        case intelligence = "Intelligence"
        case voice = "Voice"
        case connection = "Connection"
        #if os(macOS)
        case privacy = "Privacy"
        #endif

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .intelligence: return "brain"
            case .voice: return "waveform"
            case .connection: return "network"
            #if os(macOS)
            case .privacy: return "lock.shield"
            #endif
            }
        }
    }

    #if os(macOS)
    @State var selectedCategory: Category = SettingsView.startCategory
    /// Snapshot rendering only: which tab the desktop Settings page opens on.
    static var startCategory: Category = .general
    #else
    @State var selectedCategory: Category = .general
    #endif
    @State var showSetup = false
    @State var showDemo = false
    @StateObject var localIntegrations = OnboardingIntegrationsModel()
    #if os(macOS)
    @EnvironmentObject var appUpdates: AppUpdateService
    @AppStorage(DesktopCompanion.enabledKey) var companionEnabled = true
    #endif
    #if os(iOS)
    @State var showComputerPairing = false
    @State var isSigningInDirect = false
    #endif

    @State var healthStatus: ServerHealthResponse?
    @State var macSystemInfo: MacSystemInfo?
    @State var diagnosticMessage: String = ""
    @State var isTestingConnection: Bool = false

    // AI Provider & Custom Server state
    @State var providerSettings: ProviderSettings = ProviderSettings()
    @State var providerBaseURL: String = "http://127.0.0.1:20128/v1"
    @State var providerProtocol: ProviderProtocol = .openai
    @State var providerModel: String = "gemini-3.8-flash-high"
    @State var providerApiKey: String = ""
    @State var clearApiKeyOnSave: Bool = false
    @State var computerUseEnabled: Bool = false
    @State var turboMode: Bool = false
    @State var autoApprove: Bool = false
    @State var safeMode: Bool = false
    @State var macAdminPassword: String = ""
    @State var pendingAdminPasswordToSave: String = ""
    @State var showAdminConsentAlert: Bool = false
    @State var kokoroVoice: String = "af_heart"
    @State var ttsEngine: String = "kokoro"
    @State var honorific: String = "Sir"
    @State var customHonorific: String = ""
    @State var fishModel: String = "s2.1-pro-free"
    @State var fishReferenceID: String = "5d54f31470f743a796e3ee669941d449"
    @State var fishApiKey: String = ""
    @State var clearFishKey: Bool = false
    @State var voiceFeedback: String = ""
    @State var voiceSettingsLoaded: Bool = false
    @State var isTestingVoice: Bool = false
    @State var phoneEngine: String = PhoneVoiceService.engine
    #if os(iOS)
    @State var phoneKeySaved: Bool = PhoneVoiceService.hasKey
    #else
    @State var phoneKeySaved: Bool = false  // phone-only Fish key; no Keychain read on the Mac
    #endif

    @State var isFetchingSettings: Bool = false
    @State var isSavingSettings: Bool = false
    @State var isDiscoveringModels: Bool = false
    @State var isTestingAI: Bool = false
    @State var discoveredModels: [ProviderModel] = []
    @State var aiTestResult: ProviderTestResponse?
    @State var aiSettingsFeedback: String = ""

    let apiClient = BroBuddyAPIClient()

    public init(
        settings: Binding<ServerConnectionSettings>,
        screenClient: ScreenWebSocketClient,
        agentClient: AgentWebSocketClient,
        audioPlayer: AudioPlayerService,
        language: LanguageManager,
        onSaveAndReconnect: @escaping () -> Void,
        onClose: (() -> Void)? = nil,
        onOpenMacScreen: (() -> Void)? = nil,
        onOpenComms: (() -> Void)? = nil,
        onOpenTelemetry: (() -> Void)? = nil,
        onOpenKnowledge: (() -> Void)? = nil
    ) {
        self._settings = settings
        self.screenClient = screenClient
        self.agentClient = agentClient
        self.audioPlayer = audioPlayer
        self.language = language
        self.onSaveAndReconnect = onSaveAndReconnect
        self.onClose = onClose
        self.onOpenMacScreen = onOpenMacScreen
        self.onOpenComms = onOpenComms
        self.onOpenTelemetry = onOpenTelemetry
        self.onOpenKnowledge = onOpenKnowledge
    }

    #if os(iOS)
    /// Returns a copy that can sign in and show the phone / computer mode.
    func withAccount(_ account: AccountSession) -> SettingsView {
        var copy = self
        copy.account = account
        return copy
    }
    #endif

    public var body: some View {
        #if os(macOS)
        // DEBUG snapshots draw the iPhone layout on the Mac; the desktop app always uses macContent.
        if PhoneLook.on { lifecycle(sharedContent) } else { lifecycle(macContent) }
        #else
        lifecycle(sharedContent)
        #endif
    }

    /// iPhone settings: soft porcelain cards under category chips (the Mac draws `macContent`).
    var sharedContent: some View {
        let vi = language.isVietnamese
        let paired = PairingStore.isPairedValid()
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    PhoneTitle(title: vi ? "Cài đặt" : "Settings",
                               subtitle: vi ? "Làm BroBuddy thành của riêng bạn." : "Make BroBuddy yours.", pose: .normal)
                    if let close = onClose {
                        Button(vi ? "Xong" : "Done", action: close).font(Buddy.text(16, .bold)).frame(minHeight: 44)
                    }
                }
                categoryChips(vi: vi)
                switch selectedCategory {
                case .general:
                    PhoneCard(title: vi ? "Giao diện" : "Appearance", icon: "circle.lefthalf.filled") {
                        PresentationCard(settings: $settings)
                    }
                    PhoneCard(title: vi ? "Màu chủ đạo" : "Theme", icon: "paintpalette.fill") { ThemeAccentCard() }
                    PhoneCard(title: vi ? "Gương mặt của \(BuddyAddress.you())" : "Your picture", icon: "person.crop.circle") { ProfileAvatarCard() }
                    PhoneCard(title: vi ? "Tên, ngôn ngữ và quyền" : "Name, language and permissions", icon: "hand.wave.fill",
                              footer: vi ? "BroBuddy gọi bạn bằng tên, không dùng danh xưng." : "BroBuddy calls you by your name.") {
                        PhoneButton(title: vi ? "Mở phần thiết lập" : "Open setup and permissions", icon: "slider.horizontal.3",
                                    style: .secondary) { showSetup = true }
                    }
                    // Memories live on the computer; a phone with none paired has nothing to list.
                    if paired {
                        PhoneCard(title: vi ? "Trí nhớ" : "Memory", icon: "brain") { MemorySettingsCard(settings: settings) }
                    }
                case .intelligence:
                    if !agentClient.macLinked {
                        PhoneCard(title: vi ? "AI trên iPhone này" : "AI on this phone", icon: "brain") {
                            Text(vi ? "Khi chưa nối máy Mac, BroBuddy trả lời qua đám mây BroBuddy. Nối máy Mac ở thẻ Máy Mac để chọn AI khác."
                                    : "Without a Mac, BroBuddy answers through the BroBuddy cloud. Connect your Mac in the Mac tab to pick a different AI.")
                                .font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        PhoneCard(title: vi ? "Nhà cung cấp AI" : "AI provider", icon: "brain") { aiProviderCard }
                        PhoneCard(title: vi ? "An toàn" : "Safety", icon: "checkmark.shield.fill") { autonomousModulesCard }
                        Phase4IntelligenceSections(settings: settings, vi: vi, onOpenKnowledge: onOpenKnowledge)
                    }
                case .voice:
                    PhoneCard(title: vi ? "Giọng nói" : "Voice", icon: "waveform") { ttsVoiceCard }
                #if os(macOS)
                case .privacy:
                    EmptyView() // The desktop page draws this tab itself (BuddySettingsMac).
                #endif
                case .connection:
                    #if os(iOS)
                    PhoneCard(title: vi ? "iPhone này và máy tính" : "This phone and your computer", icon: "laptopcomputer.and.iphone") {
                        phoneComputerCard
                    }
                    #endif
                    if paired {
                        // Fish Audio and Composio keys live on the computer, so they sit with the computer.
                        PhoneCard(title: vi ? "Tích hợp trên máy tính" : "Computer integrations", icon: "puzzlepiece.extension.fill") {
                            OnboardingIntegrationCard(provider: "fish", settings: settings, model: localIntegrations)
                            Divider().overlay(Buddy.line)
                            OnboardingIntegrationCard(provider: "composio", settings: settings, model: localIntegrations)
                        }
                        PhoneCard(title: vi ? "Máy chủ trên Mac" : "Mac connection", icon: "network") { MacServerUplinkCard(settings: $settings) }
                        PhoneCard(title: vi ? "Chia sẻ màn hình" : "Screen sharing", icon: "display") { DisplayStreamingCard(settings: $settings) }
                    }
                }

                if paired {
                    PhoneCard(title: vi ? "Kiểm tra máy Mac" : "Check your Mac", icon: "stethoscope") {
                        HStack(spacing: 10) {
                            PhoneButton(title: vi ? "Lưu và nối lại" : "Save & reconnect", icon: "arrow.clockwise") {
                                KeychainHelper.saveConnectionSettings(settings)
                                onSaveAndReconnect()
                                diagnosticMessage = vi ? "Đã lưu. Đang nối lại…" : "Saved. Reconnecting…"
                            }
                            PhoneButton(title: vi ? "Kiểm tra" : "Check", icon: "stethoscope", style: .secondary,
                                        busy: isTestingConnection) { runDiagnostics() }
                                .disabled(isTestingConnection)
                        }
                        if !diagnosticMessage.isEmpty || healthStatus != nil || macSystemInfo != nil {
                            telemetryCard
                        }
                    }
                }

                if selectedCategory != .intelligence && !aiSettingsFeedback.isEmpty {
                    Text(aiSettingsFeedback).font(Buddy.text(14)).foregroundStyle(Buddy.inkSoft)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .id(selectedCategory)
        }
        .background { if onClose != nil { BuddySkyBackground() } } // a tab sits on the shell's sky
        .foregroundStyle(Buddy.ink)
        .tint(Buddy.accent)
        .toggleStyle(.switch)
        .fontDesign(.rounded)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Four equal chips that always fit (no sideways scrolling, no cut-off words).
    private func categoryChips(vi: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(Self.phoneCategories) { cat in
                let on = selectedCategory == cat
                Button { withAnimation(.easeOut(duration: 0.2)) { selectedCategory = cat } } label: {
                    Text(Self.phoneTitle(cat, vi: vi))
                        .font(Buddy.text(14, .bold)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(on ? Color.white : Buddy.ink)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Capsule().fill(on ? Buddy.accentStrong : Buddy.surface))
                        .overlay(Capsule().strokeBorder(on ? .clear : Buddy.line, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
    }

    static var phoneCategories: [Category] { [.general, .intelligence, .voice, .connection] }

    static func phoneTitle(_ cat: Category, vi: Bool) -> String {
        switch cat {
        case .general: return vi ? "Chung" : "General"
        case .intelligence: return "AI"
        case .voice: return vi ? "Giọng nói" : "Voice"
        case .connection: return vi ? "Kết nối" : "Connection"
        #if os(macOS)
        case .privacy: return vi ? "Quyền riêng tư" : "Privacy"
        #endif
        }
    }

    static func phoneIcon(_ cat: Category) -> String {
        switch cat {
        case .general: return "gearshape.fill"
        case .intelligence: return "brain"
        case .voice: return "waveform"
        case .connection: return "laptopcomputer.and.iphone"
        #if os(macOS)
        case .privacy: return "lock.fill"
        #endif
        }
    }
}

/// Sheets, alerts and loading shared by the iPhone form and the desktop card layout.
extension SettingsView {
    func lifecycle<C: View>(_ content: C) -> some View {
        content
        .task { await localIntegrations.refresh(settings: settings) }
        .sheet(isPresented: $showSetup) {
            VStack {
                HStack { Spacer(); Button("Close setup") { showSetup = false } }.padding()
                OnboardingView(settings: settings, language: language) { showSetup = false }
            }
        }
        #if os(macOS)
        .sheet(isPresented: $showDemo) {
            BuddyDemoView(vi: language.isVietnamese) { showDemo = false }.frame(width: 980, height: 620)
        }
        #endif
        #if os(macOS)
        .alert("Mac Administrator Password & Sudo Consent", isPresented: $showAdminConsentAlert) {
            Button("I Understand & Consent", role: .none) {
                confirmAndSaveAdminPassword()
            }
            Button("Cancel", role: .cancel) {
                pendingAdminPasswordToSave = ""
            }
        } message: {
            Text("Consent Question:\n\nDo you authorize BroBuddy to securely store your Mac administrator password in macOS Keychain and use it to execute privileged (sudo) commands autonomously?\n\nThis grants root-level execution capability on your Mac for tasks you request. You can remove this password at any time.")
        }
        #endif
        .onAppear {
            #if os(iOS)
            // On its own the phone has no computer to ask.
            guard PairingStore.isPairedValid() else { return }
            #endif
            fetchProviderSettings()
            fetchHealthCheck()
        }
        #if os(iOS)
        .sheet(isPresented: $showComputerPairing) {
            PairingView(
                settings: $settings,
                onPaired: {
                    onSaveAndReconnect()
                    showComputerPairing = false
                },
                onUnpaired: { onSaveAndReconnect() },
                onClose: { showComputerPairing = false }
            )
        }
        #endif
    }


    // MARK: - Header (Shown in modal sheet)

    var headerView: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.title2.weight(.bold))
                Text("Customize BroBuddy behavior, AI provider, and system connection.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let close = onClose {
                Button("Done", action: close)
                    .settingsPrimaryButton()
                    .controlSize(.regular)
            }
        }
    }
}
