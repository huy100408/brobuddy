#if os(macOS)
import XCTest
@testable import BroBuddyApp

final class DesktopVoiceBridgeTests: XCTestCase {
    func testStatusPriority() {
        typealias B = DesktopVoiceBridge
        XCTAssertEqual(B.status(connected: false, state: .thinking, listening: true, playing: true), .offline)
        XCTAssertEqual(B.status(connected: true, state: .thinking, listening: true, playing: true), .listening)
        XCTAssertEqual(B.status(connected: true, state: .thinking, listening: false, playing: true), .speaking)
        XCTAssertEqual(B.status(connected: true, state: .awaitingApproval, listening: false, playing: false), .thinking)
        XCTAssertEqual(B.status(connected: true, state: .idle, listening: false, playing: false), .idle)
    }

    @MainActor
    func testPermissionStatusDecodesAndListsOnlyExplicitlyMissing() throws {
        let json = #"{"accessibility": false, "screen_recording": null, "process": "BroBuddy.app", "platform": "darwin"}"#
        let status = try JSONDecoder().decode(PermissionCheckService.Status.self, from: Data(json.utf8))
        XCTAssertEqual(status.accessibility, false)
        XCTAssertNil(status.screenRecording)
        XCTAssertEqual(status.process, "BroBuddy.app")
        XCTAssertEqual(status.missing, [.accessibility])
        XCTAssertTrue(PermissionCheckService.Kind.screenRecording.paneURL.absoluteString.hasSuffix("Privacy_ScreenCapture"))
    }

    func testGrantPathPointsAtTheHiddenFrameworkPythonBundle() throws {
        let path = "/opt/homebrew/Cellar/python@3.12/3.12.16/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python"
        let json = #"{"accessibility": false, "screen_recording": false, "process": "Python.app", "platform": "darwin", "process_path": "\#(path)"}"#
        let status = try JSONDecoder().decode(PermissionCheckService.Status.self, from: Data(json.utf8))
        XCTAssertEqual(status.grantPath, "/opt/homebrew/Cellar/python@3.12/3.12.16/Frameworks/Python.framework/Versions/3.12/Resources/Python.app")
        XCTAssertEqual(status.missing, [.accessibility, .screenRecording])
    }
}
#endif
