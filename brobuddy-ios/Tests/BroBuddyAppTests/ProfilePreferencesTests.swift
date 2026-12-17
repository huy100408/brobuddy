import XCTest
import Foundation
@testable import BroBuddyApp

final class ProfilePreferencesTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "ProfilePreferencesTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    func testVietnamesePrefixNeverOverwritesSavedEnglishAddress() {
        let draft = ProfilePreferences.draft(
            name: "Huy", isVietnamese: true, addressChoice: "Anh",
            pronouns: "they/them", existingHonorific: "Commander", existingViPrefix: "")
        XCTAssertEqual(draft.userName, "Huy")
        XCTAssertEqual(draft.englishAddress, "Commander")
        XCTAssertEqual(draft.viPrefix, "Anh")
        XCTAssertEqual(draft.pronouns, "they/them")

        let payload = ProfilePreferences.settingsPayload(draft, isVietnamese: true)
        XCTAssertEqual(payload["user_name"] as? String, "Huy")
        XCTAssertEqual(payload["vi_address_prefix"] as? String, "Anh")
        XCTAssertEqual(payload["pronouns"] as? String, "they/them")
        XCTAssertNil(payload["honorific"]) // must not clobber the saved English address
    }

    func testEnglishSelectionDrivesHonorificAndKeepsVietnamesePrefix() {
        let draft = ProfilePreferences.draft(
            name: "Huy", isVietnamese: false, addressChoice: "Ma'am",
            pronouns: "Prefer not to say", existingHonorific: "Commander", existingViPrefix: "Chị")
        XCTAssertEqual(draft.englishAddress, "Ma'am")
        XCTAssertEqual(draft.viPrefix, "Chị")
        XCTAssertEqual(draft.pronouns, "")

        let payload = ProfilePreferences.settingsPayload(draft, isVietnamese: false)
        XCTAssertEqual(payload["honorific"] as? String, "Ma'am")
        XCTAssertNil(payload["vi_address_prefix"]) // server keeps the saved Vietnamese prefix
    }

    func testVietnameseAddressIsNameBasedAndValidated() {
        XCTAssertEqual(ProfilePreferences.vietnameseAddress(name: "Huy", prefix: "Anh"), "Anh Huy")
        XCTAssertEqual(ProfilePreferences.vietnameseAddress(name: "Huy", prefix: "Chị"), "Chị Huy")
        XCTAssertEqual(ProfilePreferences.vietnameseAddress(name: "Huy", prefix: "Bạn"), "Bạn Huy")
        XCTAssertEqual(ProfilePreferences.vietnameseAddress(name: "Huy", prefix: ""), "Huy")
        XCTAssertNil(ProfilePreferences.vietnameseAddress(name: "Sir", prefix: "Anh"))
        XCTAssertNil(ProfilePreferences.vietnameseAddress(name: "", prefix: "Anh"))
    }

    func testOnlySupportedPronounsSurvive() {
        for raw in ["Prefer not to say", "", "  ", "anything"] {
            XCTAssertEqual(ProfilePreferences.normalizedPronouns(raw), "")
        }
        for pronoun in ["they/them", "she/her", "he/him"] {
            XCTAssertEqual(ProfilePreferences.normalizedPronouns(pronoun), pronoun)
        }
    }

    func testStoreKeepsLocalKeysSeparate() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let draft = ProfilePreferences.draft(
            name: "Huy", isVietnamese: true, addressChoice: "Chị",
            pronouns: "she/her", existingHonorific: "Sir", existingViPrefix: "")
        ProfilePreferences.store(draft, addressChoice: "Chị", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: ProfilePreferences.userNameKey), "Huy")
        XCTAssertEqual(defaults.string(forKey: ProfilePreferences.honorificKey), "Sir")
        XCTAssertEqual(defaults.string(forKey: ProfilePreferences.viAddressPrefixKey), "Chị")
        XCTAssertEqual(defaults.string(forKey: ProfilePreferences.pronounsKey), "she/her")
    }

    @MainActor
    func testStandalonePhonePromptUsesVietnamesePrefixAndPronouns() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Huy", forKey: ProfilePreferences.userNameKey)
        defaults.set("Sir", forKey: ProfilePreferences.honorificKey)
        defaults.set("Anh", forKey: ProfilePreferences.viAddressPrefixKey)
        defaults.set("they/them", forKey: ProfilePreferences.pronounsKey)

        let vi = CloudChatService.systemPrompt(language: "vi", defaults: defaults)
        XCTAssertTrue(vi.contains("Anh Huy"))
        XCTAssertTrue(vi.contains("they/them"))
        XCTAssertFalse(vi.contains("Sir"))

        let en = CloudChatService.systemPrompt(language: "en", defaults: defaults)
        XCTAssertTrue(en.contains("Sir"))
        XCTAssertTrue(en.contains("they/them"))
        XCTAssertFalse(en.contains("Anh Huy"))
    }

    @MainActor
    func testEnglishPromptIgnoresVietnamesePrefixWhenNoEnglishAddressSaved() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Huy", forKey: ProfilePreferences.userNameKey)
        defaults.removeObject(forKey: ProfilePreferences.honorificKey)
        defaults.set("Chị", forKey: ProfilePreferences.viAddressPrefixKey)

        let en = CloudChatService.systemPrompt(language: "en", defaults: defaults)
        XCTAssertTrue(en.contains("Huy"))
        XCTAssertFalse(en.contains("Chị Huy"))
        XCTAssertFalse(en.contains("they/them")) // no pronoun rule when unspecified
    }

    func testOldProfileAcknowledgementDoesNotClearNewDraft() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let first = ProfilePreferences.draft(name: "Brian", isVietnamese: false, addressChoice: "Sir",
                                            pronouns: "he/him", existingHonorific: nil, existingViPrefix: nil)
        ProfilePreferences.store(first, addressChoice: "Sir", defaults: defaults)
        defaults.set(true, forKey: ProfilePreferences.pendingSyncKey)
        await ProfilePreferences.syncPendingIfNeeded(settings: ServerConnectionSettings(), defaults: defaults, send: { _ in
            let newer = ProfilePreferences.draft(name: "Alex", isVietnamese: false, addressChoice: "Name only",
                                                pronouns: "they/them", existingHonorific: nil, existingViPrefix: nil)
            ProfilePreferences.store(newer, addressChoice: "Name only", defaults: defaults)
            defaults.set(true, forKey: ProfilePreferences.pendingSyncKey)
        })
        XCTAssertTrue(defaults.bool(forKey: ProfilePreferences.pendingSyncKey))
        XCTAssertEqual(defaults.string(forKey: ProfilePreferences.userNameKey), "Alex")
    }

    func testStoredPayloadSendsOnlyTheEnteredLanguagesAddress() {
        let defaults = UserDefaults(suiteName: "profile-pending-\(UUID().uuidString)")!
        XCTAssertNil(ProfilePreferences.storedPayload(isVietnamese: false, defaults: defaults))
        let draft = ProfilePreferences.draft(name: "Brian", isVietnamese: false, addressChoice: "Sir",
                                             pronouns: "he/him", existingHonorific: nil, existingViPrefix: nil)
        ProfilePreferences.store(draft, addressChoice: "Sir", defaults: defaults)
        let english = ProfilePreferences.storedPayload(isVietnamese: false, defaults: defaults)
        XCTAssertEqual(english?["user_name"] as? String, "Brian")
        XCTAssertEqual(english?["honorific"] as? String, "Sir")
        XCTAssertEqual(english?["pronouns"] as? String, "he/him")
        XCTAssertNil(english?["vi_address_prefix"], "must not wipe the computer's Vietnamese address")
        let vietnamese = ProfilePreferences.storedPayload(isVietnamese: true, defaults: defaults)
        XCTAssertNil(vietnamese?["honorific"], "must not wipe the computer's English address")
        XCTAssertNotNil(vietnamese?["vi_address_prefix"])
    }
}
