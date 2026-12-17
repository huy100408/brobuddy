import Foundation
import Security

/// Nonisolated consumer guard: a quarantined or differently-owned credential must
/// never be selected for synthesis while reconciliation is waiting for Keychain access.
enum FishVoiceCredentialPolicy {
    static func canUseKey(defaults: UserDefaults = .standard) -> Bool {
        guard let data = defaults.data(forKey: "jarvis.fishKeySync.state.v2") else { return true }
        guard let state = try? JSONDecoder().decode(FishSyncLocalState.self, from: data),
              state.needsClear != true else { return false }
        if let owner = state.owner {
            return owner == defaults.string(forKey: "jarvis.cloud.activeAccountID")
        }
        return true // A deliberately entered pre-sign-in, device-only key.
    }
}

/// Voice that runs on the phone itself: the Fish Audio key stays in this device's
/// Keychain; model, reference id and engine are local UserDefaults preferences.
enum PhoneVoiceService {
    static let defaultModel = "s2.1-pro-free"
    static let vietnameseReaderModel = "744c96768ad9470099d989a1b1135d3a"
    static let englishReferenceID = "5d54f31470f743a796e3ee669941d449"
    /// The previous English default; a phone that saved it gets the new voice.
    static let legacyEnglishReferenceID = "14129c3e320149449d6bada6862f7338"
    static let vietnameseReferenceID = "efce6f430c594d9185f7c827c53a283b"
    static let maxChars = 1500

    private static let service = "com.jarvis.phone-voice"
    private static let account = "fish_api_key"
    private static let modelKey = "jarvis.phone.fishModel"
    private static let referenceKey = "jarvis.phone.fishReferenceID"
    private static let engineKey = "jarvis.phone.ttsEngine"

    struct VoiceError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Local settings

    /// "fish" or "iphone".
    static var engine: String {
        get { UserDefaults.standard.string(forKey: engineKey) == "iphone" ? "iphone" : "fish" }
        set { UserDefaults.standard.set(newValue == "iphone" ? "iphone" : "fish", forKey: engineKey) }
    }

    static var model: String {
        get { UserDefaults.standard.string(forKey: modelKey) ?? defaultModel }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }

    static var referenceID: String {
        get {
            let saved = UserDefaults.standard.string(forKey: referenceKey)
            return saved == nil || saved == legacyEnglishReferenceID ? englishReferenceID : saved!
        }
        set { UserDefaults.standard.set(newValue, forKey: referenceKey) }
    }

    static var hasKey: Bool { !(loadKey() ?? "").isEmpty }

    /// True when replies should be spoken through Fish on this phone.
    static var fishActive: Bool { engine == "fish" && hasKey }

    static func loadKey() -> String? {
        guard FishVoiceCredentialPolicy.canUseKey() else { return nil }
        return loadKeyForSync()
    }

    /// Raw accessor only for ownership-aware reconciliation, never for audio consumers.
    static func loadKeyForSync() -> String? {
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8) else { return nil }
        return key
    }

    @discardableResult
    static func saveKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return clearKey() }
        let data = Data(trimmed.utf8)
        let status = SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = baseQuery()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func clearKey() -> Bool {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Forgets everything stored on this phone (sign-out or account switch).
    static func resetLocal() {
        clearKey()
        let d = UserDefaults.standard
        for k in [modelKey, referenceKey, engineKey] { d.removeObject(forKey: k) }
    }

    private static func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// The reference id to use for a language. A custom id wins; the stock English id
    /// switches to the Vietnamese voice when the app speaks Vietnamese.
    static func effectiveReferenceID(language: String, custom: String? = nil) -> String {
        let id = (custom ?? referenceID).trimmingCharacters(in: .whitespacesAndNewlines)
        if language == "vi" && (id.isEmpty || id == englishReferenceID) { return vietnameseReferenceID }
        return id.isEmpty ? (language == "vi" ? vietnameseReferenceID : englishReferenceID) : id
    }

    // MARK: - Fish synthesis

    /// Synthesizes `text` (capped to 1500 chars) to mp3 bytes. Runs off the main thread.
    static func synthesize(_ text: String, language: String, key overrideKey: String? = nil,
                           model overrideModel: String? = nil, referenceID overrideReference: String? = nil) async throws -> Data {
        guard let key = overrideKey ?? loadKey(), !key.isEmpty else {
            throw VoiceError(message: "No Fish Audio key saved on this phone.")
        }
        let spoken = String(VietnameseSpeechText.forSpeech(text, language: language).prefix(maxChars))
        guard !spoken.isEmpty else { throw VoiceError(message: "Nothing to say.") }
        let model = overrideModel ?? Self.model
        let reference = effectiveReferenceID(language: language, custom: overrideReference ?? referenceID)
        // URLSession.data is async and cancellation-aware, so a cancelled caller aborts the request.
        return try await request(text: spoken, key: key, model: model, reference: reference, language: language)
    }

    /// Vietnamese tells Fish the language (it otherwise guesses per chunk) and asks for its
    /// most stable mode; the default "balanced" trades pronunciation for speed.
    static func requestBody(text: String, reference: String, language: String) throws -> [String: Any] {
        var body: [String: Any] = ["text": text, "format": "mp3"]
        if !reference.isEmpty { body["reference_id"] = reference }
        if language == "vi" {
            body["language"] = "vi"
            body["latency"] = "normal"
        }
        return body
    }

    private static func request(text: String, key: String, model: String, reference: String,
                                language: String) async throws -> Data {
        guard let url = URL(string: "https://api.fish.audio/v1/tts") else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(model, forHTTPHeaderField: "model")
        req.httpBody = try JSONSerialization.data(
            withJSONObject: requestBody(text: text, reference: reference, language: language))
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200..<300:
                guard !data.isEmpty else { throw VoiceError(message: "Fish Audio returned no audio.") }
                return data
            case 401, 402, 403:
                throw VoiceError(message: "Fish Audio rejected the key (HTTP \(status)). Check the key and your Fish credit.")
            case 429:
                throw VoiceError(message: "Fish Audio is rate limiting this key. Try again shortly.")
            default:
                throw VoiceError(message: "Fish Audio error (HTTP \(status)).")
            }
        } catch let error as VoiceError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw VoiceError(message: "Fish Audio timed out after 20 seconds.")
            case .cancelled: throw error
            default: throw VoiceError(message: "No network connection to Fish Audio.")
            }
        }
    }

    /// Splits text into pieces of at most `maxChars`, cutting at sentence ends where possible.
    static func chunks(_ text: String, limit: Int = maxChars, maxChunks: Int = 4) -> [String] {
        var rest = Substring(SpeechMarkup.strip(text))
        var out: [String] = []
        while !rest.isEmpty && out.count < maxChunks {
            if rest.count <= limit { out.append(String(rest)); break }
            let window = rest.prefix(limit)
            let cut = window.lastIndex(where: { ".!?\n".contains($0) }).map { window.index(after: $0) } ?? window.endIndex
            out.append(String(rest[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines))
            rest = rest[cut...].drop(while: { $0.isWhitespace })
        }
        return out.filter { !$0.isEmpty }
    }

    // MARK: - Retired account synchronization

    /// Kept for older sign-in callers; device credentials never come from cloud storage.
    @MainActor
    @discardableResult
    static func loadFromAccount() async -> Bool { false }

    /// Compatibility no-op while older settings callers upgrade to local-only storage.
    @MainActor
    static func pushToAccount(key: String?, model: String?, referenceID: String?) async throws {}
}