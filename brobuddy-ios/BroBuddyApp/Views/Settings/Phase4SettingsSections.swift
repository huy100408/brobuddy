import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Settings sections for the Phase 4 backends. Hosted by `SettingsView` (Intelligence / Connection tabs).
/// Everything here talks to master-token routes, so a paired phone sees plain "Mac only" errors.
struct Phase4IntelligenceSections: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var onOpenKnowledge: (() -> Void)?

    @State private var showKnowledge = false

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        #if os(macOS)
        // Desktop: porcelain cards instead of grouped-form sections.
        SettingsCard(title: t("Macros & packs", "Macro & Gói"), icon: "record.circle") { MacrosPacksSection(settings: settings, vi: vi) }
        SettingsCard(title: t("Ambient helpers", "Trợ giúp ngầm"), icon: "lightbulb.fill") { AmbientSection(settings: settings, vi: vi) }
        SettingsCard(title: t("Security shield", "Lá chắn bảo mật"), icon: "checkmark.shield.fill") { ShieldSection(settings: settings, vi: vi) }
        SettingsCard(title: t("Knowledge", "Tri thức"), icon: "point.3.connected.trianglepath.dotted") { knowledgeBody }
        #else
        Section(t("Security shield", "Lá chắn bảo mật")) { ShieldSection(settings: settings, vi: vi) }
        Section(t("Knowledge", "Tri thức")) { knowledgeBody }
        #endif
    }

    private var knowledgeBody: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("A map of the files BroBuddy has read or opened for you and which ones were used together. It keeps names and dates only, never file contents.",
                       "Bản đồ các tệp BroBuddy đã đọc hoặc mở giúp bạn và những tệp được dùng cùng nhau. Chỉ lưu tên và ngày, không lưu nội dung tệp."))
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    if let onOpenKnowledge { onOpenKnowledge() } else { showKnowledge = true }
                } label: {
                    Label(t("Open knowledge map", "Mở bản đồ tri thức"), systemImage: "point.3.connected.trianglepath.dotted")
                }
            }
            .padding(.vertical, 4)
        }
        .sheet(isPresented: $showKnowledge) {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button(t("Close", "Đóng")) { showKnowledge = false }.keyboardShortcut(.cancelAction)
                }
                .padding(10)
                KnowledgeConstellationView(settings: settings, vi: vi)
            }
            #if os(macOS)
            .frame(minWidth: 720, minHeight: 520)
            #endif
        }
    }
}

#if os(macOS)
/// Discord owners. The server has no route for this: `owner_user_ids` lives only in ~/.brobuddy/discord.json.
struct DiscordOwnersGuidance: View {
    let vi: Bool
    @State private var copied = false

    private static let example = #"{"guild_id": 123, "text_channel_id": 456, "voice_channel_id": 789, "owner_user_ids": ["111111111111111111"]}"#
    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("The Discord bot only obeys the Discord users listed as owners. With no owners it takes no commands, and everyone else gets one polite refusal.",
                   "Bot Discord chỉ nghe lời những người dùng Discord được liệt kê là chủ sở hữu. Không có chủ sở hữu thì bot không nhận lệnh nào, và người khác chỉ nhận một lời từ chối lịch sự."))
                .font(.subheadline).foregroundStyle(.secondary)
            Text(t("This server version has no setting for it yet, so it cannot be changed from here. Add your Discord user id (a long number, from Developer Mode > Copy User ID) to owner_user_ids in ~/.brobuddy/discord.json, then restart BroBuddy:",
                   "Phiên bản máy chủ này chưa có cài đặt cho việc này nên chưa đổi được ở đây. Hãy thêm mã người dùng Discord của bạn (một dãy số dài, lấy từ Chế độ nhà phát triển > Sao chép ID người dùng) vào owner_user_ids trong ~/.brobuddy/discord.json, rồi khởi động lại BroBuddy:"))
                .font(.subheadline)
            Text(verbatim: Self.example)
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.example, forType: .string)
                copied = true
            } label: {
                Label(copied ? t("Copied", "Đã chép") : t("Copy example", "Chép ví dụ"), systemImage: copied ? "checkmark" : "doc.on.doc")
            }
        }
        .padding(.vertical, 4)
    }
}
#endif
