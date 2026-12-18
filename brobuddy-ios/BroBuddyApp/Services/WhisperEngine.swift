import Foundation
import AVFoundation
import whisper

/// The loaded context, for the exit handler (C callbacks cannot capture the actor).
private var contextForExit: OpaquePointer?

extension Notification.Name {
    /// Posted once the speech model is loaded, so a recognizer created earlier can start using it.
    static let whisperModelReady = Notification.Name("BroBuddyWhisperModelReady")
}

/// The on-device speech models. Python twin: brobuddy_core/whisper_models.py (a test checks parity).
enum WhisperModelChoice: String, CaseIterable, Codable, Sendable {
    case turbo, medium, small

    /// Benchmark winner (scripts/bench_stt.py); new Mac installs get it. iPhone stays on Medium.
    static let defaultChoice: WhisperModelChoice = .turbo
    static let legacy: WhisperModelChoice = .medium

    var file: String {
        switch self {
        case .turbo: return "ggml-large-v3-turbo-q5_0.bin"
        case .medium: return "whisper-medium-q4_1.bin"
        case .small: return "ggml-small-q5_1.bin"
        }
    }

    var url: URL {
        switch self {
        case .turbo: return URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin")!
        case .medium: return URL(string: "https://blob.handy.computer/whisper-medium-q4_1.bin")!
        case .small: return URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small-q5_1.bin")!
        }
    }

    var sha256: String {
        switch self {
        case .turbo: return "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
        case .medium: return "79283fc1f9fe12ca3248543fbd54b73292164d8df5a16e095e2bceeaaabddf57"
        case .small: return "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        }
    }

    var bytes: Int64 {
        switch self {
        case .turbo: return 574_041_195
        case .medium: return 491_852_915
        case .small: return 190_085_487
        }
    }

    /// Decimal megabytes, like the long-standing "492 MB".
    var sizeDescription: String { "\(Int((Double(bytes) / 1_000_000).rounded())) MB" }
}

/// Picks the model file. Same rule as the server, so both load the same model.
struct WhisperModelStore {
    var base: URL
    var legacyBase: URL?

    static var live: WhisperModelStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return WhisperModelStore(base: support.appendingPathComponent("BroBuddy"), legacyBase: support.appendingPathComponent("JARVIS"))
    }

    var choiceFile: URL { base.appendingPathComponent("whisper/model.json") }

    /// The model is too big for the server's one-time folder move, so an install made before the
    /// rename may still keep it under the old folder name.
    func file(_ choice: WhisperModelChoice) -> URL {
        let model = base.appendingPathComponent("whisper/\(choice.file)")
        if let legacyBase, !FileManager.default.fileExists(atPath: model.path) {
            let old = legacyBase.appendingPathComponent("whisper/\(choice.file)")
            if FileManager.default.fileExists(atPath: old.path) { return old }
        }
        return model
    }

    func isInstalled(_ choice: WhisperModelChoice) -> Bool { FileManager.default.fileExists(atPath: file(choice).path) }

    /// The saved pick; with none saved an existing Medium download wins, so nobody re-downloads silently.
    var selected: WhisperModelChoice {
        if let data = try? Data(contentsOf: choiceFile),
           let saved = try? JSONDecoder().decode([String: String].self, from: data),
           let choice = saved["model"].flatMap(WhisperModelChoice.init(rawValue:)) { return choice }
        return isInstalled(.legacy) ? .legacy : .defaultChoice
    }

    var hasSavedChoice: Bool { FileManager.default.fileExists(atPath: choiceFile.path) }

    /// The pick, else an installed model (Medium first) while the pick is still downloading.
    var active: WhisperModelChoice {
        let pick = selected
        if isInstalled(pick) { return pick }
        return ([.legacy] + WhisperModelChoice.allCases).first(where: isInstalled) ?? pick
    }

    func select(_ choice: WhisperModelChoice) throws {
        try FileManager.default.createDirectory(at: choiceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(["model": choice.rawValue]).write(to: choiceFile, options: .atomic)
    }
}

/// Offline push-to-talk speech-to-text: whisper.cpp (the engine behind Handy) with the model picked in
/// Settings (Turbo, Medium or Small), which all cover English and Vietnamese.
actor WhisperEngine {
    static let shared = WhisperEngine()

    /// Vocabulary hint (whisper's initial prompt): app names the user says most.
    static let prompts = [
        "en": "BroBuddy, Safari, Finder, TextEdit, Calculator, Notes, YouTube, Zalo, Messenger.",
        "vi": "BroBuddy, Safari, Finder, YouTube, Zalo, Messenger. Mở, nhắc tôi, ghi chú, máy tính.",
    ]

    static var store: WhisperModelStore { .live }

    /// The model this device downloads. iPhone keeps Medium (unchanged while under App Store review).
    static var selectedChoice: WhisperModelChoice {
        #if os(iOS)
        return .medium
        #else
        return store.selected
        #endif
    }

    /// What the download card tells the user before anything is fetched.
    static var modelSizeDescription: String { selectedChoice.sizeDescription }

    /// True when a usable model file is already on this device. On iPhone nothing is downloaded until the
    /// user asks for it (App Store 4.2.3: disclose the size and ask before downloading resources).
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: modelFile.path) }

    /// Same path the BroBuddy server reads on the Mac, so the model downloads once.
    static var modelFile: URL {
        #if os(iOS)
        return store.file(.medium)
        #else
        return store.file(store.active)
        #endif
    }

    private var context: OpaquePointer?
    private var loadedFile: URL?
    private var preparing: Task<Bool, Never>?
    private static var exitHookInstalled = false

    /// Downloads (once, verified) and loads the model. True when push-to-talk can use Whisper.
    func prepare() async -> Bool {
        #if DEBUG
        // Simulators and UI tests: ggml's Metal backend traps while loading the model on a
        // headless simulator (ggml_metal_buffer_set_tensor -> _xpc_api_misuse). Speech input
        // is not needed there, so this debug-only flag skips loading it. Never in Release.
        if ProcessInfo.processInfo.arguments.contains("-BroBuddySkipWhisper") { return false }
        #endif
        if context != nil, loadedFile == Self.modelFile { return true }
        if let preparing { return await preparing.value }
        let task = Task { await self.load() }
        preparing = task
        let ok = await task.value
        preparing = nil
        return ok
    }

    private func load() async -> Bool {
        let file = Self.modelFile
        if !FileManager.default.fileExists(atPath: file.path) {
            guard await Self.download(Self.selectedChoice, progress: { _, _ in }) else { return false }
        }
        var params = whisper_context_default_params()
        params.use_gpu = true
        guard let fresh = whisper_init_from_file_with_params(file.path, params) else { return context != nil }
        if let old = context { whisper_free(old) } // the user picked another model
        context = fresh
        loadedFile = file
        // ggml's Metal device is torn down by a C++ static destructor at exit and aborts if a
        // context is still alive. atexit handlers registered later run earlier, so free it first.
        contextForExit = fresh
        if !Self.exitHookInstalled {
            Self.exitHookInstalled = true
            atexit { if let ctx = contextForExit { contextForExit = nil; whisper_free(ctx) } }
        }
        NotificationCenter.default.post(name: .whisperModelReady, object: nil)
        return true
    }

    /// Downloads the model now (resumes an interrupted try, verifies SHA-256). Setup's voice step
    /// and Check my setup's "Download voice model" call this; `load()` uses it too.
    static func downloadModel(progress: @escaping (_ done: Int64, _ total: Int64?) -> Void = { _, _ in }) async -> Bool {
        let choice = selectedChoice
        if store.isInstalled(choice) { return true }
        return await download(choice, progress: progress)
    }

    /// Bytes kept from an interrupted download of the picked model (shown as "resumes at 120 MB").
    static var partialBytes: Int64 { job(selectedChoice).resumableBytes }

    static func job(_ choice: WhisperModelChoice, store: WhisperModelStore = store,
                    configuration: URLSessionConfiguration? = nil) -> ResumableDownload {
        let config = configuration ?? {
            let config = URLSessionConfiguration.default
            config.allowsExpensiveNetworkAccess = false // ~500 MB: Wi-Fi / wired only on iPhone
            config.timeoutIntervalForResource = 3600
            return config
        }()
        return ResumableDownload(url: choice.url, destination: store.file(choice), sha256: choice.sha256, configuration: config)
    }

    static func download(_ choice: WhisperModelChoice, progress: @escaping (Int64, Int64?) -> Void) async -> Bool {
        let file = store.file(choice)
        do {
            try await job(choice).run(progress: progress)
            var url = file
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    /// Transcribes 16 kHz mono samples in "en" or "vi". Empty for silence or failure.
    func transcribe(_ raw: [Float], language: String) -> String {
        guard let context, raw.count >= 4_000 else { return "" }
        // Whisper invents text ("Thank you.") on near-silence; skip quiet recordings.
        let rms = sqrt(raw.reduce(0) { $0 + $1 * $1 } / Float(raw.count))
        guard rms > 0.003 else { return "" }
        // ponytail: no silence trim / gain normalisation: both raised noisy WER in scripts/bench_stt.py.
        let samples = raw

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        let code = language == "vi" ? "vi" : "en"
        let prompt = Self.prompts[code] ?? ""
        let status = code.withCString { lang -> Int32 in
            prompt.withCString { hint -> Int32 in
                params.language = lang
                params.initial_prompt = hint
                return samples.withUnsafeBufferPointer { whisper_full(context, params, $0.baseAddress, Int32($0.count)) }
            }
        }
        guard status == 0 else { return "" }
        var text = ""
        for i in 0..<whisper_full_n_segments(context) {
            if let segment = whisper_full_get_segment_text(context, i) { text += String(cString: segment) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Collects microphone buffers as 16 kHz mono Float32 for Whisper. Called on the audio thread.
final class WhisperPCMCollector: @unchecked Sendable {
    private static let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private static let maxSamples = 16_000 * 120 // two minutes per utterance
    private let converter: AVAudioConverter
    private let lock = NSLock()
    private var samples: [Float] = []

    init?(input: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: input, to: Self.target) else { return nil }
        self.converter = converter
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = out.floatChannelData?[0] else { return }
        lock.lock()
        if samples.count < Self.maxSamples {
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
        }
        lock.unlock()
    }

    /// A copy of the audio so far, for live partial transcripts (the recording goes on).
    func peek() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    func take() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let all = samples
        samples = []
        return all
    }
}
