import XCTest
@testable import BroBuddyApp

/// Wave 3: resumable setup state machine, resumable + verified download, doctor contract and local
/// checks, the demo flow.
final class SetupWave3Tests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "setup.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // MARK: Resume state machine

    func testFreshSetupStartsAtLanguageAndResumesAtFirstUnfinishedStep() {
        let d = defaults()
        var p = SetupProgress.load(d)
        XCTAssertEqual(p.resumeStep, .language)
        XCTAssertFalse(p.demoSeen)
        p.complete(.language); p.complete(.name)
        p.save(d)
        // Quit, restart, update: a fresh load resumes at the AI step.
        XCTAssertEqual(SetupProgress.load(d).resumeStep, .ai)
        XCTAssertEqual(SetupProgress.load(d).finishedCount, 2)
    }

    func testAIStepCountsOnlyAfterARealHello() {
        var p = SetupProgress(completed: [.language, .name])
        p.complete(.ai)
        XCTAssertFalse(p.completed.contains(.ai), "Continue without a hello must not finish the AI step")
        p.aiAnswered("claude_cli")
        XCTAssertTrue(p.completed.contains(.ai))
        XCTAssertEqual(p.resumeStep, .permissions)
        p.aiChanged(to: "claude_cli")
        XCTAssertTrue(p.completed.contains(.ai), "same provider: keep")
        p.aiChanged(to: "ollama")
        XCTAssertFalse(p.completed.contains(.ai), "new provider has to say hi again")
        XCTAssertNil(p.aiTestedProvider)
    }

    func testRevokedPermissionReopensStepAndAsksOnlyForMissing() {
        var p = SetupProgress(completed: [.language, .name, .ai, .permissions], aiTestedProvider: "x")
        let missing = p.recheck(granted: ["accessibility": true, "screen": true, "microphone": false])
        XCTAssertEqual(missing, ["microphone"])
        XCTAssertTrue(p.completed.contains(.permissions), "an optional permission never reopens setup")
        XCTAssertEqual(p.recheck(granted: ["accessibility": false, "screen": true]), ["accessibility"])
        XCTAssertFalse(p.completed.contains(.permissions))
        XCTAssertEqual(p.resumeStep, .permissions)
    }

    func testUnknownPermissionStatusIsNeverTreatedAsRevoked() {
        let g = SetupProgress.granted(["accessibility": "Server unavailable", "screen": "Granted", "microphone": "Not requested",
                                       "calendar": "Checking…", "speech": "Authorized"])
        XCTAssertEqual(g, ["screen": true, "microphone": false, "speech": true])
        var p = SetupProgress(completed: [.permissions])
        p.recheck(granted: g)
        XCTAssertTrue(p.completed.contains(.permissions))
    }

    func testVoiceStepFollowsTheModelUnlessSkipped() {
        var p = SetupProgress()
        p.voiceReady(true)
        XCTAssertTrue(p.completed.contains(.voice))
        p.voiceReady(false)
        XCTAssertFalse(p.completed.contains(.voice), "deleted model: offer the download again")
        p.voiceSkipped = true
        p.complete(.voice)
        p.voiceReady(false)
        XCTAssertTrue(p.completed.contains(.voice), "'Maybe later' is respected")
    }

    func testAllDoneResumesAtDoneAndStepNamesAreBilingual() {
        var p = SetupProgress()
        SetupStep.allCases.forEach { if $0 == .ai { p.aiAnswered("auto") } else { p.complete($0) } }
        XCTAssertEqual(p.resumeStep, .done)
        for s in SetupStep.allCases {
            XCTAssertFalse(s.title(vi: false).isEmpty)
            XCTAssertNotEqual(s.title(vi: true), "")
        }
    }

    // MARK: Resumable download

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func job(_ dest: URL, sha: String) -> ResumableDownload {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHTTP.self]
        return ResumableDownload(url: URL(string: "https://example.invalid/model.bin")!, destination: dest, sha256: sha, configuration: config)
    }

    private func sha(_ data: Data) throws -> String {
        let f = try tempDir().appendingPathComponent("x")
        try data.write(to: f)
        return try ResumableDownload.sha256(of: f)
    }

    func testResumesWithRangeAndVerifiesHash() async throws {
        let body = Data((0..<10_000).map { UInt8($0 % 251) })
        let dest = try tempDir().appendingPathComponent("model.bin")
        let d = job(dest, sha: try sha(body))
        try body.prefix(4_000).write(to: d.partFile) // an earlier try stopped here
        StubHTTP.body = body; StubHTTP.honorRange = true; StubHTTP.ranges = []
        var last: Int64 = 0
        try await d.run { done, _ in last = done }
        XCTAssertEqual(StubHTTP.ranges, ["bytes=4000-"])
        XCTAssertEqual(try Data(contentsOf: dest), body)
        XCTAssertEqual(last, 10_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.partFile.path))
    }

    func testServerIgnoringRangeStartsOver() async throws {
        let body = Data(repeating: 7, count: 5_000)
        let dest = try tempDir().appendingPathComponent("model.bin")
        let d = job(dest, sha: try sha(body))
        try Data(repeating: 1, count: 3_000).write(to: d.partFile)
        StubHTTP.body = body; StubHTTP.honorRange = false; StubHTTP.ranges = []
        try await d.run()
        XCTAssertEqual(try Data(contentsOf: dest), body, "a 200 replaces the stale part instead of appending")
    }

    func testHashMismatchDeletesPartAndKeepsDestinationEmpty() async throws {
        let dest = try tempDir().appendingPathComponent("model.bin")
        let d = job(dest, sha: String(repeating: "0", count: 64))
        StubHTTP.body = Data(repeating: 9, count: 2_000); StubHTTP.honorRange = true; StubHTTP.ranges = []
        do { try await d.run(); XCTFail("must refuse a file with the wrong fingerprint") }
        catch { XCTAssertEqual(error as? ResumableDownload.Failure, .hashMismatch) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.partFile.path))
    }

    func testHTTPErrorKeepsPartForNextTry() async throws {
        let dest = try tempDir().appendingPathComponent("model.bin")
        let d = job(dest, sha: String(repeating: "0", count: 64))
        try Data(repeating: 1, count: 100).write(to: d.partFile)
        StubHTTP.status = 503; defer { StubHTTP.status = nil }
        do { try await d.run(); XCTFail() } catch { XCTAssertEqual(error as? ResumableDownload.Failure, .http(503)) }
        XCTAssertEqual(d.resumableBytes, 100)
    }

    func testContentRangeParsing() {
        let r = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 206, httpVersion: nil,
                                headerFields: ["Content-Range": "bytes 100-499/500"])!
        XCTAssertEqual(ResumableDownload.rangeStart(r), 100)
    }

    #if os(macOS)
    // MARK: Doctor contract and local checks

    @MainActor
    func testDoctorReportDecodesAndMergesWorstFirst() throws {
        let json = """
        {"overall": "ok", "counts": {"ok": 2}, "generated_at": 1, "checks": [
          {"id": "server", "status": "ok", "title": "BroBuddy server", "title_vi": "Máy chủ", "detail": "Running", "detail_vi": "Đang chạy", "fix": null},
          {"id": "disk", "status": "warn", "title": "Disk", "title_vi": "Ổ đĩa", "detail": "Low", "detail_vi": "Sắp đầy",
           "fix": {"action": "open_pane", "label": "Open", "label_vi": "Mở", "url": "x-apple.systempreferences:com.apple.settings.Storage"}}]}
        """
        let report = try JSONDecoder().decode(DoctorReport.self, from: Data(json.utf8))
        XCTAssertEqual(report.checks[1].fix?.labelVi, "Mở")
        let merged = report.merged(with: [LocalDoctor.microphone(.denied)])
        XCTAssertEqual(merged.overall, "fail")
        XCTAssertEqual(merged.checks.map(\.id), ["microphone", "disk", "server"])
        XCTAssertEqual(merged.count("ok"), 1)
    }

    @MainActor
    func testLocalChecksEachState() {
        XCTAssertEqual(LocalDoctor.microphone(.authorized).status, "ok")
        XCTAssertEqual(LocalDoctor.microphone(.notDetermined).fix?.action, "ask_microphone")
        XCTAssertEqual(LocalDoctor.microphone(.denied).fix?.url, LocalDoctor.pane + "Privacy_Microphone")
        XCTAssertEqual(LocalDoctor.automation(noErr).status, "ok")
        XCTAssertEqual(LocalDoctor.automation(OSStatus(errAEEventNotPermitted)).status, "warn")
        XCTAssertEqual(LocalDoctor.automation(OSStatus(errAEEventWouldRequireUserConsent)).status, "skip")
        XCTAssertEqual(LocalDoctor.automation(nil).status, "skip")
        let defaults = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        XCTAssertEqual(LocalDoctor.shortcuts(bindings: defaults, unavailable: []).status, "ok")
        let clash = LocalDoctor.shortcuts(bindings: defaults, unavailable: [.askAboutThis])
        XCTAssertEqual(clash.status, "warn")
        XCTAssertTrue(clash.detail.contains("Ask about this"))
        XCTAssertFalse(clash.detailVi.lowercased().contains("mình"))
        XCTAssertEqual(clash.fix?.action, "open_shortcuts")
        XCTAssertEqual(LocalDoctor.serverDown().status, "fail")
    }

    @MainActor
    func testSupportSettingsCarryNoSecrets() {
        let d = defaults()
        d.set("vi", forKey: "jarvis.appLanguage")
        SetupProgress(completed: [.language], demoSeen: true).save(d)
        let s = SetupDoctorModel.appSettings(d)
        XCTAssertEqual(s["language"], "vi")
        XCTAssertEqual(s["setup_steps_done"], "language")
        XCTAssertEqual(Set(s.keys), ["language", "onboarding_completed", "setup_steps_done", "demo_seen"])
    }

    // MARK: Demo

    func testDemoFlowNeedsTheRightClickAndACommand() {
        var demo = BuddyDemoState()
        XCTAssertTrue(demo.canAdvance)
        demo.advance()
        XCTAssertEqual(demo.stage, .walkthrough)
        XCTAssertFalse(demo.canAdvance)
        demo.click(isTarget: false)
        XCTAssertEqual(demo.missedClicks, 1)
        XCTAssertFalse(demo.canAdvance)
        demo.click(isTarget: true)
        XCTAssertTrue(demo.canAdvance)
        demo.advance()
        demo.run(DemoCommand.all[1])
        XCTAssertEqual(demo.ran, DemoCommand.all[1])
        demo.advance()
        XCTAssertEqual(demo.stage, .ready)
        demo.advance()
        XCTAssertEqual(demo.stage, .ready, "ready is the last stage")
        demo.run(DemoCommand.all[0])
        XCTAssertEqual(demo.ran, DemoCommand.all[1], "commands only run on the instant stage")
    }
    #endif
}

/// Serves `body` for any request, honoring `Range: bytes=N-` when `honorRange`.
final class StubHTTP: URLProtocol {
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var honorRange = true
    nonisolated(unsafe) static var status: Int?
    nonisolated(unsafe) static var ranges: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let range = request.value(forHTTPHeaderField: "Range")
        if let range { Self.ranges.append(range) }
        if let status = Self.status {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [:])!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var start = 0
        if Self.honorRange, let range, let n = Int(range.dropFirst("bytes=".count).dropLast()) { start = n }
        let slice = Self.body.subdata(in: start..<Self.body.count)
        var headers = ["Content-Length": "\(slice.count)", "Content-Type": "application/octet-stream"]
        if start > 0 { headers["Content-Range"] = "bytes \(start)-\(Self.body.count - 1)/\(Self.body.count)" }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: start > 0 ? 206 : 200, httpVersion: nil, headerFields: headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: slice)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
