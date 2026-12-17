import Foundation

// Contract: SETTINGS_CONTRACT.md "Macros & Packs". Local master bearer token only.

struct MacroParameter: Decodable, Equatable, Hashable, Sendable {
    var name: String
    var prompt: String
}

struct MacroInfo: Decodable, Equatable, Identifiable, Sendable {
    var name: String
    var description: String
    var parameters: [MacroParameter]
    /// A step COUNT in the list endpoint, not the steps themselves.
    var steps: Int
    var id: String { name }

    enum CodingKeys: String, CodingKey { case name, description, parameters, steps }

    init(name: String, description: String = "", parameters: [MacroParameter] = [], steps: Int = 0) {
        self.name = name; self.description = description; self.parameters = parameters; self.steps = steps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        parameters = try c.decodeIfPresent([MacroParameter].self, forKey: .parameters) ?? []
        steps = (try? c.decodeIfPresent(Int.self, forKey: .steps)) ?? 0
    }
}

struct MacroRecordingStatus: Decodable, Equatable, Sendable {
    var state: String
    var steps: Int
    var isRecording: Bool { state == "recording" }

    init(state: String = "stopped", steps: Int = 0) { self.state = state; self.steps = steps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "stopped"
        steps = try c.decodeIfPresent(Int.self, forKey: .steps) ?? 0
    }
    enum CodingKeys: String, CodingKey { case state, steps }
}

struct MacroCatalog: Decodable, Equatable, Sendable {
    var macros: [MacroInfo]
    var recording: MacroRecordingStatus

    enum CodingKeys: String, CodingKey { case macros, recording }

    init(macros: [MacroInfo] = [], recording: MacroRecordingStatus = .init()) {
        self.macros = macros; self.recording = recording
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        macros = try c.decodeIfPresent([MacroInfo].self, forKey: .macros) ?? []
        recording = try c.decodeIfPresent(MacroRecordingStatus.self, forKey: .recording) ?? .init()
    }
}

struct MacroRunResult: Decodable, Equatable, Sendable {
    var ok: Bool
    var macro: String
    var steps: Int

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        macro = try c.decodeIfPresent(String.self, forKey: .macro) ?? ""
        steps = (try? c.decodeIfPresent(Int.self, forKey: .steps)) ?? 0
    }
    enum CodingKeys: String, CodingKey { case ok, macro, steps }
}

/// Valid name for a recorded macro (pack schema: `^[A-Za-z0-9][A-Za-z0-9 _.-]*$`, 1..64).
enum MacroNameRule {
    static func isValid(_ name: String) -> Bool {
        guard (1...64).contains(name.count), let first = name.unicodeScalars.first else { return false }
        func alnum(_ u: Unicode.Scalar) -> Bool { u.isASCII && (CharacterSet.alphanumerics.contains(u)) }
        guard alnum(first) else { return false }
        return name.unicodeScalars.allSatisfy { alnum($0) || " _.-".unicodeScalars.contains($0) }
    }
}

struct PackInfo: Decodable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var version: String
    var author: String
    var sha256: String
    var enabled: Bool
    /// Present for packs whose pin no longer matches (`{id, enabled:false, error}`).
    var error: String?

    enum CodingKeys: String, CodingKey { case id, name, version, author, sha256, enabled, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

// MARK: - Review payload (everything here is untrusted text from a stranger)

struct PackLocator: Decodable, Equatable, Sendable {
    var bundleId: String?
    var role: String?
    var title: String?
    var description: String?
    var identifier: String?
    var window: String?
    var secure: Bool?
    enum CodingKeys: String, CodingKey {
        case bundleId = "bundle_id", role, title, description, identifier, window, secure
    }
}

struct PackStep: Decodable, Equatable, Sendable {
    var action: String
    var risk: String
    var target: String?
    var text: String?
    var key: String?
    var modifiers: [String]?
    var locator: PackLocator?

    enum CodingKeys: String, CodingKey { case action, risk, target, text, key, modifiers, locator }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decodeIfPresent(String.self, forKey: .action) ?? "?"
        risk = try c.decodeIfPresent(String.self, forKey: .risk) ?? "?"
        target = try c.decodeIfPresent(String.self, forKey: .target)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        modifiers = try c.decodeIfPresent([String].self, forKey: .modifiers)
        locator = try c.decodeIfPresent(PackLocator.self, forKey: .locator)
    }

    /// One plain line per step. The pack's own `risk` is shown but never trusted.
    var summary: String {
        var parts = [action]
        if let target { parts.append(target) }
        if let key { parts.append(((modifiers ?? []) + [key]).joined(separator: "+")) }
        if let text { parts.append("text \(text)") }
        if let l = locator {
            var place = [l.role, l.title ?? l.identifier ?? l.description].compactMap { $0 }.joined(separator: " ")
            if let app = l.bundleId { place += " in \(app)" }
            if let window = l.window { place += " (window: \(window))" }
            if l.secure == true { place += " [secure field]" }
            if !place.isEmpty { parts.append(place) }
        }
        return parts.joined(separator: " · ")
    }
}

struct PackMacro: Decodable, Equatable, Identifiable, Sendable {
    var name: String
    var description: String
    var parameters: [MacroParameter]
    var steps: [PackStep]
    var id: String { name }

    enum CodingKeys: String, CodingKey { case name, description, parameters, steps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        parameters = try c.decodeIfPresent([MacroParameter].self, forKey: .parameters) ?? []
        steps = try c.decodeIfPresent([PackStep].self, forKey: .steps) ?? []
    }
}

struct PackPrompt: Decodable, Equatable, Identifiable, Sendable {
    var name: String
    var text: String
    var id: String { name }

    enum CodingKeys: String, CodingKey { case name, text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

struct PackContent: Decodable, Equatable, Sendable {
    var id: String
    var name: String
    var version: String
    var author: String
    var description: String
    var homepage: String
    var sha256: String
    var macros: [PackMacro]
    var prompts: [PackPrompt]

    enum CodingKeys: String, CodingKey { case id, name, version, author, description, homepage, sha256, macros, prompts }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        homepage = try c.decodeIfPresent(String.self, forKey: .homepage) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        macros = try c.decodeIfPresent([PackMacro].self, forKey: .macros) ?? []
        prompts = try c.decodeIfPresent([PackPrompt].self, forKey: .prompts) ?? []
    }
}

/// `POST /api/packs {source}` answer. `rawJSON` is the exact pack the server will install,
/// pretty-printed, so the review can show things the typed model does not surface (e.g. theme).
struct PackReview: Equatable, Sendable {
    var reviewId: String
    var pack: PackContent
    var rawJSON: String

    private struct Envelope: Decodable {
        var confirmationRequired: Bool?
        var reviewId: String
        var pack: PackContent
        enum CodingKeys: String, CodingKey { case confirmationRequired = "confirmation_required", reviewId = "review_id", pack }
    }

    static func parse(_ data: Data) throws -> PackReview {
        let env = try JSONDecoder().decode(Envelope.self, from: data)
        guard env.confirmationRequired != false, !env.reviewId.isEmpty, !env.pack.sha256.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        var raw = ""
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let pack = object["pack"],
           let pretty = try? JSONSerialization.data(withJSONObject: pack, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            raw = String(decoding: pretty, as: UTF8.self)
        }
        return PackReview(reviewId: env.reviewId, pack: env.pack, rawJSON: raw)
    }
}

enum PackSource {
    /// Accepts what `brobuddy add` accepts: an absolute path, an https URL, or github:owner/repo[@ref][/path.buddy].
    static func isPlausible(_ source: String) -> Bool {
        let s = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 2048, !s.contains(where: { $0.isNewline }) else { return false }
        if s.hasPrefix("https://") { return URL(string: s)?.host != nil }
        if s.hasPrefix("github:") {
            return s.range(of: #"^github:[\w.-]+/[\w.-]+(@[\w.-]+)?(/[\w./-]+\.buddy)?$"#, options: .regularExpression) != nil
        }
        return s.hasPrefix("/") || s.hasPrefix("~/")
    }
}

extension BroBuddyAPIClient {
    func listMacros(using settings: ServerConnectionSettings) async throws -> MacroCatalog {
        let data = try await performRequest(path: "/api/macros", method: "GET", settings: settings)
        return try JSONDecoder().decode(MacroCatalog.self, from: data)
    }

    /// Replays through the gatekeeper, so this waits on human approvals (via `/ws/agent`): long timeout.
    func runMacro(name: String, params: [String: String], using settings: ServerConnectionSettings) async throws -> MacroRunResult {
        let body = try JSONSerialization.data(withJSONObject: ["params": params])
        let data = try await performRequest(path: "/api/macros/\(Phase4.component(name))/run", method: "POST",
                                            body: body, timeout: 600, settings: settings)
        return try JSONDecoder().decode(MacroRunResult.self, from: data)
    }

    func startMacroRecording(using settings: ServerConnectionSettings) async throws -> MacroRecordingStatus {
        let data = try await performRequest(path: "/api/macros/record/start", method: "POST", timeout: 180, settings: settings)
        return try JSONDecoder().decode(MacroRecordingStatus.self, from: data)
    }

    /// Save as a new local macro, or discard when `name` is nil.
    func stopMacroRecording(name: String?, description: String = "", using settings: ServerConnectionSettings) async throws {
        var body: [String: Any] = [:]
        if let name { body["name"] = name; if !description.isEmpty { body["description"] = description } }
        else { body["discard"] = true }
        _ = try await performRequest(path: "/api/macros/record/stop", method: "POST",
                                     body: try JSONSerialization.data(withJSONObject: body), timeout: 60, settings: settings)
    }

    func listPacks(using settings: ServerConnectionSettings) async throws -> [PackInfo] {
        struct Reply: Decodable { var packs: [PackInfo] }
        let data = try await performRequest(path: "/api/packs", method: "GET", settings: settings)
        return try JSONDecoder().decode(Reply.self, from: data).packs
    }

    func previewPack(source: String, using settings: ServerConnectionSettings) async throws -> PackReview {
        let body = try JSONSerialization.data(withJSONObject: ["source": source.trimmingCharacters(in: .whitespacesAndNewlines)])
        let data = try await performRequest(path: "/api/packs", method: "POST", body: body, timeout: 60, settings: settings)
        return try PackReview.parse(data)
    }

    /// Needs the user's explicit tap AND a CRITICAL approval dialog, so wait long for the answer.
    func confirmPack(reviewId: String, sha256: String, using settings: ServerConnectionSettings) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["review_id": reviewId, "confirm_sha256": sha256])
        _ = try await performRequest(path: "/api/packs", method: "POST", body: body, timeout: 300, settings: settings)
    }

    func setPack(id: String, enabled: Bool, using settings: ServerConnectionSettings) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["action": enabled ? "enable" : "disable", "id": id])
        _ = try await performRequest(path: "/api/packs", method: "POST", body: body, settings: settings)
    }

    func uninstallPack(id: String, using settings: ServerConnectionSettings) async throws {
        _ = try await performRequest(path: "/api/packs?id=\(Phase4.component(id))", method: "DELETE", settings: settings)
    }
}
