#if os(macOS)
import XCTest
import AppKit
@testable import BroBuddyApp

/// Wave 2 "Talk, it clicks": modes, walkthroughs, previews, pause, Esc twice, Ask about this.
@MainActor
final class GuideWave2Tests: XCTestCase {
    private func json(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    private func store() throws -> (GuideSession, () -> [[String: Any]]) {
        let name = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        let s = GuideSession(defaults: d)
        var sent: [[String: Any]] = []
        s.send = { sent.append($0) }
        return (s, { sent })
    }

    // MARK: Modes

    func testModeDecodingAndSetMode() throws {
        XCTAssertEqual(GuideWire.parse(json(#"{"type":"mode","mode":"guide","conversation_id":""}"#)), .mode(.guide, conversation: ""))
        XCTAssertEqual(GuideWire.parse(json(#"{"type":"mode","mode":"preview"}"#)), .mode(.preview, conversation: ""))
        XCTAssertNil(GuideWire.parse(json(#"{"type":"mode","mode":"drive"}"#)))
        XCTAssertEqual(GuideMode(wire: "act"), .act)
        XCTAssertEqual(GuideMode.allCases.map(\.rawValue), ["act", "preview", "guide"])

        let (s, sent) = try store()
        s.conversation = { "chat-1" }
        s.setMode(.guide)
        XCTAssertEqual(sent().map { $0["type"] as? String }, ["set_mode", "set_mode"])
        XCTAssertEqual(sent().map { $0["conversation_id"] as? String }, ["", "chat-1"])
        XCTAssertEqual(sent().first?["mode"] as? String, "guide")
        // Another chat's mode does not move the picker; the default chat's does.
        s.receive(.mode(.act, conversation: "chat-9"))
        XCTAssertEqual(s.mode, .guide)
        s.receive(.mode(.preview, conversation: ""))
        XCTAssertEqual(s.mode, .preview)
        XCTAssertEqual(GuideSession(defaults: try XCTUnwrap(UserDefaults(suiteName: "x-\(UUID())"))).mode, .act)
    }

    func testCommandCarriesMode() throws {
        var packet = OutboundAgentPacket.command("hi")
        packet.mode = "guide"
        let o = json(String(decoding: try JSONEncoder().encode(packet), as: UTF8.self))
        XCTAssertEqual(o["mode"] as? String, "guide")
        let plain = json(String(decoding: try JSONEncoder().encode(OutboundAgentPacket.command("hi")), as: UTF8.self))
        XCTAssertNil(plain["mode"]) // iOS packets are unchanged
    }

    // MARK: Walkthroughs

    private let stepJSON = #"""
    {"type":"walkthrough_step","walk_id":"a1b2c3d4e5f6","step":2,"total_max":12,"generation":5,
     "instruction":"Click Appearance in the sidebar.","source":"live","app":"System Settings",
     "target":{"label":"Appearance","role":"AXRow","confidence":"confirmed",
               "rect":{"x":412.0,"y":233.0,"width":180.0,"height":24.0},"point":{"x":502.0,"y":245.0}}}
    """#

    func testStepDecodingFollowsContract() throws {
        guard case .step(let step)? = GuideWire.parse(json(stepJSON)) else { return XCTFail("no step") }
        XCTAssertEqual(step.walkID, "a1b2c3d4e5f6")
        XCTAssertEqual(step.index, 2)
        XCTAssertEqual(step.generation, 5)
        XCTAssertEqual(step.target, CGRect(x: 412, y: 233, width: 180, height: 24))
        XCTAssertEqual(step.label, "Appearance")
        XCTAssertEqual(step.confidence, .confirmed)
        XCTAssertEqual(step.app, "System Settings")

        var guess = json(stepJSON)
        guess["target"] = ["confidence": "best_guess", "point": ["x": 100.0, "y": -50.0]]
        guard case .step(let g)? = GuideWire.parse(guess) else { return XCTFail() }
        XCTAssertEqual(g.confidence, .bestGuess)
        XCTAssertEqual(g.target, CGRect(x: 88, y: -62, width: 24, height: 24)) // a display above main keeps its sign

        var none = json(stepJSON); none["target"] = NSNull()
        guard case .step(let n)? = GuideWire.parse(none) else { return XCTFail() }
        XCTAssertNil(n.target)

        for broken in [#"{"type":"walkthrough_step","step":1,"instruction":"x"}"#,
                       #"{"type":"walkthrough_step","walk_id":"w","step":1,"instruction":""}"#,
                       #"{"type":"walkthrough_step","walk_id":"w","step":true,"instruction":"x"}"#,
                       #"{"type":"walkthrough_step","walk_id":"w","step":1,"instruction":"a\u0007b"}"#] {
            XCTAssertNil(GuideWire.parse(json(broken)), broken)
        }
        XCTAssertNil(GuideWire.parse(json(#"{"type":"walkthrough_back","walk_id":"w","step":1,"generation":6}"#)))
    }

    /// Regression: the live first step (step 1, generation 1, menu bar target at y 0) was dropped because
    /// `is Bool` matches NSNumber 0/1, so no card, ring or pointing appeared.
    func testFirstStepWithZeroAndOneNumbersDecodes() throws {
        let live = #"""
        {"type":"walkthrough_step","walk_id":"70f6ec4e09b9","step":1,"total_max":12,"generation":1,
         "instruction":"Look at the very top-left corner of the screen: the Apple logo is the Apple menu.",
         "target":{"label":"Apple","role":"AXMenuBarItem","confidence":"confirmed",
                   "rect":{"x":10.0,"y":0.0,"width":34.0,"height":30.0},"point":{"x":27.0,"y":15.0}},
         "source":"live","app":"Finder"}
        """#
        guard case .step(let step)? = GuideWire.parse(json(live)) else { return XCTFail("step 1 dropped") }
        XCTAssertEqual(step.index, 1)
        XCTAssertEqual(step.generation, 1)
        XCTAssertEqual(step.target, CGRect(x: 10, y: 0, width: 34, height: 30))
        XCTAssertEqual(GuideWire.int(json(#"{"v":0}"#)["v"]), 0)
        XCTAssertNil(GuideWire.int(json(#"{"v":false}"#)["v"]))
        guard case .preview(let p)? = GuideWire.parse(json(#"{"type":"action_preview","preview_id":"p1","hold_ms":1200,"tool":"scroll","friendly_label":"Scroll down","target":{"rect":{"x":0,"y":0,"width":1,"height":1}}}"#))
        else { return XCTFail("preview dropped") }
        XCTAssertEqual(p.target, CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testWalkthroughControlsAndClicks() throws {
        let (s, sent) = try store()
        guard case .step(let step)? = GuideWire.parse(json(stepJSON)) else { return XCTFail() }
        s.receive(.step(step))
        XCTAssertTrue(s.walkthroughActive)

        s.next()
        XCTAssertEqual(sent().last?["type"] as? String, "walkthrough_advance")
        XCTAssertEqual(sent().last?["reason"] as? String, "next")
        XCTAssertEqual(sent().last?["generation"] as? Int, 5)

        // A click on the target (8 pt slack) advances with its position; elsewhere nothing is sent.
        XCTAssertFalse(s.userClicked(at: CGPoint(x: 300, y: 245)))
        XCTAssertFalse(s.userClicked(at: CGPoint(x: 502, y: 266)))
        let before = sent().count
        XCTAssertTrue(s.userClicked(at: CGPoint(x: 595, y: 250)))
        XCTAssertEqual(sent().count, before + 1)
        XCTAssertEqual(sent().last?["reason"] as? String, "user_click")
        XCTAssertEqual(sent().last?["x"] as? Double, 595)

        s.back()
        XCTAssertEqual(sent().last?["type"] as? String, "walkthrough_back")

        // An older generation never replaces the step on show.
        let stale = WalkthroughStep(walkID: step.walkID, index: 1, generation: 4, instruction: "old", target: nil, label: "",
                                    confidence: .confirmed, app: "", saved: false)
        s.receive(.step(stale))
        XCTAssertEqual(s.step?.generation, 5)

        s.stopWalkthrough()
        XCTAssertEqual(sent().last?["type"] as? String, "walkthrough_stop")
        XCTAssertEqual(sent().last?["walk_id"] as? String, "a1b2c3d4e5f6")
        XCTAssertNil(s.step)
    }

    func testFinishKeepSkip() throws {
        let (s, sent) = try store()
        s.start(goal: "turn on dark mode")
        XCTAssertEqual(sent().last?["type"] as? String, "guide_me")
        let done = GuideWire.parse(json(#"{"type":"walkthrough_done","walk_id":"w1","steps":4,"can_save":true,"summary":"Dark mode is on."}"#))
        guard case .done(let finish)? = done else { return XCTFail() }
        s.receive(.done(finish))
        let count = sent().count
        s.keep(false) // Skip: no message
        XCTAssertEqual(sent().count, count)
        XCTAssertNil(s.finish)

        s.receive(.done(finish))
        s.keep(true)
        XCTAssertEqual(sent().last?["type"] as? String, "save_walkthrough")
        XCTAssertEqual(sent().last?["name"] as? String, "Turn on dark mode")

        s.receive(.step(WalkthroughStep(walkID: "w2", index: 1, generation: 1, instruction: "x", target: nil, label: "",
                                        confidence: .confirmed, app: "", saved: false)))
        s.receive(.abandoned(walkID: "w2", reason: "timeout"))
        XCTAssertNil(s.step)
        XCTAssertEqual(GuideWire.saveName(goal: "", summary: "", app: ""), "Walkthrough")
        XCTAssertEqual(GuideWire.saveName(goal: String(repeating: "a", count: 60), summary: "", app: "").count, 40)
    }

    func testSavedWalkthroughs() throws {
        let list = GuideWire.parse(json(#"""
        {"type":"walkthroughs","walkthroughs":[{"id":"wt-dark-mode-3f9a","name":"Dark mode","goal":"turn on dark mode",
         "app_bundle_id":"com.apple.systempreferences","app":"System Settings","steps":4,"misses":0,"created_at":1797000000.0},
         {"id":"","name":"bad"}]}
        """#))
        guard case .saved(let items)? = list else { return XCTFail() }
        XCTAssertEqual(items.map(\.id), ["wt-dark-mode-3f9a"])
        XCTAssertEqual(items.first?.bundleID, "com.apple.systempreferences")
        XCTAssertEqual(items.first?.steps, 4)
        let (s, sent) = try store()
        s.receive(.saved(items))
        s.run(items[0])
        XCTAssertEqual(sent().last?["type"] as? String, "run_walkthrough")
        s.delete(items[0])
        XCTAssertEqual(sent().last?["type"] as? String, "delete_walkthrough")
        XCTAssertTrue(s.saved.isEmpty)
        s.receive(.savedChanged)
        XCTAssertEqual(sent().last?["type"] as? String, "list_walkthroughs")
    }

    // MARK: Preview

    func testPreviewDecodingAndHold() throws {
        let raw = #"{"type":"action_preview","preview_id":"p1","tool":"click_element","friendly_label":"Click “Send” in Mail","target":{"point":{"x":10,"y":20},"space":"screen"},"hold_ms":1200,"app":"Mail"}"#
        guard case .preview(let p)? = GuideWire.parse(json(raw)) else { return XCTFail() }
        XCTAssertEqual(p.holdMs, 1200)
        XCTAssertEqual(p.target, CGRect(x: -2, y: 8, width: 24, height: 24))
        XCTAssertEqual(p.sentence(vi: false), "About to click “Send” in Mail")
        // English server labels never reach Vietnamese; clicks are always "Bấm".
        XCTAssertEqual(p.sentence(vi: true), "Sắp bấm “Send” trong Mail")
        XCTAssertEqual(ActionPreview.vietnamese("Type “log in now” in Notes"), "Gõ “log in now” trong Notes")
        XCTAssertEqual(ActionPreview.vietnamese("Scroll down"), "Cuộn xuống")
        XCTAssertEqual(ActionPreview(id: "x", tool: "foo", label: "Foo bar", target: nil, holdMs: 1).sentence(vi: true), "Sắp làm bước tiếp theo")
        // Informational previews (hold 0) and screenshot-pixel targets: no card / no ring.
        XCTAssertNil(GuideWire.parse(json(raw.replacingOccurrences(of: "\"hold_ms\":1200", with: "\"hold_ms\":0"))))
        guard case .preview(let px)? = GuideWire.parse(json(raw.replacingOccurrences(of: "\"screen\"", with: "\"screenshot\""))) else { return XCTFail() }
        XCTAssertNil(px.target)

        let hold = PreviewHold(start: 100, holdMs: 2000)
        XCTAssertEqual(hold.remaining(at: 100), 1)
        XCTAssertEqual(hold.remaining(at: 101), 0.5, accuracy: 1e-9)
        XCTAssertEqual(hold.remaining(at: 99), 1)
        XCTAssertFalse(hold.expired(at: 101.99))
        XCTAssertTrue(hold.expired(at: 102))
        XCTAssertEqual(hold.remaining(at: 200), 0)

        let (s, sent) = try store()
        s.receive(.preview(p))
        s.respond(now: false)
        XCTAssertEqual(sent().last?["type"] as? String, "preview_response")
        XCTAssertEqual(sent().last?["decision"] as? String, "cancel")
        XCTAssertNil(s.preview)
        s.receive(.preview(p))
        s.previewExpired("other")
        XCTAssertNotNil(s.preview)
        let count = sent().count
        s.previewExpired("p1") // the server decides on timeout; nothing is sent
        XCTAssertNil(s.preview)
        XCTAssertEqual(sent().count, count)
    }

    // MARK: Pause, Esc twice, synthetic input

    func testPauseEvents() throws {
        XCTAssertEqual(GuideWire.parse(json(#"{"type":"paused","reason":"you are typing","kind":"keyboard","resume_after_s":3}"#)), .paused(.keyboard))
        XCTAssertEqual(GuideWire.parse(json(#"{"type":"resumed","reason":"quiet"}"#)), .resumed)
        let r = IslandMood.resolve(status: .thinking, caption: "", step: nil, lastReply: "", vi: false, paused: .mouse)
        XCTAssertEqual(r.mood, .paused)
        XCTAssertEqual(r.text, "Paused while you use the mouse")
        XCTAssertEqual(IslandMood.pausedText(.keyboard, vi: true), "Tạm dừng vì bạn đang gõ phím")
        XCTAssertEqual(IslandMood.pausedHint(.keyboard, vi: true), "để dừng · gõ xong là tiếp tục")
        // Stop everything still wins.
        XCTAssertEqual(IslandMood.resolve(status: .thinking, caption: "", step: nil, lastReply: "", vi: false, stopped: true, paused: .mouse).mood, .stopped)
        XCTAssertEqual(GuideWire.userActivity(.mouse)["kind"] as? String, "mouse")
    }

    func testEscTwiceWithinOneSecond() {
        var esc = EscTwice()
        XCTAssertFalse(esc.press(at: 10))
        XCTAssertTrue(esc.press(at: 10.9))
        XCTAssertFalse(esc.press(at: 11.0)) // a third press starts over
        XCTAssertFalse(esc.press(at: 12.2)) // 1.2 s later: too slow
        XCTAssertTrue(esc.press(at: 13.1))
        XCTAssertFalse(esc.press(at: 20))
        XCTAssertFalse(esc.press(at: 19)) // clock went backwards: never a stop
    }

    func testSyntheticInputIsFiltered() {
        // Hardware: no posting process, HID state, no marker.
        XCTAssertTrue(InputOrigin.isUser(sourcePID: 0, userData: 0, stateID: 1, at: 50, lastSyntheticAt: nil))
        // Posted by a process (BroBuddy's server, pyautogui, this app).
        XCTAssertFalse(InputOrigin.isUser(sourcePID: 4242, userData: 0, stateID: 1, at: 50, lastSyntheticAt: nil))
        XCTAssertFalse(InputOrigin.isUser(sourcePID: 0, userData: InputOrigin.marker, stateID: 1, at: 50, lastSyntheticAt: nil))
        XCTAssertFalse(InputOrigin.isUser(sourcePID: 0, userData: 0, stateID: -1, at: 50, lastSyntheticAt: nil))
        // Right after BroBuddy acted, then not.
        XCTAssertFalse(InputOrigin.isUser(sourcePID: 0, userData: 0, stateID: 1, at: 50.1, lastSyntheticAt: 50))
        XCTAssertTrue(InputOrigin.isUser(sourcePID: 0, userData: 0, stateID: 1, at: 50.5, lastSyntheticAt: 50))

        var gate = ActivityGate()
        XCTAssertFalse(gate.move(to: CGPoint(x: 100, y: 100))) // first sample only anchors
        XCTAssertFalse(gate.move(to: CGPoint(x: 103, y: 103))) // jitter
        XCTAssertTrue(gate.move(to: CGPoint(x: 120, y: 100)))
        XCTAssertTrue(gate.shouldSend(at: 1))
        XCTAssertFalse(gate.shouldSend(at: 1.5)) // throttled
        XCTAssertTrue(gate.shouldSend(at: 2.1))
    }

    /// A real posted event carries the poster's PID, which is what the tap filters on.
    func testPostedEventCarriesSourcePID() throws {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let e = try XCTUnwrap(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left))
        e.setIntegerValueField(.eventSourceUserData, value: InputOrigin.marker)
        XCTAssertEqual(e.getIntegerValueField(.eventSourceUserData), InputOrigin.marker)
        XCTAssertFalse(InputOrigin.isUser(sourcePID: e.getIntegerValueField(.eventSourceUnixProcessID),
                                          userData: e.getIntegerValueField(.eventSourceUserData),
                                          stateID: e.getIntegerValueField(.eventSourceStateID), at: 0, lastSyntheticAt: nil))
    }

    // MARK: Bubble placement

    func testBubbleNeverCoversTargetOrCompanion() {
        let size = CGSize(width: 332, height: 170)
        // Main display and a second one to the left and above (negative coordinates).
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1920, y: 200, width: 1920, height: 1080)]
        for frame in screens {
            let visible = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 25)
            for fx in stride(from: 0.0, through: 1.0, by: 0.125) {
                for fy in stride(from: 0.0, through: 1.0, by: 0.125) {
                    let target = CGRect(x: visible.minX + fx * (visible.width - 80), y: visible.minY + fy * (visible.height - 24),
                                        width: 80, height: 24)
                    let ring = GuideInk.ring(around: target)
                    let companion = CompanionDisplay.pointing(at: ring, anchors: CompanionDisplay.fallbackAnchors, in: visible).frame
                    let b = WalkthroughLayout.bubble(size: size, target: ring, companion: companion, visible: visible)
                    XCTAssertFalse(b.intersects(ring), "covers target at \(fx),\(fy) on \(frame)")
                    XCTAssertTrue(visible.contains(b), "off its display at \(fx),\(fy) on \(frame)")
                    XCTAssertFalse(b.intersects(companion.insetBy(dx: 1, dy: 1)), "covers companion at \(fx),\(fy)")
                }
            }
        }
    }

    func testBubblePrefersSideClearOfNeighbours() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let target = CGRect(x: 300, y: 100, width: 80, height: 24)
        let size = CGSize(width: 352, height: 110)
        let above = WalkthroughLayout.bubble(size: size, target: target, companion: nil, visible: visible)
        let neighbour = above.insetBy(dx: 40, dy: 30) // a control right where "above" would land
        let b = WalkthroughLayout.bubble(size: size, target: target, companion: nil, visible: visible, neighbours: [neighbour])
        XCTAssertFalse(b.insetBy(dx: 16, dy: 16).intersects(neighbour))
        XCTAssertFalse(b.intersects(target))
    }

    func testPlanDrawsRingAndStrandInQuartz() {
        let display = CompanionDisplay(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), primaryTop: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let target = CGRect(x: 700, y: 400, width: 80, height: 24) // Quartz
        let plan = WalkthroughLayout.plan(target: target, panelSize: CGSize(width: 332, height: 170), display: display,
                                          visible: visible, companion: nil, soft: true)
        XCTAssertEqual(plan.strokes.first?.kind, .circle)
        XCTAssertEqual(plan.strokes.first?.soft, true)
        XCTAssertEqual(plan.strokes.first?.points.first, target.origin)
        XCTAssertFalse(plan.bubble.intersects(display.appKit(GuideInk.ring(around: target))))
        // The strand ends just outside the ring, in Quartz space (y down).
        let strand = plan.strokes.last
        XCTAssertEqual(strand?.kind, .arrow)
        if let end = strand?.points.last {
            XCTAssertFalse(GuideInk.ring(around: target).contains(end))
            XCTAssertLessThan(abs(end.x - target.midX), 41)
        }
    }

    // MARK: Ask about this

    func testAskAboutThisRefusesPrivateFields() {
        let password = PointedElement(role: "AXSecureTextField", title: "Password")
        XCTAssertEqual(AskAboutThis.check(password, trusted: true, secureInput: false), .sensitive)
        XCTAssertEqual(AskAboutThis.check(PointedElement(role: "AXTextField", placeholder: "Card number"), trusted: true, secureInput: false), .sensitive)
        XCTAssertEqual(AskAboutThis.check(PointedElement(role: "AXTextField", title: "Mật khẩu"), trusted: true, secureInput: false), .sensitive)
        XCTAssertNil(AskAboutThis.check(PointedElement(role: "AXButton", title: "Forgot password?"), trusted: true, secureInput: false))
        XCTAssertNil(AskAboutThis.check(PointedElement(role: "AXButton", title: "Export"), trusted: true, secureInput: false))
        XCTAssertEqual(AskAboutThis.check(PointedElement(role: "AXButton", title: "Export"), trusted: true, secureInput: true), .secureInput)
        XCTAssertEqual(AskAboutThis.check(nil, trusted: false, secureInput: false), .noAccessibility)
        XCTAssertEqual(AskAboutThis.check(nil, trusted: true, secureInput: false), .nothingThere)

        // The command names the element, never a value; the crop stays small.
        let text = AskAboutThis.command(question: "what is this", element: PointedElement(role: "AXButton", title: "Export", app: "Keynote"), vi: false)
        XCTAssertTrue(text.hasPrefix("what is this"))
        XCTAssertTrue(text.contains("“Export”"))
        let crop = PointedElement.cropRect(element: CGRect(x: 0, y: 0, width: 3000, height: 2000), pointer: CGPoint(x: 900, y: 700))
        XCTAssertLessThanOrEqual(crop.width, 641)
        XCTAssertLessThanOrEqual(crop.height, 421)
        XCTAssertTrue(crop.contains(CGPoint(x: 900, y: 700)))
        XCTAssertEqual(PointedElement.cropRect(element: CGRect(x: 100, y: 100, width: 60, height: 20), pointer: .zero),
                       CGRect(x: 52, y: 52, width: 156, height: 116))
    }

    // MARK: Review fixes

    func testNoMinhInAnyAppString() throws {
        // House rule: BroBuddy never says "mình" (any case), anywhere in the app's Swift.
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("BroBuddyApp")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertGreaterThan(files.count, 50)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8).precomposedStringWithCanonicalMapping
            for (n, line) in text.components(separatedBy: "\n").enumerated() where line.lowercased().contains("mình") {
                XCTFail("\(file.lastPathComponent):\(n + 1) says “mình”: \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
    }

    func testModeNamesAreTheSameEverywhere() {
        XCTAssertEqual(GuideMode.allCases.map { $0.title(vi: false) }, ["Do it", "Show me first", "Just guide me"])
        XCTAssertEqual(GuideMode.allCases.map { $0.title(vi: true) }, ["Làm luôn", "Cho xem trước", "Chỉ hướng dẫn"])
    }

    func testStepHeadingShowsTotalOnlyWhenKnown() {
        var step = WalkthroughStep(walkID: "w", index: 2, generation: 1, instruction: "x", target: nil, label: "",
                                   confidence: .confirmed, app: "", saved: true)
        XCTAssertEqual(step.heading(vi: false), "Step 2")
        step.total = 5
        XCTAssertEqual(step.heading(vi: false), "Step 2 of 5")
        XCTAssertEqual(step.heading(vi: true), "Bước 2/5")
    }

    func testCompanionLandsWhereHeHidesNoNeighbour() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let ring = CGRect(x: 700, y: 500, width: 90, height: 34)
        // Toolbar buttons to the left of the target: he must stand on the right and point left.
        let left = [CGRect(x: 540, y: 504, width: 66, height: 26), CGRect(x: 618, y: 504, width: 66, height: 26)]
        let a = CompanionDisplay.pointing(at: ring, anchors: CompanionDisplay.fallbackAnchors, in: visible, avoid: left)
        XCTAssertEqual(a.side, -1)
        XCTAssertFalse(left.contains { CompanionDisplay.body(of: a.frame).intersects($0) })
        // Mirror image: neighbours on the right keep him on the left.
        let right = left.map { CGRect(x: ring.maxX + (ring.minX - $0.maxX), y: $0.minY, width: $0.width, height: $0.height) }
        let b = CompanionDisplay.pointing(at: ring, anchors: CompanionDisplay.fallbackAnchors, in: visible, avoid: right)
        XCTAssertEqual(b.side, 1)
        XCTAssertFalse(right.contains { CompanionDisplay.body(of: b.frame).intersects($0) })
        // Either way the hand hugs the ring (within ~6 pt) without touching it; the tap tap pokes ~2.7 pt.
        for l in [a, b] {
            let gap = l.side == 1 ? ring.minX - l.tip.x : l.tip.x - ring.maxX
            XCTAssertGreaterThan(gap, 3)
            XCTAssertLessThanOrEqual(gap, 6)
        }
    }

    func testAskCardLeavesTheElementAndTheBandAboveItClear() {
        let size = CGSize(width: 362, height: 170)
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 875), CGRect(x: -1920, y: 200, width: 1920, height: 1055)]
        for visible in screens {
            for fx in stride(from: 0.0, through: 1.0, by: 0.25) {
                for fy in stride(from: 0.0, through: 1.0, by: 0.25) {
                    let el = CGRect(x: visible.minX + fx * (visible.width - 100), y: visible.minY + fy * (visible.height - 30), width: 100, height: 30)
                    let card = WalkthroughLayout.askCard(size: size, element: el, visible: visible).insetBy(dx: 16, dy: 16)
                    XCTAssertFalse(card.intersects(el), "covers the element at \(fx),\(fy)")
                    let above = CGRect(x: el.minX, y: el.maxY, width: el.width, height: 36).intersection(visible)
                    if !above.isEmpty { XCTAssertFalse(card.intersects(above), "covers the band above at \(fx),\(fy)") }
                }
            }
        }
    }

    // MARK: Permission-free walkthrough input

    func testPressEdgeAdvancesOncePerPressOnTarget() {
        let target = CGRect(x: 10, y: 0, width: 30, height: 24)
        var e = PressEdge()
        XCTAssertFalse(e.update(down: false, at: CGPoint(x: 20, y: 10), target: target))
        XCTAssertTrue(e.update(down: true, at: CGPoint(x: 20, y: 10), target: target))   // press edge on target
        XCTAssertFalse(e.update(down: true, at: CGPoint(x: 20, y: 10), target: target))  // still held
        XCTAssertFalse(e.update(down: false, at: CGPoint(x: 20, y: 10), target: target))
        XCTAssertFalse(e.update(down: true, at: CGPoint(x: 400, y: 400), target: target)) // press elsewhere
        XCTAssertFalse(e.update(down: false, at: .zero, target: target))
        XCTAssertFalse(e.update(down: true, at: CGPoint(x: 20, y: 10), target: nil))     // no target
        var held = PressEdge(wasDown: true) // already down when the step appeared
        XCTAssertFalse(held.update(down: true, at: CGPoint(x: 20, y: 10), target: target))
    }

    func testUserClickedIsIdempotentPerGeneration() throws {
        let (s, sent) = try store()
        guard case .step(let step)? = GuideWire.parse(json(stepJSON)) else { return XCTFail() }
        s.receive(.step(step))
        XCTAssertTrue(s.userClicked(at: CGPoint(x: 595, y: 250)))
        XCTAssertFalse(s.userClicked(at: CGPoint(x: 595, y: 250)))
        XCTAssertEqual(sent().filter { $0["reason"] as? String == "user_click" }.count, 1)
        guard case .step(let next)? = GuideWire.parse(json(stepJSON.replacingOccurrences(of: "\"generation\":5", with: "\"generation\":6")))
        else { return XCTFail() }
        s.receive(.step(next))
        XCTAssertTrue(s.userClicked(at: CGPoint(x: 595, y: 250)))
        XCTAssertEqual(sent().filter { $0["reason"] as? String == "user_click" }.count, 2)
    }

    func testCardEscHotkeyOnlyWhileCardVisible() {
        var log: [String] = []
        var k = CardEscHotkey(register: { log.append("on"); return true }, unregister: { log.append("off") })
        k.update(cardVisible: false)
        XCTAssertEqual(log, [])
        k.update(cardVisible: true); k.update(cardVisible: true)
        XCTAssertTrue(k.on)
        k.update(cardVisible: false); k.update(cardVisible: false)
        XCTAssertFalse(k.on)
        XCTAssertEqual(log, ["on", "off"])
        var taken = CardEscHotkey(register: { false }, unregister: { XCTFail("never registered") })
        taken.update(cardVisible: true)
        XCTAssertFalse(taken.on)
        taken.update(cardVisible: false)
    }

    func testInputMonitoringHintShownOnce() throws {
        let name = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertFalse(InputMonitoringNudge.take(allowed: true, defaults: d))
        XCTAssertTrue(InputMonitoringNudge.take(allowed: false, defaults: d))
        XCTAssertFalse(InputMonitoringNudge.take(allowed: false, defaults: d))
    }
}
#endif
