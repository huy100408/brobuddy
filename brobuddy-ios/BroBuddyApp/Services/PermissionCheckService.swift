#if os(macOS)
import AppKit
import Foundation

/// Asks the local server which macOS privacy permissions *its* process holds.
/// TCC charges the server's permissions to whichever process launched it, so the app
/// cannot check its own status and must ask the server.
@MainActor
final class PermissionCheckService: ObservableObject {
    struct Status: Decodable, Equatable {
        let accessibility: Bool?
        let screenRecording: Bool?
        let process: String
        let processPath: String?
        let platform: String

        enum CodingKeys: String, CodingKey {
            case accessibility, process, platform
            case screenRecording = "screen_recording"
            case processPath = "process_path"
        }

        /// Only explicit `false` counts as missing; unknown (nil) never nags.
        var missing: [Kind] {
            var out: [Kind] = []
            if accessibility == false { out.append(.accessibility) }
            if screenRecording == false { out.append(.screenRecording) }
            return out
        }

        /// What to add in System Settings: the enclosing .app bundle, else the binary.
        /// Homebrew's framework Python is a Python.app hidden in the Cellar, so the
        /// name alone can't be found in the "+" picker.
        var grantPath: String? {
            guard let path = processPath, !path.isEmpty else { return nil }
            if let range = path.range(of: ".app/") {
                return String(path[..<path.index(range.lowerBound, offsetBy: 4)])
            }
            return path
        }
    }

    enum Kind: String, CaseIterable, Identifiable {
        case accessibility, screenRecording
        var id: String { rawValue }

        var title: String {
            self == .accessibility ? "Accessibility" : "Screen Recording"
        }

        var purpose: String {
            self == .accessibility
                ? "lets BroBuddy click and type for you"
                : "lets BroBuddy see your screen"
        }

        var paneURL: URL {
            let anchor = self == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    @Published private(set) var status: Status?
    @Published var dismissed = false

    var missing: [Kind] { status?.missing ?? [] }

    private var lastSettings: ServerConnectionSettings?

    func refresh(settings: ServerConnectionSettings) async {
        lastSettings = settings
        guard let url = settings.baseHTTPURL?.appendingPathComponent("api/permissions") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if !settings.token.isEmpty {
            request.setValue("Bearer \(settings.token)", forHTTPHeaderField: "Authorization")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Status.self, from: data) else { return }
        if decoded != status { dismissed = false }
        status = decoded
    }

    func open(_ kind: Kind) {
        NSWorkspace.shared.open(kind.paneURL)
    }

    /// Selects the process in Finder so it can be dragged into the Settings list.
    func revealProcess() {
        guard let path = status?.grantPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// The label stays com.jarvis.server until the server installs a renamed agent.
    private static var launchAgentLabel: String {
        let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let renamed = agents.appendingPathComponent("com.brobuddy.server.plist").path
        return FileManager.default.fileExists(atPath: renamed) ? "com.brobuddy.server" : "com.jarvis.server"
    }

    /// Screen Recording is read once per process, so a new grant needs a server restart.
    /// Only offered for the launchd-managed server, the same job ServerProcessManager kickstarts.
    var canRestartServer: Bool {
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Self.launchAgentLabel).plist").path
        return FileManager.default.fileExists(atPath: plist)
    }

    func restartServer() {
        let kickstart = Process()
        kickstart.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        kickstart.arguments = ["kickstart", "-k", "gui/\(getuid())/\(Self.launchAgentLabel)"]
        kickstart.standardOutput = FileHandle.nullDevice
        kickstart.standardError = FileHandle.nullDevice
        guard (try? kickstart.run()) != nil, let settings = lastSettings else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await self?.refresh(settings: settings)
        }
    }
}
#endif
