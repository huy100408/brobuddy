import SwiftUI

// iPhone only: the Mac uses BuddyShellView. Four tabs in the BroBuddy desktop look; the screens
// themselves live in Views/Phone (shared, so the Mac snapshot harness can draw them).
#if os(iOS)
import UIKit

struct WorkspaceView: View {
    @ObservedObject var account: AccountSession
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    /// Plain reference: stats are read via `ObserveScreen`, so frame ticks never re-run this view.
    let screenClient: ScreenWebSocketClient
    @ObservedObject var language: LanguageManager
    @Binding var settings: ServerConnectionSettings
    var reconnect: () -> Void

    @State private var tab = Self.startTab
    @State private var draft = ""
    @State private var attachments: [FileAttachment] = []
    @State private var showPairing = false
    @State private var zoomed: URL?
    @State private var keyboardUp = false
    @State private var showHistory = false

    private static var startTab: PhoneTab {
        #if DEBUG
        // Screenshot demo 4 opens the Account screen (App Review walkthrough: sign-out and Delete Account).
        if let name = ScreenshotDemo.tab, let demo = PhoneTab(rawValue: name) { return demo }
        if ScreenshotDemo.scene == 4 { return .account }
        #endif
        return .chat
    }

    private var vi: Bool { language.isVietnamese }

    private var status: PhoneLinkStatus {
        if agentClient.macLinked { return .connected }
        return PairingStore.isPairedValid() ? .computerOffline : .phone
    }

    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            // The floating tab bar insets every tab, so the last card scrolls fully clear of it.
            .safeAreaInset(edge: .bottom, spacing: 16) {
                if !keyboardUp { PhoneTabBar(selection: $tab, vi: vi) }
            }
        .background(BuddySkyBackground())
        .fontDesign(.rounded) // SF Pro Rounded for every system text style too, like the Mac
        .onAppear {
            agentClient.loadChatThreads()
            syncLanguage()
            speechRecognizer.onCommandRecognized = { cmd in
                let t = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { send(t) }
            }
            // Opening the app must not undo a skipped onboarding permission.
            if speechRecognizer.refreshPermissionStatus() && settings.handsFreeVoiceEnabled {
                speechRecognizer.setHandsFree(true)
            }
        }
        .onChange(of: language.appLanguage) { _ in syncLanguage() }
        .onChange(of: audioPlayer.isPlaying) { playing in
            if playing { speechRecognizer.duckHandsFree() }
            else if settings.handsFreeVoiceEnabled { speechRecognizer.resumeHandsFree() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .sheet(isPresented: $showPairing) {
            PairingView(settings: $settings,
                        onPaired: { reconnect(); showPairing = false },
                        onUnpaired: { reconnect() },
                        onClose: { showPairing = false })
        }
        .sheet(isPresented: $showHistory) {
            PhoneChatHistory(rows: agentClient.chatThreads.map { PhoneChatHistory.Row(id: $0.id, title: $0.title) },
                             activeID: agentClient.activeThreadId, vi: vi, locked: taskActive,
                             onPick: { id in agentClient.switchToThread(id); showHistory = false },
                             onDelete: { agentClient.deleteThread($0) },
                             onNew: { newChat(); showHistory = false },
                             onClose: { showHistory = false })
        }
        .fullScreenCover(item: zoomBinding) { pic in
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                HUDZoomImage(url: pic.url).padding(16)
                Button { zoomed = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Buddy.ink)
                        .frame(width: 44, height: 44).background(Circle().fill(Buddy.surface))
                }
                .padding(16)
                .accessibilityLabel(vi ? "Đóng" : "Close")
            }
        }
    }

    private var zoomBinding: Binding<ZoomedPicture?> {
        Binding(get: { zoomed.map(ZoomedPicture.init(url:)) }, set: { zoomed = $0?.url })
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .chat: home
        case .computer:
            PhoneComputerView(status: status, vi: vi, host: settings.host, daysLeft: PairingStore.daysRemaining(),
                              details: [(vi ? "Trạng thái" : "Status", connectionWord)],
                              onConnect: { showPairing = true }, onRetry: reconnect) {
                LiveScreenView(screenClient: screenClient, agentClient: agentClient, settings: settings)
            }
        case .settings:
            SettingsView(
                settings: $settings,
                screenClient: screenClient,
                agentClient: agentClient,
                audioPlayer: audioPlayer,
                language: language,
                onSaveAndReconnect: reconnect,
                onClose: nil,
                onOpenMacScreen: { tab = .computer },
                onOpenComms: { tab = .chat },
                onOpenTelemetry: { tab = .computer }
            )
            .withAccount(account)
        case .account:
            // App Store 2.5.19: the iPhone has no plan, payment or admin destinations.
            AccountProfileView(account: account, language: language, settings: settings)
        }
    }

    private var connectionWord: String {
        if agentClient.isConnected { return vi ? "Đang nối" : "Connected" }
        return vi ? "Mất kết nối" : "Offline"
    }

    private var home: some View {
        let lastFailed = agentClient.feedItems.last?.kind == .error
        let hour = Calendar.current.component(.hour, from: Date())
        let mood = BuddyMood.resolve(connected: agentClient.isConnected, recording: speechRecognizer.isRecording,
                                     playing: audioPlayer.isPlaying, state: agentClient.executionState,
                                     approvalPending: agentClient.activeApprovalModal != nil, celebrating: false,
                                     lastTurnFailed: lastFailed, hour: hour)
        let handsFree = speechRecognizer.isHandsFreeMode || settings.handsFreeVoiceEnabled
        return PhoneHomeView(
            items: agentClient.feedItems, mood: mood, vi: vi, status: status,
            showTools: settings.showTerminalInHUD,
            listening: speechRecognizer.isRecording,
            handsFree: handsFree,
            micProblem: speechRecognizer.errorMessage,
            suggestions: PhoneSuggestions.list(vi: vi, paired: PairingStore.isPairedValid()),
            hour: hour,
            draft: $draft, attachments: $attachments,
            richCard: { item in
                BuddyRichCard.card(for: item, screenClient: screenClient, agentClient: agentClient,
                                   settings: settings, onZoom: { url, _ in zoomed = url })
            },
            onSend: submit,
            onSuggestion: { send($0) },
            onTalkStart: { speechRecognizer.startPushToTalk() },
            onTalkEnd: finishTalking,
            onHandsFree: toggleHandsFree,
            onStatus: { tab = .computer },
            onNewChat: newChat,
            onHistory: { showHistory = true },
            onReadAloud: { audioPlayer.speakWithLocalFallback(text: $0) }
        )
    }

    private var taskActive: Bool {
        ![BroBuddyExecutionState.idle, .disconnected, .listening].contains(agentClient.executionState)
    }

    private func finishTalking() {
        Task {
            if let cmd = await speechRecognizer.finishPushToTalk(),
               !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { send(cmd) }
        }
    }

    private func toggleHandsFree() {
        settings.handsFreeVoiceEnabled.toggle()
        speechRecognizer.setHandsFree(settings.handsFreeVoiceEnabled)
        KeychainHelper.saveConnectionSettings(settings)
    }

    private func newChat() {
        guard !taskActive else { return }
        audioPlayer.stopPlayback()
        agentClient.startNewChat()
        tab = .chat
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        let files = attachments
        draft = ""
        attachments.removeAll()
        send(text, attachments: files)
    }

    private func send(_ text: String, attachments: [FileAttachment] = []) {
        syncLanguage()
        agentClient.sendCommand(text, attachments: attachments)
    }

    private func syncLanguage() {
        let lang = language.appLanguage
        speechRecognizer.appLanguage = lang
        audioPlayer.appLanguage = lang
        agentClient.appLanguage = lang
    }
}

private struct ZoomedPicture: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
#endif // os(iOS)

/// Starter questions on the iPhone Home. Only what the phone really does on its own (App Store 2.3);
/// a paired Mac adds its screen.
enum PhoneSuggestions {
    static func list(vi: Bool, paired: Bool) -> [String] {
        if vi {
            return [paired ? "Trên màn hình Mac đang có gì?" : "Hà Nội hôm nay thời tiết thế nào?",
                    "Tìm tin tức mới nhất trên mạng",
                    "Giúp viết một tin nhắn ngắn"]
        }
        return [paired ? "What's on my Mac's screen?" : "What's the weather in Hanoi today?",
                "Search the web for the latest news",
                "Help me write a short message"]
    }
}
