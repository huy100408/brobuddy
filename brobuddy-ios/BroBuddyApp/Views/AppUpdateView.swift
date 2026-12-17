#if os(macOS)
import SwiftUI

/// Embed in desktop Settings and surface `.available` after a non-blocking launch check.
struct AppUpdateView: View {
    @ObservedObject var service: AppUpdateService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Software updates", systemImage: "arrow.down.circle")
                .font(.headline)
            switch service.state {
            case .idle:
                Text("Check for a newer published version of BroBuddy.")
                checkButton
            case .checking:
                ProgressView("Checking official releases…")
            case .current:
                Text("You’re up to date.")
                checkButton
            case .available(let release):
                Text("Update available: \(release.version)")
                    .font(.headline)
                    .textSelection(.enabled)
                Text(AppUpdateService.installationBlocker)
                    .foregroundStyle(.secondary)
                Button("Open official download") { service.openOfficialDownload() }
                    .buttonStyle(.borderedProminent)
                if let message = service.handoffMessage {
                    Text(message).foregroundStyle(.secondary)
                }
            case .unknownInstalledVersion:
                Text("Update checks need an installed release version. This development or older install has no comparable release version.")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                checkButton
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
    }

    private var checkButton: some View {
        Button("Check for updates") { Task { await service.checkForUpdates() } }
    }
}
#endif
