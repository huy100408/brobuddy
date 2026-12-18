#if os(macOS)
import AVFoundation
import Foundation
import XCTest
import whisper

/// Opt-in timing of the app's own engine path (whisper.cpp, Metal on): set BROBUDDY_BENCH_MODELS to
/// model paths (colon-separated) and BROBUDDY_BENCH_WAVS to 16 kHz WAVs (from scripts/bench_stt.py).
final class WhisperMetalBenchTests: XCTestCase {
    func testRealTimeFactorWithMetal() throws {
        let env = ProcessInfo.processInfo.environment
        guard let models = env["BROBUDDY_BENCH_MODELS"], let wavs = env["BROBUDDY_BENCH_WAVS"] else {
            throw XCTSkip("set BROBUDDY_BENCH_MODELS and BROBUDDY_BENCH_WAVS")
        }
        let clips: [[Float]] = try wavs.split(separator: ":").map { path in
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: String(path)), commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buf)
            return Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
        }
        for model in models.split(separator: ":") {
            var cparams = whisper_context_default_params()
            cparams.use_gpu = true
            let ctx = try XCTUnwrap(whisper_init_from_file_with_params(String(model), cparams))
            defer { whisper_free(ctx) }
            var audio = 0.0, wall = 0.0
            for (i, clip) in clips.enumerated() {
                var p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
                p.print_progress = false; p.print_realtime = false; p.no_context = true
                if env["BROBUDDY_BENCH_AUDIO_CTX"] != nil { p.audio_ctx = Int32(min(1500, clip.count / 320 + 128)) }
                p.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
                let t0 = Date()
                _ = "en".withCString { lang in
                    p.language = lang
                    return clip.withUnsafeBufferPointer { whisper_full(ctx, p, $0.baseAddress, Int32($0.count)) }
                }
                if i > 0 { wall += Date().timeIntervalSince(t0); audio += Double(clip.count) / 16_000 } // first = warm-up
            }
            print("METAL-BENCH \((String(model) as NSString).lastPathComponent) RTF \(String(format: "%.3f", wall / audio)) avg \(String(format: "%.2f", wall / Double(clips.count - 1))) s/clip")
        }
    }
}
#endif
