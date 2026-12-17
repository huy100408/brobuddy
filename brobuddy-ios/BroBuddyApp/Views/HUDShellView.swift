import SwiftUI

/// Primary BroBuddy HUD: centered particle orb, in-HUD previews, no top tab bar.
struct HUDShellView: View {
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    @ObservedObject var language: LanguageManager
    @Binding var settings: ServerConnectionSettings
    /// Plain reference on purpose: stream stats are read through `ObserveScreen` so frame
    /// ticks re-render a label, not this whole view.
    let screenClient: ScreenWebSocketClient
    var onSaveAndReconnect: () -> Void
    var voiceOnly: Bool = false

    enum Sheet: Equatable {
        case none, settings, screen, comms, telemetry, knowledge
    }

    @State var sheet: Sheet = .none
    @State var commandInput: String = ""
    @State var typedUser: String = ""
    @State var typedResp: String = ""
    @State var pttDownAt: Date?
    @State var chatHidden = false
    @State var hideChatTask: Task<Void, Never>?
    @State var zoomedPic: (url: URL, title: String)?
    @State var attachedFiles: [FileAttachment] = []
    #if os(macOS)
    @StateObject private var permissions = PermissionCheckService()
    #endif

    var orbState: OrbVoiceState {
        if !agentClient.isConnected { return .offline }
        if speechRecognizer.isRecording { return .listening }
        if audioPlayer.isPlaying { return .speaking }
        switch agentClient.executionState {
        case .thinking, .executingTool: return .thinking
        case .listening: return .listening
        case .speaking: return .speaking
        default: return .idle
        }
    }

    var isRun: Bool {
        orbState != .idle || agentClient.executionState == .awaitingApproval
    }

    var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 12 { return "Good morning" }
        if hour < 18 { return "Good afternoon" }
        return "Good evening"
    }

    var lastUser: String {
        SpeechMarkup.strip(agentClient.feedItems.last(where: { $0.kind == .userCommand })?.detail ?? "")
    }

    var lastVoice: String {
        if !audioPlayer.currentSpokenText.isEmpty { return SpeechMarkup.strip(audioPlayer.currentSpokenText) }
        return SpeechMarkup.strip(agentClient.feedItems.last(where: { $0.kind == .brobuddyVoice })?.detail ?? "")
    }

    var latestEarth: EarthPayload? {
        let start = agentClient.feedItems.lastIndex(where: { $0.kind == .userCommand }) ?? 0
        for item in agentClient.feedItems[start...].reversed() {
            if let hud = item.hudPayload, let earth = EarthPayload.decode(hud) {
                return earth
            }
        }
        return nil
    }

    var latestMusic: MusicPayload? {
        let start = agentClient.feedItems.lastIndex(where: { $0.kind == .userCommand }) ?? 0
        for item in agentClient.feedItems[start...].reversed() {
            if let hud = item.hudPayload, let music = MusicPayload.decode(hud) {
                return music
            }
        }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            // Decoded once per pass (each access re-scans the feed JSON).
            let latestEarth = self.latestEarth
            let latestMusic = self.latestMusic
            let compact = geo.size.width < 700
            let orbSide: CGFloat = compact
                ? min(geo.size.width * 0.72, 280)
                : min(geo.size.width * 0.42, 480)

            ZStack {
                if !voiceOnly, let earth = latestEarth {
                    HUDCesiumGlobe(payload: earth, light: settings.isLightAppearance)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .id(HUDCesiumGlobe.routeId(payload: earth, light: settings.isLightAppearance))
                    RadialGradient(
                        colors: [.clear, (settings.isLightAppearance ? Color.white : Color.black).opacity(settings.isLightAppearance ? 0.10 : 0.16)],
                        center: .center,
                        startRadius: geo.size.height * 0.45,
                        endRadius: geo.size.height * 0.85
                    )
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
                }

                if voiceOnly || latestEarth == nil {
                    FibonacciOrbView(
                        state: orbState,
                        levels: [audioPlayer.levelMeter, speechRecognizer.levelMeter],
                        size: orbSide,
                        voice: voiceOnly
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .animation(.easeInOut(duration: 0.4), value: orbState)
                }

                if !voiceOnly {
                tacticalDeck(compact: compact, geo: geo)

                if let earth = latestEarth {
                    VStack {
                        HStack {
                            Spacer(minLength: 0)
                            HUDEarthCard(payload: earth)
                                .frame(maxWidth: compact ? 240 : 280)
                        }
                        .padding(.horizontal, compact ? 12 : 20)
                        .padding(.top, compact ? 56 : 64)
                        Spacer(minLength: 0)
                    }
                    .zIndex(20)
                    .allowsHitTesting(false)

                    if let music = latestMusic {
                        VStack {
                            HStack {
                                Spacer(minLength: 0)
                                HUDMusicCard(payload: music)
                                    .frame(maxWidth: compact ? 240 : 280)
                            }
                            .padding(.horizontal, compact ? 12 : 20)
                            .padding(.top, compact ? 200 : 220)
                            Spacer(minLength: 0)
                        }
                        .zIndex(20)
                        .allowsHitTesting(false)
                    }

                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            FibonacciOrbView(
                                state: orbState,
                                levels: [audioPlayer.levelMeter, speechRecognizer.levelMeter],
                                size: compact ? 150 : 210,
                                minimized: true
                            )
                            .padding(.trailing, compact ? 10 : 18)
                            .padding(.bottom, compact ? 92 : 112)
                        }
                    }
                    .zIndex(25)
                    .allowsHitTesting(false)
                }

                if latestEarth == nil {
                    if let music = latestMusic {
                        VStack {
                            HStack {
                                Spacer(minLength: 0)
                                HUDMusicCard(payload: music)
                                    .frame(maxWidth: compact ? 240 : 280)
                            }
                            .padding(.horizontal, compact ? 12 : 20)
                            .padding(.top, compact ? 56 : 64)
                            Spacer(minLength: 0)
                        }
                        .zIndex(20)
                        .allowsHitTesting(false)
                    } else {
                        VStack {
                            HStack {
                                Spacer(minLength: 0)
                                ObserveScreen(client: screenClient) { screen in
                                    HUDCornerPanel(
                                        linked: agentClient.isConnected,
                                        fps: screen.measuredFPS,
                                        voice: audioPlayer.isPlaying ? "Speaking" : "Quiet",
                                        state: orbState.rawValue.capitalized,
                                        music: latestMusic,
                                        compact: compact,
                                        streaming: screen.isConnected && screen.measuredFPS > 0
                                    )
                                }
                                .frame(maxWidth: compact ? 240 : 280)
                            }
                            .padding(.horizontal, compact ? 12 : 20)
                            // On a phone the chat starts at 56 pt, so the status pill sits above it instead of covering the first message.
                            .padding(.top, compact ? 8 : 64)
                            Spacer(minLength: 0)
                        }
                        .zIndex(20)
                        .allowsHitTesting(compact)
                    }
                }
                }

                VStack {
                    Spacer()
                    commandDock(compact: compact)
                }
                .zIndex(30)

                if let z = zoomedPic {
                    zoomOverlay(z)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(settings.isLightAppearance ? Color(red: 0.94, green: 0.96, blue: 0.98) : BroBuddyHUD.void)
        .preferredColorScheme(settings.isLightAppearance ? .light : .dark)
        .onChange(of: language.appLanguage) { _ in syncLanguage() }
        .onChange(of: settings.isLightAppearance) { _ in syncLanguage() }
        .onAppear {
            syncLanguage()
            #if !os(macOS)
            speechRecognizer.onCommandRecognized = { cmd in
                let t = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { send(t) }
            }
            #endif
            // Opening the HUD must not undo a skipped onboarding permission.
            if speechRecognizer.refreshPermissionStatus() && settings.handsFreeVoiceEnabled {
                speechRecognizer.setHandsFree(true)
            }
            #if os(macOS)
            Task { await permissions.refresh(settings: settings) }
            #endif
        }
        .onChange(of: lastUser) { newValue in
            chatHidden = false
            hideChatTask?.cancel()
            typedUser = ""
            if settings.hideChatOnNewCommand {
                typedResp = ""
            }
            typeIn(&typedUser, newValue)
        }
        .onChange(of: lastVoice) { newValue in
            chatHidden = false
            hideChatTask?.cancel()
            typedResp = ""
            typeIn(&typedResp, SpeechMarkup.strip(newValue))
        }
        .onChange(of: audioPlayer.isPlaying) { playing in
            if playing {
                speechRecognizer.duckHandsFree()
            } else if settings.handsFreeVoiceEnabled {
                speechRecognizer.resumeHandsFree()
                scheduleChatHide()
            } else {
                scheduleChatHide()
            }
        }
        .onChange(of: orbState) { state in
            if state == .idle {
                scheduleChatHide()
            } else {
                chatHidden = false
                hideChatTask?.cancel()
            }
        }
        #if os(macOS)
        .overlay(alignment: .top) {
            PermissionBanner(checker: permissions) {
                Task { await permissions.refresh(settings: settings) }
            }
            .padding(.top, 64)
        }
        #endif
        .overlay { sheetOverlay }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permissions.refresh(settings: settings) }
        }
        .onChange(of: agentClient.isConnected) { connected in
            if connected { Task { await permissions.refresh(settings: settings) } }
        }
        .onExitCommand { sheet = .none }
        #endif
    }

}
