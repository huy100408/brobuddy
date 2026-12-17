import Foundation
import Combine

/// Represents the connection settings for the macOS `brobuddy-server` instance.
public struct ServerConnectionSettings: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int
    public var useTLS: Bool
    public var token: String
    public var autoReconnect: Bool
    public var handsFreeVoiceEnabled: Bool
    public var autoPlayTTS: Bool
    public var showTerminalInHUD: Bool
    public var hideChatOnNewCommand: Bool
    public var appearance: String
    public var targetFPS: Int
    public var jpegQuality: Int

    public var isLightAppearance: Bool { appearance == "light" }

    public var autoPlayVoiceResponses: Bool {
        get { autoPlayTTS }
        set { autoPlayTTS = newValue }
    }

    public init(
        host: String = "127.0.0.1",
        port: Int = 20129,
        useTLS: Bool = false,
        token: String = "",
        autoReconnect: Bool = true,
        handsFreeVoiceEnabled: Bool = false,
        autoPlayTTS: Bool = true,
        showTerminalInHUD: Bool = true,
        hideChatOnNewCommand: Bool = true,
        appearance: String = "dark",
        targetFPS: Int = 20,
        jpegQuality: Int = 65
    ) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.useTLS = useTLS
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.autoReconnect = autoReconnect
        self.handsFreeVoiceEnabled = handsFreeVoiceEnabled
        self.autoPlayTTS = autoPlayTTS
        self.showTerminalInHUD = showTerminalInHUD
        self.hideChatOnNewCommand = hideChatOnNewCommand
        self.appearance = appearance == "light" ? "light" : "dark"
        self.targetFPS = targetFPS
        self.jpegQuality = jpegQuality
    }

    enum CodingKeys: String, CodingKey {
        case host, port, useTLS, token, autoReconnect
        case handsFreeVoiceEnabled, autoPlayTTS, showTerminalInHUD
        case hideChatOnNewCommand, appearance, targetFPS, jpegQuality
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 20129
        useTLS = try c.decodeIfPresent(Bool.self, forKey: .useTLS) ?? false
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        handsFreeVoiceEnabled = try c.decodeIfPresent(Bool.self, forKey: .handsFreeVoiceEnabled) ?? false
        autoPlayTTS = try c.decodeIfPresent(Bool.self, forKey: .autoPlayTTS) ?? true
        showTerminalInHUD = try c.decodeIfPresent(Bool.self, forKey: .showTerminalInHUD) ?? true
        hideChatOnNewCommand = try c.decodeIfPresent(Bool.self, forKey: .hideChatOnNewCommand) ?? true
        appearance = (try c.decodeIfPresent(String.self, forKey: .appearance) ?? "dark") == "light" ? "light" : "dark"
        targetFPS = try c.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 20
        jpegQuality = try c.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? 65
    }

    /// Base HTTP/HTTPS URL for REST endpoints (`/health`, `/api/system/info`, etc.)
    public var baseHTTPURL: URL? {
        var components = URLComponents()
        components.scheme = useTLS ? "https" : "http"
        components.host = host.isEmpty ? "127.0.0.1" : host
        components.port = port
        return components.url
    }

    /// WebSocket URL for `/ws/screen`. The token goes in headers (`authorize`), never the URL.
    public var screenWebSocketURL: URL? { webSocketURL(path: "/ws/screen") }

    /// WebSocket URL for `/ws/agent`. The token goes in headers (`authorize`), never the URL.
    public var agentWebSocketURL: URL? { webSocketURL(path: "/ws/agent") }

    private func webSocketURL(path: String) -> URL? {
        var components = URLComponents()
        components.scheme = useTLS ? "wss" : "ws"
        components.host = host.isEmpty ? "127.0.0.1" : host
        components.port = port
        components.path = path
        return components.url
    }

    /// True when this connection targets the server on this computer.
    public var isLocalServer: Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return h.isEmpty || h == "localhost" || h == "::1" || h.hasPrefix("127.")
    }

    /// The token to send. On the Mac, the local server's own token file wins, so a token the
    /// server created after these settings were loaded is still used.
    public var authToken: String {
        #if os(macOS)
        if isLocalServer, let fileToken = KeychainHelper.serverTokenFromFiles() {
            return fileToken
        }
        #endif
        return token
    }

    /// Adds the auth headers (Bearer plus the legacy X-Jarvis-Token name older servers read).
    public func authorize(_ request: inout URLRequest) {
        let current = authToken
        guard !current.isEmpty else { return }
        request.setValue("Bearer \(current)", forHTTPHeaderField: "Authorization")
        request.setValue(current, forHTTPHeaderField: "X-Jarvis-Token")
    }
}

/// Response from `GET /health`
public struct ServerHealthResponse: Codable, Equatable, Sendable {
    public let status: String
    public let version: String
    public let uptimeSeconds: Double
    public let screenClients: Int
    public let agentClients: Int
    public let pendingApprovals: Int
    public let targetFps: Int

    public var pendingApprovalsCount: Int {
        pendingApprovals
    }

    enum CodingKeys: String, CodingKey {
        case status
        case version
        case uptimeSeconds = "uptime_seconds"
        case screenClients = "screen_clients"
        case agentClients = "agent_clients"
        case pendingApprovals = "pending_approvals"
        case targetFps = "target_fps"
    }
}

/// Response from `GET /api/system/info`
public struct MacSystemInfo: Codable, Equatable, Sendable {
    public let hostname: String
    public let osName: String
    public let osRelease: String
    public let architecture: String
    public let cpuCount: Int
    public let diskTotalGb: Double
    public let diskFreeGb: Double
    public let batteryPercent: Int?
    public let powerPlugged: Bool?
    public let screenWidth: Int
    public let screenHeight: Int

    enum CodingKeys: String, CodingKey {
        case hostname
        case osName = "os_name"
        case osRelease = "os_release"
        case architecture
        case cpuCount = "cpu_count"
        case diskTotalGb = "disk_total_gb"
        case diskFreeGb = "disk_free_gb"
        case batteryPercent = "battery_percent"
        case powerPlugged = "power_plugged"
        case screenWidth = "screen_width"
        case screenHeight = "screen_height"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hostname = try container.decodeIfPresent(String.self, forKey: .hostname) ?? "Mac"
        self.osName = try container.decodeIfPresent(String.self, forKey: .osName) ?? "macOS"
        self.osRelease = try container.decodeIfPresent(String.self, forKey: .osRelease) ?? ""
        self.architecture = try container.decodeIfPresent(String.self, forKey: .architecture) ?? "arm64"
        self.cpuCount = try container.decodeIfPresent(Int.self, forKey: .cpuCount) ?? 8
        self.diskTotalGb = try container.decodeIfPresent(Double.self, forKey: .diskTotalGb) ?? 0
        self.diskFreeGb = try container.decodeIfPresent(Double.self, forKey: .diskFreeGb) ?? 0
        self.batteryPercent = try container.decodeIfPresent(Int.self, forKey: .batteryPercent)
        self.powerPlugged = try container.decodeIfPresent(Bool.self, forKey: .powerPlugged)
        self.screenWidth = try container.decodeIfPresent(Int.self, forKey: .screenWidth) ?? 1920
        self.screenHeight = try container.decodeIfPresent(Int.self, forKey: .screenHeight) ?? 1080
    }
}
