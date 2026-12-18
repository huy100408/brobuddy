#if os(macOS)
import XCTest
import Foundation
@testable import BroBuddyApp

/// The Mac launch path must not read the Keychain: after each update the re-signed app no
/// longer matches old items' ACLs and a read blocks the main thread on a password prompt.
@MainActor
final class LaunchKeychainTests: XCTestCase {
    private var home: String!
    private var original: ((CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus)!
    nonisolated(unsafe) private static var reads = 0

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "brobuddy-launch-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home + "/.brobuddy", withIntermediateDirectories: true)
        KeychainHelper.homeOverride = home
        UserDefaults.standard.removeObject(forKey: "com.jarvis.companion.connection_settings")
        original = KeychainHelper.copyMatching
        Self.reads = 0
        KeychainHelper.copyMatching = { _, _ in LaunchKeychainTests.reads += 1; return errSecItemNotFound }
    }

    override func tearDownWithError() throws {
        KeychainHelper.copyMatching = original
        KeychainHelper.homeOverride = nil
        try? FileManager.default.removeItem(atPath: home)
    }

    func testLaunchPathReadsTokenFromFileAndNeverTheKeychain() throws {
        let token = String(repeating: "t", count: 40)
        try token.write(toFile: home + "/.brobuddy/server_token", atomically: true, encoding: .utf8)

        // What MainTabView.init does on the Mac.
        var settings = KeychainHelper.loadConnectionSettings()
        XCTAssertFalse(PairingStore.applyIfValid(to: &settings))
        KeychainHelper.saveConnectionSettings(settings)
        _ = PairingStore.isPairedValid()
        _ = DesktopSessionServices.shared

        XCTAssertTrue(settings.isLocalServer)
        XCTAssertEqual(settings.token, token, "local token comes from ~/.brobuddy/server_token")
        XCTAssertEqual(Self.reads, 0, "no SecItemCopyMatching on the launch path")
    }

    func testMissingTokenFileStillSkipsKeychain() {
        let settings = KeychainHelper.loadConnectionSettings()
        XCTAssertEqual(settings.token, "")
        XCTAssertEqual(Self.reads, 0)
    }

    func testReadsGoThroughNonInteractiveShim() {
        XCTAssertNil(KeychainHelper.readData([kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "brobuddy.test.none"]))
        XCTAssertEqual(Self.reads, 1)
        var allowed: DarwinBoolean = false
        SecKeychainGetUserInteractionAllowed(&allowed)
        XCTAssertTrue(allowed.boolValue, "interaction flag restored after the read")
    }
}
#endif
