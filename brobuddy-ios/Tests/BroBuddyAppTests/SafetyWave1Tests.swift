#if os(macOS)
import XCTest
import AppKit
import Carbon.HIToolbox
@testable import BroBuddyApp

/// Wave 1 safety: shortcuts, stop everything, "looking at your screen", sensitive fields.
@MainActor
final class SafetyWave1Tests: XCTestCase {
    private func combo(_ code: Int, _ mods: UInt32, _ key: String) -> KeyCombo { KeyCombo(keyCode: UInt32(code), modifiers: mods, key: key) }

    private func makeShortcuts(_ defaults: UserDefaults, refuse: Set<KeyCombo> = [],
                               log: @escaping (String) -> Void = { _ in }) -> DesktopShortcuts {
        DesktopShortcuts(defaults: defaults,
                         register: { action, combo in log("+\(action.rawValue) \(combo.display)"); return !refuse.contains(combo) },
                         unregister: { log("-\($0.rawValue)") })
    }

    private func suite() throws -> UserDefaults {
        let name = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    // MARK: Shortcuts

    func testDefaultsAndDisplay() {
        XCTAssertEqual(ShortcutAction.pushToTalk.defaultCombo.display, "opt Space")
        XCTAssertEqual(ShortcutAction.stopAll.defaultCombo.display, "ctrl opt esc")
        XCTAssertEqual(ShortcutAction.toggleCompanion.defaultCombo.display, "ctrl opt B")
        // Words on the caps; the tooltip keeps the symbol and the full name.
        XCTAssertEqual(ShortcutAction.stopAll.defaultCombo.caps.map(\.help), ["⌃ Control", "⌥ Option", "Escape"])
        XCTAssertEqual(KeyCombo(keyCode: 1, modifiers: KeyCombo.command | KeyCombo.shift, key: "↩").caps.map(\.label), ["shift", "cmd", "↩"])
        XCTAssertEqual(ShortcutAction.stopAll.defaultCombo.spoken, "Control Option Escape")
        XCTAssertEqual(Set(ShortcutAction.allCases.map(\.hotkeyID)).count, 5)
        XCTAssertEqual(ShortcutAction.askAboutThis.defaultCombo.display, "ctrl opt A")
        // The defaults themselves pass validation and do not collide.
        let defaults = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultCombo) })
        for action in ShortcutAction.allCases { XCTAssertNil(DesktopShortcuts.problem(action.defaultCombo, for: action, in: defaults)) }
    }

    func testValidationRefusesBareKeysReservedAndConflicts() {
        let b = ShortcutAction.allCases.reduce(into: [ShortcutAction: KeyCombo]()) { $0[$1] = $1.defaultCombo }
        let c = KeyCombo.command, s = KeyCombo.shift, o = KeyCombo.option, k = KeyCombo.control
        XCTAssertEqual(DesktopShortcuts.problem(combo(kVK_ANSI_B, 0, "B"), for: .stopAll, in: b), .needsModifier)
        XCTAssertEqual(DesktopShortcuts.problem(combo(kVK_ANSI_B, s, "B"), for: .stopAll, in: b), .needsModifier)
        XCTAssertNil(DesktopShortcuts.problem(combo(kVK_F5, 0, "F5"), for: .stopAll, in: b))
        for code in [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M, kVK_Tab, kVK_Space, kVK_Return, kVK_ANSI_C, kVK_ANSI_V,
                     kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_N] {
            XCTAssertEqual(DesktopShortcuts.problem(combo(code, c, "?"), for: .stopAll, in: b), .reserved, "⌘ key \(code)")
        }
        XCTAssertEqual(DesktopShortcuts.problem(combo(kVK_Space, c | s, "Space"), for: .pushToTalk, in: b), .reserved)
        XCTAssertNil(DesktopShortcuts.problem(combo(kVK_ANSI_K, c | o, "K"), for: .stopAll, in: b))
        XCTAssertEqual(DesktopShortcuts.problem(combo(kVK_Space, o, "Space"), for: .stopAll, in: b), .conflict(.pushToTalk))
        XCTAssertEqual(DesktopShortcuts.problem(combo(kVK_ANSI_B, k | o, "B"), for: .pushToTalk, in: b), .conflict(.toggleCompanion))
        // Its own binding is not a conflict.
        XCTAssertNil(DesktopShortcuts.problem(combo(kVK_ANSI_B, k | o, "B"), for: .toggleCompanion, in: b))
    }

    func testRebindPersistsAndRegistrationFailureRollsBack() throws {
        let d = try suite()
        var log: [String] = []
        let taken = combo(kVK_ANSI_J, KeyCombo.control | KeyCombo.option, "J")
        let shortcuts = makeShortcuts(d, refuse: [taken]) { log.append($0) }
        XCTAssertTrue(shortcuts.setLive(.stopAll, true))
        log.removeAll()

        // Another app owns ⌃⌥J: the old binding is registered again and stays.
        XCTAssertEqual(shortcuts.rebind(.stopAll, to: taken), .unavailable)
        XCTAssertEqual(log, ["-stopAll", "+stopAll ctrl opt J", "+stopAll ctrl opt esc"])
        XCTAssertEqual(shortcuts.binding(.stopAll), ShortcutAction.stopAll.defaultCombo)
        XCTAssertEqual(shortcuts.notice?.problem, .unavailable)
        XCTAssertEqual(shortcuts.notice?.kept.display, "ctrl opt esc")
        XCTAssertEqual(shortcuts.notice!.message(vi: false),
                       "ctrl opt J is taken by another app, so “Stop everything” stays ctrl opt esc. Try another combo.")
        XCTAssertFalse(shortcuts.notice!.message(vi: true).contains("mình"))
        XCTAssertNil(d.data(forKey: DesktopShortcuts.storageKey))

        // A conflict never touches the registration.
        log.removeAll()
        let refusals = shortcuts.refusals
        XCTAssertEqual(shortcuts.rebind(.stopAll, to: ShortcutAction.pushToTalk.defaultCombo), .conflict(.pushToTalk))
        XCTAssertEqual(log, [])
        XCTAssertEqual(shortcuts.refusals, refusals + 1) // the row shakes again even for a repeat
        XCTAssertEqual(shortcuts.notice!.message(vi: false),
                       "opt Space already belongs to “Push to talk”, so “Stop everything” stays ctrl opt esc. Try another combo.")
        XCTAssertEqual(shortcuts.notice!.message(vi: true),
                       "opt Space đã dùng cho “Giữ để nói”, nên “Dừng tất cả” vẫn là ctrl opt esc. Thử tổ hợp khác nhé.")
        XCTAssertEqual(ShortcutAction.stopAll.detail(vi: true), "Dừng nghe, dừng nói, dừng chỉ vào màn hình và mọi việc đang chạy.")

        // A good one swaps and survives a relaunch.
        let fresh = combo(kVK_ANSI_K, KeyCombo.control | KeyCombo.option, "K")
        XCTAssertNil(shortcuts.rebind(.stopAll, to: fresh))
        XCTAssertNil(shortcuts.notice)
        XCTAssertEqual(makeShortcuts(d).binding(.stopAll).display, "ctrl opt K")

        // Inactive (paused push-to-talk): probed, then released again.
        log.removeAll()
        XCTAssertNil(shortcuts.rebind(.pushToTalk, to: combo(kVK_F6, 0, "F6")))
        XCTAssertEqual(log, ["+pushToTalk F6", "-pushToTalk"])

        shortcuts.resetToDefaults()
        XCTAssertEqual(shortcuts.binding(.stopAll), ShortcutAction.stopAll.defaultCombo)
        XCTAssertEqual(shortcuts.binding(.pushToTalk), ShortcutAction.pushToTalk.defaultCombo)
        XCTAssertNil(d.data(forKey: DesktopShortcuts.storageKey))
    }

    func testUnavailableAtLaunchAndRecorderSuspendsHotkeys() throws {
        let d = try suite()
        var log: [String] = []
        let shortcuts = makeShortcuts(d, refuse: [ShortcutAction.pushToTalk.defaultCombo]) { log.append($0) }
        XCTAssertFalse(shortcuts.setLive(.pushToTalk, true))
        XCTAssertTrue(shortcuts.unavailable.contains(.pushToTalk))
        XCTAssertTrue(shortcuts.setLive(.stopAll, true))
        log.removeAll()
        shortcuts.recording = true
        XCTAssertEqual(Set(log), ["-pushToTalk", "-stopAll"])
        log.removeAll()
        shortcuts.recording = false
        XCTAssertEqual(Set(log), ["+pushToTalk opt Space", "+stopAll ctrl opt esc"])
        XCTAssertTrue(shortcuts.setLive(.pushToTalk, false))
        XCTAssertFalse(shortcuts.unavailable.contains(.pushToTalk))
    }

    /// The real Carbon path: a combination already held is refused with an error, which is what
    /// triggers the rollback. Uses an obscure combo and releases it at once.
    func testCarbonReportsATakenCombination() {
        let manager = GlobalHotkeyManager.shared
        let mods = KeyCombo.control | KeyCombo.option | KeyCombo.shift | KeyCombo.command
        defer { manager.unregister(901); manager.unregister(902) }
        XCTAssertEqual(manager.register(id: 901, keyCode: UInt32(kVK_F19), modifiers: mods), noErr)
        XCTAssertTrue(manager.isRegistered(901))
        XCTAssertNotEqual(manager.register(id: 902, keyCode: UInt32(kVK_F19), modifiers: mods), noErr)
        XCTAssertFalse(manager.isRegistered(902))
        manager.unregister(901)
        XCTAssertFalse(manager.isRegistered(901))
    }

    func testTamperedStorageFallsBackToDefaults() throws {
        let d = try suite()
        let bad = ["stopAll": combo(kVK_ANSI_Q, KeyCombo.command, "Q"),
                   "toggleCompanion": combo(kVK_Space, KeyCombo.option, "Space")]
        d.set(try JSONEncoder().encode(bad), forKey: DesktopShortcuts.storageKey)
        let shortcuts = makeShortcuts(d)
        XCTAssertEqual(shortcuts.binding(.stopAll), ShortcutAction.stopAll.defaultCombo) // reserved dropped
        XCTAssertEqual(shortcuts.binding(.toggleCompanion), ShortcutAction.toggleCompanion.defaultCombo) // duplicate dropped
    }

    func testHandlersRouteByHotkeyID() throws {
        let shortcuts = makeShortcuts(try suite())
        var events: [String] = []
        shortcuts.handlers[.pushToTalk] = ({ events.append("talk") }, { events.append("send") })
        shortcuts.handlers[.stopAll] = ({ events.append("stop") }, {})
        shortcuts.fire(id: ShortcutAction.pushToTalk.hotkeyID, pressed: true)
        shortcuts.fire(id: ShortcutAction.stopAll.hotkeyID, pressed: true)
        shortcuts.fire(id: ShortcutAction.pushToTalk.hotkeyID, pressed: false)
        shortcuts.fire(id: 99, pressed: true)
        XCTAssertEqual(events, ["talk", "stop", "send"])
    }

    // MARK: Stop everything

    func testStopEverythingRunsLocalStepsBeforeTheServer() {
        var steps: [String] = []
        let stop = StopEverything(stopMic: { steps.append("mic") }, stopSpeech: { steps.append("speech") },
                                  hideOverlays: { steps.append("overlays") }, idleCompanion: { steps.append("companion") },
                                  denyApprovals: { steps.append("approvals") }, notifyServer: { steps.append("server") },
                                  confirm: { steps.append("confirm") })
        stop.run(fromServer: false)
        XCTAssertEqual(steps, ["mic", "speech", "overlays", "companion", "approvals", "server", "confirm"])
        steps.removeAll()
        stop.run(fromServer: true) // e.g. the phone pressed stop: never echoed back
        XCTAssertEqual(steps, ["mic", "speech", "overlays", "companion", "approvals", "confirm"])
        XCTAssertEqual(StopEverything.confirmation(vi: true), "Bình tĩnh, đã dừng hết rồi.")
        XCTAssertEqual(StopEverything.confirmation(vi: false), "Stopped. Nothing else will happen.")
    }

    func testServerSafetyFramesAndApprovalsCloseAsDenied() {
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        var reasons: [String] = [], captures: [String] = []
        client.onStopAll = { reasons.append($0) }
        client.onScreenCapture = { captures.append("\($0 ? "start" : "end") \($1)") }
        for frame in [#"{"type":"stop_all","reason":"user"}"#,
                      #"{"type":"screen_capture","phase":"start","source":"take_screenshot"}"#,
                      #"{"type":"screen_capture","phase":"middle","source":"x"}"#,
                      #"{"type":"screen_capture","phase":"end","source":"take_screenshot"}"#] {
            client.processInboundJSONData(Data(frame.utf8))
        }
        XCTAssertEqual(reasons, ["user"])
        XCTAssertEqual(captures, ["start take_screenshot", "end take_screenshot"])

        client.handleInboundEvent(.approvalRequired(BuddySnapshotScenes.sampleApproval))
        XCTAssertNotNil(client.activeApprovalModal)
        client.closeApprovalsAsDenied()
        XCTAssertTrue(client.pendingApprovals.isEmpty)
        XCTAssertNil(client.activeApprovalModal)
        XCTAssertEqual(client.feedItems.last?.title, "Stopped")
        XCTAssertTrue(client.feedItems.last?.detail.contains("said no to 1") == true)
    }

    @MainActor
    func testStopLinesCollapseIntoOneFriendlyLine() {
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        client.handleInboundEvent(.approvalRequired(BuddySnapshotScenes.sampleApproval))
        client.handleInboundEvent(.approvalResolved(requestId: BuddySnapshotScenes.sampleApproval.requestId, decision: "deny"))
        client.handleInboundEvent(.taskCancelled)
        XCTAssertEqual(client.feedItems.map(\.detail).last, "Declined, so BroBuddy stopped.")
        XCTAssertFalse(client.feedItems.contains { $0.title == "Stopped" })
        client.cancelCurrentTask() // "Stopping…" then the server's cancel: still one line
        client.handleInboundEvent(.taskCancelled)
        XCTAssertEqual(client.feedItems.filter { $0.title == "Stopped" || $0.title == "Stopping" }.count, 1)
    }

    func testIslandShowsTheCalmConfirmationAndTheBoundTalkKey() {
        let stopped = IslandMood.resolve(status: .thinking, caption: "", step: nil, lastReply: "", vi: true, stopped: true)
        XCTAssertEqual(stopped.mood, .stopped)
        XCTAssertEqual(stopped.text, "Bình tĩnh, đã dừng hết rồi.")
        XCTAssertEqual(IslandMood.resolve(status: .idle, caption: "", step: nil, lastReply: "", vi: false, talkKey: "F6").text,
                       "Hold F6 to talk")
        XCTAssertEqual(IslandMood.stopHint(key: "ctrl opt K", vi: false), "ctrl opt K to stop")
        XCTAssertEqual(IslandMood.stopHint(key: "ctrl opt K", vi: true), "ctrl opt K để dừng")
    }

    func testCompanionStopTogglesAndLooks() throws {
        _ = NSApplication.shared
        let d = try suite()
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        let companion = DesktopCompanion(client: client, defaults: d, present: { _ in })
        companion.start()
        XCTAssertNotNil(companion.panel)
        // Hidden: the panel (and its WebGL renderer) is torn down; the choice is remembered.
        XCTAssertFalse(companion.toggleShown())
        XCTAssertNil(companion.panel)
        XCTAssertFalse(d.bool(forKey: DesktopCompanion.enabledKey))
        XCTAssertTrue(companion.toggleShown())
        XCTAssertNotNil(companion.panel)

        client.processInboundJSONData(Data(#"{"type":"mascot_pose","pose":"artist","reason":"drawing_active"}"#.utf8))
        companion.setLooking(true)
        XCTAssertEqual(companion.model.pose, .listening)
        companion.setLooking(false)
        XCTAssertEqual(companion.model.pose, .artist)
        companion.setLooking(true)
        companion.stopEverything()
        XCTAssertEqual(companion.model.pose, .normal)
        companion.setLooking(false)
        XCTAssertEqual(companion.model.pose, .normal)
        companion.setEnabled(false)
    }

    // MARK: Looking indicator

    private final class FakeTimers {
        var now: TimeInterval = 100
        var pending: [(at: TimeInterval, id: Int, fire: @MainActor () -> Void)] = []
        private var next = 0
        func schedule(_ delay: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
            next += 1
            let id = next
            pending.append((now + delay, id, fire))
            return { [weak self] in self?.pending.removeAll { $0.id == id } }
        }
        @MainActor func advance(_ by: TimeInterval) {
            now += by
            while let due = pending.filter({ $0.at <= now }).min(by: { $0.at < $1.at }) {
                pending.removeAll { $0.id == due.id }
                due.fire()
            }
        }
    }

    func testLookingIndicatorMinimumTimeTimeoutAndOverlap() {
        let timers = FakeTimers()
        let look = ScreenLookIndicator(now: { timers.now }, schedule: timers.schedule)
        var changes: [Bool] = []
        look.onChange = { changes.append($0) }

        look.end("take_screenshot") // never shows without a start
        XCTAssertFalse(look.isLooking)

        // A 0.1 s capture stays visible until 0.6 s.
        look.start("take_screenshot")
        XCTAssertTrue(look.isLooking)
        timers.advance(0.1)
        look.end("take_screenshot")
        XCTAssertTrue(look.isLooking)
        timers.advance(0.45)
        XCTAssertTrue(look.isLooking)
        timers.advance(0.06)
        XCTAssertFalse(look.isLooking)

        // A long capture hides right at its end.
        look.start("take_screenshot")
        timers.advance(2)
        look.end("take_screenshot")
        XCTAssertFalse(look.isLooking)

        // Overlap: stream and agent; hides only after both ended.
        look.start("screen_stream")
        look.start("take_screenshot")
        timers.advance(1)
        look.end("take_screenshot")
        XCTAssertTrue(look.isLooking)
        look.end("screen_stream")
        XCTAssertFalse(look.isLooking)

        // "end" never arrives: cleared 15 s after the latest start.
        look.start("pointer_capture")
        timers.advance(10)
        look.start("pointer_capture")
        timers.advance(14.9)
        XCTAssertTrue(look.isLooking)
        timers.advance(0.2)
        XCTAssertFalse(look.isLooking)
        XCTAssertEqual(changes, [true, false, true, false, true, false, true, false])
        XCTAssertTrue(timers.pending.isEmpty)
    }

    // MARK: Sensitive fields (shared fixture with brobuddy_core.security.sensitive)

    private struct Fixture: Decodable {
        struct Element: Decodable {
            let role, subrole, title, description, help, identifier, placeholder, role_description: String?
            let value_present, protected: Bool?
            let expected: Bool
        }
        struct Text: Decodable { let text: String; let expected: Bool }
        let elements: [Element]
        let texts: [Text]
    }

    func testSensitiveFieldsMatchTheSharedFixture() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../brobuddy-core/tests/fixtures/sensitive_fields.json").standardizedFileURL
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(fixture.elements.count, 20)
        XCTAssertGreaterThan(fixture.texts.count, 20)
        for c in fixture.texts {
            XCTAssertEqual(SensitiveFields.isSensitiveText(c.text), c.expected, "text \(c.text)")
        }
        for e in fixture.elements {
            let got = SensitiveFields.isSensitiveElement(
                role: e.role, subrole: e.subrole, title: e.title, description: e.description, help: e.help,
                identifier: e.identifier, valuePresent: e.value_present ?? false, placeholder: e.placeholder,
                roleDescription: e.role_description, protected: e.protected ?? false)
            XCTAssertEqual(got, e.expected, "element \(e.role ?? "") \(e.title ?? e.identifier ?? e.description ?? e.placeholder ?? "")")
        }
    }

    func testPointerAndDrawingsRefuseSensitiveTargets() {
        let base: [String: Any] = ["display_id": UInt32(1), "x": 10.0, "y": 10.0, "image_width": 100.0,
                                   "image_height": 100.0, "duration": 2.0]
        XCTAssertTrue(SensitiveFields.isSensitive(payload: base.merging(["label": "Type your password here"]) { $1 }))
        XCTAssertTrue(SensitiveFields.isSensitive(payload: base.merging(["label": "Here", "element": ["role": "AXSecureTextField"]]) { $1 }))
        XCTAssertTrue(SensitiveFields.isSensitive(payload: base.merging(["label": "Số thẻ"]) { $1 }))
        XCTAssertFalse(SensitiveFields.isSensitive(payload: base.merging(["label": "Click Send"]) { $1 }))
        XCTAssertFalse(SensitiveFields.isSensitive(payload: base.merging(["label": "Forgot password?", "role": "AXButton"]) { $1 }))
        XCTAssertFalse(SensitiveFields.isSensitive(payload: base))
    }
}
#endif
