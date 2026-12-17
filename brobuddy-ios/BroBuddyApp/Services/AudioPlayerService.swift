import Foundation
import AVFoundation
import Combine

enum SpeechMarkup {
    static func strip(_ text: String) -> String {
        let noStars = text.replacingOccurrences(of: "*", with: "")
        return noStars
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Plays streamed neural TTS WAV audio bytes received from `/ws/agent`,
/// provides native Apple `AVSpeechSynthesizer` fallback when offline or on error,
/// and publishes normalized voice amplitude levels for the HUD visualizer.
@MainActor
public final class AudioPlayerService: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentSpokenText: String = ""
    /// Playback level lives in its own meter so a 20 Hz tick does not re-render every
    /// view that observes this service. Meter views observe `levelMeter` directly.
    public let levelMeter = LevelMeter()
    public private(set) var audioLevel: Double {
        get { levelMeter.level }
        set { levelMeter.set(newValue) }
    }
    @Published public var isMuted: Bool = false
    @Published public var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate
    @Published public var speechPitch: Float = 1.0
    @Published public var selectedVoiceIdentifier: String = ""
    public var appLanguage: String = "en" {
        didSet {
            let norm = appLanguage.lowercased().hasPrefix("vi") ? "vi" : "en"
            if appLanguage != norm { appLanguage = norm; return }
            selectVoiceForLanguage()
        }
    }
    public var localeTag: String { appLanguage == "vi" ? "vi-VN" : "en-US" }

    public var lastSpokenText: String { currentSpokenText }

    private var audioPlayer: AVAudioPlayer?
    private var meterTask: Task<Void, Never>?
    private var localSpeechMeterTask: Task<Void, Never>?
    private var playbackQueue: [(text: String, data: Data)] = []
    private var activeUtterance: AVSpeechUtterance?
    var queuedChunkCount: Int { playbackQueue.count }
    private let localSynthesizer = AVSpeechSynthesizer()
    private var fishTask: Task<Void, Never>?

    /// Set by AgentWebSocketClient: tells the server to stop this run's speech.
    /// The flag says whether anything was playing or queued when the user cut in.
    public var onInterrupt: ((Bool) -> Void)?
    private var speechStartObserver: NSObjectProtocol?

    public override init() {
        super.init()
        localSynthesizer.delegate = self
        selectDefaultVoice()
        configureAudioSessionIfNeeded()
        // Any voice input (push-to-talk, hotkey, "BroBuddy" over a reply) cuts BroBuddy off.
        speechStartObserver = NotificationCenter.default.addObserver(
            forName: .brobuddyUserStartedSpeaking, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.interruptSpeech() }
        }
        #if os(iOS)
        Task { await CloudVoiceService.refreshEndpoint() }  // where Hải Đăng lives today
        #endif
    }

    /// Barge-in: the user started talking. Stops audio at once, drops everything queued,
    /// and asks the server to stop the rest of this reply. A running tool keeps running.
    public func interruptSpeech() {
        let wasActive = isPlaying || !playbackQueue.isEmpty || fishTask != nil
        stopPlayback()
        onInterrupt?(wasActive)
    }

    private func selectDefaultVoice() {
        selectVoiceForLanguage()
    }

    private func selectVoiceForLanguage() {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        let prefix = appLanguage == "vi" ? "vi" : "en"
        let matching = voices.filter { $0.language.lowercased().hasPrefix(prefix) }
        if prefix == "en" {
            for name in ["Daniel", "Samantha", "Alex"] {
                if let voice = matching.first(where: { $0.name == name }) {
                    selectedVoiceIdentifier = voice.identifier
                    return
                }
            }
            if let compact = matching.first(where: { $0.identifier.contains(".compact.") || $0.quality == .default }) {
                selectedVoiceIdentifier = compact.identifier
                return
            }
        } else if let linh = matching.first(where: { $0.name == "Linh" }) {
            selectedVoiceIdentifier = linh.identifier
            return
        }
        if let voice = matching.first {
            selectedVoiceIdentifier = voice.identifier
        }
    }

    public var availableVoicesForLanguage: [AVSpeechSynthesisVoice] {
        let prefix = appLanguage == "vi" ? "vi" : "en"
        let matching = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.lowercased().hasPrefix(prefix) }
        return matching.isEmpty ? availableEnglishVoices : matching
    }

    public var availableEnglishVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.starts(with: "en") }
    }

    /// Enqueues and plays a Base64-encoded WAV/MP3 audio payload from BroBuddy TTS.
    /// If decoding fails, falls back directly to native Apple TTS.
    public func playBase64Audio(_ base64Audio: String, text: String = "") {
        guard !isMuted else { return }
        let cleaned: String
        if let commaIdx = base64Audio.firstIndex(of: ",") {
            cleaned = String(base64Audio[base64Audio.index(after: commaIdx)...])
        } else {
            cleaned = base64Audio
        }

        if let audioData = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters), !audioData.isEmpty {
            enqueueAudioData(audioData, text: SpeechMarkup.strip(text))
        } else if !text.isEmpty {
            enqueueSpeech(text)
        }
    }

    /// Enqueues raw MP3/WAV `Data` for sequential playback.
    public func enqueueAudioData(_ data: Data, text: String = "") {
        guard !isMuted, !data.isEmpty else { return }
        playbackQueue.append((text: SpeechMarkup.strip(text), data: data))
        if !isPlaying {
            playNextInQueue()
        }
    }

    /// Plays text locally using Apple's high-fidelity `AVSpeechSynthesizer`.
    public func speakWithLocalFallback(text: String) {
        guard !isMuted, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        stopPlayback()
        enqueueSpeech(text)
    }

    /// Native acknowledgments and streamed audio share one ordered queue.
    public func enqueueSpeech(_ text: String) {
        let spoken = SpeechMarkup.strip(text)
        guard !isMuted, !spoken.isEmpty else { return }
        playbackQueue.append((text: spoken, data: Data()))
        if !isPlaying { playNextInQueue() }
    }

    /// Speaks a chat reply. On iPhone, Vietnamese tries the Hải Đăng cloud voice, then Fish
    /// (with a key), then the iPhone voice; English tries Fish, then the iPhone voice.
    /// A reply never switches voice once it has started speaking.
    public func speakReply(_ text: String) {
        guard !isMuted else { return }
        #if os(iOS)
        let routes = CloudVoiceService.routes(language: appLanguage, engine: PhoneVoiceService.engine,
                                              hasCloud: CloudVoiceService.endpoint != nil,
                                              fishActive: PhoneVoiceService.fishActive)
        if routes != [.system] {
            fishTask?.cancel()
            let language = appLanguage
            fishTask = Task { [weak self] in
                for route in routes {
                    if route == .system {
                        self?.enqueueSpeech(text)
                        return
                    }
                    let pieces = route == .cloud ? CloudVoiceService.chunks(text) : PhoneVoiceService.chunks(text)
                    var spokeAny = false
                    for piece in pieces {
                        do {
                            let data = route == .cloud
                                ? try await CloudVoiceService.synthesize(piece)
                                : try await PhoneVoiceService.synthesize(piece, language: language)
                            guard !Task.isCancelled, let self else { return }
                            self.enqueueAudioData(data, text: piece)
                            spokeAny = true
                        } catch {
                            guard !Task.isCancelled else { return }
                            if spokeAny { return }  // never change voice mid-reply
                            break
                        }
                    }
                    if spokeAny { return }
                }
            }
            return
        }
        #endif
        enqueueSpeech(text)
    }

    private func startNativeSpeech(_ text: String) {
        configureAudioSessionIfNeeded()

        let spoken = SpeechMarkup.strip(text)
        guard !spoken.isEmpty else {
            playNextInQueue()
            return
        }
        // The caption keeps the written text; the voice gets numbers and dates as words.
        let utterance = AVSpeechUtterance(string: VietnameseSpeechText.forSpeech(spoken, language: appLanguage))
        utterance.rate = speechRate
        utterance.pitchMultiplier = speechPitch

        let prefix = appLanguage == "vi" ? "vi" : "en"
        if let voice = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier),
           voice.language.lowercased().hasPrefix(prefix) {
            utterance.voice = voice
        } else if appLanguage == "vi" {
            utterance.voice = AVSpeechSynthesisVoice(language: "vi-VN")
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "en-GB")
                ?? AVSpeechSynthesisVoice(language: "en-US")
        }

        currentSpokenText = spoken
        isPlaying = true
        startLocalSpeechMeterLoop()
        activeUtterance = utterance
        localSynthesizer.speak(utterance)
    }

    /// Tests the active voice configuration with a classic BroBuddy activation phrase.
    public func testVoice(text: String = "All systems operational, sir. BroBuddy online.") {
        speakWithLocalFallback(text: text)
    }

    /// Stops any active voice playback and clears the queue.
    public func stopPlayback() {
        fishTask?.cancel()
        fishTask = nil
        playbackQueue.removeAll()
        meterTask?.cancel()
        meterTask = nil
        localSpeechMeterTask?.cancel()
        localSpeechMeterTask = nil

        activeUtterance = nil
        if localSynthesizer.isSpeaking {
            localSynthesizer.stopSpeaking(at: .immediate)
        }

        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        currentSpokenText = ""
        audioLevel = 0.0
    }

    private func playNextInQueue() {
        guard !playbackQueue.isEmpty else {
            isPlaying = false
            currentSpokenText = ""
            audioLevel = 0.0
            meterTask?.cancel()
            meterTask = nil
            return
        }

        let nextItem = playbackQueue.removeFirst()
        if nextItem.data.isEmpty {
            startNativeSpeech(nextItem.text)
            return
        }
        do {
            configureAudioSessionIfNeeded()
            let player = try AVAudioPlayer(data: nextItem.data)
            player.delegate = self
            player.isMeteringEnabled = true
            player.prepareToPlay()

            self.audioPlayer = player
            self.currentSpokenText = nextItem.text
            self.isPlaying = player.play()
            if self.isPlaying {
                startMeterLoop()
            } else {
                startNativeSpeech(nextItem.text)
            }
        } catch {
            if !nextItem.text.isEmpty {
                startNativeSpeech(nextItem.text)
            } else {
                playNextInQueue()
            }
        }
    }

    private func startMeterLoop() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000) // 20 Hz meter update
                guard !Task.isCancelled, let self, let player = self.audioPlayer, player.isPlaying else {
                    break
                }
                player.updateMeters()
                let power = player.averagePower(forChannel: 0) // -160 dB to 0 dB
                let clamped = max(-50.0, min(0.0, Double(power)))
                let normalized = (clamped + 50.0) / 50.0
                self.audioLevel = normalized
            }
        }
    }

    private func startLocalSpeechMeterLoop() {
        localSpeechMeterTask?.cancel()
        localSpeechMeterTask = Task { [weak self] in
            var phase: Double = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled, let self, self.localSynthesizer.isSpeaking else { break }
                phase += 0.4
                let oscillation = (sin(phase) + 1.0) / 2.0
                let randomized = oscillation * 0.5 + Double.random(in: 0.2...0.5)
                self.audioLevel = min(1.0, max(0.1, randomized))
            }
        }
    }

    private func configureAudioSessionIfNeeded() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            // voiceChat turns on echo cancellation, so the mic can hear the user over BroBuddy.
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            // Audio session configuration is best-effort on simulator/background states
        }
        #endif
    }

    // MARK: - AVAudioPlayerDelegate

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.audioPlayer = nil
            self.playNextInQueue()
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.audioPlayer === player else { return }
            self.audioPlayer = nil
            if !self.currentSpokenText.isEmpty {
                self.startNativeSpeech(self.currentSpokenText)
            } else {
                self.playNextInQueue()
            }
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance else { return }
            self.isPlaying = true
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance else { return }
            self.activeUtterance = nil
            self.localSpeechMeterTask?.cancel()
            self.localSpeechMeterTask = nil
            self.audioLevel = 0.0
            self.isPlaying = false
            self.currentSpokenText = ""
            self.playNextInQueue()
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === utterance else { return }
            self.activeUtterance = nil
            self.localSpeechMeterTask?.cancel()
            self.localSpeechMeterTask = nil
            self.audioLevel = 0.0
            self.isPlaying = false
            self.currentSpokenText = ""
        }
    }
}
