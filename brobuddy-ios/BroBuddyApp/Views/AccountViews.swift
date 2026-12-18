import SwiftUI

// iPhone only: the Mac app is fully local and has no account, sign-in or plan screens.
#if os(iOS)

// MARK: - Google Sign In View

struct GoogleSignInView: View {
    @ObservedObject var account: AccountSession
    @Binding var settings: ServerConnectionSettings
    var reconnect: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var loginTask: Task<Void, Never>?
    @State private var showConnection = false
    @State private var isSyncingWithMac = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PhoneSignInContent(
            vi: vi, busy: account.isBusy, message: account.message,
            // A phone with no paired computer has nothing to sync from, so the button only shows once one is paired.
            showSyncFromMac: PairingStore.isPairedValid(), syncing: isSyncingWithMac,
            onGoogle: {
                loginTask = Task { @MainActor in await account.signInWithSystemSheet(settings: settings) }
            },
            onCancel: { loginTask?.cancel() },
            onSyncFromMac: {
                isSyncingWithMac = true
                Task {
                    let ok = await account.syncFromHost(settings: settings)
                    isSyncingWithMac = false
                    if !ok {
                        account.message = vi
                            ? "Chưa thấy tài khoản Google trên Mac. Đăng nhập Google trên Mac hoặc bấm Tiếp tục với Google."
                            : "No Google account found on Mac yet. Sign in with Google on your Mac or tap Continue with Google."
                    }
                }
            },
            appleButton: { AppleSignInButton(account: account) },
            footer: { connectionFooter }
        )
        .setupKeyboardDismissal()
        .fontDesign(.rounded)
        .onDisappear { loginTask?.cancel() }
    }

    private var vi: Bool { UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" }

    // Guest mode needs a computer; on the phone alone, sign-in is the way in.
    private var connectionFooter: some View {
        VStack(spacing: 6) {
            Button { withAnimation { showConnection.toggle() } } label: {
                Label(vi ? "Cài đặt kết nối" : "Connection settings", systemImage: "slider.horizontal.3")
                    .font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.accentInk).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            if showConnection {
                PhoneCard {
                    TextField(vi ? "Máy chủ" : "Server host", text: $settings.host)
                        .phoneField(mono: true)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().setupInput()
                    PhoneButton(title: vi ? "Kết nối lại" : "Reconnect", icon: "arrow.clockwise", style: .secondary) {
                        KeychainHelper.saveConnectionSettings(settings)
                        reconnect()
                    }
                }
            }
            TermsReaderButton {
                Text(vi ? "Điều khoản dịch vụ và Chính sách quyền riêng tư" : "Terms of Service & Privacy Policy")
                    .font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.accentInk)
                    .multilineTextAlignment(.center).frame(minHeight: 44)
            }
            .accessibilityIdentifier("openTermsSignIn")
        }
    }
}

// MARK: - Account Profile View

struct AccountProfileView: View {
    @ObservedObject var account: AccountSession
    @ObservedObject var language: LanguageManager
    let settings: ServerConnectionSettings
    @Environment(\.openURL) private var openURL
    @State private var confirmLogout = false
    @State private var copiedText: String? = nil
    @State private var loginTask: Task<Void, Never>?

    @State private var confirmDelete = false


    var body: some View {
        let vi = language.isVietnamese
        PhoneAccountContent(
            vi: vi, name: account.user?.name, email: account.user?.email,
            busy: account.isBusy, message: account.message,
            deleteTitle: AccountDeletionText.deleteButton(vi: vi),
            deleteFooter: AccountDeletionText.footer(vi: vi),
            onRefresh: { Task { await account.refresh(settings: settings) } },
            onSignOut: { confirmLogout = true },
            onDelete: { confirmDelete = true },
            avatar: { BroBuddyUserAvatarView(size: 60) },
            signIn: {
                // App Store 4.8: Sign in with Apple next to Google, and no plan or payment wording on iPhone.
                VStack(spacing: 10) {
                    AppleSignInButton(account: account).frame(height: 52).clipShape(Capsule())
                    PhoneButton(title: account.isBusy ? (vi ? "Đang mở Google…" : "Opening Google Sign-In…")
                                                      : (vi ? "Tiếp tục với Google" : "Continue with Google"),
                                style: .secondary, busy: account.isBusy) {
                        loginTask = Task { @MainActor in await account.signInWithSystemSheet(settings: settings) }
                    }
                    .disabled(account.isBusy)
                    if account.isBusy {
                        Button(vi ? "Hủy đăng nhập" : "Cancel sign-in") { loginTask?.cancel() }.frame(minHeight: 44)
                    }
                }
            },
            terms: {
                TermsReaderButton {
                    HStack {
                        Label(vi ? "Điều khoản và Quyền riêng tư" : "Terms of Service & Privacy Policy", systemImage: "doc.text")
                            .font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.ink)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(Buddy.inkFaint)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("openTerms")
            }
        )
        .confirmationDialog(language.isVietnamese ? "Đăng xuất khỏi BroBuddy?" : "Sign out of BroBuddy?", isPresented: $confirmLogout) {
            Button(language.isVietnamese ? "Đăng xuất" : "Sign out", role: .destructive) { Task { await account.signOut(settings: settings) } }
            Button(language.isVietnamese ? "Hủy" : "Cancel", role: .cancel) {}
        }
        .alert(AccountDeletionText.alertTitle(vi: language.isVietnamese), isPresented: $confirmDelete) {
            Button(AccountDeletionText.deleteButton(vi: language.isVietnamese), role: .destructive) {
                Task { await account.deleteAccount(settings: settings) }
            }
            Button(AccountDeletionText.cancelButton(vi: language.isVietnamese), role: .cancel) {}
        } message: {
            Text(AccountDeletionText.alertMessage(appleAccount: account.deletionNeedsAppleConfirmation,
                                                  vi: language.isVietnamese))
        }
        .task { await account.refresh(settings: settings) }
    }
}


// MARK: - Clipboard Helper

private func copyToClipboard(_ text: String) {
    UIPasteboard.general.string = text
}
#endif // os(iOS)
