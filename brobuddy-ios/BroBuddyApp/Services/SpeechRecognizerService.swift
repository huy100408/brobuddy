import Foundation
import AVFoundation
import Speech
import Combine
#if os(iOS)
import AudioToolbox
import UIKit
#else
import AppKit
#endif

/// Short listen-start cue (beep.mp3 equivalent), synthesized locally
/// with no audio asset so it works on iOS + macOS.
public enum ListenBeep {
    public static func play() {
        Task.detached(priority: .userInitiated) {
            #if os(iOS)
            AudioServicesPlaySystemSound(1113)
            #else
            NSSound.beep()
            #endif
        }
    }
}

public extension Notification.Name {
    /// Posted the moment the user starts talking to BroBuddy. AudioPlayerService
    /// observes it and stops speaking (barge-in).
    static let brobuddyUserStartedSpeaking = Notification.Name("BroBuddyUserStartedSpeaking")
}

/// Provides real-time Speech-to-Text for both Push-to-Talk and Hands-Free ("Hey BroBuddy") voice modes.
@MainActor
public final class SpeechRecognizerService: ObservableObject {
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var isHandsFreeMode: Bool = false
    @Published public private(set) var liveTranscript: String = ""
    /// Mic level (~47 Hz) lives in its own meter so it does not re-render every view that
    /// observes this service. Meter views observe `levelMeter` directly.
    public let levelMeter = LevelMeter()
    public private(set) var micLevel: Double {
        get { levelMeter.level }
        set { levelMeter.set(newValue) }
    }
    @Published public private(set) var permissionGranted: Bool = false
    @Published public private(set) var errorMessage: String?

    public var isRecording: Bool { isListening }
    public var handsFreeModeEnabled: Bool { isHandsFreeMode }

    public var onFinalCommandDetected: ((String) -> Void)?
    public var onCommandRecognized: ((String) -> Void)? {
        get { onFinalCommandDetected }
        set { onFinalCommandDetected = newValue }
    }
    public var appLanguage: String = "en" {
        didSet {
            let norm = appLanguage.lowercased().hasPrefix("vi") ? "vi" : "en"
            // Assigning inside didSet doesn't invoke the observer again.
            // Normalize, then still queue/configure the requested locale.
            if appLanguage != norm { appLanguage = norm }
            if isListening {
                queuedLanguage = norm
                return
            }
            queuedLanguage = nil
            configureRecognizerLocale()
        }
    }
    /// Locale to apply after the live session ends, without cancelling an utterance.
    private var queuedLanguage: String?
    public var localeTag: String { appLanguage == "vi" ? "vi-VN" : "en-US" }

    /// True once the live transcript looks Vietnamese, so the caller can flip
    /// the reply language before the command is sent.
    public var transcriptLooksVietnamese: Bool {
        SpeechLanguage.looksVietnamese(liveTranscript)
    }

    private var speechRecognizer: SFSpeechRecognizer? = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceCommitTask: Task<Void, Never>?
    private var lastDispatchedCommand: String = ""
    private var awaitingCommand = false
    private var ducked = false
    private var isPushToTalkSession = false
    private var recognitionFinished = false
    private var sessionID = UUID()
    private var handsFreeRestartTask: Task<Void, Never>?
    /// Push-to-talk runs on Whisper once its model is loaded; Apple's recognizer
    /// covers push-to-talk until then and always handles hands-free "Hey BroBuddy".
    private var whisperReady = false
    private var whisperCollector: WhisperPCMCollector?
    /// Mac push-to-talk on Whisper: a live partial transcript about every second (act while talking).
    private var whisperPartials: Task<Void, Never>?

    public init() {
        NotificationCenter.default.addObserver(forName: .whisperModelReady, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.whisperReady = true }
        }
        #if os(iOS)
        // The microphone never runs in the background: the app keeps only spoken replies alive
        // (UIBackgroundModes audio), so listening stops when the app leaves the screen.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appEnteredBackground() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appReturned() }
        }
        #endif
        Task { [weak self] in
            #if os(iOS)
            // The 492 MB model is not fetched behind the user's back on iPhone: it downloads only after
            // they ask for it in Settings > Voice. Until then Apple's recognizer handles push-to-talk.
            guard WhisperEngine.isInstalled else { return }
            #endif
            let ready = await WhisperEngine.shared.prepare()
            self?.whisperReady = ready
        }
    }

    #if os(iOS)
    private var resumeHandsFreeOnForeground = false

    private func appEnteredBackground() {
        guard isListening || isHandsFreeMode else { return }
        resumeHandsFreeOnForeground = isHandsFreeMode
        stopAllListening()
    }

    private func appReturned() {
        guard resumeHandsFreeOnForeground else { return }
        resumeHandsFreeOnForeground = false
        setHandsFree(true)
    }
    #endif

    private func configureRecognizerLocale() {
        guard !isListening else { return }
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: localeTag))
    }

    /// Reads grants without displaying a permission dialog.
    @discardableResult
    public func refreshPermissionStatus() -> Bool {
        permissionGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        return permissionGranted
    }

    /// Requests microphone and speech recognition permissions from the user.
    public func requestPermissions() {
        Task {
            _ = await requestPermissionsAndWait()
        }
    }

    /// Asynchronously requests microphone and speech recognition permissions, returning success status.
    public func requestPermissionsAndWait() async -> Bool {
        let authStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }

        let speechAllowed = (authStatus == .authorized)
        #if os(iOS)
        let micAllowed = await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
        let totalAllowed = speechAllowed && micAllowed
        #else
        let micAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        let totalAllowed = speechAllowed && micAllowed
        #endif

        self.permissionGranted = totalAllowed
        if !totalAllowed {
            self.errorMessage = "Microphone and Speech Recognition permissions are required for voice HUD."
        } else {
            self.errorMessage = nil
        }
        return totalAllowed
    }

    /// Permissions for push-to-talk: the microphone, plus Apple Speech Recognition only
    /// while Whisper is not loaded (Whisper runs on-device and needs no speech permission).
    public func requestPushToTalkPermissionsAndWait() async -> Bool {
        let all = await requestPermissionsAndWait()
        if all || !whisperReady { return all }
        let micAllowed: Bool
        #if os(iOS)
        micAllowed = AVAudioSession.sharedInstance().recordPermission == .granted
        #else
        micAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        #endif
        if micAllowed { errorMessage = nil }
        return micAllowed
    }

    /// Stable entry point for hold-to-talk callers (window button, global hotkey):
    /// cuts BroBuddy off and starts listening.
    public func startListening() {
        startPushToTalk()
    }

    /// Ends a startListening() session and returns what was heard, or nil.
    public func stopListening() async -> String? {
        await finishPushToTalk()
    }

    /// Starts Push-to-Talk recording. Does not disable Hear Me.
    public func startPushToTalk() {
        guard !isPushToTalkSession else { return }
        // Never cut off a spoken reply for an utterance that cannot be recorded at all
        // (permission denied or restricted). The barge-in notification fires after this check.
        if let blocked = Self.voicePermissionProblem(needsSpeechRecognition: !whisperReady) {
            errorMessage = blocked
            return
        }
        NotificationCenter.default.post(name: .brobuddyUserStartedSpeaking, object: self)
        // Keep Hear Me enabled, but only the explicit commit may send this utterance.
        // Start a fresh transcript rather than inheriting wake-word capture.
        stopRecordingSession()
        awaitingCommand = false
        isPushToTalkSession = true
        ListenBeep.play()
        startRecordingSession()
    }

    /// A user-facing reason push-to-talk cannot record, or nil when it can.
    private static func voicePermissionProblem(needsSpeechRecognition: Bool) -> String? {
        let speech = SFSpeechRecognizer.authorizationStatus()
        if needsSpeechRecognition && (speech == .denied || speech == .restricted) {
            return "Speech Recognition is off for BroBuddy. Turn it on in System Settings → Privacy & Security → Speech Recognition."
        }
        #if os(iOS)
        if AVAudioSession.sharedInstance().recordPermission == .denied {
            return "Microphone is off for BroBuddy. Turn it on in Settings → Privacy & Security → Microphone."
        }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted:
            return "Microphone is off for BroBuddy. Turn it on in System Settings → Privacy & Security → Microphone."
        default: break
        }
        #endif
        return nil
    }

    /// Stops the mic, waits briefly for the recognizer to finish the last words,
    /// and returns the transcript for the caller to send once.
    /// This method never invokes the shared hands-free command callback.
    public func finishPushToTalk() async -> String? {
        guard isPushToTalkSession else { return stopPushToTalkAndCommit() }
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        whisperPartials?.cancel()
        whisperPartials = nil
        if let collector = whisperCollector {
            whisperCollector = nil
            isListening = false
            micLevel = 0.0
            liveTranscript = await WhisperEngine.shared.transcribe(collector.take(), language: appLanguage)
            return stopPushToTalkAndCommit()
        }
        recognitionRequest?.endAudio()
        let deadline = Date().addingTimeInterval(1.5)
        while !recognitionFinished && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return stopPushToTalkAndCommit()
    }

    /// Stops recording at once and returns the transcript heard so far.
    @discardableResult
    public func stopPushToTalkAndCommit() -> String? {
        let finalTranscript = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let keepHF = isHandsFreeMode
        awaitingCommand = false
        isPushToTalkSession = false
        stopRecordingSession()
        liveTranscript = ""
        if keepHF {
            isHandsFreeMode = true
            restartHandsFreeSessionAfterDelay()
        }
        return finalTranscript.isEmpty ? nil : finalTranscript
    }

    /// Toggles continuous hands-free wake-word ("Hey BroBuddy") listening mode.
    public func toggleHandsFreeMode() {
        setHandsFree(!isHandsFreeMode)
    }

    public func setHandsFree(_ on: Bool) {
        ducked = false
        awaitingCommand = false
        if on {
            isHandsFreeMode = true
            if !isListening {
                ListenBeep.play()
                startRecordingSession()
            }
        } else {
            isHandsFreeMode = false
            stopRecordingSession()
        }
    }

    /// While BroBuddy is speaking, the wake word must not fire on TTS. On iOS the session runs in
    /// echo-cancelled voiceChat mode, so it keeps listening and "BroBuddy" interrupts the reply.
    /// The Mac has no echo cancellation here, so its mic stays off until the reply ends.
    public func duckHandsFree() {
        guard isHandsFreeMode else { return }
        ducked = true
        silenceCommitTask?.cancel()
        #if os(iOS)
        if !isListening { startRecordingSession() }
        #else
        stopRecordingSession()
        #endif
        isHandsFreeMode = true
    }

    public func resumeHandsFree() {
        guard isHandsFreeMode || ducked else { return }
        ducked = false
        isHandsFreeMode = true
        awaitingCommand = false
        if !isListening {
            startRecordingSession()
        }
    }

    public func stopAllListening() {
        isHandsFreeMode = false
        awaitingCommand = false
        ducked = false
        stopRecordingSession()
    }

    private func startRecordingSession() {
        #if os(iOS)
        // Never open the microphone while the app is in the background.
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        handsFreeRestartTask?.cancel()
        handsFreeRestartTask = nil
        silenceCommitTask?.cancel()
        sessionID = UUID()
        let currentSessionID = sessionID
        recognitionTask?.cancel()
        recognitionTask = nil
        liveTranscript = ""
        recognitionFinished = false

        if isPushToTalkSession && whisperReady {
            startWhisperRecording()
            return
        }
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognizer is currently unavailable."
            isPushToTalkSession = false
            return
        }

        do {
            #if os(iOS)
            let audioSession = AVAudioSession.sharedInstance()
            // voiceChat (not measurement) enables echo cancellation for barge-in.
            try audioSession.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth]
            )
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            #endif

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            // Hands-free streams the mic continuously: keep that audio on this device whenever
            // the recognizer can do it, instead of sending it to Apple's servers all day.
            if isHandsFreeMode && recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            self.recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
                request.append(buffer)
                let rms = Self.computeNormalizedRMS(from: buffer)
                Task { @MainActor [weak self] in
                    self?.micLevel = rms
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true
            errorMessage = nil

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == currentSessionID else { return }
                    if let result {
                        let text = result.bestTranscription.formattedString
                        self.liveTranscript = text
                                if self.isHandsFreeMode {
                            self.evaluateHandsFreeWakeWord(in: text)
                        }
                    }
                    if error != nil || (result?.isFinal ?? false) {
                        self.recognitionFinished = true
                        if self.isHandsFreeMode && self.isListening && !self.isPushToTalkSession {
                            self.restartHandsFreeSessionAfterDelay()
                        }
                    }
                }
            }
        } catch {
            errorMessage = "Could not start audio capture: \(error.localizedDescription)"
            isPushToTalkSession = false
            stopRecordingSession()
        }
    }

    /// Push-to-talk capture for Whisper: buffers the mic, transcribes on release.
    private func startWhisperRecording() {
        do {
            #if os(iOS)
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            #endif
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard let collector = WhisperPCMCollector(input: format) else {
                throw NSError(domain: "BroBuddy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported microphone format."])
            }
            whisperCollector = collector
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                collector.append(buffer)
                let rms = Self.computeNormalizedRMS(from: buffer)
                Task { @MainActor [weak self] in
                    self?.micLevel = rms
                }
            }
            audioEngine.prepare()
            try audioEngine.start()
            isListening = true
            errorMessage = nil
            #if os(macOS)
            startWhisperPartials(collector)
            #endif
        } catch {
            errorMessage = "Could not start audio capture: \(error.localizedDescription)"
            isPushToTalkSession = false
            stopRecordingSession()
        }
    }

    #if os(macOS)
    /// Whisper only transcribes on release, so act-while-talking would never see a partial. Every
    /// ~1.2 s the audio so far is transcribed (skipped under 0.8 s of audio); a partial from an
    /// earlier recording can never land (the collector identity is checked).
    private func startWhisperPartials(_ collector: WhisperPCMCollector) {
        whisperPartials?.cancel()
        whisperPartials = Task { @MainActor [weak self] in
            var pause: UInt64 = 1_200_000_000
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pause)
                guard let self, !Task.isCancelled, self.whisperCollector === collector else { return }
                let samples = collector.peek()
                guard samples.count >= 12_800 else { continue }
                let started = Date()
                let text = await WhisperEngine.shared.transcribe(samples, language: self.appLanguage)
                // The final transcript queues behind a running partial: on slow Macs/models (Turbo on an
                // M1 takes ~2.4 s) wait twice as long as the last partial took, so release rarely waits.
                pause = Self.partialPause(lastTook: Date().timeIntervalSince(started))
                guard Self.partialIsCurrent(cancelled: Task.isCancelled, live: self.whisperCollector, origin: collector) else { return }
                self.liveTranscript = text
            }
        }
    }

    /// A partial may only land while its own recording is still live: release (or a new recording)
    /// clears/replaces the collector before the final transcript is written, so it is never overwritten.
    nonisolated static func partialPause(lastTook seconds: TimeInterval) -> UInt64 {
        UInt64(max(1.2, min(6, seconds * 2)) * 1_000_000_000)
    }

    nonisolated static func partialIsCurrent(cancelled: Bool, live: WhisperPCMCollector?, origin: WhisperPCMCollector) -> Bool {
        !cancelled && live === origin
    }
    #endif

    private func stopRecordingSession() {
        silenceCommitTask?.cancel()
        silenceCommitTask = nil
        whisperPartials?.cancel()
        whisperPartials = nil
        whisperCollector = nil

        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
        micLevel = 0.0
        if let queued = queuedLanguage {
            queuedLanguage = nil
            if queued != appLanguage {
                appLanguage = queued
            } else {
                configureRecognizerLocale()
            }
        }
    }

    private func evaluateHandsFreeWakeWord(in transcript: String) {
        if ducked {
            // Barge-in: "BroBuddy" over a reply stops it and the rest becomes the command.
            guard Self.containsBroBuddy(transcript) else { return }
            ducked = false
            NotificationCenter.default.post(name: .brobuddyUserStartedSpeaking, object: self)
        }
        let command: String?
        if awaitingCommand {
            let stripped = Self.stripWakePrefix(transcript)
            if stripped.count >= 3 {
                command = stripped
            } else if Self.containsBroBuddy(transcript) {
                return
            } else {
                return
            }
        } else if let after = Self.commandAfterWake(transcript) {
            if after.count >= 3 {
                command = after
            } else {
                awaitingCommand = true
                ListenBeep.play()
                return
            }
        } else {
            return
        }

        guard let command, command != lastDispatchedCommand else { return }
        silenceCommitTask?.cancel()
        silenceCommitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_400_000_000) // 1.4s pause after speaking commits command
            guard !Task.isCancelled, let self, self.isHandsFreeMode else { return }
            self.awaitingCommand = false
            self.lastDispatchedCommand = command
            self.onFinalCommandDetected?(command)
            self.liveTranscript = ""
            self.restartHandsFreeSessionAfterDelay()
        }
    }

    /// The wake word. Speech recognizers often split or soften the name ("bro buddy", "bro body"),
    /// so those spellings count too. The old name still wakes it for people who are used to it.
    private static let wakeWordPattern = #"\b(?:bro\s?(?:buddy|body)|jarvis)\b"#
    private static let wakeGreetingPattern = #"\b(?:hey|yo|okay|ok|hi)\s+(?:bro\s?(?:buddy|body)|jarvis)\b"#

    private static func containsBroBuddy(_ transcript: String) -> Bool {
        transcript.lowercased().range(of: wakeWordPattern, options: .regularExpression) != nil
    }

    private static func commandAfterWake(_ transcript: String) -> String? {
        let lower = transcript.lowercased()
        guard let range = lower.range(of: wakeWordPattern, options: .regularExpression) else {
            return nil
        }
        return String(transcript[range.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func stripWakePrefix(_ transcript: String) -> String {
        var t = transcript
        let lower = t.lowercased()
        if let range = lower.range(of: wakeGreetingPattern, options: .regularExpression)
            ?? lower.range(of: wakeWordPattern, options: .regularExpression) {
            t = String(t[range.upperBound...])
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private func restartHandsFreeSessionAfterDelay() {
        stopRecordingSession()
        isHandsFreeMode = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, self.isHandsFreeMode else { return }
            self.startRecordingSession()
        }
    }

    private nonisolated static func computeNormalizedRMS(from buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData?[0] else { return 0.0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0.0 }

        var sumSquares: Float = 0.0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sumSquares += sample * sample
        }
        let rms = sqrt(sumSquares / Float(frameLength))
        return min(max(Double(rms) * 8.0, 0.0), 1.0)
    }
}

/// Mirrors the server's detect_language so the client can switch STT locale
/// before the command is sent. One tone mark, or two bare Vietnamese words.
enum SpeechLanguage {
    private static let marks = CharacterSet(charactersIn:
        "àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ")
    private static let words: Set<String> = [
        "toi", "ban", "khong", "duoc", "giup", "mo", "dong", "bat", "tat", "hay",
        "lam", "cho", "voi", "nhe", "nha", "gi", "nao", "dau", "bao", "nhieu",
        "hom", "nay", "mai", "qua", "thoi", "tiet", "nhac", "bai", "hat", "phat",
        "tim", "kiem", "xem", "noi", "dung", "roi", "cam", "on", "chao", "xin",
        "vui", "long", "ngay", "bay", "gio", "sang", "toi", "trua", "dem"
    ]

    static func looksVietnamese(_ text: String) -> Bool {
        if text.rangeOfCharacter(from: marks) != nil { return true }
        let tokens = Set(text.lowercased().components(separatedBy: CharacterSet.letters.inverted))
        return tokens.intersection(words).count >= 2
    }
}
