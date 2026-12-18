import SwiftUI

/// Primary tab container uniting the BroBuddy Voice & Chat HUD, Live Mac Screen Tab,
/// Settings uplink view, and global high-priority Security Gatekeeper Approval Modal.
public struct MainTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @StateObject private var audioPlayer: AudioPlayerService
    @StateObject private var speechRecognizer: SpeechRecognizerService
    // Plain @State: nothing here reads stream stats, so frame ticks must not re-render the tab container.
    @State private var screenClient = ScreenWebSocketClient()
    @StateObject private var agentClient: AgentWebSocketClient
    @StateObject private var languageManager = LanguageManager()
    #if os(iOS)
    @StateObject private var account = AccountSession()
    #endif
    @StateObject private var serverManager = ServerProcessManager()

    @State private var settings: ServerConnectionSettings
    @State private var showPairing = false
    #if os(macOS)
    @State private var helpSheet: HelpSheet?
    #endif
    @State private var showHonorificOnboarding = OnboardingState.needsSetup()
    @State private var showStartup = Self.startsWithIntro

    private static var startsWithIntro: Bool {
        #if DEBUG
        return ScreenshotDemo.scene == nil
        #else
        return true
        #endif
    }

    private let apiClient = BroBuddyAPIClient()
    #if os(macOS)
    static let lightThemeMigrationKey = "buddy.redesign.lightTheme.v1"
    #endif

    public init() {
        var loadedSettings = KeychainHelper.loadConnectionSettings()
        PairingStore.applyIfValid(to: &loadedSettings)
        #if os(macOS)
        // The redesigned desktop app opens in the light "porcelain sky" theme once; the user's
        // later choice in Settings → Appearance (light / dark twilight) is kept from then on.
        if !UserDefaults.standard.bool(forKey: Self.lightThemeMigrationKey) {
            UserDefaults.standard.set(true, forKey: Self.lightThemeMigrationKey)
            if !loadedSettings.isLightAppearance {
                loadedSettings.appearance = "light"
                KeychainHelper.saveConnectionSettings(loadedSettings)
            }
        }
        #endif
        _settings = State(initialValue: loadedSettings)
        // Pairing is optional everywhere: Mac hosts it in Settings, the phone offers it as an action.
        _showPairing = State(initialValue: false)
        #if os(macOS)
        let session = DesktopSessionServices.shared
        _audioPlayer = StateObject(wrappedValue: session.audioPlayer)
        _speechRecognizer = StateObject(wrappedValue: session.speechRecognizer)
        _agentClient = StateObject(wrappedValue: session.agentClient)
        #else
        let player = AudioPlayerService()
        _audioPlayer = StateObject(wrappedValue: player)
        _speechRecognizer = StateObject(wrappedValue: SpeechRecognizerService())
        _agentClient = StateObject(wrappedValue: AgentWebSocketClient(audioPlayer: player))
        #endif
    }

    /// A saved local-mode flag is not a choice. Sign-in stays up until the user
    /// finishes Google sign-in or taps Continue as Guest.
    private var needsSignIn: Bool {
        #if os(iOS)
        // A guest with no computer and no cloud sign-in cannot chat, so keep sign-in up.
        return account.user == nil
            && (!account.guestChosen || (!account.cloudSignedIn && !PairingStore.isPairedValid()))
        #else
        // The Mac app is fully local: there is no account to sign in to.
        return false
        #endif
    }

    @ViewBuilder
    private var tabContent: some View {
        if showHonorificOnboarding {
            #if os(macOS)
            MacOnboardingView(settings: settings, language: languageManager) {
                showHonorificOnboarding = false
                showStartup = true
            }
            #else
            OnboardingView(settings: settings, language: languageManager) {
                showHonorificOnboarding = false
                showStartup = true
            }
            #endif
        } else if needsSignIn {
            #if os(iOS)
            GoogleSignInView(
                account: account,
                settings: $settings,
                reconnect: {
                    reconnectAllChannels()
                }
            )
            #endif
        } else {
            #if os(macOS)
            BuddyShellView(
                agentClient: agentClient,
                audioPlayer: audioPlayer,
                speechRecognizer: speechRecognizer,
                screenClient: screenClient,
                language: languageManager,
                settings: $settings,
                reconnect: {
                    reconnectAllChannels()
                }
            )
            #else
            WorkspaceView(
                account: account,
                agentClient: agentClient,
                audioPlayer: audioPlayer,
                speechRecognizer: speechRecognizer,
                screenClient: screenClient,
                language: languageManager,
                settings: $settings,
                reconnect: {
                    reconnectAllChannels()
                }
            )
            #endif
        }
    }

    public var body: some View {
        ZStack {
            #if os(macOS)
            // Sunlit porcelain sky (light) / twilight (dark) behind every desktop screen.
            BuddySkyBackground()

            tabContent
            #else
            tabContent
            #endif

            // Global High-Priority HITL Security Gatekeeper Modal
            if let approvalRequest = agentClient.activeApprovalModal {
                SecurityApprovalModal(
                    request: approvalRequest,
                    onSubmitDecision: { decision, secretValue, userNote in
                        // Send over WebSocket immediately and also fire REST fallback for guaranteed delivery
                        agentClient.submitSecurityDecision(
                            requestId: approvalRequest.requestId,
                            decision: decision,
                            secretValue: secretValue,
                            userNote: userNote
                        )
                        let currentSettings = settings
                        Task {
                            try? await apiClient.submitSecurityApprovalREST(
                                requestId: approvalRequest.requestId,
                                decision: decision,
                                secretValue: secretValue,
                                userNote: userNote,
                                using: currentSettings
                            )
                        }
                    }
                )
                // A new request gets a fresh sheet: no typed secret or open sections carry over.
                .id(approvalRequest.requestId)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(999)
            }

            // Cinematic App Startup Sequence
            if showStartup && !showHonorificOnboarding {
                let savedHonorific = UserDefaults.standard.string(forKey: "jarvis.honorific") ?? "Sir"
                BroBuddyStartupView(
                    audioPlayer: audioPlayer,
                    serverManager: serverManager,
                    settings: settings,
                    honorific: savedHonorific
                ) {
                    withAnimation(.easeInOut(duration: 0.5)) {
                        showStartup = false
                    }
                    reconnectAllChannels()
                }
                .transition(.opacity)
                .zIndex(1000)
            }
        }
        .preferredColorScheme(settings.isLightAppearance ? .light : .dark)
        .task {
            #if os(macOS)
            if showHonorificOnboarding { _ = await serverManager.ensureServerRunning(settings: settings) }
            #else
            await account.restore(settings: settings)
            let canAskComputer = PairingStore.isPairedValid()
            if account.user == nil && !account.localMode && canAskComputer {
                _ = await account.syncFromHost(settings: settings)
            }
            agentClient.userToken = account.token.isEmpty ? nil : account.token
            agentClient.setCloudAccountID(account.user?.id)
            agentClient.setCloudReady(account.cloudSignedIn)
            FishKeySync.setAccountToken(account.token)
            await FishKeySync.restore(settings: settings)
            #endif
        }
        #if os(iOS)
        .onChange(of: account.token) { newToken in
            agentClient.userToken = newToken.isEmpty ? nil : newToken
            agentClient.setCloudAccountID(account.user?.id)
            FishKeySync.setAccountToken(newToken)
        }
        .onChange(of: account.cloudSignedIn) { ready in
            agentClient.setCloudAccountID(account.user?.id)
            agentClient.setCloudReady(ready)
            if ready { Task { await FishKeySync.restore(settings: settings) } }
        }
        #endif
        .onChange(of: agentClient.macLinked) { linked in
            guard linked else { return }
            Task {
                await ProfilePreferences.syncPendingIfNeeded(settings: settings)
                #if os(iOS)
                await FishKeySync.restore(settings: settings)
                #endif
            }
        }
        #if os(iOS)
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            Task { await FishKeySync.restore(settings: settings) }
        }
        #endif
        .onChange(of: settings.autoPlayTTS) { on in
            agentClient.speakReplies = on
        }
        .onAppear {
            if !showHonorificOnboarding { AlertNotificationService.shared.attach(to: agentClient) }
            agentClient.speakReplies = settings.autoPlayTTS
            #if os(iOS)
            agentClient.setCloudReady(account.cloudSignedIn)
            agentClient.onCloudTurnFinished = { [account] in
                Task { await account.reloadCloudAccount() }
            }
            #endif
            if !showStartup {
                reconnectAllChannels()
            }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .brobuddyHelpSheet)) { note in
            helpSheet = (note.object as? String).flatMap(HelpSheet.init(rawValue:))
        }
        .sheet(item: $helpSheet) { sheet in
            HelpSheetView(sheet: sheet, settings: settings, vi: languageManager.isVietnamese) { helpSheet = nil }
        }
        #endif
        .sheet(isPresented: $showPairing) {
            #if os(macOS)
            // macOS IS the host: pairing lives in Settings → Phone Pairing (QR + code).
            // Never show the phone join form on desktop.
            PairingHostRedirectView(settings: $settings) {
                reconnectAllChannels()
                showPairing = false
            }
            #else
            PairingView(
                settings: $settings,
                onPaired: {
                    reconnectAllChannels()
                    showPairing = false
                },
                onUnpaired: {
                    reconnectAllChannels()
                },
                onClose: { showPairing = false }
            )
            #endif
        }
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !needsSignIn && !showStartup {
                modePill
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 4)
            }
        }
        #endif
    }

    #if os(iOS)
    /// Says where messages go and opens the optional computer link.
    private var modePill: some View {
        let linked = agentClient.macLinked
        let paired = PairingStore.isPairedValid()
        let label: String
        let icon: String
        let tint: Color
        if linked {
            label = "CONNECTED TO \(settings.host.uppercased())"
            icon = "desktopcomputer"
            tint = BroBuddyTheme.emeraldReady
        } else if paired {
            label = "ON THIS PHONE  /  COMPUTER OFFLINE"
            icon = "iphone"
            tint = BroBuddyTheme.amberWarning
        } else {
            label = "ON THIS PHONE  /  CONNECT TO YOUR COMPUTER"
            icon = "iphone"
            tint = BroBuddyTheme.cyanPrimary
        }
        return Button { showPairing = true } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(label)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundColor(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.85))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(tint.opacity(0.5), lineWidth: 1))
        }
        .padding(.top, 2)
        .accessibilityLabel(linked ? "Connected to your computer" : "On this phone. Connect to your computer")
    }
    #endif

    private func reconnectAllChannels() {
        guard !showHonorificOnboarding else { return }
        AlertNotificationService.shared.attach(to: agentClient)
        #if os(macOS)
        DesktopSessionServices.shared.companion.showWindow = { [openWindow] in
            openWindow(id: BroBuddyApp.mainWindowID)
        }
        DesktopSessionServices.shared.activate()
        #endif
        // The screen socket is NOT opened here: the server encodes 20 fps for as long as a
        // client is attached. LiveScreenView opens it while visible (ScreenStreamCoordinator);
        // here we only re-dial it with the new settings if somebody is already watching.
        ScreenStreamCoordinator.shared.reconnect(client: screenClient, settings: settings)
        agentClient.disconnect()
        #if os(iOS)
        // Not paired means the phone works on its own; there is nothing to dial.
        guard PairingStore.isPairedValid() else { return }
        #endif
        agentClient.connect(using: settings)
    }
}

#if os(macOS)
/// Desktop fallback shown if the pairing sheet ever opens on macOS.
/// The Mac is the pairing HOST — phones scan its QR in Settings, it never joins.
struct PairingHostRedirectView: View {
    @Binding var settings: ServerConnectionSettings
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "qrcode")
                .font(.system(size: 44))
                .foregroundColor(BroBuddyTheme.cyanPrimary)
            Text("THIS MAC IS THE HOST")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(BroBuddyTheme.textPrimary)
            Text("Open Settings → PHONE PAIRING on this Mac and have your iPhone scan the QR or enter the 6-digit code. This Mac never needs to pair with anything.")
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(BroBuddyTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("OPEN SETTINGS") {
                onDismiss()
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundColor(.black)
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background(BroBuddyTheme.cyanPrimary)
            .cornerRadius(10)
        }
        .padding(32)
        .frame(minWidth: 380)
    }
}
#endif
