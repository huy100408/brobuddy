#if os(macOS)
import Foundation

/// Plain-words labels for what the Shield reports. The raw tool name stays available
/// for a tooltip, but it is never the headline.
enum ShieldText {
    /// Server reasons are English sentences with run details. In Vietnamese, show a fixed
    /// translation of the two escalation reasons the shield writes (security/shield.py), else a
    /// generic line; the original stays available as a tooltip.
    static func reason(_ raw: String, vi: Bool) -> String {
        guard vi else { return raw }
        if raw.hasPrefix("Sensitive data was read earlier") {
            return "Dữ liệu nhạy cảm đã được đọc trước đó trong lượt này. Gửi dữ liệu ra ngoài có thể làm lộ, nên cần được duyệt."
        }
        if raw.hasPrefix("Untrusted content entered") {
            return "Nội dung không đáng tin đã đi vào lượt này. Thao tác này có thể gửi dữ liệu ra ngoài, nên cần được duyệt."
        }
        return "BroBuddy tạm dừng thao tác này để chờ duyệt."
    }

    enum Severity: String, CaseIterable {
        case low, medium, high

        init(_ raw: String) {
            switch raw.uppercased() {
            case "CRITICAL": self = .high
            case "DANGEROUS": self = .medium
            default: self = .low
            }
        }

        func label(vi: Bool) -> String {
            switch self {
            case .low: return Phase4.tr(vi, "Low", "Thấp")
            case .medium: return Phase4.tr(vi, "Medium", "Trung bình")
            case .high: return Phase4.tr(vi, "High", "Cao")
            }
        }
    }

    static func tool(_ name: String, vi: Bool) -> String {
        func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
        switch name {
        case "send_email": return t("Send an email", "Gửi email")
        case "write_file", "edit_file": return t("Save a file", "Lưu một tệp")
        case "delete_file", "move_file_to_trash": return t("Delete a file", "Xóa một tệp")
        case "read_file": return t("Read a file", "Đọc một tệp")
        case "execute_shell", "run_terminal_command", "run_background_task":
            return t("Run a command", "Chạy một lệnh")
        case "run_applescript": return t("Run a script", "Chạy một kịch bản")
        case "open_url", "open_browser_tab": return t("Open a web page", "Mở một trang web")
        case "mouse_click", "mouse_drag": return t("Click on screen", "Bấm trên màn hình")
        case "type_text", "press_key": return t("Type on the keyboard", "Gõ bàn phím")
        case "quit_application", "open_application", "activate_application":
            return t("Control an app", "Điều khiển một ứng dụng")
        case "install_pack": return t("Install a pack", "Cài một gói")
        case "composio_execute": return t("Use a connected app", "Dùng ứng dụng đã kết nối")
        default:
            let words = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { return t("An action", "Một thao tác") }
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }
}

enum FeatureTime {
    /// "5 minutes ago", measured from `now` so a screenshot clock stays consistent.
    static func relative(_ seconds: Double, vi: Bool, now: Date = Date()) -> String {
        guard seconds > 0 else { return Phase4.tr(vi, "never", "chưa bao giờ") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: vi ? "vi_VN" : "en_US")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: Date(timeIntervalSince1970: seconds), relativeTo: now)
    }
}
#endif
