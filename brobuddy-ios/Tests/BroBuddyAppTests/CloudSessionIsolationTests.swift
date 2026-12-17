import XCTest
@testable import BroBuddyApp

@MainActor
final class CloudSessionIsolationTests: XCTestCase {
    private func makeSession(expired: Bool = false) -> CloudSession {
        let payload = Data(#"{"sub":"synthetic-account-a"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let credentials = try! JSONSerialization.data(withJSONObject: [
            "access": "e30.\(payload).synthetic", "refresh": "synthetic-refresh",
            "expiresAt": expired ? 0 : Date().timeIntervalSince1970 + 3600
        ])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudIsolationHTTPStub.self]
        return CloudSession(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: UUID().uuidString)!,
                            loadCredentials: { credentials }, saveCredentials: { _ in true }, deleteCredentials: {})
    }

    func testAccountIDUsesSessionSubjectWithoutCredentialStore() {
        let cloud = makeSession()
        XCTAssertEqual(cloud.accountID, "synthetic-account-a")
    }

    func testExpiredRPCDoesNotRetryAfterSessionWasCleared() async {
        let cloud = makeSession()
        let arrived = expectation(description: "RPC in flight")
        CloudIsolationHTTPStub.handler = { stub in
            arrived.fulfill()
            Task { @MainActor in
                cloud.expire()
                stub.respond(401, body: #"{"code":"unauthorized"}"#)
            }
        }
        defer { CloudIsolationHTTPStub.handler = nil }
        do {
            _ = try await cloud.rpcData("set_my_provider_secret", body: ["provider": "fish", "secret": "synthetic-key"])
            XCTFail("response from invalidated session must not succeed")
        } catch {}
        await fulfillment(of: [arrived], timeout: 2)
        XCTAssertFalse(cloud.isSignedIn)
    }

    func testSuccessfulLateRPCIsDiscardedAfterSessionWasCleared() async {
        let cloud = makeSession()
        CloudIsolationHTTPStub.handler = { stub in
            Task { @MainActor in
                cloud.expire()
                stub.respond(200, body: "true")
            }
        }
        defer { CloudIsolationHTTPStub.handler = nil }
        do {
            _ = try await cloud.rpcData("set_my_provider_secret", body: ["provider": "fish", "secret": "synthetic-key"])
            XCTFail("late success from old session must be discarded")
        } catch {}
    }

    func testLateRefreshCannotResurrectSignedOutSession() async {
        let cloud = makeSession(expired: true)
        CloudIsolationHTTPStub.handler = { stub in
            Task { @MainActor in
                cloud.expire()
                stub.respond(200, body: #"{"access_token":"synthetic-access","refresh_token":"synthetic-refresh","expires_in":3600}"#)
            }
        }
        defer { CloudIsolationHTTPStub.handler = nil }
        do {
            _ = try await cloud.accessToken()
            XCTFail("late refresh must not restore the session")
        } catch {}
        XCTAssertFalse(cloud.isSignedIn)
    }
}

private final class CloudIsolationHTTPStub: URLProtocol {
    static var handler: ((CloudIsolationHTTPStub) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.handler?(self) }
    override func stopLoading() {}
    func respond(_ status: Int, body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
