import SwiftUI
import XCTest
@testable import BroBuddyApp

final class Wave3RemindersAndDocumentsTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return c
    }

    func testReminderDecodesServerShapeIncludingFractionalSeconds() throws {
        let json = #"""
        {"reminders":[
          {"id":"rem-1a2b3c4d","text":"drink water","due_at":"2026-12-16T14:20:00.123456+09:00","remind_at":"2026-12-16 14:20",
           "repeat":null,"active":true,"done":false,"created_at":"2026-12-16T14:00:00+09:00","last_fired_at":null,"language":"en","source":"chat"},
          {"id":"rem-0000beef","text":"pack bag","due_at":"2026-12-17T07:00:00+09:00","repeat":{"kind":"weekdays","time":"07:00"},
           "active":true,"done":false,"last_fired_at":null,"language":"en"},
          {"id":"rem-0000cafe","text":"call grandma","due_at":"2026-12-16T13:00:00+09:00","repeat":null,
           "active":false,"done":false,"last_fired_at":"2026-12-16T13:00:05+09:00","language":"en"}]}
        """#
        struct List: Decodable { let reminders: [BuddyReminder] }
        let items = try JSONDecoder().decode(List.self, from: Data(json.utf8)).reminders
        XCTAssertEqual(items.count, 3)
        XCTAssertNotNil(items[0].dueAt)
        XCTAssertEqual(items[1].rule, .init(kind: "weekdays", time: "07:00"))
        XCTAssertFalse(items[0].rang)
        XCTAssertTrue(items[2].rang)
    }

    func testRuleBadgesEnglishAndVietnamese() {
        XCTAssertEqual(ReminderText.rule(.init(kind: "weekdays", time: "07:00"), vi: false), "Weekdays · 7:00 AM")
        XCTAssertEqual(ReminderText.rule(.init(kind: "weekdays", time: "07:00"), vi: true), "T2–T6 · 7:00")
        XCTAssertEqual(ReminderText.rule(.init(kind: "daily", time: "21:30"), vi: false), "Every day · 9:30 PM")
        XCTAssertEqual(ReminderText.rule(.init(kind: "weekly", time: "17:00", days: [3, 0]), vi: false), "Mon, Thu · 5:00 PM")
        XCTAssertEqual(ReminderText.rule(.init(kind: "weekly", time: "10:00", days: [5, 6]), vi: true), "Cuối tuần · 10:00")
        XCTAssertEqual(ReminderText.rule(.init(kind: "interval", minutes: 30), vi: false), "Every 30 min")
        XCTAssertEqual(ReminderText.rule(.init(kind: "interval", minutes: 120), vi: true), "Mỗi 2 tiếng")
        XCTAssertNil(ReminderText.rule(nil, vi: false))
    }

    func testWhenAndCountdown() {
        let cal = utc
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 14))!
        let tonight = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 20))!
        let tomorrow = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 7))!
        let friday = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9))!
        let christmas = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9))!
        XCTAssertEqual(ReminderText.when(tonight, now: now, vi: false, calendar: cal), "Today at 8:00 PM")
        XCTAssertEqual(ReminderText.when(tonight, now: now, vi: true, calendar: cal), "Hôm nay 20:00")
        XCTAssertEqual(ReminderText.when(tomorrow, now: now, vi: false, calendar: cal), "Tomorrow at 7:00 AM")
        XCTAssertEqual(ReminderText.when(friday, now: now, vi: false, calendar: cal), "Fri at 9:00 AM")
        XCTAssertEqual(ReminderText.when(christmas, now: now, vi: true, calendar: cal), "25/12 9:00")
        XCTAssertEqual(ReminderText.countdown(now.addingTimeInterval(20 * 60), now: now, vi: false), "in 20 min")
        XCTAssertEqual(ReminderText.countdown(now.addingTimeInterval(150 * 60), now: now, vi: true), "còn 2 tiếng 30 phút")
        XCTAssertNil(ReminderText.countdown(now.addingTimeInterval(2 * 86400), now: now, vi: false))
    }

    func testReminderDueFrameAndTitles() throws {
        let frame = #"{"type":"reminder_due","id":"rem-1a2b3c4d","text":"nộp bài","language":"vi","missed":true,"scheduled_for":"2026-12-16T20:00:00+09:00","time_label":"20:00","repeat":null,"line":"Lúc 20:00 có một lời nhắc bị lỡ: nộp bài.","snooze_minutes":[5,10]}"#
        let due = try XCTUnwrap(ReminderDue.decode(Data(frame.utf8)))
        XCTAssertEqual(due.title, "Bị lỡ lúc 20:00")
        XCTAssertTrue(due.vi && due.missed)
        XCTAssertNil(ReminderDue.decode(Data(#"{"id":"x","text":"","line":"","language":"en","missed":false,"time_label":""}"#.utf8)))
        XCTAssertNil(ReminderDue.decode(Data("not json".utf8)))
    }

    func testIdsNeverReachTheURLUnlessServerShaped() {
        XCTAssertEqual(BroBuddyAPIClient.safe("rem-1a2b3c4d"), "rem-1a2b3c4d")
        XCTAssertEqual(BroBuddyAPIClient.safe("reminder-deadbeef"), "reminder-deadbeef")
        XCTAssertEqual(BroBuddyAPIClient.safe("../../api/pairing"), "invalid")
        XCTAssertEqual(BroBuddyAPIClient.safe("rem-1a2b3c4d?x=1"), "invalid")
    }

    #if os(macOS)
    func testDocumentCardDecodesReadingAndRefusedWithoutText() throws {
        let reading = try XCTUnwrap(DocumentCard.decode(Data(#"{"type":"document_reading","status":"reading","name":"Essay.pdf","kind":"pdf","pages":12,"paginated":true,"chars":31877}"#.utf8)))
        XCTAssertEqual(reading.detail(vi: false), "PDF · 12 pages")
        XCTAssertEqual(reading.detail(vi: true), "PDF · 12 trang")
        XCTAssertEqual(reading.icon, "doc.richtext.fill")
        let notes = try XCTUnwrap(DocumentCard.decode(Data(#"{"status":"reading","name":"notes.md","kind":"text","pages":1,"paginated":false}"#.utf8)))
        XCTAssertEqual(notes.detail(vi: false), "Text · 1 part")
        let refused = try XCTUnwrap(DocumentCard.decode(Data(#"{"status":"refused","code":"sensitive","name":"id_rsa","message":"Protected."}"#.utf8)))
        XCTAssertTrue(refused.refused)
        XCTAssertEqual(refused.icon, "lock.doc.fill")
        XCTAssertNil(DocumentCard.decode(Data(#"{"status":"done","name":"x"}"#.utf8)))
    }

    func testPicturesStayOnThePicturePathEverythingElseIsADocument() {
        XCTAssertTrue(DocumentDrop.isPicture(URL(fileURLWithPath: "/tmp/a.PNG")))
        XCTAssertFalse(DocumentDrop.isPicture(URL(fileURLWithPath: "/tmp/a.pdf")))
        XCTAssertFalse(DocumentDrop.isPicture(URL(fileURLWithPath: "/tmp/notes.docx")))
    }

    func testDocumentsRideTheCommandPacketOnlyAsPaths() throws {
        var packet = OutboundAgentPacket.command("", language: "en")
        packet.documents = [.init(path: "/Users/me/Essay.pdf")]
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(packet), encoding: .utf8))
        XCTAssertTrue(json.contains(#""documents":[{"path":"\/Users\/me\/Essay.pdf"}]"#), json)
        let plain = try XCTUnwrap(String(data: JSONEncoder().encode(OutboundAgentPacket.command("hi")), encoding: .utf8))
        XCTAssertFalse(plain.contains("documents"))
    }

    @MainActor func testReminderBubbleAndPanelRender() throws {
        let due = ReminderDue(id: "rem-1a2b3c4d", text: "drink water", line: "", language: "en", timeLabel: "2:20 PM", missed: false)
        var choices: [ReminderChoice] = []
        let bubble = ImageRenderer(content: ReminderBubbleView(due: due) { choices.append($0) })
        XCTAssertNotNil(bubble.cgImage)
        let model = RemindersModel(items: Wave3SnapshotScenes.sampleReminders(vi: true))
        let c = FeatureContext(settings: ServerConnectionSettings(port: 9), vi: true)
        let panel = ImageRenderer(content: TodayRemindersPanel(c: c, model: model, now: Wave3SnapshotScenes.now).frame(width: 900))
        XCTAssertNotNil(panel.cgImage)
    }

    func testUserLineSplitsIntoQuestionAndFileChips() {
        let (text, files) = ChatAttachmentText.split("What's the main argument? 📎 [Biology essay.pdf, photo.png]")
        XCTAssertEqual(text, "What's the main argument?")
        XCTAssertEqual(files, ["Biology essay.pdf", "photo.png"])
        XCTAssertEqual(ChatAttachmentText.document("hi 📎 [photo.png, Essay.docx]"), "Essay.docx")
        XCTAssertEqual(ChatAttachmentText.split("plain question").files, [])
        // A stored title cut at 42 characters loses the closing bracket: still no raw bracket text.
        XCTAssertEqual(ChatAttachmentText.split("Summarize this document 📎 [Biology ess").files, ["Biology ess"])
        XCTAssertEqual(ChatAttachmentText.title("What's the main argument? 📎 [Biology essay.pdf]"), "Biology essay · What's the main argument?")
        XCTAssertEqual(ChatAttachmentText.title(" 📎 [Biology essay.pdf]"), "Biology essay")
        XCTAssertEqual(ChatAttachmentText.title("Plan my Saturday"), "Plan my Saturday")
    }

    func testPageCitationsBecomeLinkedChips() {
        let answer = "Reefs recover faster (p. 2). Parrotfish help (p. 7) and (tr. 11), again (p. 2)."
        XCTAssertEqual(DocumentCitation.find(answer).map(\.page), [2, 7, 11, 2])
        XCTAssertEqual(DocumentCitation.pages(answer), [2, 7, 11])
        XCTAssertEqual(DocumentCitation.find("see (pp. 3–4) and (part 5)").map(\.page), [3, 5])
        XCTAssertTrue(DocumentCitation.find("(page two) (p.) 3 p. 4").isEmpty)
        let linked = DocumentCitation.inline(in: AttributedString(answer), linked: true)
        XCTAssertFalse(String(linked.characters).contains("(p."))
        XCTAssertEqual(linked.runs.compactMap(\.link).compactMap(DocumentCitation.page(from:)), [2, 7, 11, 2])
        let plain = DocumentCitation.inline(in: AttributedString(answer), linked: false)
        XCTAssertTrue(plain.runs.allSatisfy { $0.link == nil })
        XCTAssertNil(DocumentCitation.page(from: URL(string: "https://example.com/2")!))
    }

    func testShortcutCopyNamesBroBuddyNotAPronoun() {
        for vi in [false, true] {
            let words = ShortcutAction.toggleCompanion.detail(vi: vi)
            XCTAssertTrue(words.contains("BroBuddy"))
            XCTAssertNil(words.range(of: #"\b(him|his|he)\b|cậu ấy"#, options: .regularExpression))
        }
    }
    #endif
}
