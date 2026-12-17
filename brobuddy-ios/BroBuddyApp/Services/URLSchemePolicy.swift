import Foundation

/// Which URL schemes the HUD may load or hand to the OS.
/// Preview URLs come from agent/tool output, which can carry prompt-injected text, so a
/// `file:`, `ssh:`, `x-apple.systempreferences:` or custom-app link must never open.
public enum URLSchemePolicy {
    /// Embedded previews (WKWebView): web pages only.
    public static let webSchemes: Set<String> = ["http", "https"]

    public static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return webSchemes.contains(scheme) && (url.host?.isEmpty == false)
    }

    /// Hand-off to the system (browser, mail): web pages plus mail links.
    public static func canOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "mailto" { return true }
        return isWeb(url)
    }

    /// Parses untrusted text. Returns nil unless the result is an http(s) URL with a host.
    public static func webURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), isWeb(url) else { return nil }
        return url
    }
}
