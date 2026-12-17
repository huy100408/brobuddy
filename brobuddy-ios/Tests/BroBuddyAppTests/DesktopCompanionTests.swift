#if os(macOS)
import XCTest
import AppKit
import Combine
@testable import BroBuddyApp

final class DesktopCompanionTests: XCTestCase {
    // Captured from EventBus -> AgentEventBridge.broadcast_json with DrawingService,
    // MascotService, AmbientService.suggest/terminal, SecurityShieldEvent and MacroRecordingEvent.
    private let frames = [
        #"{"type":"draw_strokes","id":"b758b459-095f-42db-8d05-e0ceba9092e1","strokes":[{"type":"circle","label":"Export","rect":{"x":-240,"y":20,"width":80,"height":30}},{"type":"arrow","from":{"x":-240,"y":20},"to":{"x":-120,"y":90}},{"type":"numbered_pin","text":"Next","step":3,"point":{"x":-125,"y":55}},{"type":"box","rect":{"x":-240,"y":20,"width":40,"height":20}},{"type":"underline","from":{"x":-125,"y":55},"to":{"x":-120,"y":90}},{"type":"lasso","points":[{"x":-240,"y":20},{"x":-120,"y":90},{"x":-125,"y":55}]},{"type":"freehand","points":[{"x":-120,"y":90},{"x":-125,"y":55}]}],"auto_fade_seconds":2.5,"mode":"coach"}"#,
        #"{"type":"mascot_pose","pose":"artist","reason":"drawing_active"}"#,
        #"{"type":"draw_clear","id":"b758b459-095f-42db-8d05-e0ceba9092e1"}"#,
        #"{"type":"mascot_pose","pose":"normal","reason":"idle"}"#,
        #"{"type":"ambient_suggestion","id":"7f4850f8-36cb-48c9-8b9d-3eb39bea4076","kind":"screenshot","title":"New screenshot","body":"Choose an action to ask BroBuddy for help. Nothing runs until you choose.","actions":[{"id":"7b555f0e-3731-4d74-850e-2bf974633a72","label":"Extract text","tool":"extract_text","args":{"path":"/example/Export.png","tier":"light"}},{"id":"58851159-8fc6-4711-a5af-466caad377cd","label":"Translate / summarize","tool":"translate_summarize","args":{"path":"/example/Export.png","tier":"light"}}],"source_path":"/example/Export.png"}"#,
        #"{"type":"ambient_suggestion","id":"cfec88e2-75cb-4a5a-8dec-9226aa5ea804","kind":"terminal_error","title":"Terminal command failed","body":"Choose an action to ask BroBuddy for help. Nothing runs until you choose.","actions":[{"id":"1f7082dc-43ad-4cee-bf0b-d28048988cc7","label":"Help fix error","tool":"fix_error","args":{"command":"npm test","cwd":"/example","exit_code":1,"tier":"hard"}}]}"#,
        #"{"type":"security_shield","tool":"execute_shell","reason":"Untrusted content entered this run; approval required","blocked_injections":7}"#,
        #"{"type":"mascot_pose","pose":"shield","reason":"security_shield"}"#,
        #"{"type":"macro_recording","state":"recording","steps":4}"#,
    ]

    @MainActor
    func testBridgeFramesReachCompanionWithoutChangingChatOrApprovals() throws {
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        var events: [CompanionEvent] = []
        client.onCompanionEvent = { events.append($0) }
        for frame in frames { client.processInboundJSONData(Data(frame.utf8)) }
        XCTAssertEqual(events.count, frames.count)
        guard events.count == frames.count, case let .draw(drawing) = events[0],
              case let .clear(id) = events[2], case let .ambient(photo) = events[4],
              case let .ambient(terminal) = events[5] else { return XCTFail("Bridge contract changed") }
        XCTAssertEqual(drawing.id, id)
        XCTAssertEqual(drawing.autoFadeSeconds, 2.5)
        XCTAssertEqual(drawing.strokes.map(\.kind), [.circle, .arrow, .numbered_pin, .box, .underline, .lasso, .freehand])
        XCTAssertEqual(drawing.strokes[0].caption, "Export")
        XCTAssertEqual(drawing.strokes[2].step, 3)
        XCTAssertEqual(drawing.strokes[2].caption, "Next")
        XCTAssertEqual(photo.actions.map(\.label), ["Extract text", "Translate / summarize"])
        XCTAssertEqual(terminal.kind, "terminal_error")
        XCTAssertEqual(events[1], .pose(.artist, reason: "drawing_active"))
        XCTAssertEqual(events[6], .shield(tool: "execute_shell", reason: "Untrusted content entered this run; approval required", count: 7))
        XCTAssertEqual(events[7], .pose(.shield, reason: "security_shield"))
        XCTAssertEqual(events[8], .recording(.recording, steps: 4))
        XCTAssertTrue(client.pendingApprovals.isEmpty && client.feedItems.isEmpty)
    }

    func testRejectsUnsafeOrMalformedFrames() {
        for (old, new) in [("2.5", "999"), ("-240", "false"), ("circle", "click"), ("-240", "1e30")] {
            XCTAssertNil(CompanionEvent.decode(Data(frames[0].replacingOccurrences(of: old, with: new).utf8)))
        }
        XCTAssertNil(CompanionEvent.decode(Data(frames[4].replacingOccurrences(of: "7b555f0e", with: "../bad").utf8)))
    }

    func testGlobalQuartzPointsAcrossRetinaAndOffsetDisplay() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let left = CGRect(x: -1280, y: 140, width: 1280, height: 960)
        let displays = [primary, left].map { CompanionDisplay(frame: $0, primaryTop: primary.maxY) }
        let point = CGPoint(x: -240, y: -90)
        XCTAssertFalse(displays[0].quartz.contains(point))
        XCTAssertTrue(displays[1].quartz.contains(point))
        XCTAssertEqual(displays[1].local(point), CGPoint(x: 1040, y: 110))
        XCTAssertEqual(displays[1].appKit(point), CGPoint(x: -240, y: 990))
        // A 2x display still takes points, never screenshot pixels.
        XCTAssertEqual(displays[0].appKit(CGPoint(x: 100, y: 120)), CGPoint(x: 100, y: 780))
        XCTAssertEqual(displays[0].local(CGPoint(x: 100, y: 120)), CGPoint(x: 100, y: 120))
    }

    func testLandingStaysVisibleAtEdges() {
        let visible = CGRect(x: -1280, y: 140, width: 1280, height: 920)
        for point in [CGPoint(x: -10, y: 1050), CGPoint(x: -1270, y: 150), CGPoint(x: -620, y: 800)] {
            let target = CGRect(origin: point, size: .zero).insetBy(dx: -10, dy: -10)
            let landing = CompanionDisplay.pointing(at: target, anchors: CompanionDisplay.fallbackAnchors, in: visible)
            XCTAssertTrue(visible.contains(landing.frame))
        }
    }

    func testEveryPoseHasAClip() {
        let clips = ["01_idle_normal", "02_listening", "03_thinking", "04_typing_laptop", "05_working_hard", "06_drinking_coffee",
                     "07_sleeping", "08_celebrating", "09_angry", "10_sad", "11_tired"]
        for pose in CompanionPose.allCases { XCTAssertTrue(clips.contains(pose.clip()), pose.rawValue) }
        XCTAssertEqual(Set(CompanionPose.allCases.map { $0.clip() } + [CompanionPose.normal.clip(state: .listening)]), Set(clips))
        XCTAssertEqual(CompanionPose.normal.clip(state: .thinking), "03_thinking")
        XCTAssertEqual(CompanionPose.typing.clip(state: .listening), "04_typing_laptop") // server pose wins
    }

    @MainActor
    func testOverlayIsLazyClickThroughAndExpiresAfterFade() async throws {
        _ = NSApplication.shared
        guard case let .draw(d) = CompanionEvent.decode(Data(frames[0].utf8)) else { return XCTFail() }
        let frame = CGRect(x: -1280, y: 140, width: 1280, height: 960)
        let display = CompanionDisplay(frame: frame, primaryTop: 900)
        var shown = 0
        let overlay = GuideOverlay { panel in
            XCTAssertTrue(panel.ignoresMouseEvents && panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(panel.canBecomeKey)
            shown += 1 // do not order onscreen in tests
        }
        XCTAssertEqual(overlay.panelCount, 0)
        let quick = CompanionDrawing(id: d.id, strokes: d.strokes, autoFadeSeconds: 0.5, mode: d.mode)
        let arrival = Task { await Task.yield() }
        overlay.show(quick, displays: [display], after: arrival, reduceMotion: false)
        XCTAssertEqual(shown, 0)
        overlay.clear(d.id) // also cancels a pending arrival
        overlay.show(quick, displays: [display], reduceMotion: true)
        overlay.clear("another")
        XCTAssertEqual(overlay.panelCount, 1)
        let faded = expectation(description: "last guide faded")
        overlay.onEmpty = { faded.fulfill() }
        await fulfillment(of: [faded], timeout: 12)
        overlay.onEmpty = nil
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(overlay.panelCount, 0)
        overlay.show(d, displays: [display], reduceMotion: false)
        overlay.show(quick, displays: [display], reduceMotion: false)
        overlay.clear("")
        XCTAssertEqual(overlay.panelCount, 0)
    }

    func testGuidePathsAndPinAreInLocalPoints() throws {
        guard case let .draw(d) = CompanionEvent.decode(Data(frames[0].utf8)) else { return XCTFail() }
        let display = CompanionDisplay(frame: CGRect(x: -1280, y: 140, width: 1280, height: 960), primaryTop: 900)
        let ink = d.strokes.map { GuideInk(stroke: $0, display: display) }
        XCTAssertTrue(ink.allSatisfy { !$0.path.isEmpty })
        XCTAssertEqual(ink[2].anchor, CGPoint(x: 1155, y: 255))
        XCTAssertTrue(ink[0].path.boundingRect.contains(CGPoint(x: 1080, y: 235)))
    }

    @MainActor
    func testBubbleReplacementSingleUseAndExpiry() async throws {
        guard case let .ambient(first) = CompanionEvent.decode(Data(frames[4].utf8)),
              case let .ambient(next) = CompanionEvent.decode(Data(frames[5].utf8)) else { return XCTFail() }
        let bubble = SuggestionSlot(lifetime: 0.08)
        bubble.show(first)
        bubble.show(next)
        XCTAssertEqual(bubble.current, next)
        XCTAssertFalse(bubble.consume(first)) // stale tap or expiry cannot dismiss a replacement
        XCTAssertTrue(bubble.consume(next))
        XCTAssertFalse(bubble.consume(next))
        XCTAssertNil(bubble.current)
        let expired = expectation(description: "suggestion auto-hidden")
        bubble.changed = { if $0 == nil { expired.fulfill() } }
        bubble.show(first)
        await fulfillment(of: [expired], timeout: 12)
        XCTAssertNil(bubble.current)
    }

    @MainActor
    func testDesktopPanelPreferencesAndPassiveEvents() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        let companion = DesktopCompanion(client: client, defaults: defaults, present: { _ in })
        companion.start()
        let panel = try XCTUnwrap(companion.panel)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(panel.canBecomeKey || panel.canBecomeMain || panel.isOpaque)
        XCTAssertFalse(companion.hit(at: panel.frame.origin))
        XCTAssertTrue(companion.hit(at: CGPoint(x: panel.frame.midX, y: panel.frame.midY)))
        for i in [6, 7, 8] { client.processInboundJSONData(Data(frames[i].utf8)) }
        XCTAssertEqual(companion.model.pose, .shield)
        XCTAssertEqual(companion.model.blocked, 7)
        XCTAssertEqual(companion.model.recording, 4)
        companion.hideForHour()
        XCTAssertNil(companion.panel)
        companion.start()
        XCTAssertNil(companion.panel)
        companion.setEnabled(false)
        XCTAssertFalse(defaults.bool(forKey: DesktopCompanion.enabledKey))
        companion.setEnabled(true)
        XCTAssertNotNil(companion.panel)
        companion.setEnabled(false)
    }

    func testDisplayRelativePlacementAndSpring() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let positions = CompanionPositions(defaults: defaults)
        let frame = CGRect(x: -1280, y: 140, width: 1280, height: 920)
        positions.save(origin: CGPoint(x: -940, y: 450), display: "left", visible: frame)
        XCTAssertEqual(positions.preferred, "left")
        let moved = frame.offsetBy(dx: 1280, dy: -140)
        XCTAssertEqual(positions.home(display: "left", visible: moved).origin, CGPoint(x: 340, y: 310))
        XCTAssertNotEqual(positions.home(display: "other", visible: moved).origin, CGPoint(x: 340, y: 310))
        let start = CGPoint(x: 10, y: 20), end = CGPoint(x: 700, y: 20)
        XCTAssertGreaterThan(CompanionFlight.point(from: start, to: end, elapsed: 0.1).y, 20)
        XCTAssertEqual(CompanionFlight.point(from: start, to: end, elapsed: 1), end)
    }

    @MainActor
    func testDrawFliesThenReturnsToSavedHome() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        let drawn = expectation(description: "guide arrived")
        var windows = [NSPanel]()
        weak var animation: CompanionModel?
        let companion = DesktopCompanion(client: client, defaults: defaults) { panel in
            windows.append(panel)
            if windows.count == 2 {
                XCTAssertTrue(panel.ignoresMouseEvents)
                XCTAssertEqual(animation?.moving, false, "Ink must not appear mid-flight")
                drawn.fulfill()
            }
        }
        animation = companion.model
        companion.start()
        defer { companion.setEnabled(false) }
        let sprite = try XCTUnwrap(companion.panel)
        let home = sprite.frame
        let json = #"{"type":"draw_strokes","id":"fly","strokes":[{"type":"circle","rect":{"x":100,"y":100,"width":120,"height":40},"label":"Export"}],"auto_fade_seconds":3,"mode":"coach"}"#
        client.processInboundJSONData(Data(json.utf8))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertTrue(sprite.ignoresMouseEvents)
            XCTAssertEqual(windows.count, 1)
        }
        await fulfillment(of: [drawn], timeout: 12)
        XCTAssertNotEqual(sprite.frame, home)
        client.processInboundJSONData(Data(#"{"type":"draw_clear","id":"fly"}"#.utf8))
        XCTAssertNil(try XCTUnwrap(windows.dropFirst().first).contentView)
        let returned = expectation(description: "settled back home")
        let observation = companion.model.$moving.filter { !$0 }.first().sink { _ in returned.fulfill() }
        await fulfillment(of: [returned], timeout: 12)
        observation.cancel()
        XCTAssertEqual(sprite.frame, home)
    }
}
#endif
