import XCTest
import Foundation
@testable import BroBuddyApp

final class OnboardingTests: XCTestCase {
    // The Mac's installed server writes a real token to ~/.brobuddy; keep it out of these tests.
    override class func setUp() { KeychainHelper.homeOverride = NSTemporaryDirectory() + "brobuddy-tests-home" }
    override class func tearDown() { KeychainHelper.homeOverride = nil }
    func testFreshInstallRequiresSetup() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertTrue(OnboardingState.needsSetup(defaults: defaults))
    }

    func testExistingHonorificMigratesWithoutChangingPreferences() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(true, forKey: "jarvis.honorificOnboarded")
        defaults.set("Chị Lan", forKey: "jarvis.honorific")
        defaults.set("vi", forKey: "jarvis.appLanguage")
        XCTAssertFalse(OnboardingState.needsSetup(defaults: defaults))
        XCTAssertTrue(defaults.bool(forKey: "jarvis.onboardingCompleted"))
        XCTAssertEqual(defaults.string(forKey: "jarvis.honorific"), "Chị Lan")
        XCTAssertEqual(defaults.string(forKey: "jarvis.appLanguage"), "vi")
    }

    func testCompletedSetupDoesNotRepeat() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(true, forKey: "jarvis.onboardingCompleted")
        XCTAssertFalse(OnboardingState.needsSetup(defaults: defaults))
    }

    func testPreferredNameValidation() {
        XCTAssertTrue(OnboardingState.validName("Nguyễn An"))
        XCTAssertTrue(OnboardingState.validName("Anne-Marie O'Neil"))
        for invalid in ["", "  ", "123", "<script>", "Sir", "thưa ngài", "-invalid", String(repeating: "a", count: 29)] {
            XCTAssertFalse(OnboardingState.validName(invalid))
        }
    }

    @MainActor
    func testPhoneSetupSkipNeverContactsUnreachablePairedComputer() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnboardingHTTPStub.self]
        let model = OnboardingIntegrationsModel(client: BroBuddyAPIClient(session: URLSession(configuration: config)))
        OnboardingHTTPStub.requests = []
        OnboardingHTTPStub.fail = true
        defer { OnboardingHTTPStub.fail = false }
        let stale = ServerConnectionSettings(host: "192.0.2.10", port: 20129, token: "synthetic-token")
        for provider in ["fish", "composio"] {
            let skipped = await model.skipSetup(provider, settings: stale, onPhone: true)
            XCTAssertTrue(skipped)
            XCTAssertTrue(model.error.isEmpty)
        }
        XCTAssertTrue(OnboardingHTTPStub.requests.isEmpty, "skip must not disable or delete a computer/account key")
    }

    @MainActor
    func testReadingStatusNeverClearsExistingKeys() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnboardingHTTPStub.self]
        let model = OnboardingIntegrationsModel(client: BroBuddyAPIClient(session: URLSession(configuration: config)))
        OnboardingHTTPStub.requests = []
        OnboardingHTTPStub.fail = false
        await model.refresh(settings: ServerConnectionSettings(token: "test-token"))
        XCTAssertEqual(OnboardingHTTPStub.requests.map(\.httpMethod), ["GET"])
        XCTAssertTrue(model.status(for: "fish")?.configured == true)
        XCTAssertEqual(OnboardingHTTPStub.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    @MainActor
    func testExplicitDisableDecodesDeleteResponseWithoutRefresh() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnboardingHTTPStub.self]
        let model = OnboardingIntegrationsModel(client: BroBuddyAPIClient(session: URLSession(configuration: config)))
        OnboardingHTTPStub.requests = []
        OnboardingHTTPStub.fail = false
        let result = await model.change("composio", settings: ServerConnectionSettings())
        XCTAssertTrue(result)
        // The DELETE response carries the masked statuses, so no follow-up GET is needed.
        XCTAssertEqual(OnboardingHTTPStub.requests.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(OnboardingHTTPStub.requests.first?.url?.path, "/api/integrations/composio")
        XCTAssertEqual(model.status(for: "composio")?.configured, false)
    }

    @MainActor
    func testSaveDecodesPutResponseDirectly() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnboardingHTTPStub.self]
        let model = OnboardingIntegrationsModel(client: BroBuddyAPIClient(session: URLSession(configuration: config)))
        OnboardingHTTPStub.requests = []
        OnboardingHTTPStub.fail = false
        let ok = await model.change("fish", key: "fake-input", settings: ServerConnectionSettings(token: "test-token"))
        XCTAssertTrue(ok)
        // The PUT response is decoded in place: exactly one request, no refresh.
        XCTAssertEqual(OnboardingHTTPStub.requests.map(\.httpMethod), ["PUT"])
        XCTAssertEqual(OnboardingHTTPStub.requests.first?.url?.path, "/api/integrations/fish")
        XCTAssertEqual(model.status(for: "fish")?.configured, true)
        XCTAssertEqual(OnboardingHTTPStub.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    // MARK: - Reviewed-bug regressions (key ingress + redirects)

    func testKeyDestinationRefusesRemotePlaintext() {
        XCTAssertTrue(OnboardingKeyDestination.isAllowed(host: "127.0.0.1", useTLS: false))
        XCTAssertTrue(OnboardingKeyDestination.isAllowed(host: "", useTLS: false))
        XCTAssertTrue(OnboardingKeyDestination.isAllowed(host: "localhost", useTLS: false))
        XCTAssertTrue(OnboardingKeyDestination.isAllowed(host: "10.0.0.5", useTLS: true))
        XCTAssertFalse(OnboardingKeyDestination.isAllowed(host: "10.0.0.5", useTLS: false))
        XCTAssertFalse(OnboardingKeyDestination.isAllowed(host: "jarvis.example.com", useTLS: false))
        XCTAssertFalse(OnboardingKeyDestination.isAllowed(host: "127.0.0.1.evil.example", useTLS: false))
    }

    func testRedirectBlockerNeverCrossesOrigin() {
        let start = URL(string: "http://127.0.0.1:20129/api/integrations/fish")!
        XCTAssertTrue(LocalServerRedirectBlocker.isSameOrigin(start, URL(string: "http://127.0.0.1:20129/api/integrations")!))
        XCTAssertFalse(LocalServerRedirectBlocker.isSameOrigin(start, URL(string: "http://127.0.0.1:20130/api/integrations")!))
        XCTAssertFalse(LocalServerRedirectBlocker.isSameOrigin(start, URL(string: "https://127.0.0.1:20129/api/integrations")!))
        XCTAssertFalse(LocalServerRedirectBlocker.isSameOrigin(start, URL(string: "http://evil.example/steal")!))
        XCTAssertFalse(LocalServerRedirectBlocker.isSameOrigin(nil, URL(string: "http://evil.example/steal")!))
    }

    @MainActor
    func testPlaintextRemoteKeyChangeIsNeverSent() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnboardingHTTPStub.self]
        let model = OnboardingIntegrationsModel(client: BroBuddyAPIClient(session: URLSession(configuration: config)))
        OnboardingHTTPStub.requests = []
        OnboardingHTTPStub.fail = false
        let remotePlaintext = ServerConnectionSettings(host: "10.0.0.5", port: 20129, useTLS: false, token: "test-token")
        let result = await model.change("fish", key: "fake-input", settings: remotePlaintext)
        XCTAssertFalse(result)
        XCTAssertTrue(OnboardingHTTPStub.requests.isEmpty, "a key must never leave for a remote plaintext host")
        XCTAssertTrue(model.error.contains("unencrypted"))
    }

    @MainActor
    func testErrorDoesNotExposeServerDetails() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnboardingHTTPStub.self]
        let model = OnboardingIntegrationsModel(client: BroBuddyAPIClient(session: URLSession(configuration: config)))
        OnboardingHTTPStub.requests = []
        OnboardingHTTPStub.fail = true
        let result = await model.change("fish", key: "fake-input", settings: ServerConnectionSettings())
        XCTAssertFalse(result)
        XCTAssertFalse(model.error.contains("fake-sensitive-sdk-detail"))
        XCTAssertFalse(model.error.contains("fake-input"))
        OnboardingHTTPStub.fail = false
    }

    func testIntegrationContractDecodesMaskedStatusOnly() throws {
        let data = Data(#"{"fish":{"configured":true,"hint":"••••1234"},"composio":{"configured":false,"hint":""}}"#.utf8)
        let status = try JSONDecoder().decode(OnboardingIntegrations.self, from: data)
        XCTAssertTrue(status.fish.configured)
        XCTAssertFalse(status.composio.configured)
    }

    // MARK: - Reviewed-bug regressions (provider/admin secrets over plaintext)

    func testProviderKeyUpdateRefusesRemotePlaintext() async {
        let payload = ProviderUpdatePayload(
            baseURL: "http://10.0.0.5:20129/v1",
            protocolType: .openai,
            model: "test-model",
            computerUseEnabled: false,
            apiKey: "fake-provider-key"
        )
        let remotePlaintext = ServerConnectionSettings(host: "10.0.0.5", port: 20129, useTLS: false, token: "test-token")
        do {
            _ = try await BroBuddyAPIClient().updateProviderSettings(payload, using: remotePlaintext)
            XCTFail("an AI provider key must not be sent to a remote plaintext host")
        } catch let error as AccountRequestError {
            XCTAssertEqual(error.statusCode, 403)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testAdminPasswordUpdateRefusesRemotePlaintext() async {
        let payload = ProviderUpdatePayload(
            baseURL: "http://10.0.0.5:20129/v1",
            protocolType: .openai,
            model: "test-model",
            computerUseEnabled: false,
            macAdminPassword: "fake-admin-password",
            adminConsentAccepted: true
        )
        let remotePlaintext = ServerConnectionSettings(host: "10.0.0.5", port: 20129, useTLS: false, token: "test-token")
        do {
            _ = try await BroBuddyAPIClient().updateProviderSettings(payload, using: remotePlaintext)
            XCTFail("a Mac admin password must not be sent to a remote plaintext host")
        } catch let error as AccountRequestError {
            XCTAssertEqual(error.statusCode, 403)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - Reviewed-bug regressions (startup verification + late greeting)

    func testStandalonePhoneIsNotReportedAsVerified() {
        // No server answered and no computer is paired: standalone, never "core online".
        XCTAssertEqual(StartupCoreStatus.resolve(reachable: false, hasComputer: false), .standalone)
        // A paired computer that did not answer is unreachable, also not a success.
        XCTAssertEqual(StartupCoreStatus.resolve(reachable: false, hasComputer: true), .serverUnreachable)
        // Only a server that actually answered may be announced as verified.
        XCTAssertEqual(StartupCoreStatus.resolve(reachable: true, hasComputer: false), .verified)
        XCTAssertEqual(StartupCoreStatus.resolve(reachable: true, hasComputer: true), .verified)
    }

    func testDismissalDropsALateStartupGreeting() {
        XCTAssertFalse(StartupGreeting.shouldDeliver(isCancelled: true),
                       "a greeting whose task was cancelled must not speak after dismissal")
        XCTAssertTrue(StartupGreeting.shouldDeliver(isCancelled: false))
    }
}

private final class OnboardingHTTPStub: URLProtocol {
    static var requests: [URLRequest] = []
    static var fail = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let data = Data((Self.fail ? #"{"detail":"fake-sensitive-sdk-detail"}"# : #"{"fish":{"configured":true,"hint":"masked"},"composio":{"configured":false,"hint":""}}"#).utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.fail ? 502 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
