import XCTest
@testable import BroBuddyApp

final class LocalVoicePrivacyTests: XCTestCase {
    @MainActor
    func testRetiredAccountSyncDoesNotChangeDevicePreferences() async throws {
        let defaults = UserDefaults.standard
        let keys = ["jarvis.phone.fishModel", "jarvis.phone.fishReferenceID", "jarvis.phone.ttsEngine"]
        let before = keys.map { defaults.object(forKey: $0) as? String }
        let loaded = await PhoneVoiceService.loadFromAccount()
        XCTAssertFalse(loaded)
        try await PhoneVoiceService.pushToAccount(key: "fake-test-key", model: "fake-model", referenceID: "fake-reference")
        XCTAssertEqual(keys.map { defaults.object(forKey: $0) as? String }, before)
    }
}
