import Foundation

// Contract: SETTINGS_CONTRACT.md "Wave 3: reminders". Master token only (this Mac's app).

struct BuddyReminder: Decodable, Identifiable, Equatable, Sendable {
    struct Rule: Decodable, Equatable, Sendable {
        var kind: String
        var time: String?
        var days: [Int]?
        var minutes: Int?
    }

    var id: String
    var text: String
    var dueAt: Date?
    var rule: Rule?
    var active: Bool
    var done: Bool
    var language: String
    var lastFiredAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, text, active, done, language
        case dueAt = "due_at", rule = "repeat", lastFiredAt = "last_fired_at"
    }

    init(id: String, text: String, dueAt: Date?, rule: Rule? = nil, active: Bool = true, done: Bool = false,
         language: String = "en", lastFiredAt: Date? = nil) {
        self.id = id; self.text = text; self.dueAt = dueAt; self.rule = rule; self.active = active; self.done = done
        self.language = language; self.lastFiredAt = lastFiredAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        dueAt = ReminderDates.parse(try c.decodeIfPresent(String.self, forKey: .dueAt))
        rule = try c.decodeIfPresent(Rule.self, forKey: .rule)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "en"
        lastFiredAt = ReminderDates.parse(try c.decodeIfPresent(String.self, forKey: .lastFiredAt))
    }

    /// A one-off that already rang and was never ticked off.
    var rang: Bool { rule == nil && !active && !done && lastFiredAt != nil }
}

/// One `reminder_due` frame: the companion bubble (and the notification fallback).
struct ReminderDue: Decodable, Equatable, Sendable {
    let id, text, line, language, timeLabel: String
    let missed: Bool

    enum CodingKeys: String, CodingKey { case id, text, line, language, missed, timeLabel = "time_label" }

    var vi: Bool { language == "vi" }
    var title: String {
        missed ? (vi ? "Bị lỡ lúc \(timeLabel)" : "Missed at \(timeLabel)") : (vi ? "Đến giờ rồi!" : "Reminder!")
    }

    static func decode(_ data: Data) -> ReminderDue? {
        guard data.count <= 16 * 1024, let due = try? JSONDecoder().decode(Self.self, from: data),
              due.id.count <= 40, !due.text.isEmpty, due.text.count <= 400 else { return nil }
        return due
    }
}

enum ReminderDates {
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        return plain.date(from: text) ?? fractional.date(from: text)
    }
}

/// Friendly EN/VI labels: "Weekdays · 7:00 AM", "Today at 8:00 PM", "in 20 min".
enum ReminderText {
    /// "drink water" -> "Drink water" for titles (the stored text keeps the user's words).
    static func headline(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    static func clock(_ date: Date, vi: Bool, calendar: Calendar = .current) -> String {
        let h = calendar.component(.hour, from: date), m = calendar.component(.minute, from: date)
        return clock(hour: h, minute: m, vi: vi)
    }

    static func clock(hour: Int, minute: Int, vi: Bool) -> String {
        if vi { return String(format: "%d:%02d", hour, minute) }
        return String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, minute, hour < 12 ? "AM" : "PM")
    }

    private static let daysEN = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private static let daysVI = ["T2", "T3", "T4", "T5", "T6", "T7", "CN"]

    /// Repeat badge text, or nil for a one-off.
    static func rule(_ rule: BuddyReminder.Rule?, vi: Bool, withTime: Bool = true) -> String? {
        guard let rule else { return nil }
        if rule.kind == "interval", let n = rule.minutes {
            if n % 60 == 0 { return vi ? "Mỗi \(n / 60) tiếng" : (n == 60 ? "Every hour" : "Every \(n / 60) hours") }
            return vi ? "Mỗi \(n) phút" : "Every \(n) min"
        }
        let parts = (rule.time ?? "").split(separator: ":").compactMap { Int($0) }
        let at = parts.count == 2 ? clock(hour: parts[0], minute: parts[1], vi: vi) : (rule.time ?? "")
        let suffix = withTime ? " · \(at)" : ""
        switch rule.kind {
        case "daily": return (vi ? "Hằng ngày" : "Every day") + suffix
        case "weekdays": return (vi ? "T2–T6" : "Weekdays") + suffix
        default:
            let days = (rule.days ?? []).sorted()
            if days == [5, 6] { return (vi ? "Cuối tuần" : "Weekends") + suffix }
            return days.filter { (0...6).contains($0) }.map { (vi ? daysVI : daysEN)[$0] }.joined(separator: ", ") + suffix
        }
    }

    /// "Today at 8:00 PM", "Tomorrow at 7:00 AM", "Fri at 9:00 AM", "Dec 25 at 9:00 AM".
    static func when(_ date: Date, now: Date, vi: Bool, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let at = clock(date, vi: vi, calendar: calendar)
        switch days {
        case 0: return vi ? "Hôm nay \(at)" : "Today at \(at)"
        case 1: return vi ? "Ngày mai \(at)" : "Tomorrow at \(at)"
        case -1: return vi ? "Hôm qua \(at)" : "Yesterday at \(at)"
        case 2..<7:
            let wd = (calendar.component(.weekday, from: date) + 5) % 7  // Monday = 0
            return vi ? "\(daysVI[wd]) \(at)" : "\(daysEN[wd]) at \(at)"
        default:
            let d = calendar.component(.day, from: date), mo = calendar.component(.month, from: date)
            if vi { return "\(d)/\(mo) \(at)" }
            let month = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][mo - 1]
            return "\(month) \(d) at \(at)"
        }
    }

    /// "in 20 min", "in 2 h", "now"; nil when it is a day or more away.
    static func countdown(_ date: Date, now: Date, vi: Bool) -> String? {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes < 24 * 60 else { return nil }
        if minutes <= 0 { return vi ? "bây giờ" : "now" }
        if minutes < 60 { return vi ? "còn \(minutes) phút" : "in \(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        if vi { return m == 0 ? "còn \(h) tiếng" : "còn \(h) tiếng \(m) phút" }
        return m == 0 ? "in \(h) h" : "in \(h) h \(m) min"
    }
}

extension BroBuddyAPIClient {
    private struct List: Decodable { let reminders: [BuddyReminder] }
    private struct Created: Decodable { let reminder: BuddyReminder; let message: String }

    func listReminders(using settings: ServerConnectionSettings) async throws -> [BuddyReminder] {
        let data = try await performRequest(path: "/api/reminders", method: "GET", settings: settings)
        return try JSONDecoder().decode(List.self, from: data).reminders
    }

    /// Natural phrase, EN or VI ("drink water in 20 minutes"). Returns BroBuddy's confirmation line.
    func createReminder(phrase: String, using settings: ServerConnectionSettings) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["phrase": String(phrase.prefix(500))])
        let data = try await performRequest(path: "/api/reminders", method: "POST", body: body, settings: settings)
        return try JSONDecoder().decode(Created.self, from: data).message
    }

    func setReminder(_ id: String, active: Bool, using settings: ServerConnectionSettings) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["active": active])
        _ = try await performRequest(path: "/api/reminders/\(Self.safe(id))", method: "PATCH", body: body, settings: settings)
    }

    func deleteReminder(_ id: String, using settings: ServerConnectionSettings) async throws {
        _ = try await performRequest(path: "/api/reminders/\(Self.safe(id))", method: "DELETE", settings: settings)
    }

    func snoozeReminder(_ id: String, minutes: Int, using settings: ServerConnectionSettings) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["minutes": minutes])
        _ = try await performRequest(path: "/api/reminders/\(Self.safe(id))/snooze", method: "POST", body: body, settings: settings)
    }

    func finishReminder(_ id: String, using settings: ServerConnectionSettings) async throws {
        _ = try await performRequest(path: "/api/reminders/\(Self.safe(id))/done", method: "POST", settings: settings)
    }

    /// Ids are server-made ("rem-1a2b3c4d"); anything else never reaches a URL path.
    static func safe(_ id: String) -> String {
        id.range(of: #"^(rem|reminder)-[0-9a-f]{8}$"#, options: .regularExpression) != nil ? id : "invalid"
    }
}
