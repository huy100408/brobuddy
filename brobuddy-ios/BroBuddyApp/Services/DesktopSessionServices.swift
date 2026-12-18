#if os(macOS)
import Combine
import Foundation

/// Retained by the app, not a window. All desktop surfaces use these same services.
@MainActor
final class DesktopSessionServices: ObservableObject {
    static let shared = DesktopSessionServices()
    let audioPlayer: AudioPlayerService
    let speechRecognizer: SpeechRecognizerService
    let agentClient: AgentWebSocketClient
    lazy var companion = DesktopCompanion(client: agentClient)
    lazy var guide = DesktopGuideSurfaces(agent: agentClient, companion: companion) { [weak self] in self?.stopEverything() }
    private var subscriptions: Set<AnyCancellable> = []

    func activate() {
        guard !OnboardingState.needsSetup() else { return }
        companion.start()
        _ = guide // wave 2 surfaces listen from the first frame
        FastSession.shared.attach(agentClient) // wave 5 speed setting, ticker, act while talking
        let agent = agentClient
        DesktopVoiceBridge.shared.attach(agent: agent, speech: speechRecognizer, audio: audioPlayer,
                                         send: { [weak agent] in agent?.sendCommand($0) })
        wireSafety()
    }

    private var safetyWired = false
    private var vi: Bool { agentClient.appLanguage == "vi" }

    /// Stop-everything and show/hide hotkeys stay live even while push-to-talk is paused.
    private func wireSafety() {
        guard !safetyWired else { return }
        safetyWired = true
        let shortcuts = DesktopShortcuts.shared
        shortcuts.handlers[.stopAll] = ({ [weak self] in self?.stopEverything() }, {})
        shortcuts.handlers[.toggleCompanion] = ({ [weak self] in
            guard let self else { return }
            let shown = self.companion.toggleShown()
            buddyAnnounce(shown ? (self.vi ? "BroBuddy đã quay lại" : "BroBuddy is back")
                                : (self.vi ? "Đã ẩn BroBuddy" : "BroBuddy is hidden"))
        }, {})
        shortcuts.handlers[.askAboutThis] = ({ [weak self] in self?.guide.askAboutThis() }, {})
        shortcuts.setLive(.stopAll, true)
        shortcuts.setLive(.toggleCompanion, true)
        shortcuts.setLive(.askAboutThis, true)
        let look = ScreenLookIndicator.shared
        agentClient.onStopAll = { [weak self] _ in self?.stopEverything(fromServer: true) }
        agentClient.onScreenCapture = { $0 ? look.start($1) : look.end($1) }
        look.onChange = { [weak self] looking in
            guard let self else { return }
            self.companion.setLooking(looking)
            if looking {
                DesktopVoiceBridge.shared.showIsland()
                buddyAnnounce(ScreenLookIndicator.announcement(vi: self.vi))
            }
        }
    }

    /// Instant and local first; see StopEverything.
    func stopEverything(fromServer: Bool = false) {
        let bridge = DesktopVoiceBridge.shared, agent = agentClient, speech = speechRecognizer, companion = companion
        StopEverything(
            stopMic: {
                bridge.cancelTalk()
                speech.stopPushToTalkAndCommit()
                speech.stopAllListening()
            },
            stopSpeech: { agent.silenceForStop() },
            hideOverlays: { [guide] in PointerOverlayController.shared.hide(); guide.stopEverythingLocal() },
            idleCompanion: { companion.stopEverything() },
            denyApprovals: { agent.closeApprovalsAsDenied() },
            notifyServer: { agent.sendStopAll() },
            confirm: { bridge.showStopped() }
        ).run(fromServer: fromServer)
    }

    private init() {
        let audio = AudioPlayerService()
        audioPlayer = audio
        speechRecognizer = SpeechRecognizerService()
        agentClient = AgentWebSocketClient(audioPlayer: audio)
        let agent = agentClient
        speechRecognizer.onCommandRecognized = { [weak agent] text in
            let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !command.isEmpty { agent?.sendCommand(command) }
        }
        audio.$isPlaying.removeDuplicates().sink { [weak self] playing in
            if playing { self?.speechRecognizer.duckHandsFree() }
            else { self?.speechRecognizer.resumeHandsFree() }
        }.store(in: &subscriptions)
    }
}
#endif
