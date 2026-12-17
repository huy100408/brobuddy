import Foundation
import Combine

/// Supported wire protocols for custom AI providers and Antigravity.
public enum ProviderProtocol: String, Codable, CaseIterable, Sendable, Identifiable {
    case openai = "openai"
    case anthropic = "anthropic"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openai: return "OpenAI Compatible (/v1/chat/completions)"
        case .anthropic: return "Anthropic Native (/v1/messages)"
        }
    }

    public var shortName: String {
        switch self {
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        }
    }
}

/// Response from `GET /api/settings` and `PUT /api/settings`.
public struct ProviderSettings: Codable, Equatable, Sendable {
    public var baseURL: String
    public var `protocol`: ProviderProtocol
    public var model: String
    public var computerUseEnabled: Bool
    public var turboMode: Bool
    public var autoApprove: Bool
    public var safeMode: Bool
    public var ttsEngine: String
    public var kokoroVoice: String
    public var fishModel: String
    public var fishReferenceID: String
    public var honorific: String
    public var revision: Int
    public var apiKeyConfigured: Bool
    public var fishApiKeyConfigured: Bool
    public var macAdminPasswordConfigured: Bool

    enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case `protocol`
        case model
        case computerUseEnabled = "computer_use_enabled"
        case turboMode = "turbo_mode"
        case autoApprove = "auto_approve"
        case safeMode = "safe_mode"
        case ttsEngine = "tts_engine"
        case kokoroVoice = "kokoro_voice"
        case fishModel = "fish_model"
        case fishReferenceID = "fish_reference_id"
        case honorific
        case revision
        case apiKeyConfigured = "api_key_configured"
        case fishApiKeyConfigured = "fish_api_key_configured"
        case macAdminPasswordConfigured = "mac_admin_password_configured"
    }

    public init(
        baseURL: String = "http://127.0.0.1:20128/v1",
        protocolType: ProviderProtocol = .openai,
        model: String = "gemini-3.8-flash-high",
        computerUseEnabled: Bool = false,
        turboMode: Bool = false,
        autoApprove: Bool = false,
        safeMode: Bool = false,
        ttsEngine: String = "auto",
        kokoroVoice: String = "af_heart",
        fishModel: String = "s2.1-pro-free",
        fishReferenceID: String = "5d54f31470f743a796e3ee669941d449",
        honorific: String = "Sir",
        revision: Int = 0,
        apiKeyConfigured: Bool = false,
        fishApiKeyConfigured: Bool = false,
        macAdminPasswordConfigured: Bool = false
    ) {
        self.baseURL = baseURL
        self.protocol = protocolType
        self.model = model
        self.computerUseEnabled = computerUseEnabled
        self.turboMode = turboMode
        self.autoApprove = autoApprove
        self.safeMode = safeMode
        self.ttsEngine = ttsEngine
        self.kokoroVoice = kokoroVoice
        self.fishModel = fishModel
        self.fishReferenceID = fishReferenceID
        self.honorific = honorific
        self.revision = revision
        self.apiKeyConfigured = apiKeyConfigured
        self.fishApiKeyConfigured = fishApiKeyConfigured
        self.macAdminPasswordConfigured = macAdminPasswordConfigured
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? "http://127.0.0.1:20128/v1"
        self.protocol = try container.decodeIfPresent(ProviderProtocol.self, forKey: .protocol) ?? .openai
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? "gemini-3.8-flash-high"
        self.computerUseEnabled = try container.decodeIfPresent(Bool.self, forKey: .computerUseEnabled) ?? false
        self.turboMode = try container.decodeIfPresent(Bool.self, forKey: .turboMode) ?? false
        self.autoApprove = try container.decodeIfPresent(Bool.self, forKey: .autoApprove) ?? false
        self.safeMode = try container.decodeIfPresent(Bool.self, forKey: .safeMode) ?? false
        self.ttsEngine = try container.decodeIfPresent(String.self, forKey: .ttsEngine) ?? "auto"
        self.kokoroVoice = try container.decodeIfPresent(String.self, forKey: .kokoroVoice) ?? "af_heart"
        self.fishModel = try container.decodeIfPresent(String.self, forKey: .fishModel) ?? "s2.1-pro-free"
        self.fishReferenceID = try container.decodeIfPresent(String.self, forKey: .fishReferenceID) ?? "5d54f31470f743a796e3ee669941d449"
        self.honorific = try container.decodeIfPresent(String.self, forKey: .honorific) ?? "Sir"
        self.fishApiKeyConfigured = try container.decodeIfPresent(Bool.self, forKey: .fishApiKeyConfigured) ?? false
        self.macAdminPasswordConfigured = try container.decodeIfPresent(Bool.self, forKey: .macAdminPasswordConfigured) ?? false
        self.revision = try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        self.apiKeyConfigured = try container.decodeIfPresent(Bool.self, forKey: .apiKeyConfigured) ?? false
    }
}

/// Request payload sent to `PUT /api/settings`.
public struct ProviderUpdatePayload: Encodable, Sendable {
    public var baseURL: String
    public var `protocol`: ProviderProtocol
    public var model: String
    public var computerUseEnabled: Bool
    public var turboMode: Bool
    public var autoApprove: Bool
    public var safeMode: Bool?
    public var ttsEngine: String
    public var kokoroVoice: String
    public var fishModel: String
    public var fishReferenceID: String
    public var honorific: String?
    public var apiKey: String?
    public var clearApiKey: Bool?
    public var fishApiKey: String?
    public var clearFishApiKey: Bool?
    public var macAdminPassword: String?
    public var clearMacAdminPassword: Bool?
    public var adminConsentAccepted: Bool?

    enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case `protocol`
        case model
        case computerUseEnabled = "computer_use_enabled"
        case turboMode = "turbo_mode"
        case autoApprove = "auto_approve"
        case safeMode = "safe_mode"
        case ttsEngine = "tts_engine"
        case kokoroVoice = "kokoro_voice"
        case fishModel = "fish_model"
        case fishReferenceID = "fish_reference_id"
        case honorific
        case apiKey = "api_key"
        case clearApiKey = "clear_api_key"
        case fishApiKey = "fish_api_key"
        case clearFishApiKey = "clear_fish_api_key"
        case macAdminPassword = "mac_admin_password"
        case clearMacAdminPassword = "clear_mac_admin_password"
        case adminConsentAccepted = "admin_consent_accepted"
    }

    public init(
        baseURL: String,
        protocolType: ProviderProtocol,
        model: String,
        computerUseEnabled: Bool,
        turboMode: Bool = false,
        autoApprove: Bool = false,
        safeMode: Bool? = nil,
        ttsEngine: String = "auto",
        kokoroVoice: String = "af_heart",
        fishModel: String = "s2.1-pro-free",
        fishReferenceID: String = "5d54f31470f743a796e3ee669941d449",
        honorific: String? = nil,
        apiKey: String? = nil,
        clearApiKey: Bool? = nil,
        fishApiKey: String? = nil,
        clearFishApiKey: Bool? = nil,
        macAdminPassword: String? = nil,
        clearMacAdminPassword: Bool? = nil,
        adminConsentAccepted: Bool? = nil
    ) {
        self.baseURL = baseURL
        self.protocol = protocolType
        self.model = model
        self.computerUseEnabled = computerUseEnabled
        self.turboMode = turboMode
        self.autoApprove = autoApprove
        self.safeMode = safeMode
        self.ttsEngine = ttsEngine
        self.kokoroVoice = kokoroVoice
        self.fishModel = fishModel
        self.fishReferenceID = fishReferenceID
        self.honorific = honorific
        self.apiKey = apiKey
        self.clearApiKey = clearApiKey
        self.fishApiKey = fishApiKey
        self.clearFishApiKey = clearFishApiKey
        self.macAdminPassword = macAdminPassword
        self.clearMacAdminPassword = clearMacAdminPassword
        self.adminConsentAccepted = adminConsentAccepted
    }
}

/// Discovered AI model from `POST /api/settings/models`.
public struct ProviderModel: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String?
    public let contextWindow: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case contextWindow = "context_window"
    }

    public init(id: String, name: String? = nil, contextWindow: Int? = nil) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
    }
}

/// Response payload from `POST /api/settings/models`.
public struct ProviderModelsResponse: Codable, Sendable {
    public let models: [ProviderModel]

    public init(models: [ProviderModel]) {
        self.models = models
    }
}

/// Response payload from `POST /api/settings/test`.
public struct ProviderTestResponse: Codable, Sendable {
    public let success: Bool
    public let response: String?
    public let latencyMs: Double?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case success
        case response
        case latencyMs = "latency_ms"
        case error
    }

    public init(success: Bool, response: String? = nil, latencyMs: Double? = nil, error: String? = nil) {
        self.success = success
        self.response = response
        self.latencyMs = latencyMs
        self.error = error
    }
}
