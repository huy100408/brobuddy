#if os(macOS)
import AppKit
import Combine
import SwiftUI
import UserNotifications

extension Notification.Name {
    /// The server said reminders changed (`reminders_changed`); open lists refresh.
    static let brobuddyRemindersChanged = Notification.Name("brobuddy.reminders.changed")
}

enum ReminderChoice: Equatable { case snooze(Int), done, dismiss }

/// Missed-reminder amber that reads as text: the bright `Buddy.sun` is only 2.1:1 on white,
/// this is 5.9:1 by day; at night the bright amber already passes on navy.
let reminderMissedInk = Buddy.adaptive(0xA44A06, 0xFFC857)

/// The companion's speech bubble when a reminder rings. The 3D BroBuddy stands right next to it,
/// so the header carries a bell, not a second tiny BroBuddy.
struct ReminderBubbleView: View {
    let due: ReminderDue
    let choose: (ReminderChoice) -> Void

    private var vi: Bool { due.vi }

    var body: some View {
        let tint = due.missed ? reminderMissedInk : Buddy.accentInk
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: due.missed ? "bell.badge.fill" : "bell.fill")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(due.missed ? Buddy.night : .white) // dark on amber: 3:1+
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(due.missed ? Buddy.sun : Buddy.accent))
                    .accessibilityHidden(true)
                Text(verbatim: due.title).font(Buddy.display(14.5, .bold))
                    .foregroundStyle(tint).lineLimit(1)
                Spacer(minLength: 4)
                Button { choose(.dismiss) } label: {
                    Image(systemName: "xmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Buddy.inkSoft)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Buddy.surfaceSoft))
                        .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1))
                }
                .buttonStyle(.plain).accessibilityLabel(vi ? "Đóng" : "Dismiss")
            }
            Text(verbatim: ReminderText.headline(due.text)).font(Buddy.display(19, .bold)).foregroundStyle(Buddy.ink)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                snooze(5)
                snooze(10)
                Spacer(minLength: 0)
                BuddyButton(title: vi ? "Xong" : "Done", icon: "checkmark", style: .primary) { choose(.done) }.fixedSize()
            }
        }
        .padding(18).frame(width: 336) // room for both snoozes + Done in VI without overflowing the inset
        .buddySurface(radius: 24)
        .padding(10)
        .accessibilityElement(children: .contain)
    }

    private func snooze(_ minutes: Int) -> some View {
        Button { choose(.snooze(minutes)) } label: {
            Label(vi ? "\(minutes) phút" : "\(minutes) min", systemImage: "zzz")
                .font(Buddy.text(12.5, .bold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 11).frame(height: 36)
                .foregroundStyle(Buddy.ink)
                .background(Capsule().fill(Buddy.surfaceSoft))
                .overlay(Capsule().strokeBorder(Buddy.inkFaint.opacity(0.55)))
        }
        .buttonStyle(BuddyPressStyle())
        .accessibilityLabel(vi ? "Nhắc lại sau \(minutes) phút" : "Snooze \(minutes) minutes")
    }
}

/// Banner when the companion is hidden (or the app has no window). Needs a bundle id and permission.
enum ReminderNotifier {
    static func post(_ due: ReminderDue) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = due.missed ? due.title : (due.vi ? "BroBuddy nhắc bạn" : "BroBuddy reminder")
        content.body = due.text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "reminder-\(due.id)", content: content, trigger: nil))
    }
}

/// Today's reminder list, loaded from the local server and refreshed on `reminders_changed`.
@MainActor
final class RemindersModel: ObservableObject {
    @Published private(set) var items: [BuddyReminder]
    @Published var error: String?
    @Published var said: String?
    private var settings: ServerConnectionSettings?
    private var vi = false
    private var observer: AnyCancellable?

    init(items: [BuddyReminder] = []) { self.items = items }

    func attach(settings: ServerConnectionSettings, vi: Bool) {
        self.settings = settings
        self.vi = vi
        if observer == nil {
            observer = NotificationCenter.default.publisher(for: .brobuddyRemindersChanged)
                .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
                .sink { [weak self] _ in Task { await self?.load() } }
        }
        Task { await load() }
    }

    func load() async {
        guard let settings else { return }
        do { items = try await LocalServerRedirectBlocker.client.listReminders(using: settings); error = nil }
        catch { self.error = Phase4.message(error, vi: vi) }
    }

    func add(_ phrase: String) async -> Bool {
        guard let settings, !phrase.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        do {
            said = try await LocalServerRedirectBlocker.client.createReminder(phrase: phrase, using: settings)
            error = nil
            await load()
            return true
        } catch {
            said = nil
            self.error = vi ? "Chưa hiểu giờ nhắc. Thử: “uống nước sau 20 phút”." : "I couldn't find a time. Try “drink water in 20 minutes”."
            return false
        }
    }

    func toggle(_ item: BuddyReminder) async {
        guard let settings else { return }
        do {
            if item.rule == nil, item.active || item.rang { try await LocalServerRedirectBlocker.client.finishReminder(item.id, using: settings) }
            else { try await LocalServerRedirectBlocker.client.setReminder(item.id, active: !item.active, using: settings) }
            await load()
        } catch { self.error = Phase4.message(error, vi: vi) }
    }

    func delete(_ item: BuddyReminder) async {
        guard let settings else { return }
        do { try await LocalServerRedirectBlocker.client.deleteReminder(item.id, using: settings); await load() }
        catch { self.error = Phase4.message(error, vi: vi) }
    }
}

/// The cute Reminders section on Today: next one big, the rest as rows with a repeat badge.
struct TodayRemindersPanel: View {
    let c: FeatureContext
    @ObservedObject var model: RemindersModel
    var now: Date
    @State private var phrase = ""

    private var open: [BuddyReminder] { model.items.filter { !$0.done } }
    private var next: BuddyReminder? { open.filter { $0.active && $0.dueAt != nil }.min { $0.dueAt! < $1.dueAt! } }

    var body: some View {
        FeaturePanel(title: c.t("Reminders", "Lời nhắc"), icon: "bell.badge",
                     trailing: open.isEmpty ? nil : c.t("\(open.filter(\.active).count) active", "\(open.filter(\.active).count) đang bật"),
                     spacing: 12) {
            FeatureField(hint: c.t("Add a reminder — e.g. “stretch in an hour”", "Thêm lời nhắc — vd: “giãn cơ sau 1 tiếng”"),
                         icon: "plus.bubble", text: $phrase) {
                let text = phrase
                Task { if await model.add(text) { phrase = "" } }
            }
            if let said = model.said {
                Label(said, systemImage: "checkmark.circle.fill").font(Buddy.text(12.5, .semibold))
                    .foregroundStyle(Buddy.mint).lineLimit(2)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle").font(Buddy.text(12.5, .semibold))
                    .foregroundStyle(Buddy.coral).lineLimit(2)
            }
            if let next {
                nextUp(next)
                if model.items.count > 1 { Divider() }
            }
            if model.items.isEmpty {
                FeatureNotice(message: c.t("Nothing yet. Say “remind me to stretch in an hour” and I'll pop up right on time.",
                                           "Chưa có gì. Nói “nhắc tôi giãn cơ sau 1 tiếng” là tôi sẽ hiện lên đúng giờ."),
                              pose: .coffee)
            }
            let rows = Array(model.items.filter { $0.id != next?.id }.prefix(6))
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                row(item)
                if index + 1 < rows.count { Divider() }
            }
        }
        // Hug the rows: FeaturePanel otherwise takes the page's spare height as an empty band.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func nextUp(_ item: BuddyReminder) -> some View {
        // A big bell, not another BroBuddy: the page already has one in its header.
        HStack(spacing: 14) {
            Image(systemName: "alarm.fill").font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Buddy.accent).shadow(color: Buddy.accent.opacity(0.35), radius: 8, y: 3))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(c.t("NEXT UP", "SẮP TỚI")).font(Buddy.mono(10.5, .bold)).tracking(1).foregroundStyle(Buddy.accentInk)
                Text(verbatim: ReminderText.headline(item.text)).font(Buddy.display(19, .bold)).lineLimit(2)
                HStack(spacing: 8) {
                    if let due = item.dueAt {
                        Text(verbatim: ReminderText.when(due, now: now, vi: c.vi)).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.inkSoft)
                        if let left = ReminderText.countdown(due, now: now, vi: c.vi) {
                            Text(verbatim: left).font(Buddy.text(11.5, .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Buddy.accent))
                        }
                    }
                    badge(item)
                }
            }
            Spacer(minLength: 0)
            actions(item)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Buddy.accentSoft))
        .accessibilityElement(children: .combine)
    }

    private func row(_ item: BuddyReminder) -> some View {
        let tint = item.done ? Buddy.mint : item.rang ? Buddy.sun : item.active ? Buddy.accent : Buddy.inkFaint
        let icon = item.done ? "checkmark" : item.rang ? "bell.badge.fill" : item.active ? "bell.fill" : "bell.slash"
        return HStack(spacing: 12) {
            BuddyIconBadge(icon: icon, tint: tint, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: ReminderText.headline(item.text)).font(Buddy.text(14, .semibold)).lineLimit(1)
                    .strikethrough(item.done)
                    .foregroundStyle(item.done || (!item.active && !item.rang) ? Buddy.inkSoft : Buddy.ink)
                HStack(spacing: 6) {
                    if item.rang && !item.done { missedBadge }
                    Text(verbatim: subtitle(item)).font(Buddy.text(12, .medium))
                        .foregroundStyle(Buddy.inkSoft).lineLimit(1)
                    badge(item)
                }
            }
            Spacer(minLength: 0)
            actions(item)
        }
        .padding(.vertical, item.rang && !item.done ? 8 : 3).padding(.horizontal, 14)
        // A missed one stands out with a faint amber wash, not only by colour of small text.
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.sun.opacity(item.rang && !item.done ? 0.09 : 0)))
        .accessibilityElement(children: .combine)
    }

    /// Rang while you were away and still not done.
    private var missedBadge: some View {
        Label(c.t("Missed", "Bị lỡ"), systemImage: "exclamationmark.circle.fill")
            .font(Buddy.text(11, .heavy)).lineLimit(1).fixedSize()
            .foregroundStyle(reminderMissedInk)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Buddy.sun.opacity(0.18)))
            .overlay(Capsule().strokeBorder(Buddy.sun.opacity(0.55), lineWidth: 1))
    }

    private func subtitle(_ item: BuddyReminder) -> String {
        if item.done { return c.t("Done", "Đã xong") }
        if item.rang, let fired = item.lastFiredAt {
            let when = ReminderText.when(fired, now: now, vi: c.vi)
            return c.t("Rang ", "Đã nhắc ") + when.prefix(1).lowercased() + when.dropFirst()
        }
        guard let due = item.dueAt else { return c.t("No time set", "Chưa đặt giờ") }
        return item.active ? ReminderText.when(due, now: now, vi: c.vi) : c.t("Paused", "Đang tắt")
    }

    @ViewBuilder private func badge(_ item: BuddyReminder) -> some View {
        if let rule = ReminderText.rule(item.rule, vi: c.vi, withTime: false) {
            Label(rule, systemImage: "repeat").font(Buddy.text(11, .bold)).lineLimit(1).fixedSize()
                .foregroundStyle(Buddy.lilac)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(Buddy.lilac.opacity(0.14)))
                .help(c.t("Repeats. The switch turns it on or off.", "Lặp lại. Công tắc bật hoặc tắt lời nhắc này."))
        }
    }

    /// One right column for every row: [done check | repeat switch | done mark] then delete, same widths,
    /// so one-off and repeating reminders line up.
    private func actions(_ item: BuddyReminder) -> some View {
        HStack(spacing: 8) {
            Group {
                if item.rule != nil {
                    Toggle(isOn: Binding(get: { item.active }, set: { _ in Task { await model.toggle(item) } })) { EmptyView() }
                        .toggleStyle(FeatureSwitch())
                        .help(c.t("Repeating reminder: on or off", "Lời nhắc lặp lại: bật hoặc tắt"))
                        .accessibilityLabel(c.t("Repeat on", "Bật lặp lại"))
                } else if item.done {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30).background(Circle().fill(Buddy.mint))
                        .accessibilityHidden(true)
                } else {
                    Button { Task { await model.toggle(item) } } label: {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Buddy.mint)
                            .frame(width: 30, height: 30).background(Circle().strokeBorder(Buddy.mint.opacity(0.7), lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(BuddyPressStyle()).help(c.t("Mark done", "Đánh dấu xong")).accessibilityLabel(c.t("Mark done", "Đánh dấu xong"))
                }
            }
            .frame(width: 44, height: 30, alignment: .trailing) // switch and checks share one right edge
            Button { Task { await model.delete(item) } } label: {
                Image(systemName: "trash").font(.system(size: 12, weight: .semibold)).foregroundStyle(Buddy.inkSoft)
                    .frame(width: 30, height: 30).background(Circle().fill(Buddy.surfaceSoft))
            }
            .buttonStyle(BuddyPressStyle()).help(c.t("Delete", "Xóa")).accessibilityLabel(c.t("Delete", "Xóa"))
        }
    }
}
#endif
