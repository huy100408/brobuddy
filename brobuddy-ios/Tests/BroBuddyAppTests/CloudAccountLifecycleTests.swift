import XCTest
import CryptoKit
@testable import BroBuddyApp

/// Sign in with Apple and in-app account deletion (App Store guidelines 4.8 and 5.1.1(v)).
@MainActor
final class CloudAccountLifecycleTests: XCTestCase {
    private func makeSession(signedIn: Bool) -> (CloudSession, () -> Bool) {
        let payload = Data(#"{"sub":"synthetic-account-a"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let credentials = try! JSONSerialization.data(withJSONObject: [
            "access": "e30.\(payload).synthetic", "refresh": "synthetic-refresh",
            "expiresAt": Date().timeIntervalSince1970 + 3600
        ])
        var deleted = false
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LifecycleHTTPStub.self]
        let cloud = CloudSession(session: URLSession(configuration: config),
                                 defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                 loadCredentials: { signedIn ? credentials : nil },
                                 saveCredentials: { _ in true }, deleteCredentials: { deleted = true })
        return (cloud, { deleted })
    }

    override func tearDown() {
        LifecycleHTTPStub.requests = []
        LifecycleHTTPStub.handler = nil
        super.tearDown()
    }

    func testAppleNonceIsRandomAndHashedWithSHA256() {
        let a = CloudSession.appleNonce(), b = CloudSession.appleNonce()
        XCTAssertNotEqual(a.raw, b.raw)
        XCTAssertGreaterThanOrEqual(a.raw.count, 32)
        let expected = SHA256.hash(data: Data(a.raw.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(a.hashed, expected)
    }

    func testAppleSignInExchangesTheIdentityTokenWithTheRawNonce() async throws {
        let (cloud, _) = makeSession(signedIn: false)
        LifecycleHTTPStub.handler = { stub in
            let path = stub.request.url!.path + "?" + (stub.request.url!.query ?? "")
            if path.contains("grant_type=id_token") {
                stub.respond(200, body: #"{"access_token":"e30.eyJzdWIiOiJhcHBsZS11c2VyIn0.x","refresh_token":"r","expires_in":3600}"#)
            } else {
                stub.respond(200, body: #"{"id":"apple-user","email":"x@privaterelay.appleid.com","plan":"free"}"#)
            }
        }
        let user = try await cloud.signInWithApple(identityToken: "apple.jwt.token", rawNonce: "raw-nonce-123")
        XCTAssertEqual(user.id, "apple-user")
        XCTAssertTrue(cloud.isSignedIn)
        let exchange = try XCTUnwrap(LifecycleHTTPStub.requests.first)
        XCTAssertEqual(exchange.url?.path, "/auth/v1/token")
        XCTAssertEqual(exchange.url?.query, "grant_type=id_token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: exchange.bodyData) as? [String: String])
        XCTAssertEqual(body, ["provider": "apple", "id_token": "apple.jwt.token", "nonce": "raw-nonce-123"])
    }

    func testDeleteAccountCallsTheServerThenForgetsTheSession() async throws {
        let (cloud, credentialsDeleted) = makeSession(signedIn: true)
        LifecycleHTTPStub.handler = { $0.respond(204, body: "") }
        try await cloud.deleteAccount()
        XCTAssertEqual(LifecycleHTTPStub.requests.map { $0.url?.path }, ["/rest/v1/rpc/delete_my_account"])
        XCTAssertFalse(cloud.isSignedIn)
        XCTAssertTrue(credentialsDeleted())
    }

    func testFailedDeletionKeepsTheUserSignedIn() async {
        let (cloud, credentialsDeleted) = makeSession(signedIn: true)
        LifecycleHTTPStub.handler = { $0.respond(500, body: #"{"message":"boom"}"#) }
        do {
            try await cloud.deleteAccount()
            XCTFail("a failed deletion must be reported")
        } catch {}
        XCTAssertTrue(cloud.isSignedIn, "never pretend the account is gone when the server kept it")
        XCTAssertFalse(credentialsDeleted())
    }
}

private extension URLRequest {
    var bodyData: Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

private final class LifecycleHTTPStub: URLProtocol {
    static var handler: ((LifecycleHTTPStub) -> Void)?
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var copy = request
        copy.httpBody = request.bodyData
        Self.requests.append(copy)
        Self.handler?(self)
    }
    override func stopLoading() {}
    func respond(_ status: Int, body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
