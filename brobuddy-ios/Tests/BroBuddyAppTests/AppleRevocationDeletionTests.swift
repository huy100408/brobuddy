import XCTest
@testable import BroBuddyApp

/// Account deletion for Sign in with Apple accounts (App Store guideline 5.1.1(v)).
@MainActor
final class AppleRevocationDeletionTests: XCTestCase {
    private final class Recorder { var events: [String] = [] }

    private final class FakeCodeProvider: AppleAuthorizationCodeProviding {
        let recorder: Recorder
        var result: Result<String, Error>
        init(_ recorder: Recorder, _ result: Result<String, Error> = .success("fresh-code")) {
            self.recorder = recorder; self.result = result
        }
        func freshAuthorizationCode() async throws -> String {
            recorder.events.append("apple-sheet")
            return try result.get()
        }
    }

    private final class FakeRevoker: AppleTokenRevoking {
        let recorder: Recorder
        var outcome: AppleRevokeOutcome
        var receivedCode: String?
        init(_ recorder: Recorder, _ outcome: AppleRevokeOutcome = .revoked) {
            self.recorder = recorder; self.outcome = outcome
        }
        func revoke(authorizationCode: String) async -> AppleRevokeOutcome {
            recorder.events.append("revoke")
            receivedCode = authorizationCode
            return outcome
        }
    }

    private struct ServerRefused: Error {}

    private func run(usesApple: Bool, code: Result<String, Error> = .success("fresh-code"),
                     revoke: AppleRevokeOutcome = .revoked, deleteFails: Bool = false)
        async -> (AccountDeletionOutcome, [String], notes: [String], FakeRevoker) {
        let recorder = Recorder()
        let revoker = FakeRevoker(recorder, revoke)
        var notes: [String] = []
        let flow = AccountDeletionFlow(
            usesApple: usesApple, codeProvider: FakeCodeProvider(recorder, code), revoker: revoker,
            deleteAccount: {
                recorder.events.append("delete")
                if deleteFails { throw ServerRefused() }
            },
            note: { notes.append($0) })
        let outcome = await flow.run()
        return (outcome, recorder.events, notes, revoker)
    }

    func testSuccessRevokesBeforeDeleting() async {
        let (outcome, events, _, revoker) = await run(usesApple: true)
        guard case .deleted = outcome else { return XCTFail("expected deleted, got \(outcome)") }
        XCTAssertEqual(events, ["apple-sheet", "revoke", "delete"], "revoke must come before delete_my_account")
        XCTAssertEqual(revoker.receivedCode, "fresh-code")
    }

    func testCancellingTheAppleSheetDeletesNothing() async {
        let (outcome, events, _, _) = await run(usesApple: true, code: .failure(AppleAuthorizationError.cancelled))
        guard case .cancelled = outcome else { return XCTFail("expected cancelled, got \(outcome)") }
        XCTAssertEqual(events, ["apple-sheet"], "no revoke and no delete after cancel")
    }

    func testRevokeNotDeployedStillDeletes() async {
        let (outcome, events, notes, _) = await run(usesApple: true, revoke: .notConfigured)
        guard case .deleted = outcome else { return XCTFail("expected deleted, got \(outcome)") }
        XCTAssertEqual(events, ["apple-sheet", "revoke", "delete"])
        XCTAssertTrue(notes.isEmpty, "a missing function is expected before setup and stays quiet")
    }

    func testAppleErrorStillDeletesWithANonSensitiveNote() async {
        let (outcome, events, notes, _) = await run(usesApple: true, revoke: .failed)
        guard case .deleted = outcome else { return XCTFail("expected deleted, got \(outcome)") }
        XCTAssertEqual(events, ["apple-sheet", "revoke", "delete"])
        XCTAssertEqual(notes.count, 1)
        XCTAssertFalse(notes.joined().contains("fresh-code"), "the code never goes in a log line")
    }

    func testAppleSheetFailureOtherThanCancelStillDeletes() async {
        let (outcome, events, notes, _) = await run(usesApple: true, code: .failure(AppleAuthorizationError.unavailable))
        guard case .deleted = outcome else { return XCTFail("expected deleted, got \(outcome)") }
        XCTAssertEqual(events, ["apple-sheet", "delete"], "an Apple outage must not block deletion")
        XCTAssertEqual(notes.count, 1)
    }

    func testGoogleAccountNeverShowsTheAppleSheet() async {
        let (outcome, events, _, _) = await run(usesApple: false)
        guard case .deleted = outcome else { return XCTFail("expected deleted, got \(outcome)") }
        XCTAssertEqual(events, ["delete"])
    }

    func testServerRefusalIsReportedAfterRevoking() async {
        let (outcome, events, _, _) = await run(usesApple: true, deleteFails: true)
        guard case .failed = outcome else { return XCTFail("expected failed, got \(outcome)") }
        XCTAssertEqual(events, ["apple-sheet", "revoke", "delete"])
    }

    // MARK: - Revoke response mapping and provider detection

    func testRevokeResponseMapping() {
        func outcome(_ status: Int, _ body: String) -> AppleRevokeOutcome {
            CloudSession.revokeOutcome(status: status, body: Data(body.utf8))
        }
        XCTAssertEqual(outcome(200, #"{"revoked":true}"#), .revoked)
        XCTAssertEqual(outcome(200, #"{"revoked":false}"#), .failed)
        XCTAssertEqual(outcome(501, #"{"revoked":false,"reason":"not_configured"}"#), .notConfigured)
        XCTAssertEqual(outcome(404, #"{"code":"NOT_FOUND"}"#), .notConfigured)
        XCTAssertEqual(outcome(502, #"{"revoked":false,"reason":"apple_invalid_grant"}"#), .failed)
        XCTAssertEqual(outcome(401, ""), .failed)
        XCTAssertEqual(outcome(200, "not json"), .failed)
    }

    private func cloud(accessClaims: [String: Any], storedProvider: String?) -> CloudSession {
        func b64(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object).base64EncodedString()
                .replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        }
        let credentials = try! JSONSerialization.data(withJSONObject: [
            "access": "e30.\(b64(accessClaims)).sig", "refresh": "r",
            "expiresAt": Date().timeIntervalSince1970 + 3600
        ])
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        if let storedProvider { defaults.set(storedProvider, forKey: CloudSession.signInProviderKey) }
        return CloudSession(defaults: defaults, loadCredentials: { credentials },
                            saveCredentials: { _ in true }, deleteCredentials: {})
    }

    func testAppleAccountIsDetectedFromTheTokenOrTheSignInFlag() {
        XCTAssertTrue(cloud(accessClaims: ["sub": "u", "app_metadata": ["provider": "apple"]], storedProvider: nil).isAppleAccount)
        XCTAssertTrue(cloud(accessClaims: ["sub": "u"], storedProvider: "apple").isAppleAccount)
        XCTAssertFalse(cloud(accessClaims: ["sub": "u", "app_metadata": ["provider": "google"]], storedProvider: "google").isAppleAccount)
        XCTAssertFalse(cloud(accessClaims: ["sub": "u"], storedProvider: nil).isAppleAccount)
    }

    func testVietnameseCopyAvoidsMinhAndKeepsTheAppleSentence() {
        let texts = [AccountDeletionText.confirmWithApple(vi: true), AccountDeletionText.cancelled(vi: true),
                     AccountDeletionText.alertMessage(appleAccount: true, vi: true), AccountDeletionText.footer(vi: true)]
        for text in texts { XCTAssertFalse(text.lowercased().contains("mình"), text) }
        XCTAssertTrue(AccountDeletionText.alertMessage(appleAccount: true, vi: false)
            .hasSuffix("Confirm with Apple to finish deleting your account."))
        XCTAssertFalse(AccountDeletionText.alertMessage(appleAccount: false, vi: false).contains("Apple"))
    }
}
