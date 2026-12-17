// iPhone only: the Mac app is fully local and has no account or sign-in.
#if os(iOS)
import Foundation
import AuthenticationServices
import UIKit
import Combine
import Security
import CryptoKit

@MainActor
final class AccountSession: ObservableObject {
    @Published private(set) var user: AccountUser?
    @Published private(set) var token = ""
    @Published private(set) var isBusy = false
    @Published var message = ""
    @Published var localMode: Bool = UserDefaults.standard.bool(forKey: "jarvis.localMode") {
        didSet {
            UserDefaults.standard.set(localMode, forKey: "jarvis.localMode")
        }
    }
    /// Set only when the user taps Continue as Guest. A missing value is not a choice,
    /// so a fresh launch shows Google sign-in instead of skipping into local mode.
    @Published var guestChosen: Bool = UserDefaults.standard.bool(forKey: "jarvis.guestChosen") {
        didSet {
            UserDefaults.standard.set(guestChosen, forKey: "jarvis.guestChosen")
        }
    }
    /// True when the phone itself is signed in to BroBuddy cloud (no computer needed).
    @Published private(set) var cloudSignedIn = CloudSession.shared.isSignedIn
    private let api = BroBuddyAPIClient()
    private var origin = ""
    private var signedOutObserver: NSObjectProtocol?

    init() {
        signedOutObserver = NotificationCenter.default.addObserver(
            forName: CloudSession.signedOutNotification, object: nil, queue: .main
        ) { [weak self] note in
            let userInitiated = (note.userInfo?[CloudSession.userInitiatedKey] as? Bool) ?? false
            Task { @MainActor [weak self] in
                #if DEBUG
                if ScreenshotDemo.scene != nil { return }
                #endif
                guard let self, !CloudSession.shared.isSignedIn else { return }
                self.cloudSignedIn = false
                PhoneVoiceService.resetLocal()
                FishKeySync.accountChanged()
                if self.token.isEmpty { self.user = nil }
                // A Sign out the user chose is not an error; only an expired session is.
                self.message = userInitiated ? "" : "Your session ended. Sign in again."
            }
        }
        #if DEBUG
        if let scene = ScreenshotDemo.scene, scene != ScreenshotDemo.signInScene {
            user = ScreenshotDemo.user
            cloudSignedIn = true
            guestChosen = true
        }
        #endif
    }

    private func keychainQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.jarvis.google-session",
         kSecAttrAccount as String: origin]
    }

    private func saveToken(_ value: String) throws {
        let query = keychainQuery()
        if value.isEmpty { SecItemDelete(query as CFDictionary); return }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
                throw AccountRequestError(statusCode: 0, message: "Could not securely save your session in Keychain. Try signing in again.")
            }
        } else if status != errSecSuccess {
            throw AccountRequestError(statusCode: 0, message: "Keychain is unavailable. Unlock your Mac and try again.")
        }
    }

    func restore(settings: ServerConnectionSettings) async {
        #if DEBUG
        // Screenshot demo: keep the fake signed-in user instead of resetting it.
        if let scene = ScreenshotDemo.scene, scene != ScreenshotDemo.signInScene { return }
        #endif
        let newOrigin = settings.baseHTTPURL?.absoluteString ?? ""
        guard origin != newOrigin else { return }
        origin = newOrigin
        user = nil
        token = ""
        localMode = UserDefaults.standard.bool(forKey: "jarvis.localMode")
        await reloadCloudAccount()
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data, let saved = String(data: data, encoding: .utf8) {
            token = saved
            // A computer that is off must not disturb a phone that works on its own.
            if PairingStore.isPairedValid() { await refresh(settings: settings) }
        }
    }

    /// Loads the cloud account for a phone signed in directly. Falls back to the last
    /// saved account when offline; clears it when the session has ended.
    func reloadCloudAccount() async {
        #if DEBUG
        if ScreenshotDemo.scene != nil { return }
        #endif
        let cloud = CloudSession.shared
        cloudSignedIn = cloud.isSignedIn
        guard cloud.isSignedIn else { return }
        do {
            let profile = try await cloud.account()
            user = profile
            localMode = false
            guestChosen = false
            message = ""
            await FishKeySync.restore(settings: KeychainHelper.loadConnectionSettings())
        } catch let failure as CloudAuthError where failure.signedOut {
            cloudSignedIn = cloud.isSignedIn
            if token.isEmpty { user = nil }
            message = failure.message
        } catch {
            if user == nil, let cached = cloud.cachedAccount { user = cached }
        }
    }

    func refresh(settings: ServerConnectionSettings) async {
        guard !token.isEmpty else {
            await reloadCloudAccount()
            return
        }
        let current = token
        do {
            let profile: AccountUser = try await api.accountRequest("/api/me", token: current, settings: settings)
            guard token == current else { return }
            user = profile
            message = ""
        } catch {
            guard token == current else { return }
            let unauthorized = (error as? AccountRequestError)?.statusCode == 401
            if unauthorized {
                try? saveToken("")
                token = ""
                user = nil
            }
            // A stale or unreachable Mac must not sign out a phone that is signed in on its own.
            if CloudSession.shared.isSignedIn {
                message = ""
                await reloadCloudAccount()
                return
            }
            message = error.localizedDescription
        }
    }

    func signIn(settings: ServerConnectionSettings, open: (URL) -> Void) async {
        // Every iPhone sign-in uses the system sheet; Safari can't reach the Mac's 127.0.0.1 callback.
        guard !isBusy else { return }
        await signInWithSystemSheet(settings: settings)
        return
    }

    @discardableResult
    func syncFromHost(settings: ServerConnectionSettings) async -> Bool {
        do {
            struct PairedSession: Decodable {
                let hasUser: Bool
                let token: String?
                let user: AccountUser?
            }
            let res: PairedSession = try await api.accountRequest("/api/auth/paired_session", settings: settings)
            if res.hasUser, let newToken = res.token, let profile = res.user {
                try saveToken(newToken)
                token = newToken
                user = profile
                localMode = false
                message = ""
                return true
            }
        } catch {
            // Host is unreachable or has not signed in yet
        }
        return false
    }

    /// Sign in directly with Google through Supabase. No computer needed.
    /// Google blocks sign-in inside embedded web views, so this uses the system sheet.
    func signInWithSystemSheet(settings: ServerConnectionSettings) async {
        guard !isBusy else { return }
        isBusy = true
        message = ""
        defer { isBusy = false }
        do {
            let profile = try await CloudSession.shared.signIn()
            cloudSignedIn = true
            user = profile
            localMode = false
            guestChosen = false
            await FishKeySync.restore(settings: KeychainHelper.loadConnectionSettings())
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            message = ""
        } catch {
            message = error.localizedDescription
        }
    }

    /// Finishes Sign in with Apple: the system sheet's identity token becomes a BroBuddy session.
    func signInWithApple(result: Result<ASAuthorization, Error>, rawNonce: String) async {
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { message = "" }
            else { message = "Apple sign-in did not finish. Please try again." }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8) else {
                message = "Apple sign-in did not finish. Please try again."
                return
            }
            guard !isBusy else { return }
            isBusy = true
            message = ""
            defer { isBusy = false }
            do {
                let profile = try await CloudSession.shared.signInWithApple(identityToken: identityToken,
                                                                             rawNonce: rawNonce)
                cloudSignedIn = true
                user = profile
                localMode = false
                guestChosen = false
                await FishKeySync.restore(settings: KeychainHelper.loadConnectionSettings())
            } catch {
                message = error.localizedDescription
            }
        }
    }

    /// True when deleting this account also needs a fresh Sign in with Apple confirmation,
    /// so the delete dialog can say so.
    var deletionNeedsAppleConfirmation: Bool {
        return CloudSession.shared.isSignedIn && CloudSession.shared.isAppleAccount
    }

    private let appleAuthorization: AppleAuthorizationCodeProviding = SystemAppleAuthorization()

    /// Deletes the account for good (server data included). Accounts made with Sign in with Apple
    /// first confirm with Apple and have their Apple tokens revoked (guideline 5.1.1(v)).
    /// Returns false, with a message, when the account was not deleted (the user cancelled the Apple
    /// sheet, or the server did not confirm), in which case the user stays signed in.
    @discardableResult
    func deleteAccount(settings: ServerConnectionSettings) async -> Bool {
        let vi = AccountDeletionText.appIsVietnamese()
        guard CloudSession.shared.isSignedIn else {
            message = "Sign in on this phone first, then delete your account."
            return false
        }
        isBusy = true
        defer { isBusy = false }
        message = ""
        let flow = AccountDeletionFlow(
            usesApple: deletionNeedsAppleConfirmation,
            codeProvider: appleAuthorization,
            revoker: CloudSession.shared,
            deleteAccount: { try await CloudSession.shared.deleteAccount() })
        switch await flow.run() {
        case .cancelled:
            message = AccountDeletionText.cancelled(vi: vi)
            return false
        case .failed(let error):
            message = vi ? AccountDeletionText.notDeleted(reason: error.localizedDescription, vi: true)
                         : "Your account was not deleted: \(error.localizedDescription)"
            return false
        case .deleted:
            break
        }
        message = ""
        cloudSignedIn = false
        try? saveToken("")
        token = ""
        user = nil
        localMode = false
        guestChosen = false
        return true
    }

    func signOut(settings: ServerConnectionSettings) async {
        let oldToken = token
        if !oldToken.isEmpty {
            do {
                struct Result: Decodable { let ok: Bool }
                let _: Result = try await api.accountRequest("/api/auth/logout", method: "POST", token: oldToken, settings: settings)
                message = ""
            } catch {
                message = "Signed out on this device. Server revocation failed; reconnect to revoke the session."
            }
        } else {
            message = ""
        }
        await CloudSession.shared.signOut()
        PhoneVoiceService.resetLocal()
        FishKeySync.accountChanged()
        cloudSignedIn = false
        try? saveToken("")
        token = ""
        user = nil
        localMode = false
        guestChosen = false
    }
}

/// accountRequest converts snake_case, so auth_url arrives as authUrl.
private struct GoogleStartResponse: Decodable {
    let authUrl: String
    let state: String
}

@MainActor
final class SystemAuthSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private static var current: SystemAuthSheet?
    private var session: ASWebAuthenticationSession?

    static func run(url: URL, scheme: String) async throws -> URL {
        let sheet = SystemAuthSheet()
        current = sheet
        defer { current = nil }
        return try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
                if let callback { cont.resume(returning: callback) }
                else { cont.resume(throwing: error ?? URLError(.cancelled)) }
            }
            session.presentationContextProvider = sheet
            session.prefersEphemeralWebBrowserSession = false
            sheet.session = session
            if !session.start() { cont.resume(throwing: URLError(.cannotOpenFile)) }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first ?? ASPresentationAnchor()
        }
    }
}
#endif // os(iOS)
