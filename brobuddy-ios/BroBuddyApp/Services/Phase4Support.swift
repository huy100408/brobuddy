import Foundation

/// Shared helpers for the Phase 4 settings (router, macros, ambient, shield, knowledge).
enum Phase4 {
    /// Every user-visible string needs EN + VI; the call site passes `language.isVietnamese`.
    static func tr(_ vi: Bool, _ en: String, _ vn: String) -> String { vi ? vn : en }

    /// Numbers follow the APP language, not the Mac's region: "1,2" in Vietnamese, "1.2" in English.
    static func number(_ value: Double, digits: Int = 0, vi: Bool) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: vi ? "vi_VN" : "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// File sizes in the app language (`binary`: 1024-based, like the "492 MB" voice model).
    static func bytes(_ count: Int64, vi: Bool, binary: Bool = false) -> String {
        let base: Double = binary ? 1024 : 1000
        let units = ["KB", "MB", "GB", "TB"]
        guard Double(count) >= base else { return "\(count) " + (vi ? "byte" : count == 1 ? "byte" : "bytes") }
        var value = Double(count) / base, unit = 0
        while value >= base && unit < units.count - 1 { value /= base; unit += 1 }
        return number(value, digits: value < 10 ? 1 : 0, vi: vi) + " " + units[unit]
    }

    /// Unreserved characters only, so ids like `pack:My macro` can never alter the path or query.
    static func component(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// Plain-word error text. Never echoes request bodies, so a typed key cannot leak through it.
    static func message(_ error: Error, vi: Bool) -> String {
        if let http = error as? AccountRequestError {
            let generic = http.message.hasPrefix("Request failed")
            switch http.statusCode {
            case 401:
                return tr(vi, "BroBuddy did not accept this Mac's token. Reconnect in the Connection tab.",
                          "BroBuddy không chấp nhận mã truy cập của máy này. Hãy kết nối lại trong tab Kết nối.")
            case 403:
                if generic || http.message.lowercased().contains("master") {
                    return tr(vi, "Only the BroBuddy on this Mac can do this. A paired phone cannot.",
                              "Chỉ BroBuddy trên chính máy Mac này làm được việc này, điện thoại đã ghép đôi thì không.")
                }
                return http.message
            case 404, 405:
                if generic || http.message == "Not Found" {
                    return tr(vi, "This needs the latest BroBuddy server.", "Cần máy chủ BroBuddy bản mới nhất.")
                }
                return http.message
            case 409 where generic:
                return tr(vi, "BroBuddy is busy with a task. Try again when it finishes.",
                          "BroBuddy đang bận với một tác vụ. Thử lại khi xong.")
            case 503 where generic:
                return tr(vi, "The BroBuddy server could not save this. Try again.",
                          "Máy chủ BroBuddy chưa lưu được. Thử lại.")
            default:
                return http.message
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut:
                return tr(vi, "BroBuddy took too long to answer.", "BroBuddy trả lời quá lâu.")
            case .cannotConnectToHost, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost:
                return tr(vi, "Cannot reach the BroBuddy server on this Mac.", "Không kết nối được máy chủ BroBuddy trên máy này.")
            default:
                break
            }
        }
        if error is DecodingError {
            return tr(vi, "BroBuddy answered in an unexpected form. The server may need updating.",
                      "BroBuddy trả lời theo dạng không mong đợi. Máy chủ có thể cần cập nhật.")
        }
        return tr(vi, "Something went wrong. Try again.", "Có lỗi xảy ra. Thử lại.")
    }

    /// Keys may travel only over HTTPS, or in plaintext to this computer. Same rule as the provider card.
    static func secretClient(_ client: BroBuddyAPIClient, settings: ServerConnectionSettings) throws -> BroBuddyAPIClient {
        let url = settings.baseHTTPURL
        guard OnboardingKeyDestination.isAllowed(host: url?.host, useTLS: url?.scheme?.lowercased() == "https") else {
            throw AccountRequestError(statusCode: 403, message: "Save keys over HTTPS or on this computer.")
        }
        return LocalServerRedirectBlocker.client
    }
}
