#if os(iOS)
import SwiftUI

// MARK: - On this phone / Connect to your computer (iPhone only)

extension SettingsView {
    var phoneComputerCard: some View {
        let linked = agentClient.macLinked
        let paired = PairingStore.isPairedValid()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: linked ? "desktopcomputer" : "iphone")
                    .foregroundStyle(linked ? BroBuddyTheme.emeraldReady : BroBuddyTheme.cyanPrimary)
                Text(linked ? "Connected to \(settings.host)" : (paired ? "On this phone (computer offline)" : "On this phone"))
                    .font(.headline)
            }
            Text(linked
                 ? "BroBuddy can control your computer, show its screen and ask your approval for risky actions."
                 : "BroBuddy answers on its own. Connect your computer if you want it to control that computer.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if let account, !account.cloudSignedIn {
                Text("Sign in to chat from this phone without a computer.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                #if os(iOS)
                AppleSignInButton(account: account)
                #endif
                Button {
                    isSigningInDirect = true
                    Task {
                        await account.signInWithSystemSheet(settings: settings)
                        isSigningInDirect = false
                    }
                } label: {
                    HStack {
                        if isSigningInDirect { ProgressView().controlSize(.small) }
                        Text("Sign in with Google")
                    }
                    .frame(maxWidth: .infinity)
                }
                .settingsPrimaryButton()
                .disabled(isSigningInDirect)
                if !account.message.isEmpty {
                    Text(account.message).font(.callout).foregroundStyle(.red)
                }
            }

            Button {
                showComputerPairing = true
            } label: {
                Text(paired ? "Manage computer connection" : "Connect to your computer")
                    .frame(maxWidth: .infinity)
            }
            .settingsButton()
        }
        .padding(.vertical, 4)
    }
}
#endif
