import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(macOS)
/// Mac settings: ambient helpers (off by default). One master switch and three sources.
struct AmbientSection: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var apiClient = BroBuddyAPIClient()

    @State private var state: AmbientSettings?
    @State private var busy = false
    @State private var error = ""
    @State private var copied = false

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    private func binding(_ keyPath: WritableKeyPath<AmbientSettings, Bool>, _ field: @escaping (Bool) -> AmbientUpdate) -> Binding<Bool> {
        Binding(get: { state?[keyPath: keyPath] ?? false }, set: { value in Task { await apply(field(value)) } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: binding(\.enabled) { AmbientUpdate(enabled: $0) }) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("Offer help when something new shows up", "Gợi ý giúp khi có thứ mới xuất hiện")).font(.body.weight(.medium))
                    Text(t("Off by default. When on, a small bubble offers actions for a new screenshot, a new download or a failed terminal command. Nothing runs, and no file is opened, until you click an action.",
                           "Mặc định tắt. Khi bật, một bong bóng nhỏ gợi ý hành động cho ảnh chụp màn hình mới, tệp tải xuống mới hoặc lệnh terminal thất bại. Không có gì chạy và không tệp nào được mở cho tới khi bạn bấm một hành động."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .disabled(state == nil || busy)
            .accessibilityIdentifier("ambientToggle")

            Group {
                Toggle(isOn: binding(\.screenshot) { AmbientUpdate(screenshot: $0) }) {
                    explain(t("Screenshots", "Ảnh chụp màn hình"), t("Watches the folder where macOS saves screenshots.", "Theo dõi thư mục macOS lưu ảnh chụp màn hình."))
                }
                Toggle(isOn: binding(\.downloads) { AmbientUpdate(downloads: $0) }) {
                    explain(t("Downloads", "Tệp tải xuống"), t("Watches your Downloads folder for new files.", "Theo dõi thư mục Downloads xem có tệp mới."))
                }
                Toggle(isOn: binding(\.terminal) { AmbientUpdate(terminal: $0) }) {
                    explain(t("Terminal errors", "Lỗi terminal"), t("Needs the optional shell hook below. It reports only a redacted, shortened command that failed.",
                                                                   "Cần đoạn hook shell tùy chọn bên dưới. Chỉ báo lại lệnh đã thất bại, đã che bí mật và rút gọn."))
                }
            }
            .padding(.leading, 18)
            .disabled(state?.enabled != true || busy)

            hookInstructions

            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .padding(.vertical, 4)
        .task { await load() }
    }

    private func explain(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var hookInstructions: some View {
        DisclosureGroup(t("Install the terminal hook yourself", "Tự cài hook cho terminal")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("BroBuddy never edits your .zshrc or .bashrc. Paste this into the terminal you want to watch; it lasts for that session only. Replace CHECKOUT with the folder where BroBuddy lives. Open a new terminal to remove it. Do not use it on a shared shell.",
                       "BroBuddy không bao giờ sửa .zshrc hay .bashrc của bạn. Dán đoạn này vào terminal bạn muốn theo dõi; chỉ có hiệu lực trong phiên đó. Thay CHECKOUT bằng thư mục chứa BroBuddy. Mở terminal mới để gỡ. Đừng dùng trên shell dùng chung."))
                    .font(.caption).foregroundStyle(.secondary)
                Text(verbatim: AmbientHookInstructions.snippet)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AmbientHookInstructions.snippet, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? t("Copied", "Đã chép") : t("Copy", "Chép"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            }
            .padding(.top, 4)
        }
    }

    private func load() async {
        do { state = try await apiClient.getAmbient(using: settings); error = "" }
        catch { self.error = Phase4.message(error, vi: vi) }
    }

    private func apply(_ update: AmbientUpdate) async {
        busy = true; defer { busy = false }
        do { state = try await apiClient.updateAmbient(update, using: settings); error = "" }
        catch { self.error = Phase4.message(error, vi: vi) }
    }
}
#endif

/// Mac + iPhone (read-only): how many times BroBuddy stopped to ask because content might be giving it orders.
struct ShieldSection: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var apiClient = BroBuddyAPIClient()

    @State private var stats: ShieldStats?
    @State private var busy = false
    @State private var error = ""

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("Blocked injections", "Lệnh chèn đã chặn")).font(.body.weight(.medium))
                Spacer()
                Text(verbatim: stats.map { String($0.blockedInjections) } ?? "-")
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .accessibilityLabel(t("Blocked injections", "Lệnh chèn đã chặn") + ": " + (stats.map { String($0.blockedInjections) } ?? "-"))
                Button { Task { await load() } } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                    .buttonStyle(.borderless).disabled(busy)
                    .accessibilityLabel(t("Refresh blocked injections", "Làm mới số lệnh chèn đã chặn"))
            }
            Text(t("Web pages, files and screens can contain hidden text that tries to give BroBuddy orders. When that content is in play, BroBuddy pauses and asks you before anything risky. This counts those pauses; it is not proof that each one was an attack.",
                   "Trang web, tệp và màn hình có thể chứa văn bản ẩn cố ra lệnh cho BroBuddy. Khi nội dung như vậy xuất hiện, BroBuddy dừng và hỏi bạn trước mọi việc rủi ro. Số này đếm các lần dừng đó, không có nghĩa lần nào cũng là một cuộc tấn công."))
                .font(.subheadline).foregroundStyle(.secondary)

            if let stats, stats.lastEvents.isEmpty {
                Text(t("Nothing blocked recently.", "Gần đây chưa chặn gì.")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(stats?.lastEvents ?? []) { event in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "\(event.tool) · \(event.severity)").font(.callout.weight(.medium))
                    Text(verbatim: event.reason).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: Date(timeIntervalSince1970: event.ts).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .padding(.vertical, 4)
        .task { await load() }
    }

    private func load() async {
        busy = true; defer { busy = false }
        do { stats = try await apiClient.getShield(using: settings); error = "" }
        catch { self.error = Phase4.message(error, vi: vi) }
    }
}
