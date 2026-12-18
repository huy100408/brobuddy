#if os(macOS)
import AppKit
import Combine
import Foundation

/// Shared presentation bridge; DesktopSessionServices owns the live services.
@MainActor
final class DesktopVoiceBridge: ObservableObject {
    static let shared = DesktopVoiceBridge()

    enum Status: String {
        case offline = "Offline"
        case idle = "Idle"
        case listening = "Listening"
        case thinking = "Thinking"
        case speaking = "Speaking"

        var symbol: String {
            switch self {
            case .offline: return "waveform.slash"
            case .idle: return "waveform"
            case .listening: return "mic.fill"
            case .thinking: return "ellipsis.circle"
            case .speaking: return "speaker.wave.2.fill"
            }
        }
    }

    static let menuBarOnlyKey = "jarvis.desktop.menuBarOnly"
    static let hotkeyPausedKey = "jarvis.desktop.hotkeyPaused"

    @Published private(set) var status: Status = .offline
    @Published private(set) var lastReply: String = ""
    @Published private(set) var isAttached = false
    /// A hotkey or menu push-to-talk is held (not the same as Hear Me's always-on mic).
    @Published private(set) var isTalking = false
    @Published private(set) var hotkeyAvailable = true
    @Published var hotkeyPaused: Bool = UserDefaults.standard.bool(forKey: hotkeyPausedKey) {
        didSet {
            UserDefaults.standard.set(hotkeyPaused, forKey: Self.hotkeyPausedKey)
            applyHotkey()
        }
    }
    @Published var menuBarOnly: Bool = UserDefaults.standard.bool(forKey: menuBarOnlyKey) {
        didSet {
            UserDefaults.standard.set(menuBarOnly, forKey: Self.menuBarOnlyKey)
            applyActivationPolicy()
        }
    }

    private weak var agent: AgentWebSocketClient?
    private weak var speech: SpeechRecognizerService?
    private weak var audio: AudioPlayerService?
    private var send: ((String) -> Void)?
    private var cancellables: Set<AnyCancellable> = []
    /// Start/stop steps run in order, so a press right after a release waits for the
    /// previous utterance to finish instead of being dropped by the recognizer.
    private var talkChain: Task<Void, Never>?
    /// Combined mic/playback level. Not `@Published`: the menu-bar glyph and island header
    /// observe this bridge, and a ~47 Hz level tick must not re-render them. Waveform
    /// observes `levelMeter`; animated views poll it per frame.
    let levelMeter = LevelMeter()
    var audioLevel: Double { levelMeter.level }
    @Published private(set) var caption = ""
    @Published private(set) var transcript: [HUDFeedItem] = []
    /// Latest step of the current turn (tool call/result/failure or a thought); nil before any.
    @Published private(set) var toolStep: HUDFeedItem?
    /// "Stopped. Nothing else will happen." is on show.
    @Published private(set) var stopped = false
    /// The server paused the task because the user took the mouse or keyboard.
    @Published private(set) var paused: PauseKind?
    private var stoppedTask: Task<Void, Never>?
    /// Bumped by stop everything: queued talk steps from before it never start or send.
    private var talkGeneration = 0
    private lazy var island = IslandPanelController(bridge: self)
    private lazy var orb = SpeakingOrbController(bridge: self) { [weak self] in self?.stopSpeaking() }
    private var orbHideTask: Task<Void, Never>?

    private init() {}

    /// Detach when the window that owned the services is gone.
    func detachIfServicesGone() {
        guard isAttached, agent == nil || speech == nil || audio == nil else { return }
        isAttached = false
        isTalking = false
        talkChain = nil
        send = nil
        cancellables.removeAll()
        status = .offline
        applyHotkey()
    }

    func attach(agent: AgentWebSocketClient, speech: SpeechRecognizerService,
                audio: AudioPlayerService, send: @escaping (String) -> Void) {
        self.agent = agent
        self.speech = speech
        self.audio = audio
        self.send = send
        isAttached = true
        cancellables.removeAll()

        Publishers.CombineLatest4(agent.$isConnected, agent.$executionState, speech.$isListening, audio.$isPlaying)
            .receive(on: RunLoop.main)
            .sink { [weak self] connected, state, listening, playing in
                let next = Self.status(connected: connected, state: state, listening: listening, playing: playing)
                self?.status = next
                self?.updateOrb(speaking: next == .speaking)
            }
            .store(in: &cancellables)

        agent.$feedItems
            .map { items in SpeechMarkup.strip(items.last(where: { $0.kind == .brobuddyVoice })?.detail ?? "") }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] text in self?.lastReply = text }
            .store(in: &cancellables)

        Publishers.CombineLatest(speech.levelMeter.$level, audio.levelMeter.$level)
            .receive(on: RunLoop.main)
            .sink { [weak self] mic, playback in self?.levelMeter.set(max(mic, playback)) }
            .store(in: &cancellables)
        Publishers.CombineLatest(speech.$liveTranscript, audio.$currentSpokenText)
            .receive(on: RunLoop.main)
            .sink { [weak self] heard, spoken in
                self?.caption = SpeechMarkup.strip(self?.status == .listening ? heard : spoken)
            }.store(in: &cancellables)
        agent.$feedItems.receive(on: RunLoop.main).sink { [weak self] items in
            self?.transcript = Array(items.suffix(40))
            self?.toolStep = Self.toolStep(in: items)
        }.store(in: &cancellables)

        DesktopShortcuts.shared.handlers[.pushToTalk] = ({ [weak self] in self?.beginTalk(fromHotkey: true) },
                                                          { [weak self] in self?.endTalk() })
        DesktopShortcuts.shared.handlers[.talkSession] = ({ [weak self] in self?.talkSessionPressed() }, {})
        // Act while talking: partial transcripts go to the server while push to talk is held, or after
        // the wake word in hands-free mode (never everything the room says).
        speech.$liveTranscript.receive(on: RunLoop.main).sink { [weak self, weak speech] heard in
            guard let self, let speech else { return }
            let lower = heard.lowercased()
            if self.isTalking || (speech.isHandsFreeMode && (lower.contains("brobuddy") || lower.contains("bro buddy"))) {
                FastSession.shared.heard(heard)
            }
        }.store(in: &cancellables)
        applyHotkey()
        Task { [weak self] in
            await DesktopShortcuts.shared.refreshClashes() // ctrl Space goes live only when macOS doesn't use it
            self?.applyHotkey()
        }
    }

    nonisolated static func toolStep(in items: [HUDFeedItem]) -> HUDFeedItem? {
        let step = items.last { [.userCommand, .toolCall, .toolResult, .error, .agentThought].contains($0.kind) }
        return step?.kind == .userCommand ? nil : step
    }

    #if DEBUG
    /// Snapshot harness only: pose the bridge without live services.
    func snapshotState(_ status: Status, caption: String = "", lastReply: String = "", items: [HUDFeedItem] = [],
                       stopped: Bool = false, looking: Bool = false, paused: PauseKind? = nil) {
        self.stopped = stopped
        self.paused = paused
        GuideSession.shared.snapshot(paused: paused)
        ScreenLookIndicator.shared.snapshot(looking)
        self.status = status
        self.caption = caption
        self.lastReply = lastReply
        transcript = Array(items.suffix(40))
        toolStep = Self.toolStep(in: items)
    }
    #endif

    nonisolated static func status(connected: Bool, state: BroBuddyExecutionState,
                                   listening: Bool, playing: Bool) -> Status {
        if !connected { return .offline }
        if listening { return .listening }
        if playing { return .speaking }
        switch state {
        case .thinking, .executingTool, .awaitingApproval: return .thinking
        case .speaking: return .speaking
        case .listening: return .listening
        default: return .idle
        }
    }

    /// Start listening. startListening() itself cuts off any reply being spoken
    /// (via brobuddyUserStartedSpeaking), so no separate interrupt is sent here.
    func beginTalk(fromHotkey: Bool = false) {
        // No ctrl Space session key on this Mac: push to talk is the session key, so pressing it while
        // BroBuddy works stops that run first (Skydive: the same key halts it), then listens.
        if fromHotkey, !isTalking, status == .thinking, !DesktopShortcuts.shared.talkSessionUsable {
            agent?.sendJSON(["type": "cancel"])
        }
        guard speech != nil, !isTalking else {
            if speech == nil { detachIfServicesGone() }
            return
        }
        island.show()
        isTalking = true
        let generation = talkGeneration
        enqueueTalkStep { [weak self] in
            guard let speech = self?.speech, await speech.requestPushToTalkPermissionsAndWait(),
                  self?.talkGeneration == generation else { return }
            speech.startListening()
        }
    }

    /// Stop listening and send whatever was heard through the HUD's send path.
    func endTalk() {
        guard speech != nil, isTalking else { return }
        isTalking = false
        let generation = talkGeneration
        enqueueTalkStep { [weak self] in
            guard let speech = self?.speech, self?.talkGeneration == generation else { return }
            if let cmd = await speech.stopListening()?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cmd.isEmpty, self?.talkGeneration == generation {
                FastSession.shared.utteranceEnded(sent: true)
                self?.send?(cmd)
            } else {
                FastSession.shared.utteranceEnded(sent: false) // undo an app opened while talking
            }
        }
    }

    /// Stop everything: drop the push-to-talk turn without sending what was heard.
    func cancelTalk() {
        talkGeneration += 1
        if isTalking { FastSession.shared.utteranceEnded(sent: false) }
        isTalking = false
        talkChain = nil
    }

    /// The friendly confirmation on the island, plus VoiceOver.
    func showStopped() {
        let vi = agent?.appLanguage == "vi"
        stopped = true
        island.show()
        buddyAnnounce(StopEverything.confirmation(vi: vi))
        stoppedTask?.cancel()
        stoppedTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.stopped = false
        }
    }

    func showIsland() { island.show() }

    func setPaused(_ kind: PauseKind?) {
        guard kind != paused else { return }
        paused = kind
        if let kind {
            island.show()
            buddyAnnounce(IslandMood.pausedText(kind, vi: agent?.appLanguage == "vi"))
        }
    }

    /// Barge-in from the orb: stop audio and ask the server to drop the rest of the reply.
    func stopSpeaking() {
        audio?.interruptSpeech()
    }

    private func updateOrb(speaking: Bool) {
        orbHideTask?.cancel()
        orbHideTask = nil
        if speaking {
            orb.show()
        } else {
            orbHideTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled else { return }
                self?.orb.hide()
            }
        }
    }

    func toggleTalk() {
        isTalking ? endTalk() : beginTalk()
    }

    /// Talk to BroBuddy (ctrl Space): press to talk, again to send; while BroBuddy works, stop it.
    func talkSessionPressed() {
        switch TalkSessionKey.press(listening: isTalking, busy: status == .thinking) {
        case .listen: beginTalk()
        case .send: endTalk()
        case .stop: DesktopSessionServices.shared.stopEverything()
        }
    }

    private func enqueueTalkStep(_ step: @escaping @MainActor () async -> Void) {
        let previous = talkChain
        talkChain = Task { @MainActor in
            await previous?.value
            await step()
        }
    }

    func openMainWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        for window in NSApplication.shared.windows where window.canBecomeMain {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applyActivationPolicy() {
        NSApplication.shared.setActivationPolicy(menuBarOnly ? .accessory : .regular)
    }

    func applyHotkey() {
        let shortcuts = DesktopShortcuts.shared
        hotkeyAvailable = shortcuts.setLive(.pushToTalk, !hotkeyPaused && isAttached)
        shortcuts.setLive(.talkSession, !hotkeyPaused && isAttached && shortcuts.talkSessionUsable)
    }
}
#endif
