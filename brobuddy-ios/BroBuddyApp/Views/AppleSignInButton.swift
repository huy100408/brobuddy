#if os(iOS)
import SwiftUI
import AuthenticationServices

/// The system "Sign in with Apple" button (App Store guideline 4.8: offered alongside Google).
/// A new nonce is made for every attempt; Apple signs its SHA-256 into the identity token and
/// Supabase checks it against the raw value.
struct AppleSignInButton: View {
    @ObservedObject var account: AccountSession
    @Environment(\.colorScheme) private var colorScheme
    @State private var rawNonce = ""

    var body: some View {
        SignInWithAppleButton(.continue) { request in
            let nonce = CloudSession.appleNonce()
            rawNonce = nonce.raw
            request.requestedScopes = [.fullName, .email]
            request.nonce = nonce.hashed
        } onCompletion: { result in
            let nonce = rawNonce
            Task { await account.signInWithApple(result: result, rawNonce: nonce) }
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
        .disabled(account.isBusy)
        .accessibilityIdentifier("signInWithApple")
    }
}
#endif
