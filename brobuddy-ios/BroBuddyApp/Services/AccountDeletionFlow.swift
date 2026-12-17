import Foundation
#if os(iOS)
import AuthenticationServices
import UIKit
#endif

// Account deletion for accounts created with Sign in with Apple (App Store guideline 5.1.1(v)):
// get a fresh Apple authorization code, have the server revoke the Apple tokens, then delete.

/// What the revoke call came back with. Only `.revoked` means Apple's tokens are gone;
/// the other two never block deleting the account.
enum AppleRevokeOutcome: Equatable, Sendable {
    case revoked
    /// The apple-revoke function is not deployed (404) or has no Apple key yet (501).
    case notConfigured
    /// Apple, the network or the function failed.
    case failed
}

enum AppleAuthorizationError: Error, Equatable {
    /// The user closed the Apple sheet.
    case cancelled
    /// The sheet could not produce a code (no iCloud, Apple outage, nothing to present on).
    case unavailable
}

@MainActor
protocol AppleAuthorizationCodeProviding: AnyObject {
    /// Runs a fresh Sign in with Apple request (no scopes) and returns its authorization code.
    func freshAuthorizationCode() async throws -> String
}

@MainActor
protocol AppleTokenRevoking: AnyObject {
    func revoke(authorizationCode: String) async -> AppleRevokeOutcome
}

enum AccountDeletionOutcome {
    case deleted
    /// The user cancelled the Apple confirmation. Nothing was deleted.
    case cancelled
    /// The server refused the deletion. Nothing was deleted.
    case failed(Error)
}

/// Orders the steps of account deletion. Apple outages never block deletion: only a cancelled
/// Apple sheet stops it, because that is the user changing their mind.
@MainActor
struct AccountDeletionFlow {
    let usesApple: Bool
    let codeProvider: AppleAuthorizationCodeProviding
    let revoker: AppleTokenRevoking
    let deleteAccount: () async throws -> Void
    /// Console notes. Never given codes, tokens or addresses.
    var note: (String) -> Void = { print($0) }

    func run() async -> AccountDeletionOutcome {
        if usesApple {
            do {
                let code = try await codeProvider.freshAuthorizationCode()
                switch await revoker.revoke(authorizationCode: code) {
                case .revoked: break
                case .notConfigured: break // not set up yet; deletion still goes ahead
                case .failed: note("[account-deletion] Apple token revocation failed; deleting the account anyway.")
                }
            } catch AppleAuthorizationError.cancelled {
                return .cancelled
            } catch {
                note("[account-deletion] Apple confirmation unavailable; deleting the account without it.")
            }
        }
        do {
            try await deleteAccount()
            return .deleted
        } catch {
            return .failed(error)
        }
    }
}

/// Text for the deletion screens, English and Vietnamese. `vi` follows the app language setting.
enum AccountDeletionText {
    /// The app language as LanguageManager stores it, for code that has no LanguageManager.
    static func appIsVietnamese(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: "jarvis.languageChosen") else { return false }
        return (defaults.string(forKey: "jarvis.appLanguage") ?? "").lowercased().hasPrefix("vi")
    }

    static func confirmWithApple(vi: Bool) -> String {
        vi ? "Hãy xác nhận với Apple để hoàn tất việc xóa tài khoản." : "Confirm with Apple to finish deleting your account."
    }

    static func cancelled(vi: Bool) -> String {
        vi ? "Tài khoản chưa bị xóa vì bạn đã hủy bước xác nhận với Apple."
           : "Your account was not deleted because the Apple confirmation was cancelled."
    }

    static func notDeleted(reason: String, vi: Bool) -> String {
        vi ? "Tài khoản chưa bị xóa: \(reason)" : "Your account was not deleted: \(reason)"
    }

    static func alertTitle(vi: Bool) -> String { vi ? "Xóa tài khoản BroBuddy?" : "Delete your BroBuddy account?" }
    static func deleteButton(vi: Bool) -> String { vi ? "Xóa tài khoản" : "Delete Account" }
    static func cancelButton(vi: Bool) -> String { vi ? "Hủy" : "Cancel" }

    static func alertMessage(appleAccount: Bool, vi: Bool) -> String {
        let base = vi
            ? "Hồ sơ, các cuộc trò chuyện đã đồng bộ và khóa đã lưu của bạn sẽ bị xóa khỏi máy chủ BroBuddy. Thao tác này không thể hoàn tác."
            : "Your profile, synced chats and saved keys are deleted from BroBuddy's servers. This can't be undone."
        return appleAccount ? base + " " + confirmWithApple(vi: vi) : base
    }

    static func footer(vi: Bool) -> String {
        vi ? "Xóa vĩnh viễn tài khoản BroBuddy và mọi thứ đã lưu cùng tài khoản: hồ sơ, các cuộc trò chuyện đã đồng bộ và khóa đã lưu. Thao tác này không thể hoàn tác."
           : "Permanently deletes your BroBuddy account and everything saved with it: profile, synced chats and saved keys. This can't be undone."
    }
}

/// Used where Sign in with Apple does not exist (the Mac app signs in with Google only).
@MainActor
final class NoAppleAuthorization: AppleAuthorizationCodeProviding {
    func freshAuthorizationCode() async throws -> String { throw AppleAuthorizationError.unavailable }
}

#if os(iOS)
/// Shows the system Sign in with Apple sheet with no scopes, only to get a current authorization code.
@MainActor
final class SystemAppleAuthorization: NSObject, AppleAuthorizationCodeProviding,
                                      ASAuthorizationControllerDelegate,
                                      ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<String, Error>?
    private var controller: ASAuthorizationController?

    func freshAuthorizationCode() async throws -> String {
        guard continuation == nil else { throw AppleAuthorizationError.unavailable }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<String, Error>) {
        let cont = continuation
        continuation = nil
        controller = nil
        cont?.resume(with: result)
    }

    nonisolated func authorizationController(controller: ASAuthorizationController,
                                             didCompleteWithAuthorization authorization: ASAuthorization) {
        let code = (authorization.credential as? ASAuthorizationAppleIDCredential)?
            .authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        MainActor.assumeIsolated {
            if let code, !code.isEmpty { finish(.success(code)) }
            else { finish(.failure(AppleAuthorizationError.unavailable)) }
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let cancelled = (error as? ASAuthorizationError)?.code == .canceled
        MainActor.assumeIsolated {
            finish(.failure(cancelled ? AppleAuthorizationError.cancelled : AppleAuthorizationError.unavailable))
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first ?? ASPresentationAnchor()
        }
    }
}
#endif
