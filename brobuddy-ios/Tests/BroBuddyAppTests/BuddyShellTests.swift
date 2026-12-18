#if os(macOS)
import XCTest
@testable import BroBuddyApp

final class BuddyShellTests: XCTestCase {
    func testMarkdownSplitsProseCodeAndImages() {
        let reply = """
        Here you go:
        ```bash
        swift test
        ```
        ![cat](https://example.com/cat.png)
        - done
        ```swift
        let streaming = true
        """
        XCTAssertEqual(BuddyMarkdown.blocks(reply), [
            .text("Here you go:"),
            .code(language: "bash", code: "swift test"),
            .image(URL(string: "https://example.com/cat.png")!, alt: "cat"),
            .text("- done"),
            .code(language: "swift", code: "let streaming = true"), // unterminated while streaming
        ])
        XCTAssertEqual(BuddyMarkdown.blocks("![x](file:///etc/passwd)"), [.text("![x](file:///etc/passwd)")],
                       "Only http(s) images are fetched")
    }

    func testMoodPutsApprovalFirstAndFollowsTheAgent() {
        func mood(_ state: BroBuddyExecutionState, connected: Bool = true, recording: Bool = false,
                  approval: Bool = false, celebrating: Bool = false, failed: Bool = false, hour: Int = 12) -> BuddyMood {
            BuddyMood.resolve(connected: connected, recording: recording, playing: false, state: state,
                              approvalPending: approval, celebrating: celebrating, lastTurnFailed: failed, hour: hour)
        }
        XCTAssertEqual(mood(.thinking, recording: true, approval: true), .approval)
        XCTAssertEqual(mood(.idle, connected: false), .offline)
        XCTAssertEqual(mood(.idle, connected: false, recording: true), .listening)
        XCTAssertEqual(mood(.thinking), .thinking)
        XCTAssertEqual(mood(.executingTool).pose, .typing)
        XCTAssertEqual(mood(.idle, celebrating: true).pose, .success)
        XCTAssertEqual(mood(.idle, failed: true).pose, .sad)
        XCTAssertEqual(mood(.idle, hour: 2).pose, .sleeping)
        XCTAssertEqual(mood(.idle).pose, .normal)
    }

    func testToolStepsGetFriendlyLabelsNeverRawCalls() {
        let call = HUDFeedItem(kind: .toolCall, title: "TOOL // SCREEN_CAPTURE", detail: #"{"display":"main"}"#)
        XCTAssertEqual(BuddyActivity.label(for: call, vi: false).text, "Looking at your screen")
        XCTAssertEqual(BuddyActivity.label(for: call, vi: true).text, "Đang xem màn hình")
        let done = HUDFeedItem(kind: .toolResult, title: "OK // RUN_BASH", detail: "ok")
        XCTAssertEqual(BuddyActivity.label(for: done, vi: false).text, "Command finished")
        let odd = HUDFeedItem(kind: .toolCall, title: "TOOL // FROBNICATE", detail: "x")
        XCTAssertEqual(BuddyActivity.label(for: odd, vi: false).text, "Working on it…")
    }

    func testSharedToolLabelsAreFriendlyInBothLanguages() {
        XCTAssertEqual(BuddyToolLabel.text(for: "get_calendar_events", .running, vi: false), "Checking your calendar")
        XCTAssertEqual(BuddyToolLabel.text(for: "get_calendar_events", .running, vi: true), "Đang xem lịch của bạn")
        XCTAssertEqual(BuddyToolLabel.text(for: "get_calendar_events", .done, vi: false), "Calendar checked")
        XCTAssertEqual(BuddyToolLabel.text(for: "get_calendar_events", .failed, vi: false), "Couldn't check your calendar")
        XCTAssertEqual(BuddyToolLabel.text(for: "totally_new_mcp_thing", .running, vi: false), "Working on it…")
        // Every registered tool, plus unknowns: never snake_case, never the raw name, never "mình".
        let names = Array(BuddyToolLabel.exact.keys) + ["totally_new_mcp_thing", "x", ""]
        for name in names {
            for phase in [BuddyToolLabel.Phase.running, .done, .failed] {
                for vi in [false, true] {
                    let text = BuddyToolLabel.text(for: name, phase, vi: vi)
                    XCTAssertFalse(text.contains("_") || text.isEmpty || text.lowercased() == name, "\(name) -> \(text)")
                    XCTAssertFalse(text.lowercased().contains("mình"), text)
                }
            }
        }
        XCTAssertTrue(Set(BuddyToolLabel.exact.values).isSubset(of: Set(BuddyToolLabel.groups.keys)), "every group has words")
    }

    func testIslandSaysFriendlyStepsAndPicksAFace() {
        func say(_ status: DesktopVoiceBridge.Status, _ step: HUDFeedItem? = nil) -> (IslandMood, String) {
            let r = IslandMood.resolve(status: status, caption: "", step: step, lastReply: "", vi: false)
            return (r.mood, r.text)
        }
        let call = HUDFeedItem(kind: .toolCall, title: "TOOL // GET_CALENDAR_EVENTS", detail: "{}")
        let ok = HUDFeedItem(kind: .toolResult, title: "OK // GET_CALENDAR_EVENTS", detail: "")
        let err = HUDFeedItem(kind: .error, title: "ERR // GET_CALENDAR_EVENTS", detail: "")
        XCTAssertTrue(say(.thinking, call) == (.working, "Checking your calendar"))
        XCTAssertTrue(say(.thinking, ok) == (.success, "Calendar checked"))
        XCTAssertTrue(say(.thinking, err) == (.error, "Couldn't check your calendar"))
        XCTAssertEqual(say(.thinking).0, .thinking)
        XCTAssertEqual(say(.offline).0.pose, .tired)
        XCTAssertNil(DesktopVoiceBridge.toolStep(in: [call, HUDFeedItem(kind: .userCommand, title: "You", detail: "hi")]),
                     "A new question starts with no stale tool step")
    }

    func testGreetingUsesLanguageAndFormOfAddress() {
        let defaults = UserDefaults(suiteName: "buddy.greeting.test")!
        defaults.removePersistentDomain(forName: "buddy.greeting.test")
        defaults.set("Huy", forKey: ProfilePreferences.honorificKey)
        XCTAssertEqual(BuddyGreeting.title(vi: false, hour: 9, defaults: defaults), "Good morning, Huy!")
        XCTAssertEqual(BuddyGreeting.title(vi: false, hour: 23, defaults: defaults), "Still up, Huy?")
        defaults.removeObject(forKey: ProfilePreferences.honorificKey)
        XCTAssertEqual(BuddyGreeting.title(vi: true, hour: 15, defaults: defaults), "Chào buổi chiều!")
        // Settings → You and Home read the same friendly name and Vietnamese form of address.
        defaults.set("Sir", forKey: ProfilePreferences.honorificKey)
        XCTAssertEqual(BuddyGreeting.title(vi: false, hour: 9, defaults: defaults), "Good morning!", "No Sir/Ma'am")
        defaults.set("Huy", forKey: ProfilePreferences.userNameKey)
        defaults.set("Anh", forKey: ProfilePreferences.viAddressPrefixKey)
        XCTAssertEqual(BuddyGreeting.title(vi: false, hour: 9, defaults: defaults), "Good morning, Huy!")
        XCTAssertEqual(BuddyGreeting.title(vi: true, hour: 15, defaults: defaults), "Chào buổi chiều, anh Huy!")
    }
}
#endif
