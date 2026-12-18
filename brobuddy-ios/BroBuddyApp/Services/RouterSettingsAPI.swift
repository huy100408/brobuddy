#if os(macOS)
import Foundation

// Contract: docs/SETTINGS_CONTRACT.md "Router (AI providers, local desktop)". Master token only.
// The desktop is fully local: these routes pick which AI answers, never an account or cloud.

enum RouterTier: String, CaseIterable, Identifiable, Sendable {
    case light, normal, hard
    case veryHardFrontend = "very_hard_frontend"
    var id: String { rawValue }

    func title(vi: Bool) -> String {
        switch self {
        case .light: return Phase4.tr(vi, "Light", "Nhẹ")
        case .normal: return Phase4.tr(vi, "Normal", "Thường")
        case .hard: return Phase4.tr(vi, "Hard", "Khó")
        case .veryHardFrontend: return Phase4.tr(vi, "Very hard front-end", "Rất khó (giao diện)")
        }
    }
}

/// Provider kinds the server knows. Unknown kinds from a newer server still decode as plain strings.
enum AIProviderKind: String, CaseIterable, Identifiable, Sendable {
    case claudeCLI = "claude_cli", codexCLI = "codex_cli", ollama, lmstudio
    case anthropicAPI = "anthropic_api", openaiAPI = "openai_api", geminiAPI = "gemini_api"
    case openrouterAPI = "openrouter_api", openaiCompatible = "openai_compatible"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCLI: return "Claude Code"
        case .codexCLI: return "Codex"
        case .ollama: return "Ollama"
        case .lmstudio: return "LM Studio"
        case .anthropicAPI: return "Anthropic"
        case .openaiAPI: return "OpenAI"
        case .geminiAPI: return "Gemini"
        case .openrouterAPI: return "OpenRouter"
        case .openaiCompatible: return "Other server"
        }
    }

    var icon: String {
        switch self {
        case .claudeCLI: return "sparkles"
        case .codexCLI: return "chevron.left.forwardslash.chevron.right"
        case .ollama: return "hare.fill"
        case .lmstudio: return "cpu.fill"
        case .anthropicAPI: return "a.circle.fill"
        case .openaiAPI: return "circle.hexagongrid.fill"
        case .geminiAPI: return "diamond.fill"
        case .openrouterAPI: return "arrow.triangle.branch"
        case .openaiCompatible: return "server.rack"
        }
    }

    func blurb(vi: Bool) -> String {
        switch self {
        case .claudeCLI: return Phase4.tr(vi, "Uses your Claude subscription.", "Dùng gói Claude của bạn.")
        case .codexCLI: return Phase4.tr(vi, "Uses your ChatGPT subscription.", "Dùng gói ChatGPT của bạn.")
        case .ollama, .lmstudio: return Phase4.tr(vi, "Free and private. Runs on this Mac.", "Miễn phí, riêng tư, chạy trên máy này.")
        case .anthropicAPI: return Phase4.tr(vi, "Your own Anthropic API key.", "Khóa API Anthropic của bạn.")
        case .openaiAPI: return Phase4.tr(vi, "Your own OpenAI API key.", "Khóa API OpenAI của bạn.")
        case .geminiAPI: return Phase4.tr(vi, "Your own Google Gemini key.", "Khóa Google Gemini của bạn.")
        case .openrouterAPI: return Phase4.tr(vi, "One key, many models.", "Một khóa, nhiều mô hình.")
        case .openaiCompatible: return Phase4.tr(vi, "Any OpenAI-style address.", "Bất kỳ địa chỉ kiểu OpenAI.")
        }
    }

    var takesKey: Bool { [.anthropicAPI, .openaiAPI, .geminiAPI, .openrouterAPI, .openaiCompatible].contains(self) }
    var takesURL: Bool { self == .openaiCompatible }
}

struct AIProviderModel: Decodable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    init(id: String, name: String? = nil) { self.id = id; self.name = name ?? id }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
    }
    enum CodingKeys: String, CodingKey { case id, name }
}

/// One detected provider row. Never carries a secret; `keyConfigured` is all the server says about a key.
struct AIProviderStatus: Decodable, Equatable, Identifiable, Sendable {
    var kind: String
    var label: String
    var group: String
    var installed: Bool?
    var version: String?
    var signedIn: Bool?
    var running: Bool?
    var keyConfigured: Bool
    var baseURL: String?
    var models: [AIProviderModel]
    var status: String
    var available: Bool
    var message: String
    var fix: String?
    var installURL: String?

    var id: String { kind }
    var known: AIProviderKind? { AIProviderKind(rawValue: kind) }

    enum CodingKeys: String, CodingKey {
        case kind, label, group, installed, version, models, status, available, message, fix, running
        case signedIn = "signed_in", keyConfigured = "key_configured", baseURL = "base_url", installURL = "install_url"
    }

    init(kind: String, label: String = "", group: String = "", installed: Bool? = nil, version: String? = nil,
         signedIn: Bool? = nil, running: Bool? = nil, keyConfigured: Bool = false, baseURL: String? = nil,
         models: [AIProviderModel] = [], status: String = "unknown", available: Bool = false,
         message: String = "", fix: String? = nil, installURL: String? = nil) {
        self.kind = kind; self.label = label; self.group = group; self.installed = installed; self.version = version
        self.signedIn = signedIn; self.running = running; self.keyConfigured = keyConfigured; self.baseURL = baseURL
        self.models = models; self.status = status; self.available = available; self.message = message
        self.fix = fix; self.installURL = installURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? kind
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        signedIn = try c.decodeIfPresent(Bool.self, forKey: .signedIn)
        running = try c.decodeIfPresent(Bool.self, forKey: .running)
        keyConfigured = try c.decodeIfPresent(Bool.self, forKey: .keyConfigured) ?? false
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        models = try c.decodeIfPresent([AIProviderModel].self, forKey: .models) ?? []
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        fix = try c.decodeIfPresent(String.self, forKey: .fix)
        installURL = try c.decodeIfPresent(String.self, forKey: .installURL)
    }
}

struct RouterResolved: Decodable, Equatable, Sendable {
    var provider: String
    var model: String
}

/// A tier's saved choice. `baseURL`, `protocolType` and `resolved` are read-only (derived by the server).
struct RouterTierPublic: Decodable, Equatable, Sendable {
    var provider: String
    var model: String
    var enabled: Bool
    var baseURL: String?
    var protocolType: String?
    var resolved: RouterResolved?

    enum CodingKeys: String, CodingKey {
        case provider, model, enabled, resolved, baseURL = "base_url", protocolType = "protocol"
    }

    init(provider: String = "auto", model: String = "", enabled: Bool = true, resolved: RouterResolved? = nil) {
        self.provider = provider; self.model = model; self.enabled = enabled; self.resolved = resolved
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? "auto"
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL)
        protocolType = try c.decodeIfPresent(String.self, forKey: .protocolType)
        resolved = try? c.decodeIfPresent(RouterResolved.self, forKey: .resolved)
    }
}

struct RouterRecommendation: Decodable, Equatable, Sendable {
    var provider: String?
    var reason: String
    init(provider: String?, reason: String = "") { self.provider = provider; self.reason = reason }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }
    enum CodingKeys: String, CodingKey { case provider, reason }
}

struct RouterPublic: Decodable, Equatable, Sendable {
    var enabled: Bool
    var classifierEnabled: Bool
    var tiers: [String: RouterTierPublic]
    var providers: [AIProviderStatus]
    var recommended: RouterRecommendation?

    enum CodingKeys: String, CodingKey {
        case enabled, classifierEnabled = "classifier_enabled", tiers, providers, recommended
    }

    init(enabled: Bool = false, classifierEnabled: Bool = false, tiers: [String: RouterTierPublic] = [:],
         providers: [AIProviderStatus] = [], recommended: RouterRecommendation? = nil) {
        self.enabled = enabled; self.classifierEnabled = classifierEnabled; self.tiers = tiers
        self.providers = providers; self.recommended = recommended
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        classifierEnabled = try c.decodeIfPresent(Bool.self, forKey: .classifierEnabled) ?? false
        tiers = try c.decodeIfPresent([String: RouterTierPublic].self, forKey: .tiers) ?? [:]
        providers = try c.decodeIfPresent([AIProviderStatus].self, forKey: .providers) ?? []
        recommended = try? c.decodeIfPresent(RouterRecommendation.self, forKey: .recommended)
    }

    func tier(_ tier: RouterTier) -> RouterTierPublic? { tiers[tier.rawValue] }
    func provider(_ kind: String) -> AIProviderStatus? { providers.first { $0.kind == kind } }

    /// The kind every enabled tier points at, when they all agree ("auto" included).
    var chosenKind: String? {
        let kinds = Set(RouterTier.allCases.compactMap { tier($0) }.filter(\.enabled).map(\.provider))
        return kinds.count == 1 ? kinds.first : nil
    }
}

/// One tier in a PUT: only `provider`, `model`, `enabled` (the server rejects anything else).
struct RouterTierUpdate: Encodable, Equatable, Sendable {
    var provider: String
    var model: String
    var enabled: Bool
}

/// Per-provider write. The key is write-only: `api_key` only when typed, `clear_api_key` only when asked, never both.
struct RouterProviderUpdate: Encodable, Equatable, Sendable {
    private(set) var apiKey: String?
    private(set) var clearApiKey: Bool?
    private(set) var baseURL: String?

    enum CodingKeys: String, CodingKey { case apiKey = "api_key", clearApiKey = "clear_api_key", baseURL = "base_url" }

    init(typedKey: String = "", clearKey: Bool = false, baseURL: String? = nil) {
        let trimmed = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed.isEmpty ? nil : trimmed
        clearApiKey = (apiKey == nil && clearKey) ? true : nil
        let url = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.baseURL = url.isEmpty ? nil : url
    }

    var carriesSecret: Bool { apiKey != nil }
}

struct RouterUpdate: Encodable, Equatable, Sendable {
    var enabled: Bool?
    var classifierEnabled: Bool?
    var tiers: [String: RouterTierUpdate]?
    var providers: [String: RouterProviderUpdate]?

    enum CodingKeys: String, CodingKey { case enabled, classifierEnabled = "classifier_enabled", tiers, providers }

    init(enabled: Bool? = nil, classifierEnabled: Bool? = nil, tiers: [String: RouterTierUpdate]? = nil,
         providers: [String: RouterProviderUpdate]? = nil) {
        self.enabled = enabled; self.classifierEnabled = classifierEnabled; self.tiers = tiers; self.providers = providers
    }

    var carriesSecret: Bool { providers?.values.contains { $0.carriesSecret } ?? false }

    /// Every tier on one provider with the best listed model per tier (`""` = the server's default).
    static func useEverywhere(_ kind: String, models: [String]) -> RouterUpdate {
        var tiers: [String: RouterTierUpdate] = [:]
        for tier in RouterTier.allCases {
            tiers[tier.rawValue] = RouterTierUpdate(provider: kind, model: RouterModelPicker.pick(tier: tier, models: models, current: ""),
                                                    enabled: true)
        }
        return RouterUpdate(enabled: true, tiers: tiers)
    }
}

struct RouterTestResult: Decodable, Equatable, Sendable {
    var success: Bool
    var latencyMs: Double?
    var provider: String?
    var model: String?
    var errorCode: String?
    var error: String?
    var fix: String?
    var reply: String?
    enum CodingKeys: String, CodingKey {
        case success, provider, model, error, fix, reply, latencyMs = "latency_ms", errorCode = "error_code"
    }
}

struct RouterModelList: Decodable, Sendable {
    var models: [AIProviderModel]
    var message: String?
}

/// Picks a sensible model per tier from a provider's list without replacing a valid choice.
enum RouterModelPicker {
    static func pick(tier: RouterTier, models: [String], current: String) -> String {
        guard !models.isEmpty else { return current }
        if models.contains(current) { return current }
        let hints: [String]
        switch tier {
        case .light: hints = ["haiku", "mini", "flash", "lite", "small", "light", "3b", "7b", "8b"]
        case .normal: hints = ["sonnet", "gpt-4", "medium", "chat", "instruct"]
        case .hard: hints = ["opus", "large", "max", "70b", "pro"]
        case .veryHardFrontend: hints = ["fable", "opus", "ultra", "max", "large"]
        }
        let lower = models.map { $0.lowercased() }
        for hint in hints {
            if let index = lower.firstIndex(where: { $0.contains(hint) }) { return models[index] }
        }
        return models[0]
    }
}

extension BroBuddyAPIClient {
    func getRouter(using settings: ServerConnectionSettings) async throws -> RouterPublic {
        let data = try await performRequest(path: "/api/settings/router", method: "GET", settings: settings)
        return try JSONDecoder().decode(RouterPublic.self, from: data)
    }

    /// Re-runs detection now (after the user installs or signs in to something).
    func refreshRouter(using settings: ServerConnectionSettings) async throws -> RouterPublic {
        let data = try await performRequest(path: "/api/settings/router/refresh", method: "POST", timeout: 30, settings: settings)
        return try JSONDecoder().decode(RouterPublic.self, from: data)
    }

    /// Every tier on `auto`: the best detected provider answers each turn. Never touches keys.
    func autoRouter(using settings: ServerConnectionSettings) async throws -> RouterPublic {
        let data = try await performRequest(path: "/api/settings/router/auto", method: "POST", settings: settings)
        return try JSONDecoder().decode(RouterPublic.self, from: data)
    }

    func updateRouter(_ update: RouterUpdate, using settings: ServerConnectionSettings) async throws -> RouterPublic {
        let body = try JSONEncoder().encode(update)
        let client = update.carriesSecret ? try Phase4.secretClient(self, settings: settings) : self
        let data = try await client.performRequest(path: "/api/settings/router", method: "PUT", body: body, settings: settings)
        return try JSONDecoder().decode(RouterPublic.self, from: data)
    }

    func listRouterModels(_ kind: String, using settings: ServerConnectionSettings) async throws -> RouterModelList {
        let body = try JSONSerialization.data(withJSONObject: ["provider": kind])
        let data = try await performRequest(path: "/api/settings/router/models", method: "POST", body: body,
                                            timeout: 30, settings: settings)
        return try JSONDecoder().decode(RouterModelList.self, from: data)
    }

    /// Tests the SAVED tier. A real generation call, so allow more than the default 10 s.
    func testRouterTier(_ tier: RouterTier, using settings: ServerConnectionSettings) async throws -> RouterTestResult {
        try await routerTest(["tier": tier.rawValue], settings: settings)
    }

    /// Tests one provider with its saved key/URL, without saving anything.
    func testRouterProvider(_ kind: String, model: String? = nil, using settings: ServerConnectionSettings) async throws -> RouterTestResult {
        var body = ["provider": kind]
        if let model, !model.isEmpty { body["model"] = model }
        return try await routerTest(body, settings: settings)
    }

    /// Setup's "say hi": a real tiny generation from `kind` ("auto" included); `reply` is the greeting.
    func sayHi(_ kind: String, using settings: ServerConnectionSettings) async throws -> RouterTestResult {
        let data = try await performRequest(path: "/api/settings/router/test", method: "POST",
                                            body: try JSONSerialization.data(withJSONObject: ["provider": kind, "say_hi": true] as [String: Any],
                                                                             options: [.sortedKeys]),
                                            timeout: 60, settings: settings)
        return try JSONDecoder().decode(RouterTestResult.self, from: data)
    }

    private func routerTest(_ body: [String: String], settings: ServerConnectionSettings) async throws -> RouterTestResult {
        let data = try await performRequest(path: "/api/settings/router/test", method: "POST",
                                            body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
                                            timeout: 60, settings: settings)
        return try JSONDecoder().decode(RouterTestResult.self, from: data)
    }
}
#endif
