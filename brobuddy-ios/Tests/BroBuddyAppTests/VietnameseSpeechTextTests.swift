import XCTest
@testable import BroBuddyApp

final class VietnameseSpeechTextTests: XCTestCase {
    /// Same cases as the Mac server (brobuddy-core/tests/fixtures/vi_speech_cases.json), so both read alike.
    func testSharedCasesMatchMacServer() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("brobuddy-core/tests/fixtures/vi_speech_cases.json"))
        let cases = try JSONDecoder().decode([[String]].self, from: data)
        XCTAssertGreaterThan(cases.count, 50)
        for pair in cases {
            XCTAssertEqual(VietnameseSpeechText.normalize(pair[0]), pair[1], "input: \(pair[0])")
        }
    }

    func testPlainVietnameseIsUntouched() {
        let text = "Chào anh Huy, hôm nay trời đẹp."
        XCTAssertEqual(VietnameseSpeechText.normalize(text), text)
    }

    func testBroBuddyIsSpokenAsVietnameseSyllables() {
        XCTAssertEqual(VietnameseSpeechText.normalize("Chào anh, BroBuddy đây."), "Chào anh, Brô Bá-đi đây.")
        XCTAssertEqual(VietnameseSpeechText.normalize("brobuddy đã sẵn sàng"), "Brô Bá-đi đã sẵn sàng")
        XCTAssertEqual(VietnameseSpeechText.normalize("BROBUDDY"), "Brô Bá-đi")
    }

    func testTypicalReplyHasNoDigitsLeft() {
        let spoken = VietnameseSpeechText.normalize(
            "Hôm nay 6/12/2026, Hà Nội 22°C, độ ẩm 75%. Giá vàng 85.500.000đ, tăng 1,2%.")
        XCTAssertFalse(spoken.contains(where: \.isNumber), spoken)
    }

    func testOnlyVietnameseIsRewritten() {
        XCTAssertEqual(VietnameseSpeechText.forSpeech("Year 2026", language: "en"), "Year 2026")
        XCTAssertEqual(VietnameseSpeechText.forSpeech("Năm **2026**", language: "vi"),
                       "Năm hai nghìn không trăm hai mươi sáu")
    }

    func testFishRequestDeclaresVietnameseAndStableQuality() throws {
        let vi = try PhoneVoiceService.requestBody(text: "Xin chào", reference: "ref", language: "vi")
        XCTAssertEqual(vi["language"] as? String, "vi")
        XCTAssertEqual(vi["latency"] as? String, "normal")
        let en = try PhoneVoiceService.requestBody(text: "Hello", reference: "ref", language: "en")
        XCTAssertNil(en["language"])
        XCTAssertNil(en["latency"])
    }
}
