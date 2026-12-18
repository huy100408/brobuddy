import Foundation
import Security

/// Thread-safe helper for persisting the BroBuddy server token in the system Keychain
/// and storing non-sensitive connection parameters in `UserDefaults`.
public enum KeychainHelper {
    private static let serviceName = "com.jarvis.companion.auth"
    /// Shared with the server's Keychain mirror; kept from before the rename.
    private static let tokenAccount = "jarvis_server_token"
    /// Written by early BroBuddy builds; read once and moved to `tokenAccount`.
    private static let renamedTokenAccount = "brobuddy_server_token"
    private static let settingsKey = "com.jarvis.companion.connection_settings"
    private static let fallbackTokenKey = "com.jarvis.companion.fallback_token"

    /// Tokens shorter than this are old shipped defaults or guessable; they are ignored.
    public static let minimumTokenLength = 24

    public static func isUsableToken(_ token: String) -> Bool {
        token.trimmingCharacters(in: .whitespacesAndNewlines).count >= minimumTokenLength
    }

    /// Saves the token to the Keychain only (never a plaintext fallback). Returns false on failure.
    @discardableResult
    public static func saveToken(_ token: String) -> Bool {
        // Older builds kept a plaintext copy when the Keychain refused; remove it.
        UserDefaults.standard.removeObject(forKey: fallbackTokenKey)
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteItem(account: tokenAccount)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return true }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: tokenAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return nonInteractive { SecItemAdd(addQuery as CFDictionary, nil) } == errSecSuccess
    }

    /// Loads the token from the Keychain. Weak or legacy default tokens count as missing.
    public static func loadToken() -> String {
        if let token = readItem(account: tokenAccount) {
            return isUsableToken(token) ? token : ""
        }
        if let renamed = readItem(account: renamedTokenAccount) {
            deleteItem(account: renamedTokenAccount)
            if isUsableToken(renamed) {
                saveToken(renamed)
                return renamed
            }
        }
        return ""
    }

    /// Tests point this at a temporary folder so the Mac's real server token never leaks into them.
    nonisolated(unsafe) static var homeOverride: String?

    /// The local server's token from `~/.brobuddy/server_token`, else `~/.jarvis/server_token`.
    /// Returns nil when neither holds a usable token. Read-only.
    public static func serverTokenFromFiles(home: String? = nil) -> String? {
        let home = home ?? homeOverride ?? NSHomeDirectory()
        for path in tokenFilePaths(home: home) {
            if let raw = try? String(contentsOfFile: path, encoding: .utf8) {
                let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if isUsableToken(token) { return token }
            }
        }
        return nil
    }

    /// Makes sure `~/.brobuddy/server_token` holds a strong token before the server starts:
    /// keeps a usable one, copies a usable pre-rename one, otherwise writes a new random
    /// token (32 bytes, base64url, file mode 0600). Never replaces a usable token.
    @discardableResult
    public static func ensureServerTokenFile(home: String = NSHomeDirectory()) -> String? {
        let paths = tokenFilePaths(home: home)
        let primary = paths[0]
        if let raw = try? String(contentsOfFile: primary, encoding: .utf8),
           isUsableToken(raw) {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var token = serverTokenFromFiles(home: home)  // the pre-rename file, if usable
        if token == nil {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
            token = Data(bytes).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        guard let value = token else { return nil }
        let fm = FileManager.default
        let directory = (primary as NSString).deletingLastPathComponent
        let temporary = "\(directory)/.server_token.\(UUID().uuidString).tmp"
        do {
            try fm.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            guard fm.createFile(atPath: temporary, contents: Data(value.utf8),
                                attributes: [.posixPermissions: 0o600]) else { return nil }
            guard rename(temporary, primary) == 0 else {
                try? fm.removeItem(atPath: temporary)
                return nil
            }
        } catch {
            return nil
        }
        return value
    }

    static func tokenFilePaths(home: String) -> [String] {
        ["\(home)/.brobuddy/server_token", "\(home)/.jarvis/server_token"]
    }

    private static func readItem(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        guard let data = readData(query) else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func deleteItem(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        _ = nonInteractive { SecItemDelete(query as CFDictionary) }
    }

    /// Every Keychain read in the app goes through here; tests swap it to count reads.
    nonisolated(unsafe) static var copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
        = SecItemCopyMatching

    /// One item's data, or nil. On the Mac this never shows the login-password prompt: each
    /// update re-signs the app, so an old item's ACL stops trusting it and a normal read would
    /// block the calling thread on SecurityAgent. Such an item reads as missing instead.
    static func readData(_ query: [String: Any]) -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = nonInteractive { copyMatching(q as CFDictionary, &result) }
        return status == errSecSuccess ? result as? Data : nil
    }

    #if os(macOS)
    private static let interactionLock = NSLock()
    #endif

    /// Runs a Keychain call with user interaction off on the Mac (kSecUseAuthenticationUISkip
    /// does not stop the legacy file-keychain ACL prompt; this does). No-op on iOS.
    static func nonInteractive(_ call: () -> OSStatus) -> OSStatus {
        #if os(macOS)
        interactionLock.lock()
        defer { interactionLock.unlock() }
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        #endif
        return call()
    }

    /// Persists the complete `ServerConnectionSettings` and stores its token in Keychain.
    public static func saveSettings(_ settings: ServerConnectionSettings) {
        #if os(macOS)
        // The Mac's own server token lives in the server's file; never touch the Keychain for it.
        if !settings.isLocalServer { saveToken(settings.token) }
        #else
        if !(settings.isLocalServer && settings.token == serverTokenFromFiles()) {
            saveToken(settings.token)
        }
        #endif
        var sanitized = settings
        sanitized.token = ""
        if let encoded = try? JSONEncoder().encode(sanitized) {
            UserDefaults.standard.set(encoded, forKey: settingsKey)
        }
    }

    /// Loads `ServerConnectionSettings` with its token: on the Mac the local server's token
    /// file (no Keychain), otherwise the Keychain. Never a built-in default token.
    public static func loadSettings() -> ServerConnectionSettings {
        var settings: ServerConnectionSettings
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(ServerConnectionSettings.self, from: data) {
            settings = decoded
        } else {
            settings = ServerConnectionSettings()
        }
        #if os(macOS)
        // Launch path: the local server's token comes from its file only, never the Keychain.
        if settings.isLocalServer {
            settings.token = serverTokenFromFiles() ?? ""
            return settings
        }
        #endif
        settings.token = loadToken()
        return settings
    }

    /// Alias for `saveSettings(_:)` used by views.
    public static func saveConnectionSettings(_ settings: ServerConnectionSettings) {
        saveSettings(settings)
    }

    /// Alias for `loadSettings()` used by views.
    public static func loadConnectionSettings() -> ServerConnectionSettings {
        loadSettings()
    }
}
