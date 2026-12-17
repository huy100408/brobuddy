import Foundation

// Contract: SETTINGS_CONTRACT.md "Ambient" and "Shield"; docs/AMBIENT.md. Master token only.

struct AmbientSettings: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var screenshot: Bool = true
    var downloads: Bool = true
    var terminal: Bool = true

    init(enabled: Bool = false, screenshot: Bool = true, downloads: Bool = true, terminal: Bool = true) {
        self.enabled = enabled; self.screenshot = screenshot; self.downloads = downloads; self.terminal = terminal
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        screenshot = try c.decodeIfPresent(Bool.self, forKey: .screenshot) ?? true
        downloads = try c.decodeIfPresent(Bool.self, forKey: .downloads) ?? true
        terminal = try c.decodeIfPresent(Bool.self, forKey: .terminal) ?? true
    }
}

/// PUT is a strict partial update of the four booleans only.
struct AmbientUpdate: Encodable, Equatable, Sendable {
    var enabled: Bool?
    var screenshot: Bool?
    var downloads: Bool?
    var terminal: Bool?
}

struct ShieldEvent: Decodable, Equatable, Identifiable, Sendable {
    var id: Int
    var ts: Double
    var runId: String
    var tool: String
    var reason: String
    var severity: String

    enum CodingKeys: String, CodingKey { case id, ts, runId = "run_id", tool, reason, severity }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        ts = try c.decodeIfPresent(Double.self, forKey: .ts) ?? 0
        runId = try c.decodeIfPresent(String.self, forKey: .runId) ?? ""
        tool = try c.decodeIfPresent(String.self, forKey: .tool) ?? ""
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        severity = try c.decodeIfPresent(String.self, forKey: .severity) ?? ""
    }
}

struct ShieldStats: Decodable, Equatable, Sendable {
    var blockedInjections: Int
    var lastEvents: [ShieldEvent]

    enum CodingKeys: String, CodingKey { case blockedInjections = "blocked_injections", lastEvents = "last_events" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blockedInjections = try c.decodeIfPresent(Int.self, forKey: .blockedInjections) ?? 0
        lastEvents = try c.decodeIfPresent([ShieldEvent].self, forKey: .lastEvents) ?? []
    }
}

extension BroBuddyAPIClient {
    #if os(macOS)
    func acceptSuggestion(id: String, action: String, userToken: String?, using settings: ServerConnectionSettings) async throws {
        guard UUID(uuidString: id) != nil, UUID(uuidString: action) != nil,
              let host = settings.baseHTTPURL?.host, OnboardingKeyDestination.isAllowed(host: host, useTLS: false)
        else { throw URLError(.badURL) }
        let body = try JSONEncoder().encode(userToken.map { ["user_token": $0] } ?? [:])
        let data = try await performRequest(path: "/api/ambient/\(id)/action/\(action)", method: "POST", body: body, settings: settings)
        let reply = try JSONDecoder().decode([String: String].self, from: data)
        guard reply["status"] == "accepted", reply["id"] == id, reply["action_id"] == action else {
            throw URLError(.badServerResponse)
        }
    }
    #endif

    func getAmbient(using settings: ServerConnectionSettings) async throws -> AmbientSettings {
        let data = try await performRequest(path: "/api/settings/ambient", method: "GET", settings: settings)
        return try JSONDecoder().decode(AmbientSettings.self, from: data)
    }

    func updateAmbient(_ update: AmbientUpdate, using settings: ServerConnectionSettings) async throws -> AmbientSettings {
        let body = try JSONEncoder().encode(update)
        let data = try await performRequest(path: "/api/settings/ambient", method: "PUT", body: body, settings: settings)
        return try JSONDecoder().decode(AmbientSettings.self, from: data)
    }

    func getShield(using settings: ServerConnectionSettings) async throws -> ShieldStats {
        let data = try await performRequest(path: "/api/security/shield", method: "GET", settings: settings)
        return try JSONDecoder().decode(ShieldStats.self, from: data)
    }
}

/// Opt-in terminal hook text from docs/AMBIENT.md. Shown and copied only; the app never edits dotfiles.
enum AmbientHookInstructions {
    static let snippet = """
    # Run in the terminal you want to watch (current session only).
    # Use the absolute path of the BroBuddy checkout (CHECKOUT) and the Python that has brobuddy-core.
    export BROBUDDY_PYTHON="CHECKOUT/.venv312/bin/python"
    export PYTHONPATH="CHECKOUT/brobuddy-core/src${PYTHONPATH:+:$PYTHONPATH}"
    # zsh:
    source "CHECKOUT/scripts/ambient-hooks.zsh"
    # OR bash:
    source "CHECKOUT/scripts/ambient-hooks.bash"
    """
}
