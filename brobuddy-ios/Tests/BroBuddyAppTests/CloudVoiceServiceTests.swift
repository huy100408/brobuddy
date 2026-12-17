import XCTest
@testable import BroBuddyApp

final class CloudVoiceServiceTests: XCTestCase {
    func testVietnameseTriesHaiDangFirstThenFishThenPhoneVoice() {
        XCTAssertEqual(CloudVoiceService.routes(language: "vi", engine: "fish", hasCloud: true, fishActive: true),
                       [.cloud, .fish, .system])
        XCTAssertEqual(CloudVoiceService.routes(language: "vi", engine: "fish", hasCloud: true, fishActive: false),
                       [.cloud, .system])
        XCTAssertEqual(CloudVoiceService.routes(language: "vi", engine: "fish", hasCloud: false, fishActive: true),
                       [.fish, .system])
    }

    func testEnglishAndAnExplicitPhoneVoiceChoiceAreUnchanged() {
        XCTAssertEqual(CloudVoiceService.routes(language: "en", engine: "fish", hasCloud: true, fishActive: true),
                       [.fish, .system])
        XCTAssertEqual(CloudVoiceService.routes(language: "vi", engine: "iphone", hasCloud: true, fishActive: true),
                       [.system])
    }

    func testEndpointMustBeHTTPSOnTheVoiceHost() {
        func parse(_ url: String) -> URL? {
            CloudVoiceService.endpoint(from: Data(#"{"vi_tts_url": "\#(url)"}"#.utf8))
        }
        XCTAssertEqual(parse("https://158-178-1-2.sslip.io/v1/tts")?.host, "158-178-1-2.sslip.io")
        XCTAssertNil(parse("http://158-178-1-2.sslip.io/v1/tts"), "never send a sign-in token over plain HTTP")
        XCTAssertNil(parse("https://evil.example.com/v1/tts"), "only the BroBuddy voice host")
        XCTAssertNil(parse("https://x.sslip.io.evil.com/v1/tts"))
        XCTAssertEqual(parse("https://brian-1.tail164ae8.ts.net/v1/tts")?.host, "brian-1.tail164ae8.ts.net")
        XCTAssertNil(parse("https://someone-else.tailabcdef.ts.net/v1/tts"), "only Brian's tailnet")
        XCTAssertNil(parse("https://.tail164ae8.ts.net/v1/tts"))
        XCTAssertNil(parse("https://158-178-1-2.sslip.io/other"))
        XCTAssertNil(CloudVoiceService.endpoint(from: Data("not json".utf8)))
    }

    func testRepliesAreCutIntoShortPiecesSoSpeechStartsSoon() {
        let text = String(repeating: "Câu này khá dài để thử chia nhỏ. ", count: 30)
        let pieces = CloudVoiceService.chunks(text)
        XCTAssertGreaterThan(pieces.count, 3)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= CloudVoiceService.pieceLimit })
        XCTAssertEqual(pieces.joined(separator: " ").count, text.trimmingCharacters(in: .whitespaces).count)
    }

    func testOnlyRealWAVAudioIsAccepted() {
        XCTAssertTrue(CloudVoiceService.isWAV(Data("RIFF\0\0\0\0WAVEfmt ".utf8) + Data(count: 40)))
        XCTAssertFalse(CloudVoiceService.isWAV(Data(#"{"error":"Sign in"}"#.utf8)))
    }
}
