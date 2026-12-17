#if os(macOS)
import XCTest
@testable import BroBuddyApp

final class PointerGeometryTests: XCTestCase {
    func testRetinaAndDownscaledImage() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertEqual(PointerGeometry.point(x: 640, y: 416, imageWidth: 1280, imageHeight: 832, screen: screen), CGPoint(x: 756, y: 491))
    }

    func testSecondaryDisplayToLeftAndAbove() {
        let screen = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
        XCTAssertEqual(PointerGeometry.point(x: 960, y: 540, imageWidth: 1920, imageHeight: 1080, screen: screen), CGPoint(x: -960, y: 840))
    }

    func testTopRowIncludesMenuBarNoGuessedOffset() {
        XCTAssertEqual(PointerGeometry.point(x: 0, y: 0, imageWidth: 2000, imageHeight: 1600,
                                            screen: CGRect(x: 50, y: -600, width: 1000, height: 800)), CGPoint(x: 50, y: 200))
    }

    func testRejectsOutOfBoundsAndNonFinite() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for (x, y) in [(-1.0, 1.0), (2000.0, 1.0), (1.0, 1600.0), (Double.nan, 1.0), (1.0, Double.infinity)] {
            XCTAssertNil(PointerGeometry.point(x: x, y: y, imageWidth: 2000, imageHeight: 1600, screen: screen))
        }
    }
}
#endif
