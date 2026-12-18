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
            case .intelligence: return "sparkles"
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
        lifecycle(macContent)
        #else
        lifecycle(sharedContent)
        #endif
    }

    private var sharedContent: some View {
        VStack(spacing: 0) {
            if onClose != nil {
                headerView
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 8)
                Divider()
            }

            // Apple-style Category Navigation Bar
            AppleSegmentedControl(
                selection: $selectedCategory,
                items: Category.allCases.map { cat in
                    AppleSegmentedItem(cat, title: cat.rawValue, icon: cat.icon)
                },
                controlHeight: 34
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            Form {
                switch selectedCategory {
                case .general:
                    Section("Profile & Avatar") { ProfileAvatarCard() }
                    Section("Theme & Accent") { ThemeAccentCard() }
                    Section("Personalization") { howShouldICallYouCard }
                    Section("Setup & Local Integrations") {
                        Button("Open setup and permissions") { showSetup = true }
                        OnboardingIntegrationCard(provider: "fish", settings: settings, model: localIntegrations)
                        OnboardingIntegrationCard(provider: "composio", settings: settings, model: localIntegrations)
                    }
                    Section("Appearance & Interface") {
                        #if os(macOS)
                        Toggle(Phase4.tr(language.isVietnamese, "Show desktop companion", "Hiện bạn đồng hành trên màn hình"),
                               isOn: $companionEnabled)
                            .onChange(of: companionEnabled) { DesktopSessionServices.shared.companion.setEnabled($0) }
                        #endif
                        PresentationCard(settings: $settings)
                    }
                    Section("HUD Shortcuts") {
                        HUDShortcutsCard(
                            onOpenMacScreen: onOpenMacScreen,
                            onOpenComms: onOpenComms,
                            onOpenTelemetry: onOpenTelemetry,
                            onOpenKnowledge: onOpenKnowledge
                        )
                    }
                    #if os(iOS)
                    // Memories live on the computer; a phone with none paired has nothing to list.
                    if PairingStore.isPairedValid() { Section("Memory") { MemorySettingsCard(settings: settings) } }
                    #else
                    Section("Memory") { MemorySettingsCard(settings: settings) }
                    #endif
                    #if os(macOS)
                    Section("Menu Bar & Hotkey") { DesktopAccessSettingsCard() }
                    Section("Software Updates") { AppUpdateView(service: appUpdates) }
                    #endif
                case .intelligence:
                    #if os(iOS)
                    if !agentClient.macLinked {
                        Section("AI on this phone") {
                            Text("BroBuddy runs through the managed BroBuddy cloud while your computer is not connected. Connect your computer in Settings to change the provider or let BroBuddy control it.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Section("AI Provider") { aiProviderCard }
                        Section("Autonomous Control & Safety") { autonomousModulesCard }
                        Phase4IntelligenceSections(settings: settings, vi: language.isVietnamese, onOpenKnowledge: onOpenKnowledge)
                    }
                    #else
                    Section("AI Provider") { aiProviderCard }
                    Section("Autonomous Control & Safety") { autonomousModulesCard }
                    Phase4IntelligenceSections(settings: settings, vi: language.isVietnamese, onOpenKnowledge: onOpenKnowledge)
                    #endif
                case .voice:
                    Section("Speech & Audio Synthesis") { ttsVoiceCard }
                #if os(macOS)
                case .privacy:
                    EmptyView() // The desktop page draws this tab itself (BuddySettingsMac).
                #endif
                case .connection:
                    #if os(iOS)
                    Section("This phone and your computer") { phoneComputerCard }
                    if PairingStore.isPairedValid() {
                        Section("Computer Uplink") { MacServerUplinkCard(settings: $settings) }
                        Section("Screen Streaming") { DisplayStreamingCard(settings: $settings) }
                    }
                    #else
                    Section("Mac Server Uplink") { MacServerUplinkCard(settings: $settings) }
                    Section("Phone Pairing") { PairingQRCard(settings: settings) }
                    Section("Remote Access") { RemoteAccessSection(settings: settings) }
                    Section(language.isVietnamese ? "Chủ sở hữu Discord" : "Discord owners") { DiscordOwnersGuidance(vi: language.isVietnamese) }
                    Section("Paired Phones") { PairedDevicesSection(settings: settings) }
                    Section("Screen Streaming") { DisplayStreamingCard(settings: $settings) }
                    #endif
                }

                Section {
                    saveAndProbeCard
                    if !diagnosticMessage.isEmpty || healthStatus != nil || macSystemInfo != nil {
                        telemetryCard
                    }
                }

                if selectedCategory != .intelligence && !aiSettingsFeedback.isEmpty {
                    Section {
                        Text(aiSettingsFeedback)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .id(selectedCategory)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
