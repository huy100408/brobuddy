#if os(macOS)
import XCTest
@testable import BroBuddyApp

/// The rendered 3D stills (scripts/generate_brobuddy_icons.py) must cover every pose the UI can ask for.
final class BuddyArtTests: XCTestCase {
    func testEveryPoseHasAvatarAndHeroStills() {
        for still in BuddyPose.allCases.map(\.rawValue) + ["listening"] {
            XCTAssertEqual(BuddyArt.image("buddy-\(still)")?.representations.first?.pixelsWide, 256, still)
            XCTAssertEqual(BuddyArt.image("buddy-\(still)-hero")?.representations.first?.pixelsWide, 640, still)
        }
        XCTAssertNotNil(BuddyArt.image("buddy-logo"))
    }

    func testMenuBarGlyphIsAnEighteenPointTemplate() throws {
        let glyph = try XCTUnwrap(BuddyArt.menuBarGlyph)
        XCTAssertTrue(glyph.isTemplate)
        XCTAssertEqual(glyph.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(Set(glyph.representations.map(\.pixelsWide)), [18, 36])
    }
}
#endif
