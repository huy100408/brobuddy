#if os(macOS)
import XCTest
@testable import BroBuddyApp

final class PrivacyTests: XCTestCase {
    private func picture(_ patch: (inout PrivacyPicture) -> Void = { _ in }) -> PrivacyPicture {
        var p = PrivacyPicture.sample; patch(&p); return p
    }

    func testSampleDecodesLikeTheServer() {
        let p = PrivacyPicture.sample
        XCTAssertEqual(p.categories.map(\.id), ["chats", "memory", "documents", "reminders", "macros", "walkthroughs", "logs", "voice_cache"])
        XCTAssertTrue(p.categories[0].clientSide)
        XCTAssertEqual(p.voice.stt, "local-whisper")
        XCTAssertEqual(p.neverLeaves, ["passwords", "keychain", "secure_fields", "api_keys"])
    }

    func testScreenLineNamesTheSelectedProvider() {
        let cloud = PrivacyText.screen(picture(), vi: false)
        XCTAssertTrue(cloud.contains("Claude Code") && cloud.contains("eye badge"))
        let local = PrivacyText.screen(picture { $0.provider = .init(providers: [.init(kind: "ollama", label: "Ollama (runs on this computer)", local: true)], allLocal: true) }, vi: false)
        XCTAssertTrue(local.contains("never leave"))
    }

    func testProviderNamesLocalizedForEveryKnownKind() {
        for kind in ["claude_cli", "codex_cli", "ollama", "lmstudio", "anthropic_api", "openai_api", "gemini_api", "openrouter_api", "openai_compatible", "auto"] {
            let p = PrivacyPicture.Provider(kind: kind, label: "EN label", local: false)
            XCTAssertNotEqual(PrivacyText.providerName(p, vi: true), "EN label", kind)
            XCTAssertFalse(PrivacyText.providerName(p, vi: true).lowercased().contains("mình"))
        }
    }

    func testVoiceLinesFollowTheFacts() {
        XCTAssertTrue(PrivacyText.listening(picture(), vi: false).contains("never uploaded"))
        XCTAssertTrue(PrivacyText.listening(picture { $0.voice.stt = "apple" }, vi: false).contains("Apple"))
        XCTAssertTrue(PrivacyText.speaking(picture(), vi: false).contains("Fish Audio"))
        XCTAssertTrue(PrivacyText.speaking(picture { $0.voice.ttsCloudWhen = "always" }, vi: false).contains("you picked it"))
        let off = PrivacyText.speaking(picture { $0.voice.ttsCloud = false; $0.voice.ttsCloudName = nil }, vi: false)
        XCTAssertTrue(off.contains("Nothing is sent"))
    }

    func testEveryCategoryHasBothLanguagesAndNoMinh() {
        let p = PrivacyPicture.sample
        for c in p.categories {
            for vi in [false, true] {
                XCTAssertNotEqual(PrivacyText.title(c.id, vi: vi), c.id)
                XCTAssertFalse(PrivacyText.detail(c.id, vi: vi).isEmpty)
                XCTAssertFalse(PrivacyText.confirmTitle(c.id, vi: vi).isEmpty)
            }
            XCTAssertNotEqual(PrivacyText.title(c.id, vi: true), PrivacyText.title(c.id, vi: false))
        }
        let vn = [PrivacyText.screen(p, vi: true), PrivacyText.listening(p, vi: true), PrivacyText.speaking(p, vi: true)]
            + p.categories.flatMap { [PrivacyText.title($0.id, vi: true), PrivacyText.detail($0.id, vi: true), PrivacyText.size($0, vi: true)] }
        XCTAssertFalse(vn.joined().lowercased().contains("mình"))
    }

    func testSizeText() {
        let docs = PrivacyPicture.sample.categories[2]
        XCTAssertEqual(PrivacyText.size(docs, vi: false), "37 files noted")
        XCTAssertEqual(PrivacyText.size(PrivacyPicture.sample.categories[3], vi: false), "Empty")
    }

    func testSizesUseTheAppLanguageDecimalMark() {
        XCTAssertEqual(PrivacyText.bytes(9_400_000, vi: false), "9.4 MB")
        XCTAssertEqual(PrivacyText.bytes(9_400_000, vi: true), "9,4 MB")
        XCTAssertEqual(PrivacyText.bytes(184_000, vi: true), "184 KB")
        XCTAssertEqual(PrivacyText.bytes(512, vi: false), "512 bytes")
        XCTAssertEqual(PrivacyText.size(PrivacyPicture.sample.categories[7], vi: true), "58 tệp · 9,4 MB")
    }

    func testProviderLineIsFriendlyInBothLanguages() {
        let claude = PrivacyPicture.sample.provider.providers[0]
        XCTAssertEqual(PrivacyText.providerName(claude, vi: false), "Claude Code — on your Claude plan")
        XCTAssertEqual(PrivacyText.providerName(claude, vi: true), "Claude Code — gói Claude của bạn")
        XCTAssertFalse(PrivacyText.screen(PrivacyPicture.sample, vi: true).contains("subscription"))
        XCTAssertEqual(PrivacyText.providerName(.init(kind: "custom", label: "http://127.0.0.1:8080", local: true), vi: true), "http://127.0.0.1:8080")
        XCTAssertEqual(PrivacyText.title("voice_cache", vi: true), "Bộ nhớ đệm giọng nói")
    }

    func testPrivacyTabExistsAndIsReachableFromSettings() {
        XCTAssertTrue(SettingsView.Category.allCases.contains(.privacy))
        XCTAssertEqual(SettingsView.Category.privacy.title(vi: true), "Quyền riêng tư")
    }
}
#endif
