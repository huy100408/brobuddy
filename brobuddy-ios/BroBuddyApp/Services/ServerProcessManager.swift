import Foundation
import Combine

public enum StartupStage: Int, CaseIterable, Sendable {
    case server, ai, ready

    public var title: String {
        switch self {
        case .server: return "Starting BroBuddy"
        case .ai: return "Getting the AI ready"
        case .ready: return "Ready"
        }
    }
}

#if os(macOS)
import AppKit

@MainActor
public final class ServerProcessManager: ObservableObject {
    @Published public private(set) var isServerStarting = false
    @Published public private(set) var isServerOnline = false
    @Published public private(set) var statusMessage = "Checking server status…"
    @Published public private(set) var hasStartupError = false
    @Published public private(set) var errorDetails = ""
    @Published public private(set) var stage: StartupStage = .server
    /// 0...1. Server stage is estimated from elapsed time; later stages are real checkpoints.
    @Published public private(set) var progress: Double = 0.04

    private var spawnedProcess: Process?

    public init() {}

    /// Ping the local Mac server health endpoint at /api/health (with fallback to /health).
    public func pingServer(settings: ServerConnectionSettings) async -> Bool {
        let candidatePaths = ["/api/health", "/health"]
        for path in candidatePaths {
            guard let url = URL(string: "http://127.0.0.1:\(settings.port)\(path)") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 1.2
            request.cachePolicy = .reloadIgnoringLocalCacheData

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        if let status = json["status"] as? String, (status == "online" || status == "ok") {
                            return true
                        }
                        if json["version"] != nil || json["server_version"] != nil {
                            return true
                        }
                    }
                    return true
                }
            } catch {
                // Endpoint not reachable yet
            }
        }
        return false
    }

    /// Automatically launches brobuddy-server in the background if offline,
    /// polls the health endpoint, and returns only after the server is verified online.
    @discardableResult
    public func ensureServerRunning(settings: ServerConnectionSettings) async -> Bool {
        hasStartupError = false
        errorDetails = ""
        stage = .server
        progress = 0.04

        // 1. If already online, return immediately
        statusMessage = "Connecting to BroBuddy…"
        if await pingServer(settings: settings) {
            isServerOnline = true
            isServerStarting = false
            hasStartupError = false
            statusMessage = "BroBuddy is running."
            progress = 0.55
            return true
        }

        isServerOnline = false
        isServerStarting = true
        statusMessage = "Starting local BroBuddy server on port \(settings.port)…"

        let home = NSHomeDirectory()

        // 2. Ensure ~/.brobuddy/server_token exists before boot so auth is ready
        ensureTokenConfigured(home: home)

        // 3. Multi-tier launch:
        // Tier A: Canonical launcher script (~/.local/bin/brobuddy or ~/Documents/BroBuddy/scripts/brobuddy)
        let launchedViaScript = launchViaCanonicalScript(home: home)

        // Tier B: LaunchAgent via launchctl kickstart / load
        if !launchedViaScript {
            launchViaLaunchAgent(home: home)
        }

        // Tier C: Direct Python process fallback
        startDirectProcessFallback(home: home, port: settings.port)

        // 4. Poll health endpoint every 250ms up to 30 seconds
        let startTime = Date()
        let timeout: TimeInterval = 30.0

        while Date().timeIntervalSince(startTime) < timeout {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled {
                isServerStarting = false
                return false
            }

            let elapsed = Date().timeIntervalSince(startTime)
            // Eases toward 0.5 so the bar never looks stuck or finishes early.
            progress = max(progress, 0.04 + 0.46 * (1 - exp(-elapsed / 6)))
            if elapsed < 6.0 {
                statusMessage = "Starting BroBuddy on this Mac…"
            } else if elapsed < 15.0 {
                statusMessage = "Still starting. First launch can take a moment."
            } else {
                statusMessage = "Almost there… (\(max(1, Int(timeout - elapsed)))s)"
            }

            if await pingServer(settings: settings) {
                isServerOnline = true
                isServerStarting = false
                hasStartupError = false
                statusMessage = "BroBuddy is running."
                progress = 0.55
                return true
            }
        }

        // 5. Timed out
        isServerStarting = false
        isServerOnline = false
        hasStartupError = true
        statusMessage = "BroBuddy could not start."
        errorDetails = "The local server did not respond within \(Int(timeout)) seconds. Logs: ~/Library/Application Support/BroBuddy/server/"
        return false
    }

    /// Account and AI readiness. Never blocks startup: the cloud path needs no local setup,
    /// so any failure here just lets the app continue.
    public func checkAIReady(settings: ServerConnectionSettings) async {
        guard !Task.isCancelled else { return }
        stage = .ai
        statusMessage = "Getting the AI ready…"
        progress = max(progress, 0.8)
        if let url = URL(string: "http://127.0.0.1:\(settings.port)/api/settings/bridge") {
            var request = URLRequest(url: url)
            request.timeoutInterval = 3
            request.cachePolicy = .reloadIgnoringLocalCacheData
            settings.authorize(&request)
            _ = try? await URLSession.shared.data(for: request)
        }
        guard !Task.isCancelled else { return }
        stage = .ready
        statusMessage = "BroBuddy is ready."
        progress = 1
    }

    public func retryLaunch(settings: ServerConnectionSettings) async -> Bool {
        return await ensureServerRunning(settings: settings)
    }

    /// The server reads its token from ~/.brobuddy/server_token (0600). Before the first
    /// launch, make sure it holds a strong random token; a usable one is never replaced.
    private func ensureTokenConfigured(home: String) {
        KeychainHelper.ensureServerTokenFile(home: home)
    }

    /// The install folder: ~/Documents/BroBuddy, or ~/Documents/Jarvis on an older install.
    nonisolated static func installRoot(home: String) -> String {
        let fm = FileManager.default
        let preferred = "\(home)/Documents/BroBuddy"
        let legacy = "\(home)/Documents/Jarvis"
        if fm.fileExists(atPath: preferred) || !fm.fileExists(atPath: legacy) { return preferred }
        return legacy
    }

    /// Launcher scripts in the order to try them: `brobuddy` first, then the old `jarvis` name.
    nonisolated static func launcherCandidates(home: String) -> [String] {
        let root = installRoot(home: home)
        return [
            "\(home)/.local/bin/brobuddy",
            "\(root)/scripts/brobuddy",
            "/usr/local/bin/brobuddy",
            "\(home)/.local/bin/jarvis",
            "\(root)/scripts/jarvis",
            "/usr/local/bin/jarvis"
        ]
    }

    private func launchViaCanonicalScript(home: String) -> Bool {
        let scriptCandidates = Self.launcherCandidates(home: home)

        guard let script = scriptCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return false
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script, "ensure"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            return true
        } catch {
            return false
        }
    }

    private func launchViaLaunchAgent(home: String) {
        // The label stays com.jarvis.server until the server installs a renamed agent.
        let label = ["com.brobuddy.server", "com.jarvis.server"].first {
            FileManager.default.fileExists(atPath: "\(home)/Library/LaunchAgents/\($0).plist")
        }
        guard let label else { return }
        let plistPath = "\(home)/Library/LaunchAgents/\(label).plist"

        let uid = getuid()
        let kickstart = Process()
        kickstart.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        kickstart.arguments = ["kickstart", "-k", "gui/\(uid)/\(label)"]
        kickstart.standardOutput = FileHandle.nullDevice
        kickstart.standardError = FileHandle.nullDevice
        try? kickstart.run()

        let load = Process()
        load.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        load.arguments = ["load", "-w", plistPath]
        load.standardOutput = FileHandle.nullDevice
        load.standardError = FileHandle.nullDevice
        try? load.run()
    }

    private func startDirectProcessFallback(home: String, port: Int) {
        if let proc = spawnedProcess, proc.isRunning { return }

        let pythonCandidates = [
            "\(Self.installRoot(home: home))/.venv312/bin/python3",
            "\(Self.installRoot(home: home))/.venv/bin/python3",
            "\(home)/.local/bin/python3",
            "/usr/local/bin/python3",
            "/opt/homebrew/bin/python3"
        ]

        guard let pythonPath = pythonCandidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return
        }

        let rootDir = Self.installRoot(home: home)
        let serverDir = "\(rootDir)/brobuddy-server"
        let coreDir = "\(rootDir)/brobuddy-core"
        guard FileManager.default.fileExists(atPath: "\(serverDir)/src/brobuddy_server") else {
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        // No --host: the server binds 127.0.0.1 unless the user turned on remote access.
        proc.arguments = ["-m", "brobuddy_server", "serve", "--port", "\(port)"]
        proc.currentDirectoryURL = URL(fileURLWithPath: rootDir)

        var env = ProcessInfo.processInfo.environment
        let pythonPathEnv = "\(serverDir)/src:\(coreDir)/src"
        env["PYTHONPATH"] = pythonPathEnv
        env["BROBUDDY_SERVER_PORT"] = "\(port)"
        env["JARVIS_SERVER_PORT"] = "\(port)"  // servers from before the rename
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:\(home)/.local/bin"
        proc.environment = env

        // Redirect stdout/stderr to application log directory
        let logDir = "\(home)/Library/Application Support/BroBuddy/server"
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        let stdoutPath = "\(logDir)/server.stdout.log"
        let stderrPath = "\(logDir)/server.stderr.log"
        if !FileManager.default.fileExists(atPath: stdoutPath) { FileManager.default.createFile(atPath: stdoutPath, contents: nil) }
        if !FileManager.default.fileExists(atPath: stderrPath) { FileManager.default.createFile(atPath: stderrPath, contents: nil) }

        proc.standardOutput = FileHandle(forWritingAtPath: stdoutPath)
        proc.standardError = FileHandle(forWritingAtPath: stderrPath)

        do {
            try proc.run()
            self.spawnedProcess = proc
        } catch {
            // Failed direct process run
        }
    }
}
#else
@MainActor
public final class ServerProcessManager: ObservableObject {
    @Published public private(set) var isServerStarting = false
    @Published public private(set) var isServerOnline = true
    @Published public private(set) var statusMessage = ""
    @Published public private(set) var hasStartupError = false
    @Published public private(set) var errorDetails = ""
    @Published public private(set) var stage: StartupStage = .ready
    @Published public private(set) var progress: Double = 1

    public init() {}

    public func checkAIReady(settings: ServerConnectionSettings) async {}

    public func pingServer(settings: ServerConnectionSettings) async -> Bool {
        guard let url = settings.baseHTTPURL?.appendingPathComponent("api/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func ensureServerRunning(settings: ServerConnectionSettings) async -> Bool {
        isServerOnline = await pingServer(settings: settings)
        return isServerOnline
    }

    public func retryLaunch(settings: ServerConnectionSettings) async -> Bool {
        return await ensureServerRunning(settings: settings)
    }
}
#endif
