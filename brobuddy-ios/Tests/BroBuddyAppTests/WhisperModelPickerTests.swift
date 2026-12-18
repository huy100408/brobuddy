#if os(macOS)
import AVFoundation
import XCTest
@testable import BroBuddyApp

/// Model picker: catalog, saved pick, Medium fallback, pinned-hash download, partial guard.
final class WhisperModelPickerTests: XCTestCase {
    private func tempStore() throws -> WhisperModelStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return WhisperModelStore(base: dir.appendingPathComponent("BroBuddy"), legacyBase: dir.appendingPathComponent("JARVIS"))
    }

    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
    }

    func testNewInstallGetsTurboAndExistingMediumStaysUntilPicked() throws {
        let store = try tempStore()
        XCTAssertEqual(store.selected, .turbo)
        XCTAssertFalse(store.hasSavedChoice)
        // Medium from before the rename, still in the legacy folder: used in place, no re-download.
        try touch(store.legacyBase!.appendingPathComponent("whisper/whisper-medium-q4_1.bin"))
        XCTAssertEqual(store.selected, .medium)
        XCTAssertEqual(store.file(.medium).path, store.legacyBase!.appendingPathComponent("whisper/whisper-medium-q4_1.bin").path)
        try store.select(.turbo)
        XCTAssertEqual(store.selected, .turbo)
        XCTAssertEqual(store.active, .medium, "Medium keeps working while Turbo downloads")
        try touch(store.file(.turbo))
        XCTAssertEqual(store.active, .turbo)
    }

    func testChoiceFileIsTheServerContract() throws {
        let store = try tempStore()
        try store.select(.small)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.choiceFile)) as? [String: String]
        XCTAssertEqual(json, ["model": "small"])
        XCTAssertEqual(store.choiceFile.lastPathComponent, "model.json")
        try Data("{\"model\":\"huge\"}".utf8).write(to: store.choiceFile)
        XCTAssertEqual(store.selected, .turbo, "unknown ids fall back to the default")
    }

    func testCatalogPinsHashesAndSizes() {
        XCTAssertEqual(WhisperModelChoice.defaultChoice, .turbo)
        for c in WhisperModelChoice.allCases {
            XCTAssertEqual(c.url.scheme, "https")
            XCTAssertEqual(c.url.lastPathComponent, c.file)
            XCTAssertEqual(c.sha256.count, 64)
        }
        XCTAssertEqual(WhisperModelChoice.turbo.sizeDescription, "574 MB")
        XCTAssertEqual(WhisperModelChoice.medium.sizeDescription, "492 MB")
        XCTAssertEqual(WhisperModelChoice.small.sizeDescription, "190 MB")
    }

    func testDownloadGoesToThePickedFileAndRejectsWrongBytes() async throws {
        let store = try tempStore()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHTTP.self]
        StubHTTP.body = Data(repeating: 3, count: 4_000); StubHTTP.honorRange = true; StubHTTP.ranges = []
        let job = WhisperEngine.job(.turbo, store: store, configuration: config)
        XCTAssertEqual(job.url, WhisperModelChoice.turbo.url)
        XCTAssertEqual(job.destination, store.file(.turbo))
        do {
            try await job.run()
            XCTFail("bytes that do not match the pinned SHA-256 must not install")
        } catch {
            XCTAssertEqual(error as? ResumableDownload.Failure, .hashMismatch)
        }
        XCTAssertFalse(store.isInstalled(.turbo))
        XCTAssertEqual(store.active, .turbo)
    }

    @MainActor
    func testPickerNudgesOnlyUnpickedMediumUsers() throws {
        let store = try tempStore()
        try touch(store.file(.medium))
        var reloads = 0
        let picker = SpeechModelPicker(store: store) { reloads += 1 }
        XCTAssertTrue(picker.showsUpgradeNudge)
        picker.pick(.medium) // installed: no download, choice saved
        XCTAssertFalse(picker.showsUpgradeNudge)
        XCTAssertNil(picker.downloading)
        XCTAssertEqual(store.selected, .medium)
        XCTAssertEqual(reloads, 1)
    }

    func testPartialNeverReplacesTheFinalTranscript() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let a = try XCTUnwrap(WhisperPCMCollector(input: format))
        let b = try XCTUnwrap(WhisperPCMCollector(input: format))
        XCTAssertTrue(SpeechRecognizerService.partialIsCurrent(cancelled: false, live: a, origin: a))
        XCTAssertFalse(SpeechRecognizerService.partialIsCurrent(cancelled: false, live: nil, origin: a), "released: final owns the text")
        XCTAssertFalse(SpeechRecognizerService.partialIsCurrent(cancelled: false, live: b, origin: a), "a newer recording")
        XCTAssertFalse(SpeechRecognizerService.partialIsCurrent(cancelled: true, live: a, origin: a))
    }

    func testSlowPartialsBackOffSoReleaseRarelyWaits() {
        XCTAssertEqual(SpeechRecognizerService.partialPause(lastTook: 0.3), 1_200_000_000)
        XCTAssertEqual(SpeechRecognizerService.partialPause(lastTook: 2.4), 4_800_000_000)
        XCTAssertEqual(SpeechRecognizerService.partialPause(lastTook: 30), 6_000_000_000)
    }
}
#endif
