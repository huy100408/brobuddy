import Foundation

/// REST client for `brobuddy-server` HTTP endpoints (`/api/health`, `/api/system/info`, `/api/security/approve`).
public final class BroBuddyAPIClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchHealth(using settings: ServerConnectionSettings) async throws -> ServerHealthResponse {
        let data = try await performRequest(path: "/api/health", method: "GET", settings: settings)
        return try JSONDecoder().decode(ServerHealthResponse.self, from: data)
    }

    public func fetchSystemInfo(using settings: ServerConnectionSettings) async throws -> MacSystemInfo {
        let data = try await performRequest(path: "/api/system/info", method: "GET", settings: settings)
        return try JSONDecoder().decode(MacSystemInfo.self, from: data)
    }

    public func submitSecurityApprovalREST(
        requestId: String,
        decision: SecurityApprovalDecision,
        secretValue: String? = nil,
        userNote: String = "",
        using settings: ServerConnectionSettings
    ) async throws {
        var bodyDict: [String: Any] = [
            "request_id": requestId,
            "decision": decision.rawValue,
            "user_note": userNote
        ]
        if let secretValue, !secretValue.isEmpty {
            bodyDict["secret_value"] = secretValue
        }
        let bodyData = try JSONSerialization.data(withJSONObject: bodyDict)
        _ = try await performRequest(
            path: "/api/security/approve",
            method: "POST",
            body: bodyData,
            settings: settings
        )
    }

    // MARK: - AI Provider & Module Settings Endpoints

    public func synthesizeSpeech(_ text: String, language: String = "en", using settings: ServerConnectionSettings) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["text": text, "language": language])
        return try await performRequest(path: "/api/voice/synthesize", method: "POST", body: body, settings: settings)
    }

    public func getProviderSettings(using settings: ServerConnectionSettings) async throws -> ProviderSettings {
        let data = try await performRequest(path: "/api/settings", method: "GET", settings: settings)
        return try JSONDecoder().decode(ProviderSettings.self, from: data)
    }

    public func updateProviderSettings(
        _ payload: ProviderUpdatePayload,
        using settings: ServerConnectionSettings
    ) async throws -> ProviderSettings {
        let encoder = JSONEncoder()
        let bodyData = try encoder.encode(payload)
        // Any write carrying a secret (AI provider key, Fish key or Mac admin password) must
        // never travel to a remote plaintext host, and must never follow a cross-origin redirect.
        let submitsSecret = payload.apiKey != nil || payload.fishApiKey != nil || payload.macAdminPassword != nil
        let client: BroBuddyAPIClient
        if submitsSecret {
            let url = settings.baseHTTPURL
            guard OnboardingKeyDestination.isAllowed(host: url?.host, useTLS: url?.scheme?.lowercased() == "https") else {
                throw AccountRequestError(statusCode: 403, message: "Save keys and passwords over HTTPS or on this computer.")
            }
            client = LocalServerRedirectBlocker.client
        } else {
            client = self
        }
        let data = try await client.performRequest(path: "/api/settings", method: "PUT", body: bodyData, settings: settings)
        return try JSONDecoder().decode(ProviderSettings.self, from: data)
    }

    /// Lightweight honorific-only update used by first-launch onboarding.
    public func updateProviderHonorific(
        _ honorific: String,
        using settings: ServerConnectionSettings
    ) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["honorific": honorific])
        _ = try await performRequest(path: "/api/settings", method: "PUT", body: body, settings: settings)
    }

    public func discoverProviderModels(
        baseURL: String? = nil,
        protocolType: ProviderProtocol? = nil,
        apiKey: String? = nil,
        using settings: ServerConnectionSettings
    ) async throws -> [ProviderModel] {
        var dict: [String: Any] = [:]
        if let baseURL, !baseURL.isEmpty { dict["base_url"] = baseURL }
        if let protocolType { dict["protocol"] = protocolType.rawValue }
        if let apiKey, !apiKey.isEmpty { dict["api_key"] = apiKey }

        let bodyData = try JSONSerialization.data(withJSONObject: dict)
        let data = try await performRequest(
            path: "/api/settings/models",
            method: "POST",
            body: bodyData,
            settings: settings
        )
        let response = try JSONDecoder().decode(ProviderModelsResponse.self, from: data)
        return response.models
    }

    public func testProvider(
        baseURL: String? = nil,
        protocolType: ProviderProtocol? = nil,
        model: String? = nil,
        apiKey: String? = nil,
        using settings: ServerConnectionSettings
    ) async throws -> ProviderTestResponse {
        var dict: [String: Any] = [:]
        if let baseURL, !baseURL.isEmpty { dict["base_url"] = baseURL }
        if let protocolType { dict["protocol"] = protocolType.rawValue }
        if let model, !model.isEmpty { dict["model"] = model }
        if let apiKey, !apiKey.isEmpty { dict["api_key"] = apiKey }

        let bodyData = try JSONSerialization.data(withJSONObject: dict)
        let data = try await performRequest(
            path: "/api/settings/test",
            method: "POST",
            body: bodyData,
            settings: settings
        )
        return try JSONDecoder().decode(ProviderTestResponse.self, from: data)
    }

    // MARK: - Pairing (no-auth redeem, authed code fetch)

    public struct PairingCodeResponse: Codable, Sendable {
        public let code: String
        public let expiresAt: Double?
        public let pairingUri: String?

        enum CodingKeys: String, CodingKey {
            case code
            case expiresAt = "expires_at"
            case pairingUri = "pairing_uri"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.code = try container.decode(String.self, forKey: .code)
            if let d = try? container.decode(Double.self, forKey: .expiresAt) {
                self.expiresAt = d
            } else if let s = try? container.decode(String.self, forKey: .expiresAt), let d = Double(s) {
                self.expiresAt = d
            } else {
                self.expiresAt = nil
            }
            self.pairingUri = try? container.decode(String.self, forKey: .pairingUri)
        }
    }

    public struct PairingRedeemResponse: Codable, Sendable {
        public let token: String
        public let expiresAt: Double?

        enum CodingKeys: String, CodingKey {
            case token
            case expiresAt = "expires_at"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.token = try container.decode(String.self, forKey: .token)
            if let d = try? container.decode(Double.self, forKey: .expiresAt) {
                self.expiresAt = d
            } else if let s = try? container.decode(String.self, forKey: .expiresAt), let d = Double(s) {
                self.expiresAt = d
            } else {
                self.expiresAt = nil
            }
        }
    }

    /// GET /api/pairing/code (requires auth). Returns the current 6-digit code + pairing URI.
    public func getPairingCode(using settings: ServerConnectionSettings) async throws -> PairingCodeResponse {
        let data = try await performRequest(path: "/api/pairing/code", method: "GET", settings: settings)
        return try JSONDecoder().decode(PairingCodeResponse.self, from: data)
    }

    /// POST {base}/api/pairing/redeem {code, device_name} with NO auth header.
    /// Returns {token, expires_at}.
    public func redeemPairing(
        code: String,
        deviceName: String,
        host: String,
        port: Int,
        useTLS: Bool = false
    ) async throws -> PairingRedeemResponse {
        var components = URLComponents()
        components.scheme = useTLS ? "https" : "http"
        components.host = host.isEmpty ? "127.0.0.1" : host
        components.port = port
        guard let base = components.url,
              let url = URL(string: base.absoluteString + "/api/pairing/redeem") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["code": code, "device_name": deviceName]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(PairingRedeemResponse.self, from: data)
    }

    func performRequest(
        path: String,
        method: String,
        body: Data? = nil,
        userToken: String? = nil,
        timeout: TimeInterval? = nil,
        settings: ServerConnectionSettings
    ) async throws -> Data {
        guard let baseURL = settings.baseHTTPURL,
              let url = URL(string: baseURL.absoluteString + path) else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout ?? (path == "/api/voice/synthesize" ? 25 : 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        settings.authorize(&request)

        if let userToken, !userToken.isEmpty {
            request.setValue(userToken, forHTTPHeaderField: "X-Jarvis-User")
        }

        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
            throw AccountRequestError(statusCode: http.statusCode, message: detail ?? "Request failed (\(http.statusCode)).")
        }
        return data
    }
}
