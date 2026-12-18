#if os(macOS)
import XCTest
@testable import BroBuddyApp

/// Pure coordinate checks for the pointer, guide ink and companion landing. AppKit frames:
/// a 1440x900 Retina main display, a 1x 1920x1080 display to its left (lower), one above it.
final class CompanionPointingTests: XCTestCase {
    private let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let left = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
    private let above = CGRect(x: 200, y: 900, width: 1920, height: 1080)
    private var displays: [CompanionDisplay] { [main, left, above].map { CompanionDisplay(frame: $0, primaryTop: main.maxY) } }

    func testScreenshotPixelsMapToPointsOnEveryDisplay() throws {
        // Retina main: a full-res 2880 capture and a 1280 downscale name the same point.
        let full = try XCTUnwrap(PointerGeometry.point(x: 1440, y: 900, imageWidth: 2880, imageHeight: 1800, screen: main))
        let small = try XCTUnwrap(PointerGeometry.point(x: 640, y: 400, imageWidth: 1280, imageHeight: 800, screen: main))
        XCTAssertEqual(full, CGPoint(x: 720, y: 450))
        XCTAssertEqual(small, full)
        // 1x display left of and below the main top edge: origin is its own frame, not the main's.
        XCTAssertEqual(PointerGeometry.point(x: 960, y: 100, imageWidth: 1920, imageHeight: 1080, screen: left), CGPoint(x: -960, y: 800))
        // Display above the main one (negative Quartz y).
        XCTAssertEqual(PointerGeometry.point(x: 0, y: 0, imageWidth: 1920, imageHeight: 1080, screen: above), CGPoint(x: 200, y: 1980))
        XCTAssertNil(PointerGeometry.point(x: 1920, y: 0, imageWidth: 1920, imageHeight: 1080, screen: above))
    }

    func testQuartzRectsRoundTripAndPickTheirOwnDisplay() {
        let d = displays
        XCTAssertEqual(d[1].quartz, CGRect(x: -1920, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(d[2].quartz, CGRect(x: 200, y: -1080, width: 1920, height: 1080))
        // A button 80x24 at Quartz (-300, 500) on the left display.
        let button = CGRect(x: -300, y: 500, width: 80, height: 24)
        XCTAssertEqual(d.firstIndex { $0.quartz.contains(CGPoint(x: button.midX, y: button.midY)) }, 1)
        let appKit = d[1].appKit(button)
        XCTAssertEqual(appKit, CGRect(x: -300, y: 376, width: 80, height: 24)) // 900 - 524
        XCTAssertEqual(d[1].appKit(CGPoint(x: button.minX, y: button.maxY)), appKit.origin)
        // Above display: Quartz y is negative there.
        let up = CGRect(x: 400, y: -600, width: 50, height: 20)
        XCTAssertEqual(d.firstIndex { $0.quartz.contains(CGPoint(x: up.midX, y: up.midY)) }, 2)
        XCTAssertEqual(d[2].appKit(up), CGRect(x: 400, y: 1480, width: 50, height: 20))
        XCTAssertEqual(d[2].local(up.origin), CGPoint(x: 200, y: 480))
    }

    func testHandTipLandsExactlyBesideTheMarker() {
        let anchors: [Int: CGPoint] = [-1: CGPoint(x: 0.21, y: 0.47), 1: CGPoint(x: 0.79, y: 0.47)]
        for (display, quartz) in [(1, CGRect(x: -900, y: 500, width: 80, height: 24)),
                                  (2, CGRect(x: 1200, y: -600, width: 50, height: 20)),
                                  (0, CGRect(x: 700, y: 400, width: 120, height: 30))] {
            let ring = displays[display].appKit(GuideInk.ring(around: quartz))
            let visible = [main, left, above][display]
            let landing = CompanionDisplay.pointing(at: ring, anchors: anchors, in: visible)
            let tip = CompanionDisplay.tip(of: landing.frame, anchor: anchors[landing.side]!)
            XCTAssertEqual(landing.side, 1, "prefers standing left, pointing right")
            XCTAssertEqual(tip.x, ring.minX - CompanionDisplay.clearance, accuracy: 0.001)
            XCTAssertEqual(tip.y, ring.midY, accuracy: 0.001)
            XCTAssertEqual(landing.tip, tip)
            XCTAssertTrue(visible.contains(landing.frame))
        }
        // Against the left edge there is no room on the left: stand right, point left.
        let edge = CGRect(x: -1915, y: 300, width: 40, height: 20)
        let landing = CompanionDisplay.pointing(at: edge, anchors: anchors, in: left)
        XCTAssertEqual(landing.side, -1)
        XCTAssertEqual(CompanionDisplay.tip(of: landing.frame, anchor: anchors[-1]!).x, edge.maxX + CompanionDisplay.clearance, accuracy: 0.001)
    }

    /// The point pose: the measured mitten tip sits within ~6 pt of the ring, outside it, and the
    /// arm aims level unless a screen edge clamped the landing.
    func testPointPoseTipHugsTheRingAndAimsAtIt() {
        let anchors = CompanionDisplay.fallbackAnchors
        XCTAssertLessThanOrEqual(CompanionDisplay.clearance, 6)
        XCTAssertGreaterThan(CompanionDisplay.clearance, 2.7) // the tap-tap poke never reaches the ring
        // Fallbacks match the page's measured point pose and mirror each other.
        XCTAssertEqual(anchors[-1]!.x + anchors[1]!.x, 1, accuracy: 0.01)
        XCTAssertEqual(anchors[-1]!.y, anchors[1]!.y, accuracy: 0.001)

        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        for (target, side) in [(CGRect(x: 700, y: 400, width: 96, height: 28), 1), (CGRect(x: 4, y: 400, width: 40, height: 20), -1)] {
            let ring = GuideInk.ring(around: target)
            let landing = CompanionDisplay.pointing(at: ring, anchors: anchors, in: visible)
            XCTAssertEqual(landing.side, side)
            let tip = CompanionDisplay.tip(of: landing.frame, anchor: anchors[side]!)
            let gap = side == 1 ? ring.minX - tip.x : tip.x - ring.maxX
            XCTAssertEqual(gap, 6, accuracy: 0.001)
            XCTAssertFalse(ring.contains(tip))
            let aim = CompanionDisplay.aim(frame: landing.frame, side: side, anchor: anchors[side]!, at: ring)
            XCTAssertEqual(aim.dx, CGFloat(side), accuracy: 0.001)
            XCTAssertEqual(aim.dy, 0, accuracy: 0.001)
        }

        // A menu bar item: he can't rise level with it, so the arm tilts up toward it (y down < 0).
        let bar = GuideInk.ring(around: CGRect(x: 900, y: 880, width: 30, height: 20))
        let high = CompanionDisplay.pointing(at: bar, anchors: anchors, in: visible)
        let up = CompanionDisplay.aim(frame: high.frame, side: high.side, anchor: anchors[high.side]!, at: bar)
        XCTAssertLessThan(up.dy, -0.3)
        XCTAssertEqual(up.dx.sign, CGFloat(high.side).sign)
        XCTAssertEqual(hypot(up.dx, up.dy), 1, accuracy: 0.001)
        // A Dock icon below the visible frame: tilts down.
        let dock = GuideInk.ring(around: CGRect(x: 600, y: -60, width: 48, height: 48))
        let low = CompanionDisplay.pointing(at: dock, anchors: anchors, in: visible)
        XCTAssertGreaterThan(CompanionDisplay.aim(frame: low.frame, side: low.side, anchor: anchors[low.side]!, at: dock).dy, 0.3)
    }

    /// Up/down targets he can't stand level with: he slides sideways (below-side / above-side) so
    /// the straight arm meets the ring at 30-40°, never a raised wave or a dangling arm, and the
    /// hand stays outside the ring.
    func testSteepTargetsAreReachedFromTheSideAtAPointingAngle() {
        let anchors = CompanionDisplay.fallbackAnchors
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        for (target, sign) in [(CGRect(x: 900, y: 880, width: 30, height: 20), CGFloat(-1)),   // menu bar: up
                               (CGRect(x: 1300, y: 880, width: 30, height: 20), -1),           // menu bar near the right edge
                               (CGRect(x: 600, y: -60, width: 48, height: 48), 1),             // Dock: down
                               (CGRect(x: 20, y: -60, width: 48, height: 48), 1)] {            // Dock, left end
            let ring = GuideInk.ring(around: target)
            let landing = CompanionDisplay.pointing(at: ring, anchors: anchors, in: visible)
            XCTAssertTrue(visible.contains(landing.frame))
            let aim = CompanionDisplay.aim(frame: landing.frame, side: landing.side, anchor: anchors[landing.side]!, at: ring)
            XCTAssertEqual(aim.dy.sign, sign.sign, "\(target)")
            XCTAssertEqual(aim.dx.sign, CGFloat(landing.side).sign, "points out on his own side")
            let angle = atan2(abs(aim.dy), abs(aim.dx)) * 180 / .pi
            XCTAssertLessThanOrEqual(angle, 38.01, "\(target)")
            XCTAssertGreaterThan(angle, 30, "\(target)")
            // The straight arm (shoulder + reach along the aim) ends outside the ring.
            let hand = CompanionDisplay.tip(of: landing.frame, anchor: anchors[landing.side]!)
            let shoulder = CGPoint(x: hand.x - CGFloat(landing.side) * CompanionDisplay.reach * landing.frame.width, y: hand.y)
            let reach = CompanionDisplay.reach * landing.frame.width
            XCTAssertFalse(ring.insetBy(dx: -CompanionDisplay.clearance, dy: -CompanionDisplay.clearance)
                .contains(CGPoint(x: shoulder.x + aim.dx * reach, y: shoulder.y - aim.dy * reach)))
        }
        // A level target keeps the level landing (no sideways slide).
        let ring = GuideInk.ring(around: CGRect(x: 700, y: 400, width: 96, height: 28))
        let level = CompanionDisplay.pointing(at: ring, anchors: anchors, in: visible)
        XCTAssertEqual(CompanionDisplay.tip(of: level.frame, anchor: anchors[level.side]!).x, ring.minX - CompanionDisplay.clearance, accuracy: 0.001)
    }

    func testRingHugsTargetWithSmallPadding() {
        for rect in [CGRect(x: 10, y: 10, width: 120, height: 40), CGRect(x: 0, y: 0, width: 40, height: 40),
                     CGRect(x: 5, y: 5, width: 300, height: 22)] {
            let ring = GuideInk.ring(around: rect)
            XCTAssertEqual(ring.midX, rect.midX, accuracy: 0.001)
            XCTAssertEqual(ring.midY, rect.midY, accuracy: 0.001)
            XCTAssertLessThanOrEqual(ring.width - rect.width, rect.width * 0.2 + 8)
            XCTAssertLessThanOrEqual(ring.height - rect.height, rect.height * 0.2 + 8)  // old: +18 pt and 5.5 pt ink
            XCTAssertGreaterThanOrEqual(min(ring.width - rect.width, ring.height - rect.height), 6) // 3 pt off every edge
            // Corners (4 pt in) stay inside the squircle |x/a|^n + |y/b|^n <= 1.
            let n = GuideInk.roundness
            XCTAssertLessThanOrEqual(pow((rect.width - 8) / ring.width, n) + pow((rect.height - 8) / ring.height, n), 1.0001)
        }
        XCTAssertEqual(GuideInk.ring(around: CGRect(x: 50, y: 50, width: 0, height: 0)).width, 20) // min size
        let button = GuideInk.ring(around: CGRect(x: 0, y: 0, width: 96, height: 28))
        XCTAssertLessThan(button.width, 109); XCTAssertLessThan(button.height, 42.5) // old ink ring measured 109 x 42.5
        XCTAssertLessThanOrEqual(GuideInk.core, 2.5)
        let display = displays[0]
        let ink = GuideInk(stroke: try! JSONDecoder().decode(GuideStroke.self, from: Data(
            #"{"type":"circle","rect":{"x":100,"y":200,"width":96,"height":28}}"#.utf8)), display: display)
        let box = ink.path.boundingRect
        XCTAssertEqual(box.midX, 148, accuracy: 1.2)
        XCTAssertEqual(box.midY, 214, accuracy: 1.2)
    }

    func testFrameRateBudget() {
        XCTAssertEqual(CompanionDisplay.fps(clip: "01_idle_normal", moving: true, active: false, dozing: true), 24)
        XCTAssertEqual(CompanionDisplay.fps(clip: "01_idle_normal", moving: false, active: true, dozing: false), 20)
        XCTAssertEqual(CompanionDisplay.fps(clip: "01_idle_normal", moving: false, active: false, dozing: false), 12)
        XCTAssertEqual(CompanionDisplay.fps(clip: "01_idle_normal", moving: false, active: false, dozing: true), 8)
        XCTAssertEqual(CompanionDisplay.fps(clip: "07_sleeping", moving: false, active: false, dozing: false), 8)
        XCTAssertEqual(CompanionDisplay.fps(clip: "04_typing_laptop", moving: false, active: false, dozing: false), 20)
    }

    func testPencilTipIsTheNib() {
        let nib = CGPoint(x: 40, y: 60)
        let pen = GuideInk.pencil(at: nib)
        XCTAssertEqual(pen.tip.boundingRect.minX, nib.x, accuracy: 0.01)
        XCTAssertEqual(pen.tip.boundingRect.maxY, nib.y, accuracy: 0.01)
    }

    func testHitMaskParsingAndLookup() throws {
        XCTAssertNil(CompanionHitMask(n: 4, grid: "0101"))
        XCTAssertNil(CompanionHitMask(n: 2, grid: "0110"))
        let mask = try XCTUnwrap(CompanionHitMask(n: 4, grid: "0000" + "0110" + "0110" + "0000"))
        XCTAssertTrue(mask.contains(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(mask.contains(CGPoint(x: 0.1, y: 0.5)))
        XCTAssertFalse(mask.contains(CGPoint(x: 1, y: 0.5)))
        XCTAssertTrue(CompanionHitMask.standing.contains(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(CompanionHitMask.standing.contains(CGPoint(x: 0.02, y: 0.02)))
    }

    func testCompanionPageIsPackagedAndOnlyAllowlistedFilesAreServed() throws {
        let dir = try XCTUnwrap(Companion3DFiles.directory)
        var total = 0
        for name in Companion3DFiles.files.keys {
            let url = try XCTUnwrap(Companion3DFiles.file(for: URL(string: "brobuddy3d://companion/\(name)"), in: dir)).url
            total += try Data(contentsOf: url).count
        }
        XCTAssertLessThan(total, 3_000_000)
        for bad in ["brobuddy3d://companion/../terms.md", "brobuddy3d://companion/terms.md", "brobuddy3d://evil/index.html",
                    "file:///etc/passwd", "https://example.com/index.html", "brobuddy3d://companion/%2E%2E/index.html"] {
            XCTAssertNil(Companion3DFiles.file(for: URL(string: bad), in: dir), bad)
        }
    }
}
#endif
