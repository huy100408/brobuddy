#if os(macOS) && DEBUG
import SwiftUI

/// Wave 3 surfaces for `--render-snapshots`: reminder bubble (on time / missed), Today with reminders,
/// document reading cards. Never connects.
@MainActor
enum Wave3SnapshotScenes {
    typealias Scene = (String, Bool, CGSize, () -> Void, AnyView)

    static func all() -> [Scene] {
        var scenes: [Scene] = []
        for dark in [false, true] {
            for vi in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                let lang = { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") }
                for missed in [false, true] {
                    scenes.append(("wave3-reminder-\(missed ? "missed" : "due")-\(tag)", dark, CGSize(width: 520, height: 420), lang,
                                   AnyView(bubbleScene(vi: vi, missed: missed, dark: dark))))
                }
                scenes.append(("wave3-today-reminders-\(tag)", dark, CGSize(width: 1100, height: 1060), lang, AnyView(todayScene(vi: vi))))
                scenes.append(("wave3-doc-cards-\(tag)", dark, CGSize(width: 440, height: 410), lang, AnyView(cardsScene(vi: vi))))
            }
        }
        scenes.append(("wave3-today-reminders-empty-light", false, CGSize(width: 1100, height: 620),
                       { UserDefaults.standard.set("en", forKey: "jarvis.appLanguage") }, AnyView(todayScene(vi: false, empty: true))))
        scenes.append(("wave3-drop-overlay-light", false, CGSize(width: 900, height: 600),
                       { UserDefaults.standard.set("en", forKey: "jarvis.appLanguage") },
                       AnyView(ZStack { BuddySkyBackground(); DocumentDropOverlay(vi: false) })))
        return scenes
    }

    static let now: Date = {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 16; c.hour = 14; c.minute = 0
        return Calendar.current.date(from: c) ?? Date()
    }()

    private static func bubbleScene(vi: Bool, missed: Bool, dark: Bool) -> some View {
        let due = ReminderDue(id: "rem-1a2b3c4d", text: vi ? (missed ? "nộp bài tập Sinh học" : "uống nước") : (missed ? "submit biology homework" : "drink water"),
                              line: "", language: vi ? "vi" : "en", timeLabel: vi ? "20:00" : "8:00 PM", missed: missed)
        return BuddySnapshotScenes.desk(dark, top: false) {
            VStack(spacing: -6) {
                ReminderBubbleView(due: due) { _ in }
                BuddyMascot(pose: missed ? .tired : .normal, size: 170, animated: false) // same pose the companion takes
            }
        }
    }

    static func sampleReminders(vi: Bool) -> [BuddyReminder] {
        let at = { (minutes: Double) in now.addingTimeInterval(minutes * 60) }
        return [
            BuddyReminder(id: "rem-00000001", text: vi ? "uống nước" : "drink water", dueAt: at(20)),
            BuddyReminder(id: "rem-00000002", text: vi ? "nộp bài tập Sinh học" : "submit biology homework", dueAt: at(6 * 60), language: vi ? "vi" : "en"),
            BuddyReminder(id: "rem-00000003", text: vi ? "soạn cặp" : "pack my bag", dueAt: at(17 * 60),
                          rule: .init(kind: "weekdays", time: "07:00")),
            BuddyReminder(id: "rem-00000004", text: vi ? "luyện piano" : "practice piano", dueAt: at(27 * 60),
                          rule: .init(kind: "weekly", time: "17:00", days: [0, 3])),
            BuddyReminder(id: "rem-00000005", text: vi ? "giãn cơ" : "stretch", dueAt: at(30), rule: .init(kind: "interval", minutes: 30), active: false),
            BuddyReminder(id: "rem-00000006", text: vi ? "gọi bà ngoại" : "call grandma", dueAt: at(-50), active: false, lastFiredAt: at(-50)),
            BuddyReminder(id: "rem-00000007", text: vi ? "tưới cây" : "water the plants", dueAt: at(-180), active: false, done: true, lastFiredAt: at(-180)),
        ]
    }

    private static func todayScene(vi: Bool, empty: Bool = false) -> some View {
        let c = FeatureContext(settings: ServerConnectionSettings(port: 9), vi: vi)
        let model = RemindersModel(items: empty ? [] : sampleReminders(vi: vi))
        let recent = [FeatureActivity(kind: .chat, title: vi ? "Lịch hôm nay có gì?" : "What's on my calendar?", date: now.addingTimeInterval(-600))]
        return TodayScreen(c: c, connected: true, voice: .idle, pending: 0, recent: recent, jump: { _ in }, now: now, reminders: model)
            .environment(\.featureStill, true).environment(\.featureNow, now)
    }

    private static func cardsScene(vi: Bool) -> some View {
        let reading = DocumentCard(status: "reading", name: vi ? "Bài luận Sinh học.pdf" : "Biology essay.pdf", kind: "pdf", pages: 12, paginated: true)
        let word = DocumentCard(status: "reading", name: "Book report.docx", kind: "docx", pages: 3, paginated: true)
        let refused = DocumentCard(status: "refused", name: "id_rsa", code: "sensitive",
                                   message: vi ? "Tệp này nằm ở chỗ được bảo vệ (mật khẩu, khóa hoặc dữ liệu riêng), nên BroBuddy không đọc."
                                               : "That file is in a protected place (passwords, keys or private app data), so BroBuddy won't read it.")
        return ZStack(alignment: .topLeading) {
            BuddySkyBackground()
            VStack(alignment: .leading, spacing: 14) {
                DocumentReadingCardView(card: reading, vi: vi)
                DocumentReadingCardView(card: word, vi: vi)
                DocumentReadingCardView(card: refused, vi: vi)
            }
            .padding(28)
        }
    }
}
#endif
