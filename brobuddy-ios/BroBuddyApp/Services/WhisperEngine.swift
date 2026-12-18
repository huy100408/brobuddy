import Foundation
import AVFoundation
import whisper

/// The loaded context, for the exit handler (C callbacks cannot capture the actor).
private var contextForExit: OpaquePointer?

extension Notification.Name {
    /// Posted once the speech model is loaded, so a recognizer created earlier can start using it.
    static let whisperModelReady = Notification.Name("BroBuddyWhisperModelReady")
}

/// Offline push-to-talk speech-to-text: whisper.cpp (the engine behind Handy) with
/// Handy's Whisper Medium q4_1 model, which covers English and Vietnamese.
actor WhisperEngine {
    static let shared = WhisperEngine()

    private static let modelURL = URL(string: "https://blob.handy.computer/whisper-medium-q4_1.bin")!
    private static let modelSHA256 = "79283fc1f9fe12ca3248543fbd54b73292164d8df5a16e095e2bceeaaabddf57"

    /// What the download card tells the user before anything is fetched.
    static let modelSizeDescription = "492 MB"

    /// True when the model file is already on this device. On iPhone nothing is downloaded until the
    /// user asks for it (App Store 4.2.3: disclose the size and ask before downloading resources).
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: modelFile.path) }

    /// Same path the BroBuddy server reads on the Mac, so the model downloads once.
    static var modelFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let model = base.appendingPathComponent("BroBuddy/whisper/whisper-medium-q4_1.bin")
        // The model is too big for the server's one-time folder move, so an install made
        // before the rename may still keep it under the old folder name.
        let legacy = base.appendingPathComponent("JARVIS/whisper/whisper-medium-q4_1.bin")
        if !FileManager.default.fileExists(atPath: model.path),
           FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        return model
    }

    private var context: OpaquePointer?
    private var preparing: Task<Bool, Never>?

    /// Downloads (once, verified) and loads the model. True when push-to-talk can use Whisper.
    func prepare() async -> Bool {
        #if DEBUG
        // Simulators and UI tests: ggml's Metal backend traps while loading the model on a
        // headless simulator (ggml_metal_buffer_set_tensor -> _xpc_api_misuse). Speech input
        // is not needed there, so this debug-only flag skips loading it. Never in Release.
        if ProcessInfo.processInfo.arguments.contains("-BroBuddySkipWhisper") { return false }
        #endif
        if context != nil { return true }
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
            guard await Self.download(to: file) else { return false }
        }
        var params = whisper_context_default_params()
        params.use_gpu = true
        context = whisper_init_from_file_with_params(file.path, params)
        guard let context else { return false }
        // ggml's Metal device is torn down by a C++ static destructor at exit and aborts if a
        // context is still alive. atexit handlers registered later run earlier, so free it first.
        contextForExit = context
        atexit { if let ctx = contextForExit { contextForExit = nil; whisper_free(ctx) } }
        NotificationCenter.default.post(name: .whisperModelReady, object: nil)
        return true
    }

    /// Downloads the model now (resumes an interrupted try, verifies SHA-256). Setup's voice step
    /// and Check my setup's "Download voice model" call this; `load()` uses it too.
    static func downloadModel(progress: @escaping (_ done: Int64, _ total: Int64?) -> Void = { _, _ in }) async -> Bool {
        if isInstalled { return true }
        return await download(to: modelFile, progress: progress)
    }

    /// Bytes kept from an interrupted download (shown as "resumes at 120 MB").
    static var partialBytes: Int64 { job(modelFile).resumableBytes }

    private static func job(_ file: URL) -> ResumableDownload {
        let config = URLSessionConfiguration.default
        config.allowsExpensiveNetworkAccess = false // 492 MB: Wi-Fi / wired only on iPhone
        config.timeoutIntervalForResource = 3600
        return ResumableDownload(url: modelURL, destination: file, sha256: modelSHA256, configuration: config)
    }

    private static func download(to file: URL, progress: @escaping (Int64, Int64?) -> Void = { _, _ in }) async -> Bool {
        do {
            try await job(file).run(progress: progress)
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
    func transcribe(_ samples: [Float], language: String) -> String {
        guard let context, samples.count >= 4_000 else { return "" }
        // Whisper invents text ("Thank you.") on near-silence; skip quiet recordings.
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        guard rms > 0.003 else { return "" }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        let code = language == "vi" ? "vi" : "en"
        let status = code.withCString { lang -> Int32 in
            params.language = lang
            return samples.withUnsafeBufferPointer { whisper_full(context, params, $0.baseAddress, Int32($0.count)) }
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
