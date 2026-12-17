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

    private var logoImage: Image? {
        if let p = Bundle.main.path(forResource: "brobuddy_logo", ofType: "png"), let img = UIImage(contentsOfFile: p) {
            return Image(uiImage: img)
        }
        if let p = Bundle.main.resourcePath?.appending("/brobuddy_logo.png"), let img = UIImage(contentsOfFile: p) {
            return Image(uiImage: img)
        }
        if let img = UIImage(named: "brobuddy_logo") {
            return Image(uiImage: img)
        }
        return nil
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 22) {
                    hero
                    actions.modifier(SetupEntrance(delay: 0.07))
                    connectionFooter.modifier(SetupEntrance(delay: 0.12))
                }
                .padding(.horizontal, 24).padding(.vertical, 28)
                .frame(maxWidth: 440).frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
            .setupKeyboardDismissal()
        }
        .background(BroBuddyTheme.backgroundDeep)
        .foregroundStyle(BroBuddyTheme.textPrimary)
        .tint(BroBuddyTheme.cyanPrimary)
        .onDisappear { loginTask?.cancel() }
    }

    private var hero: some View {
        VStack(spacing: 12) {
            ZStack {
                if let logo = logoImage {
                    logo
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: Color.black.opacity(0.3), radius: 8, y: 4)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "sparkle")
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 106)
            .background {
                if reduceMotion { glow(intensity: 0.15) }
                else {
                    TimelineView(.animation(minimumInterval: 1 / 20)) { tick in
                        glow(intensity: 0.15 + 0.035 * sin(tick.date.timeIntervalSinceReferenceDate * 0.9))
                    }
                }
            }
            VStack(spacing: 12) {
                Text("Welcome to BroBuddy").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Your autonomous assistant. Your workspace.")
                    .font(.title3).foregroundStyle(.secondary)
            }
        }.multilineTextAlignment(.center)
    }

    private func glow(intensity: Double) -> some View {
        RadialGradient(colors: [BroBuddyTheme.cyanPrimary.opacity(intensity), .clear], center: .center, startRadius: 15, endRadius: 98)
            .frame(width: 210, height: 180).allowsHitTesting(false).accessibilityHidden(true)
    }

    private var actions: some View {
        VStack(spacing: 16) {
            AppleSignInButton(account: account)
            Button {
                loginTask = Task { @MainActor in
                    await account.signInWithSystemSheet(settings: settings)
                }
            } label: {
                HStack(spacing: 12) {
                    if account.isBusy { ProgressView().controlSize(.small).tint(BroBuddyTheme.cyanPrimary) }
                    Text(account.isBusy ? "Opening Google Sign-In…" : "Continue with Google")
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .settingsButton()
            .disabled(account.isBusy)
            if account.isBusy {
                Button { loginTask?.cancel() } label: { Text("Cancel sign-in").frame(minHeight: 44) }
            }

            // A phone with no paired computer has nothing to sync from, so the button only shows once one is paired.
            if PairingStore.isPairedValid() {
                Button {
                    isSyncingWithMac = true
                    Task {
                        let ok = await account.syncFromHost(settings: settings)
                        isSyncingWithMac = false
                        if !ok {
                            account.message = "No Google account found on Mac yet. Sign in with Google on your Mac or tap Continue with Google."
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isSyncingWithMac {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "macbook.and.iphone")
                        }
                        Text(isSyncingWithMac ? "Syncing from Mac…" : "Sync Account from Paired Mac")
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .settingsButton()
                .disabled(account.isBusy || isSyncingWithMac)
            }

            // Guest mode needs a computer; on the phone alone, sign-in is the way in.


            if !account.message.isEmpty {
                Text(account.message).font(.callout).foregroundStyle(BroBuddyTheme.crimsonAlert).textSelection(.enabled)
            }
        }
        .setupPanel()
    }

    private var connectionFooter: some View {
        VStack(spacing: 10) {
            Button { showConnection.toggle() } label: {
                Label("Connection settings", systemImage: "slider.horizontal.3").frame(minHeight: 44)
            }.buttonStyle(.plain)
            if showConnection {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Server host", text: $settings.host).textFieldStyle(.roundedBorder)
                        .frame(minHeight: 44)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().setupInput()
                    Button { KeychainHelper.saveConnectionSettings(settings); reconnect() } label: {
                        Text("Reconnect").frame(maxWidth: .infinity, minHeight: 44)
                    }.settingsButton()
                }.setupPanel()
            }
            Text("Apple or Google handles sign-in. BroBuddy never sees your password.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            TermsReaderButton { Text("Terms of Service & Privacy Policy").font(.footnote).frame(minHeight: 44) }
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
        Form {
            if let user = account.user {
                Section {
                    HStack(spacing: 16) {
                        BroBuddyUserAvatarView(size: 52)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(user.name).font(.title2.weight(.semibold))
                            Text(user.email).foregroundStyle(.secondary).textSelection(.enabled)
                            HStack(spacing: 8) {
                                // App Store 2.5.19: the iPhone is free and has no tiers or badges to show.
                                Text("FREE")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.secondary)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }

                Section("Usage") {
                    Text("BroBuddy is free on iPhone. The built-in cloud chat can have fair-use limits, and BroBuddy tells you if you reach one.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Refresh Account Status") { Task { await account.refresh(settings: settings) } }
                }


                Section {
                    Button("Sign out", role: .destructive) { confirmLogout = true }
                }
                Section {
                    Button(AccountDeletionText.deleteButton(vi: language.isVietnamese), role: .destructive) { confirmDelete = true }
                        .disabled(account.isBusy)
                } footer: {
                    Text(AccountDeletionText.footer(vi: language.isVietnamese))
                }
            } else {
                Section("Local host") {
                    // App Store 4.8: Sign in with Apple next to Google, and no plan or payment wording on iPhone.
                    Text("You’re using BroBuddy through your computer, without an account. Sign in to use the built-in cloud chat on this phone and to sync your chats.")
                    AppleSignInButton(account: account)
                    Button {
                        loginTask = Task { @MainActor in await account.signInWithSystemSheet(settings: settings) }
                    } label: {
                        HStack(spacing: 8) {
                            if account.isBusy { ProgressView().controlSize(.small) }
                            Text(account.isBusy ? "Opening Google Sign-In…" : "Continue with Google")
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(account.isBusy)
                    if account.isBusy {
                        Button("Cancel sign-in") { loginTask?.cancel() }
                    }
                }
            }
            Section {
                TermsReaderButton { Label("Terms of Service & Privacy Policy", systemImage: "doc.text") }
                    .accessibilityIdentifier("openTerms")
            }
            if !account.message.isEmpty { Text(account.message).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .navigationTitle("Account")
        .confirmationDialog("Sign out of BroBuddy?", isPresented: $confirmLogout) {
            Button("Sign out", role: .destructive) { Task { await account.signOut(settings: settings) } }
            Button("Cancel", role: .cancel) {}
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
