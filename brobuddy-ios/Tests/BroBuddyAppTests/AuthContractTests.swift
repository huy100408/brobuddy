import XCTest
import Foundation
@testable import BroBuddyApp

/// Auth contract: no default token, header-only tokens, server token file handling,
/// trusted pairing hosts, and the duplicate-id chat merge (H7).
final class AuthContractTests: XCTestCase {
    private var home: String!

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "brobuddy-auth-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: home)
    }

    private func write(_ token: String, to dir: String) throws {
        try FileManager.default.createDirectory(atPath: "\(home!)/\(dir)", withIntermediateDirectories: true)
        try token.write(toFile: "\(home!)/\(dir)/server_token", atomically: true, encoding: .utf8)
    }

    func testDefaultsHaveNoTokenAndHandsFreeOff() throws {
        let fresh = ServerConnectionSettings()
        XCTAssertEqual(fresh.token, "")
        XCTAssertFalse(fresh.handsFreeVoiceEnabled)
        let decoded = try JSONDecoder().decode(ServerConnectionSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.token, "")
        XCTAssertFalse(decoded.handsFreeVoiceEnabled)
    }

    func testTokenGoesInHeadersNotURL() {
        let settings = ServerConnectionSettings(host: "192.168.1.20", token: String(repeating: "a", count: 43))
        XCTAssertNil(settings.agentWebSocketURL?.query)
        var request = URLRequest(url: settings.agentWebSocketURL!)
        settings.authorize(&request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + String(repeating: "a", count: 43))
        XCTAssertFalse(request.url!.absoluteString.contains("aaaa"))
    }

    func testServerTokenFileLoadingRejectsLegacyAndShortTokens() throws {
        XCTAssertNil(KeychainHelper.serverTokenFromFiles(home: home))
        try write("jarvis-dev-token", to: ".brobuddy")
        XCTAssertNil(KeychainHelper.serverTokenFromFiles(home: home), "legacy default must be ignored")
        let legacyStrong = String(repeating: "L", count: 43)
        try write(legacyStrong + "\n", to: ".jarvis")
        XCTAssertEqual(KeychainHelper.serverTokenFromFiles(home: home), legacyStrong, "falls back to ~/.jarvis")
        let strong = String(repeating: "S", count: 43)
        try write(strong, to: ".brobuddy")
        XCTAssertEqual(KeychainHelper.serverTokenFromFiles(home: home), strong, "~/.brobuddy wins")
    }

    func testEnsureServerTokenFileCreatesOnceAndNeverOverwrites() throws {
        let created = try XCTUnwrap(KeychainHelper.ensureServerTokenFile(home: home))
        XCTAssertGreaterThanOrEqual(created.count, 43)
        XCTAssertNil(created.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")), "base64url")
        let path = "\(home!)/.brobuddy/server_token"
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertEqual(KeychainHelper.ensureServerTokenFile(home: home), created, "never overwritten")
        XCTAssertEqual(KeychainHelper.serverTokenFromFiles(home: home), created)

        try write("jarvis-dev-token", to: ".brobuddy")
        let replaced = try XCTUnwrap(KeychainHelper.ensureServerTokenFile(home: home))
        XCTAssertNotEqual(replaced, "jarvis-dev-token", "legacy default is regenerated")
        XCTAssertGreaterThanOrEqual(replaced.count, 43)
    }

    func testPairingQRAcceptsOnlyLocalHostsUnlessConfirmed() {
        for host in ["192.168.1.20", "10.0.0.5", "172.20.1.1", "100.101.102.103", "my-mac.local", "mac.tail1234.ts.net"] {
            XCTAssertNotNil(PairingURI.parse("jarvis://pair?host=\(host)&port=20129&code=123456"), host)
        }
        for host in ["8.8.8.8", "evil.example.com", "172.32.0.1", "100.128.0.1", "192.168.1"] {
            XCTAssertNil(PairingURI.parse("jarvis://pair?host=\(host)&port=20129&code=123456"), host)
        }
        XCTAssertNotNil(PairingURI.parse("jarvis://pair?host=evil.example.com&port=20129&code=123456",
                                         allowUntrustedHost: true))
    }

    func testChatMergeToleratesDuplicateMessageIds() {
        typealias Message = AgentWebSocketClient.ChatMessage
        let remote = [Message(id: "a", role: "user", text: "old", timestamp: 1),
                      Message(id: "a", role: "user", text: "remote dup", timestamp: 1),
                      Message(id: "b", role: "jarvis", text: "remote b", timestamp: 2)]
        let local = [Message(id: "b", role: "jarvis", text: "local b", timestamp: 2),
                     Message(id: "c", role: "user", text: "local c", timestamp: 3),
                     Message(id: "c", role: "user", text: "local c dup", timestamp: 3)]
        let merged = AgentWebSocketClient.mergeMessages(local: local, remote: remote)
        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(merged.map(\.text), ["remote dup", "local b", "local c dup"])
    }
}
