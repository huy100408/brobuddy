import Foundation

/// Parsed result of a `jarvis://pair?host=<ip>&port=<port>&code=<6digits>` URI.
/// Codes are single use and expire after 10 minutes on the server.
public struct PairingURI: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let code: String

    /// Parses a pairing QR. Hosts outside the local network are refused unless the user
    /// confirmed them (`allowUntrustedHost`), so a planted QR cannot send the phone elsewhere.
    public static func parse(_ string: String, allowUntrustedHost: Bool = false) -> PairingURI? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "jarvis",
              url.host?.lowercased() == "pair",
              let components = URLComponents(string: trimmed) else { return nil }
        var host: String?
        var port: Int?
        var code: String?
        for item in components.queryItems ?? [] {
            switch item.name.lowercased() {
            case "host": host = item.value
            case "port": port = item.value.flatMap(Int.init)
            case "code": code = item.value
            default: break
            }
        }
        guard let h = host, !h.isEmpty,
              let p = port, (1...65535).contains(p),
              let c = code, c.count == 6, c.allSatisfy({ $0.isASCII && $0.isNumber }),
              allowUntrustedHost || isTrustedPairingHost(h) else { return nil }
        return PairingURI(host: h, port: p, code: c)
    }

    /// Private and local addresses only: RFC 1918, Tailscale/CGNAT 100.64.0.0/10, loopback,
    /// `*.local` (Bonjour) and `*.ts.net` (Tailscale MagicDNS).
    public static func isTrustedPairingHost(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if h.hasSuffix(".local") || h.hasSuffix(".ts.net") { return true }
        if h == "localhost" || h == "::1" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), value <= 255 else { return false }
            octets.append(value)
        }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }
}

/// Persists the device pairing token + endpoint with a 30-day expiry.
/// On expiry the pairing is auto-cleared and the user must re-pair via QR/code.
public enum PairingStore {
    private static let tokenKey = "com.jarvis.companion.pairing.token"
    private static let hostKey = "com.jarvis.companion.pairing.host"
    private static let portKey = "com.jarvis.companion.pairing.port"
    private static let expiryKey = "com.jarvis.companion.pairing.expires_at"

    /// 30-day pairing lifetime in seconds.
    public static let pairingLifetime: TimeInterval = 30 * 24 * 60 * 60

    public static func save(token: String, host: String, port: Int, expiresAt: Date?) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        KeychainHelper.saveToken(trimmed)
        let defaults = UserDefaults.standard
        defaults.set(host, forKey: hostKey)
        defaults.set(port, forKey: portKey)
        let expiry = expiresAt ?? Date().addingTimeInterval(pairingLifetime)
        defaults.set(expiry.timeIntervalSince1970, forKey: expiryKey)
        defaults.removeObject(forKey: tokenKey)  // older builds kept a plaintext copy here
    }

    /// Applies a saved, still-valid pairing onto in-memory settings. Returns true if applied.
    @discardableResult
    public static func applyIfValid(to settings: inout ServerConnectionSettings) -> Bool {
        #if os(macOS)
        return false  // the Mac hosts pairing and never joins; don't read the Keychain at launch
        #endif
        guard isPairedValid() else { return false }
        let defaults = UserDefaults.standard
        let token = KeychainHelper.loadToken()
        if !token.isEmpty { settings.token = token }
        if let host = defaults.string(forKey: hostKey), !host.isEmpty { settings.host = host }
        let port = defaults.integer(forKey: portKey)
        if (1...65535).contains(port) { settings.port = port }
        return true
    }

    public static func isPairedValid() -> Bool {
        #if os(macOS)
        return false  // the Mac hosts pairing and never joins
        #endif
        guard !KeychainHelper.loadToken().isEmpty else { return false }
        let expiry = UserDefaults.standard.double(forKey: expiryKey)
        guard expiry > 0 else { return false }
        if Date().timeIntervalSince1970 >= expiry {
            clear()
            return false
        }
        return true
    }

    public static func daysRemaining() -> Int {
        let expiry = UserDefaults.standard.double(forKey: expiryKey)
        guard expiry > 0 else { return 0 }
        let remaining = expiry - Date().timeIntervalSince1970
        guard remaining > 0 else { return 0 }
        return Int(ceil(remaining / 86400))
    }

    public static func expiresAt() -> Date? {
        let expiry = UserDefaults.standard.double(forKey: expiryKey)
        guard expiry > 0 else { return nil }
        return Date(timeIntervalSince1970: expiry)
    }

    public static func clear() {
        KeychainHelper.saveToken("")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: tokenKey)
        defaults.removeObject(forKey: hostKey)
        defaults.removeObject(forKey: portKey)
        defaults.removeObject(forKey: expiryKey)
    }
}
