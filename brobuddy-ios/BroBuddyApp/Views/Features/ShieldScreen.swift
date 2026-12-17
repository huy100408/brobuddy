#if os(macOS)
import SwiftUI

struct ShieldScreen: View {
    let c: FeatureContext
    @Environment(\.featureStill) private var still
    let revision: Int
    @State var stats: ShieldStats?
    @State var settings: AmbientSettings?
    @State private var statsError = ""
    @State private var settingsError = ""
    @State private var saving = false
    @State private var refreshing = false
    @State private var hook = false

    @Environment(\.featureNow) private var clock

    var body: some View {
        FeaturePage { compact in
            FeatureHero(eyebrow: c.t("Shield", "Lá chắn"), title: c.t("Prompt-injection shield", "Lá chắn chống chèn lệnh"),
                        detail: c.t("Web pages and files can hide sneaky instructions. BroBuddy gives anything risky a second look before it acts.",
                                    "Trang web và tệp có thể giấu lệnh lén. BroBuddy sẽ xem kỹ thêm một lần trước khi làm bất cứ việc rủi ro nào."),
                        pose: .normal, prop: "checkmark.shield.fill",
                        trailing: AnyView(FeatureReload(context: c) { Task { await refresh() } }.disabled(saving || refreshing)))
            banner(compact)
            FeatureColumns(compact: compact, first: 0.54) {
                timeline
                helpers
            }
        }
        .task(id: revision) { if !still { await loadStats() } }
        .task { if !still { await loadSettings() } }
        .sheet(isPresented: $hook) {
            VStack(alignment: .leading, spacing: 16) {
                Text(c.t("Terminal setup", "Thiết lập Terminal")).font(Buddy.display(22))
                Text(c.t("Replace CHECKOUT with your BroBuddy folder. Paste into a private terminal for this session only. BroBuddy never edits your shell files.",
                         "Thay CHECKOUT bằng thư mục BroBuddy rồi dán vào cửa sổ Terminal riêng. Chỉ có hiệu lực trong phiên này. BroBuddy không sửa tệp cấu hình shell.")).featureNote()
                Text(verbatim: AmbientHookInstructions.snippet).font(Buddy.mono(12)).textSelection(.enabled)
                Button(c.t("Done", "Xong")) { hook = false }.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width: 580)
        }
    }

    /// Sky-tinted summary strip: the count, plus words that say what it counts.
    private func banner(_ compact: Bool) -> some View {
        HStack(spacing: 18) {
            BuddyIconBadge(icon: "checkmark.shield.fill", tint: Buddy.accent, size: compact ? 46 : 58)
            if let stats {
                let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 20))
                layout {
                    Text(String(stats.blockedInjections)).font(Buddy.display(compact ? 44 : 56))
                        .foregroundStyle(Buddy.accentInk).monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.t("Blocked or held for review", "Đã chặn hoặc tạm dừng để duyệt")).font(Buddy.display(18))
                        Text(c.t("This includes extra checks, not just confirmed attacks.",
                                 "Tính cả các lần kiểm tra thêm, không chỉ những vụ tấn công đã xác nhận.")).featureNote()
                    }
                }.accessibilityElement(children: .combine)
            } else if statsError.isEmpty { Text(c.loading).featureNote() }
            else { Text(verbatim: statsError).featureNote() }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).fill(Buddy.accentSoft))
        .overlay(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).strokeBorder(Buddy.accent.opacity(0.22), lineWidth: 1))
    }

    private func severityChip(_ raw: String) -> some View {
        let level = ShieldText.Severity(raw)
        let (icon, tint): (String, Color) = {
            switch level {
            case .low: return ("info.circle.fill", Buddy.accent)
            case .medium: return ("exclamationmark.circle.fill", Buddy.sun)
            case .high: return ("exclamationmark.triangle.fill", Buddy.coral)
            }
        }()
        return FeatureChip(label: level.label(vi: c.vi), icon: icon, tint: tint)
            .accessibilityLabel(c.t("Severity: ", "Mức độ: ") + level.label(vi: c.vi))
    }

    private var timeline: some View {
        FeaturePanel(title: c.t("Recent checks", "Lần kiểm tra gần đây"), icon: "clock.arrow.circlepath", spacing: 12) {
            if !statsError.isEmpty && stats != nil { FeatureNotice(message: statsError, pose: .sad) }
            if let stats {
                if stats.lastEvents.isEmpty {
                    FeatureNotice(message: c.t("All quiet. If Shield pauses an action, you’ll see why here.",
                                               "Chưa có cảnh báo. Nếu Lá chắn dừng thao tác, lý do sẽ hiện ở đây."))
                }
                ForEach(Array(stats.lastEvents.enumerated()), id: \.offset) { index, event in
                    HStack(alignment: .top, spacing: 12) {
                        BuddyIconBadge(icon: toolIcon(event.tool), tint: Buddy.accent, size: 34)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Text(verbatim: ShieldText.tool(event.tool, vi: c.vi)).font(Buddy.display(15, .bold)).help(event.tool)
                                severityChip(event.severity)
                            }
                            Text(verbatim: ShieldText.reason(event.reason, vi: c.vi)).featureNote().help(event.reason)
                            if event.ts > 0 {
                                Text(verbatim: when(event.ts)).font(Buddy.mono(11)).foregroundStyle(Buddy.inkSoft)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
                    if index + 1 < stats.lastEvents.count { Divider() }
                }
                Spacer(minLength: 0)
            } else if statsError.isEmpty { FeatureNotice(message: c.loading, pose: .working) }
            else { FeatureNotice(message: c.t("Refresh to retry.", "Làm mới để thử lại."), pose: .sad) }
        }
    }

    private func toolIcon(_ tool: String) -> String {
        switch tool {
        case "send_email": return "envelope.fill"
        case "write_file", "edit_file": return "doc.badge.plus"
        case "delete_file", "move_file_to_trash": return "trash"
        case "execute_shell", "run_terminal_command", "run_background_task": return "terminal.fill"
        case "open_url", "open_browser_tab": return "safari"
        default: return "exclamationmark.shield"
        }
    }

    /// "Today, 10:21" / "Yesterday, 16:12" / "Dec 9, 14:40", against the screen's own clock.
    private func when(_ seconds: Double) -> String {
        let date = Date(timeIntervalSince1970: seconds), now = clock ?? Date()
        var calendar = Calendar.current
        calendar.locale = c.locale
        let time = date.formatted(.dateTime.hour().minute().locale(c.locale))
        if calendar.isDate(date, inSameDayAs: now) { return c.t("Today, ", "Hôm nay, ") + time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return c.t("Yesterday, ", "Hôm qua, ") + time
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(c.locale))
    }

    private var helpers: some View {
        FeaturePanel(title: c.t("Helpful nudges", "Gợi ý nhỏ"), icon: "bubble.left.and.exclamationmark.bubble.right", spacing: 12) {
            if !settingsError.isEmpty { FeatureNotice(message: settingsError, pose: .sad) }
            if let settings {
                ForEach(AmbientSwitch.allCases, id: \.self) { field in
                    let copy = labels(field)
                    Toggle(isOn: Binding(get: { field.value(in: settings) }, set: { apply(field.update($0)) })) {
                        HStack(spacing: 11) {
                            BuddyIconBadge(icon: copy.icon, tint: Buddy.accent, size: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(copy.title).font(Buddy.display(15, .bold))
                                Text(copy.note).featureNote()
                            }
                        }
                    }
                    .toggleStyle(FeatureSwitch()).accessibilityLabel(copy.title).accessibilityHint(copy.note)
                    .disabled(refreshing || saving || (field != .enabled && !settings.enabled))
                    if field == .enabled { Divider() }
                }
                Button(c.t("How to connect Terminal", "Cách kết nối Terminal")) { hook = true }
                    .buttonStyle(.plain).foregroundStyle(Buddy.accentInk).font(Buddy.text(13, .bold))
                Spacer(minLength: 0)
                Divider()
                Label(c.t("Nudges are only offers. Nothing opens or runs until you choose.", "Gợi ý chỉ là đề nghị. Không có gì mở hay chạy cho đến khi bạn chọn."),
                      systemImage: "hand.raised").featureNote()
            } else if settingsError.isEmpty { FeatureNotice(message: c.loading, pose: .working) }
        }
    }

    private func labels(_ field: AmbientSwitch) -> (icon: String, title: String, note: String) {
        switch field {
        case .enabled: return ("lightbulb.fill", c.t("Offer help", "Đưa ra gợi ý"),
            c.t("No files open or actions run until you choose a suggestion.", "Chỉ mở tệp hoặc chạy khi bạn chọn gợi ý."))
        case .screenshot: return ("camera.viewfinder", c.t("Screenshots", "Ảnh chụp màn hình"),
            c.t("Watch for new screenshot files.", "Theo dõi ảnh chụp màn hình mới."))
        case .downloads: return ("arrow.down.circle", c.t("Downloads", "Tệp tải về"),
            c.t("Offer a summary of a new download.", "Gợi ý tóm tắt tệp vừa tải."))
        case .terminal: return ("terminal", c.t("Terminal errors", "Lỗi Terminal"),
            c.t("Requires a hook that reports shortened, redacted commands.", "Cần cài hook để gửi lệnh lỗi đã rút gọn và che thông tin nhạy cảm."))
        }
    }

    private func apply(_ update: AmbientUpdate) {
        guard !saving, !refreshing else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do { settings = try await c.api.updateAmbient(update, using: c.settings); settingsError = "" }
            catch { settingsError = c.message(error) }
        }
    }

    private func refresh() async {
        refreshing = true
        defer { refreshing = false }
        async let security: Void = loadStats()
        await loadSettings()
        await security
    }

    private func loadStats() async {
        do {
            let result = try await c.api.getShield(using: c.settings)
            guard !Task.isCancelled else { return }
            stats = result; statsError = ""
        } catch { if !Task.isCancelled { statsError = c.message(error) } }
    }

    private func loadSettings() async {
        do { settings = try await c.api.getAmbient(using: c.settings); settingsError = "" }
        catch { if !Task.isCancelled { settingsError = c.message(error) } }
    }
}
#endif
