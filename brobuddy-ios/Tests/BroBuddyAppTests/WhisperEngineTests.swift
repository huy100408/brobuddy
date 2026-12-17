import AVFoundation
import XCTest
@testable import BroBuddyApp

/// Runs only where the Whisper model is already downloaded (it is 492 MB).
final class WhisperEngineTests: XCTestCase {
    private func speech(_ text: String, voice: String, rate: Double, channels: Int) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let aiff = dir.appendingPathComponent("s.aiff"), wav = dir.appendingPathComponent("s.wav")
        for (tool, args) in [("/usr/bin/say", ["-v", voice, "-o", aiff.path, text]),
                             ("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEF32@\(Int(rate))", "-c", "\(channels)", aiff.path, wav.path])] {
            let p = try Process.run(URL(fileURLWithPath: tool), arguments: args)
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw XCTSkip("\(tool) failed (voice \(voice) missing?)") }
        }
        return wav
    }

    private func transcribe(_ url: URL, language: String) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let collector = try XCTUnwrap(WhisperPCMCollector(input: file.processingFormat))
        collector.append(buffer)
        return await WhisperEngine.shared.transcribe(collector.take(), language: language)
    }

    func testEnglishAndVietnamese() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: WhisperEngine.modelFile.path), "model not downloaded")
        let ready = await WhisperEngine.shared.prepare()
        XCTAssertTrue(ready)
        let en = try await transcribe(speech("What is the weather in Hanoi today?", voice: "Samantha", rate: 48_000, channels: 1), language: "en")
        XCTAssertTrue(en.lowercased().contains("weather in hanoi"), en)
        let vi = try await transcribe(speech("Mở nhạc cho tôi nghe với", voice: "Linh", rate: 44_100, channels: 2), language: "vi")
        XCTAssertTrue(vi.lowercased().contains("mở nhạc"), vi)
        let silence = await WhisperEngine.shared.transcribe([Float](repeating: 0, count: 32_000), language: "en")
        XCTAssertEqual(silence, "")
    }
}
