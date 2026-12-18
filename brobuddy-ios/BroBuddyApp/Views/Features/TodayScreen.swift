#if os(macOS)
import SwiftUI

enum TodayJump { case find, record, screen, approvals }

struct TodayScreen: View {
    let c: FeatureContext
    let connected: Bool
    let voice: DesktopVoiceBridge.Status
    let pending: Int
    let recent: [FeatureActivity]
    let jump: (TodayJump) -> Void
    var now = Date()
    /// Wave 3: BroBuddy's own reminders (nil hides the section).
    var reminders: RemindersModel? = nil

    private var hour: Int { Calendar.current.component(.hour, from: now) }
    private var night: Bool { hour < 6 || hour >= 22 }
    private var greeting: String {
        switch hour {
        case 6..<12: return c.t("Good morning!", "Chào buổi sáng!")
        case 12..<18: return c.t("Good afternoon!", "Chào buổi chiều!")
        case 18..<22: return c.t("Good evening!", "Chào buổi tối!")
        default: return c.t("Still up?", "Vẫn còn thức à?")
        }
    }
    private var voiceTitle: String {
        switch voice {
        case .offline: return c.t("Voice offline", "Giọng nói ngoại tuyến")
        case .idle: return c.t("Voice ready", "Giọng nói sẵn sàng")
        case .listening: return c.t("Listening", "Đang nghe")
        case .thinking: return c.t("Thinking", "Đang suy nghĩ")
        case .speaking: return c.t("Speaking", "Đang nói")
        }
    }

    var body: some View {
        FeaturePage { compact in
            FeatureHero(eyebrow: now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(c.locale)),
                        title: greeting,
                        detail: c.t("Here’s what BroBuddy has been up to, and what’s waiting for you.",
                                    "Đây là những việc BroBuddy vừa làm và những gì đang chờ bạn."),
                        pose: night ? .sleeping : .coffee, prop: night ? "moon.stars.fill" : "cup.and.saucer.fill",
                        tint: night ? Buddy.lilac : Buddy.sun,
                        below: AnyView(chips(compact)))
            if !connected {
                Text(c.t("Reconnect in Settings for live approvals and screen sharing. Your saved chats are still here.",
                         "Kết nối lại trong Cài đặt để duyệt yêu cầu và xem màn hình. Các cuộc trò chuyện đã lưu vẫn còn ở đây.")).featureNote()
            }
            FeatureColumns(compact: compact, fill: false) {
                shortcut(.find, "scope", c.t("Find it", "Tìm giúp"))
                shortcut(.record, "record.circle", c.t("Record macro", "Ghi macro"))
                shortcut(.screen, "display", c.t("See my Mac screen", "Xem màn hình Mac"))
            }
            if let reminders { TodayRemindersPanel(c: c, model: reminders, now: now) }
            // Natural height: an empty card stays a compact strip instead of stretching to the window.
            FeatureColumns(compact: compact, thirds: true, fill: false) {
                approvals
                activity
            }
        }
    }

    private func chips(_ compact: Bool) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            FeatureTag(icon: connected ? "checkmark.circle.fill" : "wifi.slash",
                       label: connected ? c.t("BroBuddy is running", "BroBuddy đang chạy") : c.t("BroBuddy is offline", "BroBuddy đang ngoại tuyến"),
                       tint: connected ? Buddy.mint : Buddy.coral)
            FeatureTag(icon: voice.symbol, label: voiceTitle, tint: voice == .offline ? Buddy.coral : Buddy.accentInk)
        }
    }

    private func shortcut(_ jumpTo: TodayJump, _ icon: String, _ title: String) -> some View {
        Button { jump(jumpTo) } label: {
            HStack(spacing: 12) {
                BuddyIconBadge(icon: icon, tint: Buddy.accent, size: 42)
                Text(title).font(Buddy.display(16, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").foregroundStyle(Buddy.inkSoft)
            }.padding(15).frame(maxWidth: .infinity).buddySurface().contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }

    /// Small cute empty state: a tinted badge and one line, no big mascot (the header already has BroBuddy).
    private func emptyLine(_ icon: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            BuddyIconBadge(icon: icon, tint: tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(Buddy.text(14, .bold))
                Text(verbatim: detail).featureNote().fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var approvals: some View {
        FeaturePanel(title: c.t("Approvals", "Yêu cầu duyệt"), icon: "hand.raised") {
            if !connected {
                emptyLine("wifi.slash", Buddy.coral, c.t("Offline", "Ngoại tuyến"), c.t("Reconnect to check requests.", "Kết nối lại để xem yêu cầu."))
            } else if pending == 0 {
                emptyLine("checkmark.seal.fill", Buddy.mint, c.t("All caught up", "Xong hết rồi"),
                          c.t("Nothing needs your OK.", "Không có gì cần bạn duyệt."))
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    Text(String(pending)).font(Buddy.display(44)).foregroundStyle(Buddy.accentInk)
                    Text(c.t("pending", "đang chờ")).font(Buddy.display(17, .semibold))
                }.accessibilityElement(children: .combine)
                Text(c.t("Check what BroBuddy is asking to do.", "Xem BroBuddy đang xin phép làm gì nhé.")).featureNote()
                Button { jump(.approvals) } label: {
                    Label(c.t("Review requests", "Xem yêu cầu"), systemImage: "arrow.right")
                }.buttonStyle(FeatureActionStyle(primary: true))
                Divider()
                Label(c.t("BroBuddy always asks before anything risky.", "BroBuddy luôn hỏi trước khi làm việc rủi ro."),
                      systemImage: "checkmark.shield").featureNote()
            }
        }
    }

    private func kindStyle(_ kind: FeatureActivity.Kind) -> (icon: String, tint: Color, label: String) {
        switch kind {
        case .find: return ("scope", Buddy.accent, c.t("Find it", "Tìm giúp"))
        case .macro: return ("play.fill", Buddy.accent, c.t("Macro ran", "Đã chạy macro"))
        case .chat: return ("bubble.left.fill", Buddy.lilac, c.t("Chat", "Trò chuyện"))
        }
    }

    private var activity: some View {
        let rows = Array(recent.prefix(6))
        return FeaturePanel(title: c.t("Recent activity", "Hoạt động gần đây"), icon: "clock", spacing: 10) {
            if rows.isEmpty {
                emptyLine("sparkles", Buddy.lilac, c.t("Nothing yet", "Chưa có gì"),
                          c.t("Ask a question or run a macro to start your list.", "Thử hỏi một câu hoặc chạy macro để bắt đầu nhé."))
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                let style = kindStyle(entry.kind)
                HStack(spacing: 12) {
                    BuddyIconBadge(icon: style.icon, tint: style.tint, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(style.label.uppercased()).font(Buddy.mono(10.5, .bold)).tracking(0.8).foregroundStyle(Buddy.inkSoft)
                            Text("·").foregroundStyle(Buddy.inkFaint)
                            Text(FeatureTime.relative(entry.date.timeIntervalSince1970, vi: c.vi, now: now))
                                .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.inkSoft)
                        }
                        Text(verbatim: entry.title).font(Buddy.text(14, .semibold)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 5).accessibilityElement(children: .combine)
                if index + 1 < rows.count { Divider() }
            }
            Spacer(minLength: 0)
        }
    }
}
#endif
