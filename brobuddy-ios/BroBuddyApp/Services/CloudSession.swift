import Foundation
import CryptoKit
import Security
#if os(iOS)
import AuthenticationServices
#endif

/// Failure from the BroBuddy account service. `signedOut` means the saved session is gone.
struct CloudAuthError: LocalizedError {
    let message: String
    var signedOut = false
    var errorDescription: String? { message }
}

/// Direct Supabase sign-in for the phone, so it works with no computer.
/// Google OAuth with PKCE, tokens in the Keychain, refresh when expired.
/// The publishable key below is the public client key (the same one the local server ships);
/// it grants nothing without a signed-in user.
@MainActor
final class CloudSession {
    static let shared = CloudSession()

    nonisolated static let projectURL = "https://okltmpxuhjkdfudnoiis.supabase.co"
    nonisolated static let publishableKey = "sb_publishable_092FdlsfnmdUpdKMlalydQ_kfIjr4U8"
    nonisolated static let callbackScheme = "jarvis"
    nonisolated static let callbackURL = "jarvis://auth-callback"

    private struct Stored: Codable {
        var access: String
        var refresh: String
        var expiresAt: Double
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String
        let expiresIn: Double?
        let expiresAt: Double?
    }

    private struct AccountPayload: Decodable {
        let id: String
        let email: String?
        let name: String?
        let avatarUrl: String?
        let quotaRemaining: Int?
        let cloudRemaining: Int?
    }

    private let session: URLSession
    private let defaults: UserDefaults
    private var stored: Stored?
    private var refreshTask: Task<String, Error>?
    private var sessionGeneration = UUID()
    private let saveCredentials: (Data) -> Bool
    private let deleteCredentials: () -> Void
    private let keychainService = "com.jarvis.cloud-session"
    private let keychainAccount = "supabase"
    private let accountCacheKey = "jarvis.cloud.account.v1"

    init(session: URLSession = .shared, defaults: UserDefaults = .standard, loadCredentials: (() -> Data?)? = nil,
         saveCredentials: ((Data) -> Bool)? = nil, deleteCredentials: (() -> Void)? = nil) {
        self.session = session
        self.defaults = defaults
        let service = keychainService, account = keychainAccount
        self.saveCredentials = saveCredentials ?? { Self.saveStored($0, service: service, account: account) }
        self.deleteCredentials = deleteCredentials ?? { Self.deleteStored(service: service, account: account) }
        if let loadCredentials {
            self.stored = loadCredentials().flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        } else {
            self.stored = Self.loadStored(service: service, account: account)
        }
        defaults.set(accountID, forKey: "jarvis.cloud.activeAccountID")
    }

    var isSignedIn: Bool { stored != nil }

    /// Used only to scope local sync state, never as proof of authorization (the server verifies JWTs).
    var accountID: String? { stored.flatMap { Self.subject($0.access) } }

    private static func claims(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func subject(_ jwt: String) -> String? {
        guard let sub = claims(jwt)?["sub"] as? String, !sub.isEmpty else { return nil }
        return sub
    }

    /// True when the account was created with Sign in with Apple (Supabase puts the first provider in
    /// the token's app_metadata) or the user last signed in with Apple on this phone.
    /// Not secret: it only decides whether deletion asks Apple to confirm. The server re-checks.
    var isAppleAccount: Bool {
        guard let stored else { return false }
        if defaults.string(forKey: Self.signInProviderKey) == "apple" { return true }
        let meta = Self.claims(stored.access)?["app_metadata"] as? [String: Any]
        return (meta?["provider"] as? String) == "apple"
    }

    nonisolated static let signInProviderKey = "jarvis.cloud.signInProvider"

    private func checkSession(_ generation: UUID) throws {
        guard generation == sessionGeneration, stored != nil else { throw CancellationError() }
    }

    /// Last account seen, so the app can open offline.
    var cachedAccount: AccountUser? {
        guard let data = defaults.data(forKey: accountCacheKey) else { return nil }
        return try? JSONDecoder().decode(AccountUser.self, from: data)
    }

    // MARK: - Sign in (iOS)

    #if os(iOS)
    func signIn() async throws -> AccountUser {
        let signingInGeneration = sessionGeneration
        let verifier = Self.randomVerifier()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var comps = URLComponents(string: Self.projectURL + "/auth/v1/authorize")!
        comps.queryItems = [
            URLQueryItem(name: "provider", value: "google"),
            URLQueryItem(name: "redirect_to", value: Self.callbackURL),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "s256")
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        let callback = try await SystemAuthSheet.run(url: url, scheme: Self.callbackScheme)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            let reason = items.first { $0.name == "error_description" }?.value
            throw CloudAuthError(message: reason ?? "Google sign-in did not finish. Please try again.")
        }
        let data = try await post(path: "/auth/v1/token?grant_type=pkce",
                                  body: ["auth_code": code, "code_verifier": verifier], bearer: nil)
        return try await finishSignIn(data, startedIn: signingInGeneration, provider: "google")
    }
    #endif

    // MARK: - Sign in with Apple

    /// A fresh nonce: Apple gets the SHA-256 hex in the request, Supabase the raw value,
    /// so a stolen identity token cannot be replayed into another session.
    nonisolated static func appleNonce() -> (raw: String, hashed: String) {
        let raw = randomVerifier()
        let hashed = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        return (raw, hashed)
    }

    /// Exchanges the identity token from the system Sign in with Apple sheet for a session.
    func signInWithApple(identityToken: String, rawNonce: String) async throws -> AccountUser {
        let signingInGeneration = sessionGeneration
        let data = try await post(path: "/auth/v1/token?grant_type=id_token",
                                  body: ["provider": "apple", "id_token": identityToken, "nonce": rawNonce],
                                  bearer: nil)
        return try await finishSignIn(data, startedIn: signingInGeneration, provider: "apple")
    }

    private func finishSignIn(_ data: Data, startedIn generation: UUID, provider: String) async throws -> AccountUser {
        guard generation == sessionGeneration else { throw CancellationError() }
        let new = try decodeTokens(data)
        if let old = accountID, old != Self.subject(new.access) {
            PhoneVoiceService.resetLocal()
            FishKeySync.accountChanged()
        }
        sessionGeneration = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        try store(new)
        defaults.set(provider, forKey: Self.signInProviderKey)
        return try await account()
    }

    // MARK: - Delete account

    /// Permanently deletes the signed-in account and everything stored with it on the
    /// server (profile, synced chats, saved keys), then forgets it on this device.
    /// On failure the session is kept, so the user is never told it is gone when it is not.
    func deleteAccount() async throws {
        _ = try await rpcData("delete_my_account", body: [:])
        PhoneVoiceService.resetLocal()
        FishKeySync.accountChanged()
        clear(userInitiated: true)
    }

    /// Asks the apple-revoke Edge Function to exchange a fresh Apple authorization code and revoke the
    /// user's Apple tokens. Never throws and never carries the code anywhere but the request body.
    func revoke(authorizationCode: String) async -> AppleRevokeOutcome {
        guard let token = try? await accessToken(),
              let url = URL(string: Self.projectURL + "/functions/v1/apple-revoke") else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["authorization_code": authorizationCode])
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        return Self.revokeOutcome(status: http.statusCode, body: data)
    }

    /// 404 means the function is not deployed, 501 that it has no Apple key yet.
    nonisolated static func revokeOutcome(status: Int, body: Data) -> AppleRevokeOutcome {
        if status == 404 || status == 501 { return .notConfigured }
        guard (200..<300).contains(status),
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object["revoked"] as? Bool == true else { return .failed }
        return .revoked
    }

    // MARK: - Tokens

    /// A valid access token, refreshing first when it is about to expire.
    func accessToken() async throws -> String {
        guard let current = stored else {
            throw CloudAuthError(message: "Sign in first.", signedOut: true)
        }
        if current.expiresAt - 60 > Date().timeIntervalSince1970 { return current.access }
        if let running = refreshTask { return try await running.value }
        let generation = sessionGeneration
        let refresh = current.refresh
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.refreshTokens(using: refresh)
        }
        refreshTask = task
        defer { if generation == sessionGeneration { refreshTask = nil } }
        let token = try await task.value
        try checkSession(generation)
        return token
    }

    private func refreshTokens(using refresh: String) async throws -> String {
        let generation = sessionGeneration
        do {
            let data = try await post(path: "/auth/v1/token?grant_type=refresh_token",
                                      body: ["refresh_token": refresh], bearer: nil)
            try checkSession(generation)
            let tokens = try decodeTokens(data)
            try store(tokens)
            return tokens.access
        } catch let error as CloudAuthError where error.signedOut {
            try checkSession(generation)
            clear()
            throw CloudAuthError(message: "Your session ended. Sign in again.", signedOut: true)
        }
    }

    func signOut() async {
        let current = stored
        clear(userInitiated: true) // Invalidate in-flight requests before awaiting the network.
        if let current {
            _ = try? await post(path: "/auth/v1/logout?scope=local", body: [:], bearer: current.access)
        }
    }

    /// Posted when the saved session is dropped (revoked, banned, refresh failed).
    nonisolated static let signedOutNotification = Notification.Name("jarvis.cloud.signedOut")

    /// userInfo key on signedOutNotification: true when the user tapped Sign out (no error to show).
    nonisolated static let userInitiatedKey = "userInitiated"

    private func clear(userInitiated: Bool = false) {
        sessionGeneration = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        stored = nil
        defaults.removeObject(forKey: "jarvis.cloud.activeAccountID")
        defaults.removeObject(forKey: Self.signInProviderKey)
        deleteCredentials()
        defaults.removeObject(forKey: accountCacheKey)
        NotificationCenter.default.post(name: Self.signedOutNotification, object: nil,
                                        userInfo: [Self.userInitiatedKey: userInitiated])
    }

    /// The server rejected our token (401). Try one refresh. Returns true when a new token is
    /// ready to retry with; otherwise the session is cleared and the app returns to sign-in.
    func recoverFromUnauthorized(rejected token: String) async -> Bool {
        guard let current = stored else { return false }
        // Another call already refreshed since this token was rejected.
        if current.access != token { return true }
        do {
            _ = try await refreshTokens(using: current.refresh)
            return true
        } catch let error as CloudAuthError where error.signedOut {
            return false   // refreshTokens already cleared
        } catch {
            return false   // offline: keep the session, let the caller report the failure
        }
    }

    /// Drops the session after the server rejected a fresh token too.
    func expire() { clear() }

    // MARK: - Account and RPC

    /// Loads the signed-in account (name, email and remaining messages).
    func account() async throws -> AccountUser {
        let data = try await rpcData("my_account", body: [:])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let p = try? decoder.decode(AccountPayload.self, from: data) else {
            throw CloudAuthError(message: "Account not found. Sign in again.")
        }
        let user = AccountUser(
            id: p.id, email: p.email ?? "", name: p.name ?? "", avatarUrl: p.avatarUrl ?? "",
            quotaRemaining: p.cloudRemaining ?? p.quotaRemaining)
        if let encoded = try? JSONEncoder().encode(user) {
            defaults.set(encoded, forKey: accountCacheKey)
        }
        return user
    }

    /// Calls a database function as the signed-in user and returns the raw JSON.
    func rpcData(_ function: String, body: [String: Any]) async throws -> Data {
        let generation = sessionGeneration
        let token = try await accessToken()
        try checkSession(generation)
        do {
            let data = try await post(path: "/rest/v1/rpc/\(function)", body: body, bearer: token)
            try checkSession(generation)
            return data
        } catch let error as CloudAuthError where error.signedOut {
            try checkSession(generation)
            guard await recoverFromUnauthorized(rejected: token) else { throw error }
            try checkSession(generation)
            let fresh = try await accessToken()
            try checkSession(generation)
            do {
                let data = try await post(path: "/rest/v1/rpc/\(function)", body: body, bearer: fresh)
                try checkSession(generation)
                return data
            } catch let again as CloudAuthError where again.signedOut {
                try checkSession(generation)
                clear()
                throw again
            }
        }
    }

    // MARK: - HTTP

    private func post(path: String, body: [String: Any], bearer: String?) async throws -> Data {
        guard let url = URL(string: Self.projectURL + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(bearer ?? Self.publishableKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            throw CloudAuthError(message: "Can't reach BroBuddy right now. Check your connection.")
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let err = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let dbCode = err["code"] as? String
            var message = "Account service refused the request (HTTP \(http.statusCode))."
            // Database refusals are our own wording; anything else stays generic.
            if dbCode == "42501" {
                message = "Only the BroBuddy owner can do this."
            } else if dbCode == "P0001" || dbCode == "22023", let m = err["message"] as? String, !m.isEmpty {
                message = m
            } else if let m = (err["error_description"] ?? err["msg"]) as? String, !m.isEmpty,
                      path.hasPrefix("/auth/") {
                message = m
            }
            let expired = http.statusCode == 401
                || (path.contains("refresh_token") && [400, 403].contains(http.statusCode))
            throw CloudAuthError(message: message, signedOut: expired)
        }
        return data
    }

    private func decodeTokens(_ data: Data) throws -> Stored {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let t = try? decoder.decode(TokenResponse.self, from: data) else {
            throw CloudAuthError(message: "Sign-in response was not understood. Try again.")
        }
        let expires = t.expiresAt ?? (Date().timeIntervalSince1970 + (t.expiresIn ?? 3600))
        return Stored(access: t.accessToken, refresh: t.refreshToken, expiresAt: expires)
    }

    private func store(_ value: Stored) throws {
        guard let data = try? JSONEncoder().encode(value),
              saveCredentials(data) else {
            throw CloudAuthError(message: "Could not save your session in Keychain. Try signing in again.")
        }
        stored = value
        defaults.set(accountID, forKey: "jarvis.cloud.activeAccountID")
    }

    // MARK: - PKCE helpers

    nonisolated private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<48).map { _ in UInt8.random(in: 0...255) }
        }
        return base64URL(Data(bytes))
    }

    nonisolated private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Keychain

    private static func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func loadStored(service: String, account: String) -> Stored? {
        var q = query(service: service, account: account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data)
    }

    private static func saveStored(_ data: Data, service: String, account: String) -> Bool {
        let q = query(service: service, account: account)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func deleteStored(service: String, account: String) {
        SecItemDelete(query(service: service, account: account) as CFDictionary)
    }
}

extension CloudSession: AppleTokenRevoking {}
