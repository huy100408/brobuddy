import Foundation

/// Local, device-only profile preferences: how BroBuddy addresses the user and
/// which pronouns it should use. Mirrors `brobuddy_core.i18n` so the desktop agent
/// and the standalone phone prompt agree on the same validated values.
///
/// Nothing here is synced to the BroBuddy account. The English honorific, the
/// Vietnamese name prefix and the pronouns are kept separate so choosing one
/// never overwrites another.
public enum ProfilePreferences {
    public static let viAddressPrefixes = ["Anh", "Chị", "Bạn"]
    public static let supportedPronouns = ["they/them", "she/her", "he/him"]
    public static let unspecifiedPronounsLabel = "Prefer not to say"

    public static let userNameKey = "jarvis.userName"
    public static let honorificKey = "jarvis.honorific"
    public static let addressChoiceKey = "jarvis.addressChoice"
    public static let viAddressPrefixKey = "jarvis.viAddressPrefix"
    public static let pronounsKey = "jarvis.pronouns"

    public struct Draft: Equatable {
        public var userName: String
        public var englishAddress: String
        public var viPrefix: String
        public var pronouns: String
    }

    /// Supported pronoun sets only; anything else (including the picker's
    /// "Prefer not to say" label) becomes an empty "unspecified" value.
    public static func normalizedPronouns(_ raw: String?) -> String {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return supportedPronouns.contains(value) ? value : ""
    }

    /// Saved pronouns as the onboarding picker label; empty becomes "Prefer not to say".
    public static func pickerPronounLabel(_ raw: String?) -> String {
        let value = normalizedPronouns(raw)
        return value.isEmpty ? unspecifiedPronounsLabel : value
    }

    /// Supported Vietnamese address prefix only; empty means name-only.
    public static func normalizedViPrefix(_ raw: String?) -> String {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return viAddressPrefixes.contains(value) ? value : ""
    }

    public static func validatedName(_ raw: String?) -> String? {
        let name = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return OnboardingState.validName(name) ? name : nil
    }

    /// Validated name-based Vietnamese address, mirroring core `vietnamese_address`.
    public static func vietnameseAddress(name: String?, prefix: String?) -> String? {
        guard let name = validatedName(name) else { return nil }
        let prefix = normalizedViPrefix(prefix)
        return prefix.isEmpty ? name : "\(prefix) \(name)"
    }

    /// English address from the saved honorific; never empty and never a
    /// Vietnamese prefix. Falls back to the name, then "Sir".
    public static func englishAddress(honorific: String?, name: String? = nil) -> String {
        let value = (honorific ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { return value }
        return validatedName(name) ?? "Sir"
    }

    /// Build the separated local preference values from the setup/profile form.
    public static func draft(name: String,
                             isVietnamese: Bool,
                             addressChoice: String,
                             pronouns rawPronouns: String?,
                             existingHonorific: String?,
                             existingViPrefix: String?) -> Draft {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let english: String
        let viPrefix: String
        if isVietnamese {
            // Choosing a Vietnamese prefix must not overwrite the saved English address;
            // with none saved, the name is the English fallback, never a Vietnamese prefix.
            english = englishAddress(honorific: existingHonorific, name: clean)
            viPrefix = normalizedViPrefix(addressChoice == "Name only" ? "" : addressChoice)
        } else {
            english = addressChoice == "Name only" ? clean : addressChoice
            viPrefix = normalizedViPrefix(existingViPrefix)
        }
        return Draft(userName: clean, englishAddress: english, viPrefix: viPrefix,
                     pronouns: normalizedPronouns(rawPronouns))
    }

    /// `PUT /api/settings` body for the profile step. Sends only profile fields so
    /// the server's profile fast path applies and no provider settings change.
    public static func settingsPayload(_ draft: Draft, isVietnamese: Bool) -> [String: Any] {
        var body: [String: Any] = ["user_name": draft.userName, "pronouns": draft.pronouns]
        if isVietnamese {
            body["vi_address_prefix"] = draft.viPrefix
        } else {
            body["honorific"] = draft.englishAddress
        }
        return body
    }

    /// Set when the paired computer could not be reached during setup; cleared after a successful sync.
    public static let pendingSyncKey = "jarvis.profilePendingSync"

    /// Language the pending profile was entered in; only that language's address is sent,
    /// so the computer's saved address for the other language is kept.
    public static let pendingSyncVietnameseKey = "jarvis.profilePendingSyncVietnamese"

    /// `PUT /api/settings` body rebuilt from the stored values, the same shape as
    /// `settingsPayload`. Nil when no valid name is stored.
    public static func storedPayload(isVietnamese: Bool, defaults: UserDefaults = .standard) -> [String: Any]? {
        guard let name = validatedName(defaults.string(forKey: userNameKey)) else { return nil }
        let draft = Draft(userName: name,
                          englishAddress: englishAddress(honorific: defaults.string(forKey: honorificKey), name: name),
                          viPrefix: normalizedViPrefix(defaults.string(forKey: viAddressPrefixKey)),
                          pronouns: normalizedPronouns(defaults.string(forKey: pronounsKey)))
        return settingsPayload(draft, isVietnamese: isVietnamese)
    }

    /// Sends a profile saved while the computer was unreachable. No-op unless one is pending.
    public static func syncPendingIfNeeded(settings: ServerConnectionSettings, defaults: UserDefaults = .standard,
                                            send: ((Data) async throws -> Void)? = nil) async {
        let revision = defaults.string(forKey: "jarvis.profileRevision")
        let vietnamese = defaults.bool(forKey: pendingSyncVietnameseKey)
        guard defaults.bool(forKey: pendingSyncKey),
              let payload = storedPayload(isVietnamese: vietnamese, defaults: defaults),
              let body = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys) else { return }
        do {
            if let send { try await send(body) }
            else { _ = try await BroBuddyAPIClient().performRequest(path: "/api/settings", method: "PUT", body: body, settings: settings) }
            let current = storedPayload(isVietnamese: defaults.bool(forKey: pendingSyncVietnameseKey), defaults: defaults)
                .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
            guard revision == defaults.string(forKey: "jarvis.profileRevision"),
                  vietnamese == defaults.bool(forKey: pendingSyncVietnameseKey), body == current else { return }
            defaults.set(false, forKey: pendingSyncKey)
        } catch { /* Keep the draft pending for the next successful connection. */ }
    }

    /// Persist the draft locally. Values are device-only; nothing is uploaded.
    public static func store(_ draft: Draft, addressChoice: String, defaults: UserDefaults = .standard) {
        defaults.set(UUID().uuidString, forKey: "jarvis.profileRevision")
        defaults.set(draft.userName, forKey: userNameKey)
        defaults.set(draft.englishAddress, forKey: honorificKey)
        defaults.set(addressChoice, forKey: addressChoiceKey)
        defaults.set(draft.viPrefix, forKey: viAddressPrefixKey)
        defaults.set(draft.pronouns, forKey: pronounsKey)
    }
}