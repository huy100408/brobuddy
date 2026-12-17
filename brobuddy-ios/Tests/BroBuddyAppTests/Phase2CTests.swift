#if os(macOS)
import XCTest
@testable import BroBuddyApp

@MainActor
private final class FakeStream: ScreenStreamControlling {
    var starts = 0
    var stops = 0
    func startStreaming(using settings: ServerConnectionSettings) { starts += 1 }
    func stopStreaming() { stops += 1 }
}

private final class StubURLProtocol: URLProtocol {
    struct Seen { let method: String; let path: String; let body: String }
    nonisolated(unsafe) static var seen: [Seen] = []
    nonisolated(unsafe) static var reply = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(); var buf = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
            body = data
        }
        let url = request.url!
        // percentEncodedPath keeps %2F so the test can see what really went on the wire.
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        Self.seen.append(Seen(method: request.httpMethod ?? "", path: path, body: body.flatMap { String(data: $0, encoding: .utf8) } ?? ""))
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.reply)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class Phase2CTests: XCTestCase {
    // MARK: Screen stream gating

    func testGateNeedsConsumerAndLiveApp() {
        var gate = ScreenStreamGate(appLive: true)
        XCTAssertFalse(gate.shouldStream, "no viewer, no stream")
        let a = UUID(), b = UUID()
        gate.acquire(a); gate.acquire(b)
        XCTAssertTrue(gate.shouldStream)
        gate.release(a)
        XCTAssertTrue(gate.shouldStream, "second viewer keeps it open")
        gate.release(b)
        XCTAssertFalse(gate.shouldStream)
        gate.acquire(a)
        gate.appLive = false
        XCTAssertFalse(gate.shouldStream, "inactive or occluded app closes it")
    }

    func testCoordinatorConnectsOnlyWhileVisible() {
        let vis = AppVisibility(observeSystem: false)
        let coordinator = ScreenStreamCoordinator(visibility: vis)
        let fake = FakeStream()
        let settings = ServerConnectionSettings()
        let id = UUID()

        coordinator.reconnect(client: fake, settings: settings)       // app launch: nobody watching
        XCTAssertEqual(fake.starts, 0)
        XCTAssertFalse(coordinator.isStreaming)

        coordinator.acquire(id, client: fake, settings: settings)     // LiveScreenView appears
        XCTAssertEqual(fake.starts, 1)
        coordinator.acquire(id, client: fake, settings: settings)     // same settings again: no redial
        XCTAssertEqual(fake.starts, 1)

        vis.update(visible: false)                                    // window occluded
        XCTAssertFalse(coordinator.isStreaming)
        let stopsAfterOcclusion = fake.stops
        vis.update(visible: true)                                     // visible again
        XCTAssertTrue(coordinator.isStreaming)
        XCTAssertEqual(fake.starts, 2)

        vis.update(active: false)                                     // app inactive
        XCTAssertFalse(coordinator.isStreaming)
        vis.update(active: true)
        XCTAssertTrue(coordinator.isStreaming)

        coordinator.release(id)                                       // tab change
        XCTAssertFalse(coordinator.isStreaming)
        XCTAssertGreaterThan(fake.stops, stopsAfterOcclusion)
    }

    func testCoordinatorRedialsOnlyForEndpointChange() {
        let coordinator = ScreenStreamCoordinator(visibility: AppVisibility(observeSystem: false))
        let fake = FakeStream()
        var settings = ServerConnectionSettings()
        let id = UUID()
        coordinator.acquire(id, client: fake, settings: settings)
        XCTAssertEqual(fake.starts, 1)

        settings.appearance = "light"                                  // unrelated setting
        coordinator.acquire(id, client: fake, settings: settings)
        XCTAssertEqual(fake.starts, 1)

        settings.port = settings.port == 20130 ? 20131 : 20130          // new endpoint
        coordinator.acquire(id, client: fake, settings: settings)
        XCTAssertEqual(fake.starts, 2)
    }

    func testCoordinatorStaysClosedWhenAppHiddenAtAcquire() {
        let vis = AppVisibility(observeSystem: false, active: true, visible: false)
        let coordinator = ScreenStreamCoordinator(visibility: vis)
        let fake = FakeStream()
        coordinator.acquire(UUID(), client: fake, settings: ServerConnectionSettings())
        XCTAssertEqual(fake.starts, 0)
        vis.update(visible: true)
        XCTAssertEqual(fake.starts, 1)
    }

    // MARK: Ambient pacing

    func testPacingPausesWhenHiddenReducedOrAsleep() {
        XCTAssertNil(AmbientPacing.interval(state: .listening, live: false, reduceMotion: false))
        XCTAssertNil(AmbientPacing.interval(state: .speaking, live: true, reduceMotion: true))
        XCTAssertNil(AmbientPacing.interval(state: .offline, live: true, reduceMotion: false))
    }

    func testIdleOrbFreezesAfterSleepWindowAndWakesOnActivity() {
        XCTAssertNotNil(AmbientPacing.interval(state: .idle, live: true, reduceMotion: false, asleep: false))
        XCTAssertNil(AmbientPacing.interval(state: .idle, live: true, reduceMotion: false, asleep: true))
        // A busy state never sleeps, even if the flag is stale.
        XCTAssertNotNil(AmbientPacing.interval(state: .speaking, live: true, reduceMotion: false, asleep: true))
    }

    func testIdlePacingIsAtMostTenFPS() throws {
        let idle = try XCTUnwrap(AmbientPacing.interval(state: .idle, live: true, reduceMotion: false))
        XCTAssertGreaterThanOrEqual(idle, 0.1 - 1e-9)
        let active = try XCTUnwrap(AmbientPacing.interval(state: .thinking, live: true, reduceMotion: false))
        XCTAssertLessThan(active, idle)
    }

    // MARK: Level meter

    func testMeterIgnoresTinyChangesButSettlesToZero() {
        let m = LevelMeter()
        m.set(0.5)
        m.set(0.505)
        XCTAssertEqual(m.level, 0.5, accuracy: 1e-9)
        m.set(0.6)
        XCTAssertEqual(m.level, 0.6, accuracy: 1e-9)
        m.set(0.001)
        m.set(0)
        XCTAssertEqual(m.level, 0)
        XCTAssertEqual(loudest([m, LevelMeter()]), 0)
    }

    // MARK: URL scheme allow-list

    func testOnlyWebAndMailSchemesOpen() {
        let allowed = ["https://example.com/a?b=1", "http://example.com", "HTTPS://Example.com", "mailto:hi@example.com"]
        for s in allowed { XCTAssertTrue(URLSchemePolicy.canOpen(URL(string: s)!), s) }
        let blocked = [
            "file:///etc/passwd", "ssh://host", "x-apple.systempreferences:com.apple.preference.security",
            "javascript:alert(1)", "tel:123", "vnc://host", "myapp://do", "data:text/html,hi", "https://", "https:///nohost"
        ]
        for s in blocked {
            if let url = URL(string: s) { XCTAssertFalse(URLSchemePolicy.canOpen(url), s) }
        }
    }

    func testWebsitePayloadRejectsNonWebURLs() {
        func parsed(_ url: String) -> URL? { WebsitePayload(url: url, title: "t").parsedURL }
        XCTAssertNotNil(parsed("https://example.com"))
        XCTAssertNotNil(parsed("  http://example.com/x  "))
        XCTAssertNil(parsed("file:///Applications"))
        XCTAssertNil(parsed("mailto:a@b.c"), "mail opens via the OS but never loads in the web preview")
        XCTAssertNil(parsed("not a url"))
        XCTAssertNil(parsed("ssh://evil"))
    }

    // MARK: Remote access + paired devices client

    func testRemoteAccessStateParsing() throws {
        let on = try RemoteAccessState.parse(Data(#"{"enabled":true,"requires_restart":true,"addresses":["192.168.1.5:20129","100.64.0.2:20129"]}"#.utf8))
        XCTAssertEqual(on, RemoteAccessState(enabled: true, requiresRestart: true, addresses: ["192.168.1.5:20129", "100.64.0.2:20129"]))
        let off = try RemoteAccessState.parse(Data(#"{"enabled":false}"#.utf8))
        XCTAssertEqual(off, RemoteAccessState(enabled: false, requiresRestart: false, addresses: []))
        XCTAssertThrowsError(try RemoteAccessState.parse(Data(#"{"requires_restart":true}"#.utf8)))
    }

    func testPairedDeviceListShapes() throws {
        let wrapped = try PairedDevice.parseList(Data(#"{"devices":[{"id":"d1","name":"Huy's iPhone","created_at":1700000000,"last_seen":1700000100},{"id":7,"device_name":"iPad"},{"name":"no id"}]}"#.utf8))
        XCTAssertEqual(wrapped.map(\.id), ["d1", "7"], "entries without an id cannot be revoked and are dropped")
        XCTAssertEqual(wrapped[0].name, "Huy's iPhone")
        XCTAssertEqual(wrapped[0].lastSeen, Date(timeIntervalSince1970: 1700000100))
        XCTAssertEqual(wrapped[1].name, "iPad")
        let bare = try PairedDevice.parseList(Data(#"[{"id":"x","name":""}]"#.utf8))
        XCTAssertEqual(bare.first?.name, "Unnamed phone")
        XCTAssertThrowsError(try PairedDevice.parseList(Data("42".utf8)))
    }

    func testRemoteAccessRequestsUseRightVerbsAndPaths() async throws {
        StubURLProtocol.seen = []
        StubURLProtocol.reply = Data(#"{"enabled":true,"requires_restart":false,"addresses":[]}"#.utf8)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let api = BroBuddyAPIClient(session: URLSession(configuration: config))
        let settings = ServerConnectionSettings(token: "t")

        _ = try await api.getRemoteAccess(using: settings)
        let state = try await api.setRemoteAccess(true, using: settings)
        XCTAssertTrue(state.enabled)
        StubURLProtocol.reply = Data("{}".utf8)
        try await api.revokePairedDevice(id: "a/b c", using: settings)

        let seen = StubURLProtocol.seen
        XCTAssertEqual(seen.map(\.method), ["GET", "PUT", "DELETE"])
        XCTAssertEqual(seen.map(\.path), ["/api/settings/remote-access", "/api/settings/remote-access", "/api/pairing/devices/a%2Fb%20c"])
        XCTAssertEqual(seen[1].body, #"{"enabled":true}"#)
    }

    // MARK: Local-first desktop: no payment, plan or admin UI anywhere; account UI is iPhone-only

    private func appSources() throws -> [(URL, String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BroBuddyApp")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        return try files.map { ($0, try String(contentsOf: $0)) }
    }

    func testPaymentPlanAndAdminUIIsGone() throws {
        let gone = ["struct PlansView", "struct VietQRImageView", "struct BankDetails", "struct AdminDashboardView",
                    "struct AIKeysAdminSection", "enum CloudAccountAPI", "momo_vietqr"]
        let sources = try appSources()
        XCTAssertGreaterThan(sources.count, 50)
        for (file, text) in sources {
            for name in gone { XCTAssertFalse(text.contains(name), "\(file.lastPathComponent) still has \(name)") }
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("BroBuddyApp/Resources/momo_vietqr.jpg").path))
    }

    func testAccountAndSignInCodeIsFencedToIPhone() throws {
        let names = ["struct GoogleSignInView", "struct AccountProfileView", "final class AccountSession", "struct WorkspaceView"]
        var seen = 0
        for (file, text) in try appSources() {
            var stack: [Bool] = []          // one entry per open #if: "is this an iOS-only branch"
            for line in text.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("#if ") { stack.append(t.hasPrefix("#if os(iOS)")) }
                else if t.hasPrefix("#endif") { _ = stack.popLast() }
                else if t.hasPrefix("#else") || t.hasPrefix("#elseif") { if !stack.isEmpty { stack[stack.count - 1] = false } }
                if names.contains(where: { line.contains($0) }) {
                    seen += 1
                    XCTAssertTrue(stack.contains(true), "\(file.lastPathComponent): \(t) is not inside #if os(iOS)")
                }
            }
        }
        XCTAssertEqual(seen, names.count, "account types not found; update this test if they were renamed")
    }
}
#endif
