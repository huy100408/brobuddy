import SwiftUI

#if os(macOS)
/// GET /api/usage (docs/SETTINGS_CONTRACT.md "Usage"). Estimated tokens only; no message text.
struct UsageSummary: Decodable, Equatable {
    struct Period: Decodable, Equatable {
        var calls: Int
        var instant: Int
        var inputTokens: Int
        var outputTokens: Int
        var tokens: Int
        var images: Int
    }
    struct Part: Decodable, Equatable {
        var part: String
        var tokens: Int
        var share: Double
    }
    var today: Period
    var week: Period
    var parts: [Part]
    var tip: String
    var estimated: Bool

    static func decode(_ data: Data) throws -> UsageSummary {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(UsageSummary.self, from: data)
    }
}

extension BroBuddyAPIClient {
    func getUsage(using settings: ServerConnectionSettings) async throws -> UsageSummary {
        try UsageSummary.decode(try await performRequest(path: "/api/usage", method: "GET", settings: settings))
    }
}

/// Settings > General: "Usage" — how many AI tokens BroBuddy used today / this week, what costs most, one tip.
struct UsageCard: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var preview: UsageSummary? = nil   // snapshots: never connects
    var apiClient = BroBuddyAPIClient()

    @State private var summary: UsageSummary?
    @State private var error = ""

    private func t(_ en: String, _ vn: String) -> String { vi ? vn : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = summary ?? preview {
                HStack(spacing: 10) {
                    stat(t("Today", "Hôm nay"), s.today, tint: Buddy.accent)
                    stat(t("This week", "Tuần này"), s.week, tint: Buddy.lilac)
                }
                instantRow(s)
                if !s.parts.isEmpty { partsBar(s.parts) }
                tipRow(s.tip)
                Text(t("Estimates from sizes. BroBuddy never saves what you said, only how big each request was.",
                       "Số liệu ước tính theo kích thước. BroBuddy không lưu nội dung bạn nói, chỉ lưu kích thước của mỗi yêu cầu."))
                    .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint)
            } else if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(Buddy.coral)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task { if preview == nil { await load() } }
        .accessibilityIdentifier("usageCard")
    }

    private func load() async {
        do { summary = try await apiClient.getUsage(using: settings); error = "" }
        catch { self.error = t("Usage numbers aren't available right now.", "Hiện chưa xem được số liệu sử dụng.") }
    }

    static func short(_ n: Int, vi: Bool = false) -> String {
        let text = n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 1_000 ? String(format: "%.1fk", Double(n) / 1_000) : "\(n)"
        return vi ? text.replacingOccurrences(of: ".", with: ",") : text  // Vietnamese decimal comma
    }

    private func stat(_ title: String, _ p: UsageSummary.Period, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.inkSoft)
            Text("~" + Self.short(p.tokens, vi: vi)).font(Buddy.display(26, .heavy)).foregroundStyle(tint)
                .accessibilityLabel(t("About \(p.tokens) tokens", "Khoảng \(p.tokens) token"))
            Text(t("tokens · \(p.calls) AI \(p.calls == 1 ? "call" : "calls")", "token · \(p.calls) lần gọi AI"))
                .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.25), lineWidth: 1))
    }

    private func instantRow(_ s: UsageSummary) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.fill").foregroundStyle(Buddy.sun)
            Text(t("\(s.week.instant) instant commands this week used no AI at all",
                   "\(s.week.instant) lệnh tuần này chạy tức thì, không cần AI"))
                .font(Buddy.text(12.5, .medium)).foregroundStyle(Buddy.ink)
            Spacer(minLength: 0)
            if s.week.images > 0 {
                Label(t("\(s.week.images) screenshots", "\(s.week.images) ảnh"), systemImage: "photo")
                    .font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.inkSoft)
                    .help(t("Screenshots sent this week", "Ảnh chụp màn hình đã gửi tuần này"))
            }
        }
    }

    static let colors: [String: Color] = [
        // Teal, not coral: coral stays reserved for warnings.
        "tools": Buddy.accent, "images": Buddy.adaptive(0x0D9488, 0x5EEAD4), "history": Buddy.lilac, "system": Buddy.inkSoft,
        "tool_results": Buddy.sun, "memory": Buddy.mint, "this_turn": Buddy.blush,
    ]

    private func name(_ part: String) -> String {
        switch part {
        case "tools": return t("Tool list", "Danh sách công cụ")
        case "images": return t("Screenshots", "Ảnh màn hình")
        case "history": return t("Earlier chat", "Tin nhắn cũ")
        case "system": return t("Instructions", "Hướng dẫn")
        case "tool_results": return t("Tool results", "Kết quả công cụ")
        case "memory": return t("Memories", "Trí nhớ")
        default: return t("Your messages", "Tin nhắn của bạn")
        }
    }

    private func partsBar(_ parts: [UsageSummary.Part]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("Where tokens go this week", "Token tuần này đi đâu?")).font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.inkSoft)
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.part) { p in
                        Capsule().fill(Self.colors[p.part] ?? Buddy.inkFaint)
                            .frame(width: max(4, (geo.size.width - CGFloat(parts.count * 2)) * CGFloat(p.share)))
                    }
                }
            }
            .frame(height: 12)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(parts, id: \.part) { p in
                    HStack(spacing: 5) {
                        Circle().fill(Self.colors[p.part] ?? Buddy.inkFaint).frame(width: 8, height: 8)
                        Text("\(name(p.part)) \(Int((p.share * 100).rounded()))%").font(Buddy.text(11.5)).foregroundStyle(Buddy.ink)
                            .lineLimit(1).fixedSize()
                    }
                }
            }
        }
    }

    private func tip(_ key: String) -> String {
        switch key {
        case "images": return t("Screenshots cost the most. BroBuddy reads the screen as text first and sends at most one small picture.",
                                "Ảnh màn hình tốn nhiều token nhất. BroBuddy đọc màn hình dạng chữ trước và chỉ gửi tối đa một ảnh nhỏ.")
        case "tools": return t("The tool list costs the most. Simple questions already get a short list.",
                               "Danh sách công cụ tốn nhiều token nhất. Câu hỏi đơn giản chỉ được gửi kèm danh sách rút gọn.")
        case "history": return t("Long chats cost the most. Start a new chat for a new topic.",
                                 "Cuộc trò chuyện dài tốn nhiều token nhất. Hãy mở cuộc trò chuyện mới cho chủ đề mới.")
        case "tool_results": return t("Big tool results cost the most. Ask for one file or one page at a time.",
                                      "Kết quả công cụ lớn tốn nhiều token nhất. Hãy hỏi từng tệp hoặc từng trang một.")
        case "memory": return t("Saved memories cost the most. Remove ones you don't need in Memory.",
                                "Trí nhớ đã lưu tốn nhiều token nhất. Hãy xóa những điều không cần trong mục Trí nhớ.")
        default: return t("Try instant commands like \u{201C}open Safari\u{201D}, \u{201C}volume 30\u{201D} or \u{201C}set a timer for 5 minutes\u{201D}: they use no AI.",
                          "Thử lệnh tức thì như \u{201C}mở Safari\u{201D}, \u{201C}âm lượng 30\u{201D} hay \u{201C}hẹn giờ 5 phút\u{201D}: không tốn AI.")
        }
    }

    private func tipRow(_ key: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb.fill").foregroundStyle(Buddy.sun)
            Text(tip(key)).font(Buddy.text(12.5)).foregroundStyle(Buddy.ink).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Buddy.sun.opacity(0.12)))
    }
}

#if DEBUG
/// `--render-snapshots DIR usage`: the Usage card, light/dark, EN/VI. Never connects.
@MainActor
enum UsageSnapshotScenes {
    static let sample = UsageSummary(
        today: .init(calls: 14, instant: 6, inputTokens: 61_200, outputTokens: 2_300, tokens: 63_500, images: 2),
        week: .init(calls: 88, instant: 31, inputTokens: 402_000, outputTokens: 14_900, tokens: 416_900, images: 9),
        parts: [.init(part: "tools", tokens: 160_000, share: 0.40), .init(part: "system", tokens: 96_000, share: 0.24),
                .init(part: "images", tokens: 60_000, share: 0.15), .init(part: "history", tokens: 48_000, share: 0.12),
                .init(part: "tool_results", tokens: 36_000, share: 0.09)],
        tip: "tools", estimated: true)

    static func all() -> [(String, Bool, CGSize, () -> Void, AnyView)] {
        var scenes: [(String, Bool, CGSize, () -> Void, AnyView)] = []
        for dark in [false, true] {
            for vi in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                scenes.append(("usage-card-\(tag)", dark, CGSize(width: 560, height: 470),
                               { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") },
                               AnyView(ZStack(alignment: .top) {
                                   BuddySkyBackground()
                                   SettingsCard(title: vi ? "Mức dùng AI" : "Usage", icon: "gauge.with.needle.fill") {
                                       UsageCard(settings: ServerConnectionSettings(port: 9), vi: vi, preview: sample)
                                   }
                                   .padding(20)
                               })))
            }
        }
        return scenes
    }
}
#endif
#endif
