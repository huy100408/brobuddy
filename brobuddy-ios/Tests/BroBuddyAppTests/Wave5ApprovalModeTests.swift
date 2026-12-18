#if os(macOS)
import XCTest
import AppKit
@testable import BroBuddyApp

/// Wave 5: approval modes and BroBuddy's windows invisible to its own agent.
@MainActor
final class Wave5ApprovalModeTests: XCTestCase {
    private func json(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    /// Every file that makes a BroBuddy window or panel hides it from screen capture (sharingType .none).
    func testEveryPanelFactorySetsSharingTypeNone() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("BroBuddyApp")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.lastPathComponent.contains("Snapshot") } ?? []
        XCTAssertGreaterThan(files.count, 50)
        let makes = try NSRegularExpression(pattern: #"\b(NSPanel|NSWindow|OrbPanel|IslandPanel|KeyablePanel)\(contentRect|super\.init\(contentRect"#)
        var factories: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard makes.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { continue }
            factories.append(file.lastPathComponent)
            XCTAssertTrue(text.contains("sharingType = .none"), "\(file.lastPathComponent) makes a window without sharingType = .none")
        }
        for expected in ["GuideOverlay.swift", "IslandPanel.swift", "SpeakingOrb.swift", "PointerOverlayController.swift",
                         "GuideSurfaces.swift", "DocumentCard.swift", "ApprovalMode.swift"] {
            XCTAssertTrue(factories.contains(expected), "\(expected) no longer matched: update this test")
        }
    }

    func testCompanionPanelIsHiddenFromCapture() {
        XCTAssertEqual(CompanionPanel(frame: CGRect(x: 0, y: 0, width: 10, height: 10)).sharingType, .none)
    }

    func testStoreDecodesAndOnlyFullAsksFirst() {
        let store = ApprovalModeStore()
        var sent: [[String: Any]] = []
        store.send = { sent.append($0) }
        XCTAssertEqual(store.mode, .auto)
        store.receive("full"); XCTAssertEqual(store.mode, .full)
        store.receive("yolo"); store.receive(3); store.receive(nil)
        XCTAssertEqual(store.mode, .full)
        store.receive("auto")
        store.pick(.safe)
        XCTAssertEqual(store.mode, .safe)
        XCTAssertEqual(sent.last?["type"] as? String, "set_approval_mode")
        XCTAssertEqual(sent.last?["mode"] as? String, "safe")
        store.pick(.full) // confirm first: nothing sent yet
        XCTAssertTrue(store.confirmingFull)
        XCTAssertEqual(store.mode, .safe)
        XCTAssertEqual(sent.count, 1)
        store.confirmFull(false)
        XCTAssertEqual(store.mode, .safe)
        store.pick(.full); store.confirmFull(true)
        XCTAssertEqual(store.mode, .full)
        XCTAssertEqual(sent.last?["mode"] as? String, "full")
    }

    func testLoudPreviewDecodes() {
        let frame = #"{"type":"action_preview","preview_id":"p1","tool":"execute_shell","friendly_label":"Empty Trash","hold_ms":3000,"loud":true}"#
        guard case .preview(let p)? = GuideWire.parse(json(frame)) else { return XCTFail("no preview") }
        XCTAssertTrue(p.loud)
        XCTAssertEqual(p.holdMs, 3000)
        let quiet = #"{"type":"action_preview","preview_id":"p1","tool":"x","hold_ms":3000,"loud":1}"#
        guard case .preview(let q)? = GuideWire.parse(json(quiet)) else { return XCTFail("no preview") }
        XCTAssertFalse(q.loud, "only JSON true is loud")
    }

    func testCopyIsBilingualAndModern() {
        for m in ApprovalMode.allCases {
            for vi in [false, true] {
                XCTAssertFalse(m.title(vi: vi).isEmpty)
                XCTAssertFalse(m.blurb(vi: vi).lowercased().contains("mình"))
            }
            XCTAssertNotEqual(m.title(vi: true), m.title(vi: false))
        }
        XCTAssertEqual(ApprovalMode.full.title(vi: false), "Full Control")
    }

    func testStepAsideMakesWindowsClickThroughAndRestores() {
        _ = NSApplication.shared
        let w = NSPanel(contentRect: CGRect(x: -5000, y: -5000, width: 50, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
        w.sharingType = .none
        w.orderFrontRegardless()
        defer { w.orderOut(nil) }
        BroBuddyWindows.stepAside(true, ttlMs: 5000)
        XCTAssertEqual(w.alphaValue, 0)
        XCTAssertTrue(w.ignoresMouseEvents)
        BroBuddyWindows.stepAside(false, ttlMs: 0)
        XCTAssertEqual(w.alphaValue, 1)
        XCTAssertFalse(w.ignoresMouseEvents)
    }
}
#endif
