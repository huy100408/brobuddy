#if os(macOS)
import XCTest
import AppKit
import Carbon.HIToolbox
@testable import BroBuddyApp

/// Wave 5 "like Skydive": speed setting, step ticker, act while talking, Talk to BroBuddy hotkey, cursor trail.
@MainActor
final class FastActingTests: XCTestCase {
    private func suite() throws -> UserDefaults {
        let name = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    private func step(_ i: Int, _ state: ActionStep.State, _ en: String, _ vi: String = "", run: String = "r1") -> ActionStep {
        ActionStep(runID: run, index: i, state: state, labelEN: en, labelVI: vi)
    }

    func testTickerShowsTheLastThreeStepsAndUpdatesInPlace() {
        var t = ActionTicker()
        t.apply(step(1, .doing, "Opening Safari", "Mở Safari"))
        t.apply(step(1, .done, "Opening Safari", "Mở Safari"))
        t.apply(step(2, .doing, "Typing “cats”", "Gõ “cats”"))
        XCTAssertEqual(t.steps.count, 2)
        XCTAssertEqual(t.line(vi: false), "Opening Safari → Typing “cats”")
        XCTAssertEqual(t.line(vi: true), "Mở Safari → Gõ “cats”")
        t.apply(step(3, .doing, "Pressing Return"))
        t.apply(step(4, .doing, "Clicking “Search”"))
        XCTAssertEqual(t.line(vi: false), "Typing “cats” → Pressing Return → Clicking “Search”")
        XCTAssertEqual(t.line(vi: true), "Gõ “cats” → Pressing Return → Clicking “Search”") // no VI label: English stays
        t.apply(step(1, .doing, "Opening Notes", run: "r2")) // a new run starts over
        XCTAssertEqual(t.line(vi: false), "Opening Notes")
    }

    func testWireParsesActionStepDefensively() {
        let ok: [String: Any] = ["type": "action_step", "run_id": "r", "step": 2, "state": "done", "label_en": "Pressing Return",
                                 "label_vi": "Nhấn Return", "tool": "press_key", "point": NSNull()]
        XCTAssertEqual(FastWire.parse(ok), ActionStep(runID: "r", index: 2, state: .done, labelEN: "Pressing Return", labelVI: "Nhấn Return"))
        for bad: [String: Any] in [["type": "action_step", "step": true, "state": "done", "label_en": "x"],
                                   ["type": "action_step", "step": 1, "state": "exploded", "label_en": "x"],
                                   ["type": "action_step", "step": 1, "state": "done", "label_en": "a\u{7}b"],
                                   ["type": "action_step", "step": 0, "state": "done", "label_en": "x"],
                                   ["type": "status", "step": 1, "state": "done", "label_en": "x"]] {
            XCTAssertNil(FastWire.parse(bad), "\(bad)")
        }
        XCTAssertEqual(FastWire.config(speed: .fastest, actWhileTalking: false)["speed"] as? String, "fastest")
        XCTAssertEqual(FastWire.partial(String(repeating: "a", count: 900), language: "vi")["text"] as? String, String(repeating: "a", count: 500))
    }

    func testPartialGateSendsChangedMultiWordTextAtMostEveryInterval() {
        var g = PartialGate(interval: 0.35)
        XCTAssertFalse(g.shouldSend("open", at: 0))            // one word: intent not clear yet
        XCTAssertTrue(g.shouldSend("open Safari", at: 0.1))
        XCTAssertFalse(g.shouldSend("open Safari", at: 1))      // unchanged
        XCTAssertFalse(g.shouldSend("open Safari and", at: 0.2)) // too soon
        XCTAssertTrue(g.shouldSend("open Safari and", at: 0.5))
        g.reset()
        XCTAssertTrue(g.shouldSend("open Safari and", at: 0.6))
    }

    func testSessionSpeedPersistsAndSendsConfigAndPartials() throws {
        let d = try suite()
        let s = FastSession(defaults: d)
        var sent: [[String: Any]] = []
        s.send = { sent.append($0) }
        XCTAssertEqual(s.speed, .default)
        XCTAssertTrue(s.actWhileTalking)
        s.setSpeed(.fastest)
        XCTAssertEqual(FastSession(defaults: d).speed, .fastest)
        XCTAssertEqual(sent.last?["type"] as? String, "fast_config")
        s.heard("open Safari and")
        XCTAssertEqual(sent.last?["type"] as? String, "speech_partial")
        s.utteranceEnded(sent: false)
        XCTAssertEqual(sent.last?["type"] as? String, "speech_partial_cancel")
        s.setActWhileTalking(false)
        let count = sent.count
        s.heard("open Notes and write")
        XCTAssertEqual(sent.count, count) // off: nothing is sent while talking
    }

    func testTakeOverHintShowsOnlyOnTheFirstRunEver() throws {
        let d = try suite()
        let s = FastSession(defaults: d)
        s.receive(["type": "action_step", "run_id": "r", "step": 1, "state": "doing", "label_en": "Opening Safari"])
        XCTAssertTrue(s.takeOverHint)
        XCTAssertEqual(s.ticker.current?.labelEN, "Opening Safari")
        let again = FastSession(defaults: d)
        again.receive(["type": "action_step", "run_id": "r2", "step": 1, "state": "doing", "label_en": "Opening Notes"])
        XCTAssertFalse(again.takeOverHint)
    }

    func testTalkSessionKeyPressesAndFallback() {
        XCTAssertEqual(TalkSessionKey.press(listening: false, busy: false), .listen)
        XCTAssertEqual(TalkSessionKey.press(listening: true, busy: true), .send)
        XCTAssertEqual(TalkSessionKey.press(listening: false, busy: true), .stop)
        let inputSources = ShortcutClash.Clash(bindingID: ShortcutAction.talkSession.rawValue, owner: "Input Sources", kind: .system, suggestion: nil)
        let raycast = ShortcutClash.Clash(bindingID: ShortcutAction.talkSession.rawValue, owner: "Raycast", kind: .app, suggestion: nil)
        XCTAssertFalse(TalkSessionKey.usable([inputSources]))
        XCTAssertTrue(TalkSessionKey.usable([raycast])) // an app clash is a warning, like the other shortcuts
        XCTAssertTrue(TalkSessionKey.usable([]))
        XCTAssertEqual(ShortcutAction.talkSession.defaultCombo.display, "ctrl Space")
        for vi in [false, true] {
            let note = TalkSessionKey.fallbackNote(vi: vi, talkKey: "opt Space")
            XCTAssertTrue(note.contains("opt Space"))
            XCTAssertFalse(note.lowercased().contains("mình"))
        }
    }

    func testCtrlSpaceIsReservedForEveryoneButTheSessionKey() {
        let b = ShortcutAction.allCases.reduce(into: [ShortcutAction: KeyCombo]()) { $0[$1] = $1.defaultCombo }
        XCTAssertNil(DesktopShortcuts.problem(TalkSessionKey.preferred, for: .talkSession, in: b))
        XCTAssertEqual(DesktopShortcuts.problem(TalkSessionKey.preferred, for: .askAboutThis, in: b), .reserved)
    }

    func testSessionKeyRegistersOnlyAfterTheClashCheckSaysMacOSIsNotUsingIt() throws {
        var log: [String] = []
        let shortcuts = DesktopShortcuts(defaults: try suite(), register: { a, _ in log.append(a.rawValue); return true }, unregister: { _ in })
        XCTAssertFalse(shortcuts.talkSessionUsable) // not checked yet: never grab ctrl Space blind
        shortcuts.preset(clashes: [ShortcutClash.Clash(bindingID: "talkSession", owner: "Input Sources", kind: .system, suggestion: nil)])
        XCTAssertFalse(shortcuts.talkSessionUsable)
        shortcuts.preset(clashes: [])
        XCTAssertTrue(shortcuts.talkSessionUsable)
    }

    func testSpeedCopyIsBilingualAndModern() {
        for s in ActSpeed.allCases {
            for vi in [false, true] {
                XCTAssertFalse(s.title(vi: vi).isEmpty)
                XCTAssertFalse(s.blurb(vi: vi).lowercased().contains("mình"))
            }
        }
        XCTAssertFalse(FastSession.takeOverText(vi: true).lowercased().contains("mình"))
        XCTAssertFalse(ShortcutAction.talkSession.detail(vi: true).lowercased().contains("mình"))
    }

    func testCursorTrailGlidesOnFromTheLastStepOnlyWhenRecent() {
        let now = Date()
        let last = (point: CGPoint(x: 10, y: 20), display: UInt32(1), at: now.addingTimeInterval(-1))
        XCTAssertEqual(PointerTrail.origin(last: last, display: 1, now: now), CGPoint(x: 10, y: 20))
        XCTAssertNil(PointerTrail.origin(last: last, display: 2, now: now))
        XCTAssertNil(PointerTrail.origin(last: last, display: 1, now: now.addingTimeInterval(10)))
        XCTAssertNil(PointerTrail.origin(last: nil, display: 1, now: now))
    }
}
#endif
