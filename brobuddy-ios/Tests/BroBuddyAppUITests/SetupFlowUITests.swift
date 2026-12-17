import XCTest

/// UI tests for the first-run screens on iPhone. They launch straight into the state they
/// check (through the app's own UserDefaults keys) so they do not depend on the terms gate.
///
///   xcodebuild test -project BroBuddyApp.xcodeproj -scheme BroBuddyApp \
///     -destination 'id=<simulator-udid>' -only-testing:BroBuddyAppUITests
///
/// Needs a full Xcode with Simulator.app. On a headless Xcode the simulator has no working
/// Metal, so the app's bundled Whisper engine SIGTRAPs while loading its model (WhisperEngine
/// .load -> ggml_metal_buffer_set_tensor -> _xpc_api_misuse), and the keyboard never appears
/// because a hardware keyboard is attached. Both are harness limits, not app bugs: run this
/// suite on a normal Mac or CI runner with Simulator.app.
final class SetupFlowUITests: XCTestCase {
    private var app: XCUIApplication!
    /// The simulator has no working Metal, so the bundled Whisper engine traps while loading;
    /// the debug-only flag below skips it (see WhisperEngine.prepare).
    private let baseArguments = ["-BroBuddySkipWhisper", "-jarvis.termsAcceptedVersion", "2026-12-12.2"]

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// The setup flow asks for a name, and the keyboard must appear and then go away when
    /// the user taps empty space (the bug reported from the device).
    func testKeyboardDismissesWhenTappingEmptySpace() throws {
        app.launchArguments = baseArguments + ["-jarvis.onboardingCompleted", "NO"]
        app.launch()

        let name = app.textFields["Preferred name"]
        XCTAssertTrue(name.waitForExistence(timeout: 30), "the setup flow should ask for a name")

        name.tap()
        // A simulator with a hardware keyboard attached never shows the software keyboard,
        // so there is nothing to dismiss there; run this on a normal simulator or CI.
        guard app.keyboards.element.waitForExistence(timeout: 20) else {
            throw XCTSkip("no software keyboard on this simulator (hardware keyboard attached)")
        }
        name.typeText("Huy")
        // Simulator keyboards drop fast keystrokes; what matters here is that the field
        // received focus and text, not the exact string.
        XCTAssertFalse((name.value as? String ?? "").isEmpty, "typing should reach the field")

        tapEmptySpace()
        XCTAssertTrue(waitForKeyboardToGoAway(), "tapping empty space must dismiss the keyboard")

        name.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 20), "the field must still be usable afterwards")
    }

    /// After setup, the welcome screen offers Sign in with Apple (App Store rule 4.8)
    /// next to Google, plus the paired-Mac sync.
    func testWelcomeScreenOffersBothSignInOptions() throws {
        // The debug-only demo entry skips the branded intro so the welcome screen is the
        // first thing on screen (release builds never contain it).
        app.launchArguments = baseArguments + ["-jarvis.onboardingCompleted", "YES", "-BroBuddyScreenshotDemo", "3"]
        app.launch()

        XCTAssertTrue(app.buttons["Continue with Google"].waitForExistence(timeout: 30),
                      "the welcome screen should offer Google sign-in")
        let apple = ["Continue with Apple", "Sign in with Apple"].map { app.buttons[$0] }.first { $0.exists }
        XCTAssertNotNil(apple, "Sign in with Apple must be offered next to Google")
        XCTAssertTrue(app.buttons["Sync Account from Paired Mac"].exists)
    }

    // MARK: - Helpers

    /// A tap in the header area, where no field or button can be.
    private func tapEmptySpace() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
    }

    private func waitForKeyboardToGoAway() -> Bool {
        let gone = NSPredicate(format: "count == 0")
        let expectation = XCTNSPredicateExpectation(predicate: gone, object: app.keyboards)
        return XCTWaiter().wait(for: [expectation], timeout: 20) == .completed
    }

}
