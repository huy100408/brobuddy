#if os(macOS)
import XCTest
import CryptoKit
import SwiftUI
@testable import BroBuddyApp

final class FeatureScreensTests: XCTestCase {
    func testShieldReasonsAreVietnameseInVietnamese() {
        let raw = "Untrusted content entered this run (web_fetch); 'send_email' can send data out, so it needs your approval"
        XCTAssertEqual(ShieldText.reason(raw, vi: false), raw)
        XCTAssertTrue(ShieldText.reason(raw, vi: true).hasPrefix("Nội dung không đáng tin"))
        XCTAssertTrue(ShieldText.reason("Sensitive data was read earlier in this run (~/.ssh)", vi: true).hasPrefix("Dữ liệu nhạy cảm"))
        XCTAssertFalse(ShieldText.reason("Anything else", vi: true).contains("Anything"))
    }
    func testFindRequiresCurrentDrawingAndDoesNotClaimArrowsAreCircles() throws {
        let circle = try XCTUnwrap(CompanionEvent.decode(Data(#"{"type":"draw_strokes","id":"guide","mode":"coach","auto_fade_seconds":3,"strokes":[{"type":"circle","rect":{"x":2,"y":8,"width":40,"height":20}}]}"#.utf8)))
        let arrow = try XCTUnwrap(CompanionEvent.decode(Data(#"{"type":"draw_strokes","id":"hint","mode":"coach","auto_fade_seconds":3,"strokes":[{"type":"arrow","from":{"x":1,"y":1},"to":{"x":2,"y":2}}]}"#.utf8)))
        var find = FindTracker()
        XCTAssertNil(find.receive(circle))
        XCTAssertEqual(find.phase, .idle)
        find.begin("Export")
        XCTAssertEqual(find.phase, .looking)
        XCTAssertNil(find.receive(arrow))
        XCTAssertEqual(find.phase, .found)
        XCTAssertEqual(find.receive(circle), "guide")
        find.finishDrawing("hint")
        XCTAssertEqual(find.phase, .found)
        find.finishDrawing("guide")
        XCTAssertEqual(find.phase, .circled)
        find.finishTurn()
        XCTAssertEqual(find.phase, .circled)
        find.begin("New tab")
        _ = find.receive(circle)
        _ = find.receive(.clear("guide"))
        find.finishDrawing("guide")
        XCTAssertEqual(find.phase, .found)
        find.begin("Missing")
        find.finishTurn()
        XCTAssertEqual(find.phase, .missed)
        XCTAssertNil(find.receive(circle))
    }
    func testStudioCatalogAndRealtimeRecording() {
        var studio = MacroStudioState()
        let first = MacroInfo(name: "Morning"), second = MacroInfo(name: "work:Inbox")
        studio.update(MacroCatalog(macros: [first, second]))
        XCTAssertEqual(studio.selected, first)
        studio.select(second.name)
        let start = Date(timeIntervalSince1970: 200)
        studio.receive(.recording(.recording, steps: 0), now: start)
        studio.receive(.recording(.recording, steps: 4), now: start.addingTimeInterval(7))
        XCTAssertEqual(studio.started, start)
        XCTAssertEqual(studio.status.steps, 4)
        XCTAssertFalse(studio.canRun)
        studio.receive(.recording(.discarded, steps: 0))
        XCTAssertNil(studio.started)
        XCTAssertTrue(studio.canRun)
        studio.update(MacroCatalog(macros: [second, first]))
        XCTAssertEqual(studio.selected, second)
        studio.update(MacroCatalog(macros: [first], recording: .init(state: "recording", steps: 7)))
        XCTAssertEqual(studio.selected, first)
        XCTAssertNil(studio.started, "A reconnect cannot tell us the original start time")
        studio.receive(.recording(.stopped, steps: 9))
        studio.update(MacroCatalog())
        XCTAssertNil(studio.selected)
        XCTAssertFalse(studio.canRun)
    }

    private func scratchURL() throws -> URL {
        // macOS /var is a symlink; resolve only the test sandbox, not any .buddy path.
        let path = ProcessInfo.processInfo.environment["TMPDIR"] ?? FileManager.default.temporaryDirectory.path
        let base = try XCTUnwrap(realpath(path, nil))
        defer { free(base) }
        return URL(fileURLWithPath: String(cString: base)).appendingPathComponent(UUID().uuidString)
    }

    func testLocalPreviewRequiresExactCatalogMatchAndRejectsSymlinks() throws {
        let root = try scratchURL()
        let folder = root.appendingPathComponent("macros")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("Morning.buddy")
        let data = Data(#"{"name":"Morning","description":"","parameters":[],"steps":[{"action":"open_app","target":"Calendar"}]}"#.utf8)
        try data.write(to: file)
        let store = LocalMacroFiles(root: root)
        let item = MacroInfo(name: "Morning", steps: 1)
        let preview = try store.preview(item)
        XCTAssertEqual(preview.steps.first?.target, "Calendar")
        XCTAssertTrue(preview.canDelete)
        XCTAssertThrowsError(try store.preview(.init(name: "Morning", steps: 2)))
        XCTAssertThrowsError(try store.preview(.init(name: "../Morning", steps: 1)))
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("other"))
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "../other")
        XCTAssertThrowsError(try store.preview(item))
        XCTAssertThrowsError(try store.trash(item, reviewed: preview))
    }
    func testPackReviewRequiresCurrentAcknowledgementAndPin() throws {
        let pin = String(repeating: "a", count: 64)
        let data = Data(#"{"confirmation_required":true,"review_id":"review","pack":{"name":"Work","id":"work","sha256":"\#(pin)"}}"#.utf8)
        let review = try PackReview.parse(data)
        XCTAssertFalse(review.accepts(confirmation: nil, installed: []))
        XCTAssertFalse(review.accepts(confirmation: "other", installed: []))
        XCTAssertFalse(review.accepts(confirmation: pin, installed: ["work"]))
        XCTAssertTrue(review.accepts(confirmation: pin, installed: []))
        var broken = review
        broken.pack.sha256 = "bad"
        XCTAssertFalse(broken.accepts(confirmation: "bad", installed: []))
    }
    func testShieldUsesServerTotalAndOnlyChangesRequestedSwitch() throws {
        let stats = try JSONDecoder().decode(ShieldStats.self, from: Data(#"{"blocked_injections":19,"last_events":[{"id":21,"ts":1800,"run_id":"work","tool":"send_email","reason":"Approval required","severity":"DANGEROUS"}]}"#.utf8))
        XCTAssertEqual(stats.blockedInjections, 19)
        XCTAssertEqual(stats.lastEvents.first?.runId, "work")
        XCTAssertEqual(stats.lastEvents.first?.reason, "Approval required")
        let encoded = try JSONEncoder().encode(AmbientSwitch.downloads.update(false))
        XCTAssertEqual(try JSONDecoder().decode([String: Bool].self, from: encoded), ["downloads": false])
    }
    @MainActor func testFeatureStreamForwardsFramesWithoutHijackingCompanion() async throws {
        let agent = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        var events: [CompanionEvent] = []
        agent.onCompanionEvent = { events.append($0) }
        let stream = FeatureStream()
        stream.observe(agent, canDraw: { true })
        stream.observe(agent, canDraw: { true })
        agent.processInboundJSONData(Data(#"{"type":"macro_recording","state":"recording","steps":4}"#.utf8))
        agent.processInboundJSONData(Data(#"{"type":"security_shield","tool":"send_email","reason":"Check","blocked_injections":19}"#.utf8))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(stream.recording, .recording(.recording, steps: 4))
        XCTAssertEqual(stream.shieldRevision, 1)
        XCTAssertNil(stream.recordingStarted)
        agent.processInboundJSONData(Data(#"{"type":"macro_recording","state":"recording","steps":0}"#.utf8))
        let start = try XCTUnwrap(stream.recordingStarted)
        agent.processInboundJSONData(Data(#"{"type":"macro_recording","state":"recording","steps":1}"#.utf8))
        var reopened = MacroStudioState()
        reopened.update(.init(recording: .init(state: "recording", steps: 1)), observedStart: stream.recordingStarted)
        XCTAssertEqual(reopened.started, start)
        agent.processInboundJSONData(Data(#"{"type":"macro_recording","state":"discarded","steps":0}"#.utf8))
        XCTAssertNil(stream.recordingStarted)
        let question = FindTracker.command("Export", vi: false)
        XCTAssertTrue(question.contains("draw_on_screen"))
        XCTAssertTrue(question.contains("Export"))
    }
    func testActivitySortsRecentQuestionsAndOmitsDeletedChats() {
        let threads: [AgentWebSocketClient.ChatThread] = [
            .init(id: "chat", title: "Chat", messages: [
                .init(role: "user", text: "Hello", timestamp: 10),
                .init(role: "user", text: FindTracker.command("Nút Lưu", vi: true), timestamp: 20),
                .init(role: "jarvis", text: "Saved", timestamp: 21)
            ], updatedAt: 21),
            .init(id: "gone", title: "Removed", messages: [.init(role: "user", text: "Secret")], updatedAt: 30, syncDeletedAt: 31)
        ]
        let runs = [FeatureActivity(kind: .macro, title: "Mail", date: Date(timeIntervalSince1970: 15))]
        XCTAssertEqual(FeatureActivity.recent(in: threads, runs: runs).map(\.title), ["Nút Lưu", "Mail", "Hello"])
    }

    @MainActor func testKnowledgeSearchSortsAndFoldsAccents() async {
        let graph = KnowledgeGraph(nodes: [.init(id: "1", label: "Báo cáo", lastSeen: 10),
                                          .init(id: "2", label: "Log", lastSeen: 20),
                                          .init(id: "3", label: "Bao cao 2", lastSeen: 30)])
        XCTAssertEqual(graph.matches(" bao cao ").map(\.id), ["3", "1"])
        XCTAssertEqual(graph.matches("").map(\.id), ["3", "2", "1"])
    }
    /// Opt-in only: BROBUDDY_FEATURE_PNGS=/path swift test --filter testRenderFeaturePages
    /// No app launch, HTTP connection, recording, or screen capture.
    @MainActor func testRenderFeaturePages() async throws {
        guard let path = ProcessInfo.processInfo.environment["BROBUDDY_FEATURE_PNGS"] else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let vi = ProcessInfo.processInfo.environment["BROBUDDY_FEATURE_VI"] == "1"
        let dark = ProcessInfo.processInfo.environment["BROBUDDY_FEATURE_DARK"].map { $0 == "1" } ?? vi
        let width = ProcessInfo.processInfo.environment["BROBUDDY_FEATURE_WIDTH"].flatMap { Double($0) } ?? (vi ? 680 : 1100)
        let c = FeatureContext(settings: .init(), vi: vi)
        // A fixed clock: Sunday 10:30, so "Good morning" and every sample time agree.
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10, minute: 30)))
        let t = now.timeIntervalSince1970
        var find = FindTracker()
        find.begin(c.t("Where’s the Export button?", "Nút Xuất ở đâu?"))
        let frame = try XCTUnwrap(CompanionEvent.decode(Data(#"{"type":"draw_strokes","id":"guide","mode":"coach","auto_fade_seconds":3,"strokes":[{"type":"circle","rect":{"x":2,"y":8,"width":40,"height":20}}]}"#.utf8)))
        _ = find.receive(frame)
        find.finishDrawing("guide")
        find.finishTurn()
        let activity: [FeatureActivity] = [
            .init(kind: .find, title: find.question, date: now.addingTimeInterval(-4 * 60)),
            .init(kind: .macro, title: "Morning notes", date: now.addingTimeInterval(-38 * 60)),
            .init(kind: .chat, title: c.t("Summarize the workshop notes", "Tóm tắt ghi chú buổi workshop"), date: now.addingTimeInterval(-95 * 60)),
            .init(kind: .find, title: c.t("Where do I adjust the font size?", "Đổi cỡ chữ ở đâu?"), date: now.addingTimeInterval(-3 * 3600 - 20 * 60)),
            .init(kind: .macro, title: "Review artwork", date: now.addingTimeInterval(-26 * 3600)),
            .init(kind: .chat, title: c.t("Draft a reply to Linh", "Soạn thư trả lời Linh"), date: now.addingTimeInterval(-50 * 3600)),
            .init(kind: .find, title: c.t("How do I switch to Dark Mode?", "Bật chế độ tối ở đâu?"), date: now.addingTimeInterval(-52 * 3600)),
            .init(kind: .find, title: c.t("Where’s the Share menu?", "Menu Chia sẻ ở đâu?"), date: now.addingTimeInterval(-5 * 86400)),
            .init(kind: .find, title: c.t("Where do I turn on Focus?", "Bật chế độ Tập trung ở đâu?"), date: now.addingTimeInterval(-8 * 86400))
        ]
        let steps = try JSONDecoder().decode([PackStep].self, from: Data(#"""
        [{"action":"activate","target":"Notes","risk":"SAFE"},
         {"action":"key_chord","key":"n","modifiers":["command"],"risk":"DANGEROUS"},
         {"action":"set_value","text":"{{heading}}","risk":"DANGEROUS","locator":{"role":"AXTextArea","title":"Note","bundle_id":"com.apple.Notes"}},
         {"action":"press","risk":"DANGEROUS","locator":{"role":"AXButton","title":"Pin note","bundle_id":"com.apple.Notes"}},
         {"action":"wait","risk":"SAFE"}]
        """#.utf8))
        var studio = MacroStudioState()
        studio.update(.init(macros: [
            .init(name: "Morning notes", description: c.t("Start a fresh note with a heading of your choice.", "Tạo ghi chú mới với tiêu đề bạn chọn."), parameters: [.init(name: "heading", prompt: "Heading")], steps: steps.count),
            .init(name: "Open reading list", steps: 3), .init(name: "studio:Review artwork", steps: 7)
        ]))
        let packs = try JSONDecoder().decode([PackInfo].self, from: Data(#"""
        [{"id":"studio","name":"Studio days","author":"Linh","version":"1.2","enabled":true,"sha256":"9c22d951fe17"},
         {"id":"writer","name":"Writing nook","author":"Minh","version":"2.0","enabled":false,"sha256":"b9e87ba80e4b"},
         {"id":"desk","name":"Tidy desk","author":"Kai","version":"1.1","enabled":true,"sha256":"1df5a935ee54"},
         {"id":"reading","name":"Reading club","author":"Anh","version":"1.0","enabled":true,"sha256":"d1a80d50457e"}]
        """#.utf8))
        let details = [
            "studio": PackSummary(description: c.t("Macros for review days: open the artwork folder, leave notes and share a recap.", "Macro cho ngày duyệt tranh: mở thư mục, ghi chú và gửi bản tóm tắt."), macros: 3, prompts: 2),
            "writer": PackSummary(description: c.t("A calm set for drafting, outlining and polishing short pieces.", "Bộ nhẹ nhàng để phác thảo, lên dàn ý và chỉnh sửa bài ngắn."), macros: 2, prompts: 4),
            "desk": PackSummary(description: c.t("Quick tidy-ups for downloads, screenshots and the desktop.", "Dọn nhanh thư mục tải về, ảnh chụp và màn hình nền."), macros: 4, prompts: 1),
            "reading": PackSummary(description: c.t("Save links, summarise articles and keep a reading list.", "Lưu liên kết, tóm tắt bài viết và giữ danh sách đọc."), macros: 1, prompts: 3)
        ]
        let stats = try JSONDecoder().decode(ShieldStats.self, from: Data(#"""
        {"blocked_injections":12,"last_events":[
          {"id":12,"ts":\#(t - 9 * 60),"tool":"send_email","reason":"A web page suggested sending an email. Approval required.","severity":"DANGEROUS"},
          {"id":11,"ts":\#(t - 93 * 60),"tool":"write_file","reason":"Untrusted content entered this task. Approval required.","severity":"DANGEROUS"},
          {"id":10,"ts":\#(t - 18 * 3600),"tool":"execute_shell","reason":"Command blocked after reading an untrusted file.","severity":"CRITICAL"},
          {"id":9,"ts":\#(t - 27 * 3600),"tool":"open_url","reason":"A document linked to an unfamiliar site. Held for a quick look.","severity":"SAFE"},
          {"id":8,"ts":\#(t - 51 * 3600),"tool":"delete_file","reason":"A note asked to delete a folder. Approval required.","severity":"DANGEROUS"}]}
        """#.utf8))
        let labels = ["Workshop notes", "Agenda.pdf", "Sketch.png", "Ideas", "Follow up", "Outline.md", "Cover.jpg", "Budget.xlsx"]
        let kinds = ["note", "file", "image", "note", "task", "file", "image", "file"]
        let ages: [Double] = [180, 47 * 60, 3 * 3600 + 600, 26 * 3600, 2 * 86400 + 4000, 4 * 86400, 9 * 86400, 13 * 86400]
        let weights: [Double] = [6, 3, 2, 1, 2.5, 1, 1.5, 0.5]
        let nodes = labels.indices.map { i in
            KnowledgeNode(id: i == 0 ? "file:/Users/linh/Documents/Workshop notes.md" : "node:\(i)", label: labels[i], kind: kinds[i], weight: weights[i], lastSeen: t - ages[i])
        }
        let graph = KnowledgeGraph(nodes: nodes, edges: nodes.dropFirst().map { .init(source: nodes[0].id, target: $0.id) })
        let pages: [FeatureDestination: AnyView] = [
            .findIt: AnyView(FindItScreen(c: c, find: find, recent: activity.filter { $0.kind == .find }, connected: true,
                                          ready: true, canDraw: true, enable: {}, ask: { _ in })),
            .macros: AnyView(MacroStudioScreen(c: c, stream: FeatureStream(), connected: true, owner: nil,
                                              studio: studio, preview: .init(steps: steps, fingerprint: Data()), loaded: true)),
            .packs: AnyView(PacksScreen(c: c, connected: true, packs: packs, details: details)),
            .knowledge: AnyView(KnowledgeScreen(c: c, graph: graph)),
            .shield: AnyView(ShieldScreen(c: c, revision: 0, stats: stats, settings: .init(enabled: true, terminal: false))),
            .today: AnyView(TodayScreen(c: c, connected: true, voice: .idle, pending: 2, recent: activity, jump: { _ in }, now: now))
        ]
        var seen: Set<Data> = []
        for feature in FeatureDestination.allCases {
            let view = try XCTUnwrap(pages[feature])
            let size = CGSize(width: width, height: 820)
            let renderer = ImageRenderer(content: view.environment(\.featureStill, true).environment(\.featureNow, now)
                .environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: size.width, height: size.height))
            renderer.scale = 1
            renderer.proposedSize = ProposedViewSize(size)
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, Int(size.width))
            XCTAssertEqual(image.height, Int(size.height))
            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            XCTAssertTrue(seen.insert(data).inserted, "Duplicate render (missing scroll content): \(feature.rawValue)")
            try data.write(to: dir.appendingPathComponent(feature.rawValue + ".png"))
        }
    }
    func testStepCardsHumanizeKeysInputsAndPackNames() throws {
        let steps = try JSONDecoder().decode([PackStep].self, from: Data(#"[{"action":"key_chord","modifiers":["command","shift"],"key":"k"},{"action":"set_value","text":"{{heading}}","locator":{"title":"Note","bundle_id":"com.apple.Notes"}}]"#.utf8))
        XCTAssertEqual(steps[0].studioLabel(vi: false), "Press ⌘⇧K")
        XCTAssertEqual(steps[0].studioLabel(vi: true), "Nhấn ⌘⇧K")
        XCTAssertEqual(steps[1].studioLabel(vi: false), "Type a heading in Notes")
        XCTAssertEqual(steps[1].studioLabel(vi: true), "Nhập tiêu đề trong Notes")
        let secret = try JSONDecoder().decode(PackStep.self, from: Data(#"{"action":"set_value","text":"{{secret:field2}}","locator":{"role":"AXSecureTextField","secure":true}}"#.utf8))
        XCTAssertEqual(secret.studioLabel(vi: false), "Ask for secure input")
        let item = MacroInfo(name: "studio:Review artwork")
        XCTAssertEqual(item.displayName, "Review artwork")
        XCTAssertEqual(item.packID, "studio")
        XCTAssertEqual(item.forDisplay(vi: true).name, "Review artwork")
        XCTAssertEqual(item.name, "studio:Review artwork")
        XCTAssertNil(MacroInfo(name: "Open Notes").packID)
    }
    func testInstalledPackPreviewChecksPinAndIsNeverDeletable() throws {
        let root = try scratchURL()
        let folder = root.appendingPathComponent("packs/studio")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let json = #"{"id":"studio","macros":[{"name":"Start","steps":[{"action":"press"}]}],"version":"1"}"#
        let pin = SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined()
        let signed = json.replacingOccurrences(of: #""version""#, with: #""sha256":"\#(pin)","version""#)
        let file = folder.appendingPathComponent("pack.buddy")
        try Data(signed.utf8).write(to: file)
        try Data(pin.utf8).write(to: folder.appendingPathComponent("sha256"))
        let store = LocalMacroFiles(root: root)
        let item = MacroInfo(name: "studio:Start", steps: 1)
        let preview = try store.preview(item)
        XCTAssertFalse(preview.canDelete)
        XCTAssertThrowsError(try store.trash(item, reviewed: preview))
        try Data(signed.replacingOccurrences(of: "press", with: "scroll").utf8).write(to: file)
        XCTAssertThrowsError(try store.preview(item))
    }

    func testAdaptivePackRowsAvoidAnOrphan() {
        XCTAssertEqual(PackRows.groups(count: 4, width: 1032), [2, 2])
        XCTAssertEqual(PackRows.groups(count: 5, width: 1032), [3, 2])
        XCTAssertEqual(PackRows.groups(count: 3, width: 1032), [3])
        XCTAssertEqual(PackRows.groups(count: 3, width: 520), [1, 1, 1])
        XCTAssertEqual(PackRows.groups(count: 7, width: 1032), [3, 2, 2])
        XCTAssertEqual(PackRows.groups(count: 0, width: 720), [])
    }

    func testShieldSpeaksPlainWordsAndLabelsSeverity() {
        XCTAssertEqual(ShieldText.tool("send_email", vi: false), "Send an email")
        XCTAssertEqual(ShieldText.tool("write_file", vi: false), "Save a file")
        XCTAssertEqual(ShieldText.tool("execute_shell", vi: false), "Run a command")
        XCTAssertEqual(ShieldText.tool("execute_shell", vi: true), "Chạy một lệnh")
        XCTAssertEqual(ShieldText.tool("some_new_tool", vi: false), "Some new tool")
        XCTAssertFalse(ShieldText.tool("send_email", vi: true).contains("_"))
        XCTAssertEqual(ShieldText.Severity("CRITICAL").label(vi: false), "High")
        XCTAssertEqual(ShieldText.Severity("DANGEROUS").label(vi: false), "Medium")
        XCTAssertEqual(ShieldText.Severity("SAFE").label(vi: true), "Thấp")
    }

    func testStepKindsMatchActionsAndTimesFollowTheGivenClock() throws {
        let steps = try JSONDecoder().decode([PackStep].self, from: Data(#"[{"action":"activate","target":"com.apple.Notes"},{"action":"wait"},{"action":"press","locator":{"title":"Pin","bundle_id":"com.apple.Notes"}}]"#.utf8))
        XCTAssertEqual(steps.map { $0.studioKind(vi: false) }, ["App switch", "Wait", "Click"])
        XCTAssertEqual(steps.map(\.studioIcon), ["macwindow.on.rectangle", "hourglass", "cursorarrow.click"])
        XCTAssertEqual(steps[0].studioLabel(vi: false), "Switch to Notes")
        XCTAssertEqual(steps[2].studioLabel(vi: false), "Click Pin in Notes")
        XCTAssertEqual(MacroInfo(name: "studio-days:Recap").packBadge, "Studio days")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(FeatureTime.relative(now.timeIntervalSince1970 - 240, vi: false, now: now), "4 minutes ago")
        XCTAssertEqual(FeatureTime.relative(0, vi: false, now: now), "never")
    }

    func testInstalledPackSummaryReportsDescriptionAndCountsOnlyWhenPinned() throws {
        let root = try scratchURL()
        let folder = root.appendingPathComponent("packs/studio")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let json = #"{"description":"Review days","id":"studio","macros":[{"name":"A","steps":[]},{"name":"B","steps":[]}],"prompts":[{"name":"P","text":"t"}],"version":"1"}"#
        let pin = SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined()
        let signed = json.replacingOccurrences(of: #""version""#, with: #""sha256":"\#(pin)","version""#)
        let file = folder.appendingPathComponent("pack.buddy")
        try Data(signed.utf8).write(to: file)
        try Data(pin.utf8).write(to: folder.appendingPathComponent("sha256"))
        let store = LocalMacroFiles(root: root)
        XCTAssertEqual(store.summary(packID: "studio"), PackSummary(description: "Review days", macros: 2, prompts: 1))
        XCTAssertNil(store.summary(packID: "../studio"))
        try Data(signed.replacingOccurrences(of: "Review days", with: "Tampered").utf8).write(to: file)
        XCTAssertNil(store.summary(packID: "studio"))
    }
}
#endif
