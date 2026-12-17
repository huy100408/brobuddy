import Foundation
import Combine
import SwiftUI

/// App-wide bilingual state (English / Vietnamese) for UI, STT, TTS, and agent reasoning.
@MainActor
public final class LanguageManager: ObservableObject {
    /// Authoritative language ("en" or "vi"). Mutate only via `setLanguage` / `toggle`.
    @Published public private(set) var appLanguage: String

    private let defaults: UserDefaults

    public init(language: String? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let chosen = defaults.bool(forKey: "jarvis.languageChosen")
        let stored = language ?? (chosen ? defaults.string(forKey: "jarvis.appLanguage") : nil)
        self.appLanguage = Self.normalize(stored)
    }

    /// Normalizes, publishes and persists the language.
    public func setLanguage(_ value: String?) {
        let normalized = Self.normalize(value)
        if normalized != appLanguage { appLanguage = normalized }
        defaults.set(normalized, forKey: "jarvis.appLanguage")
        defaults.set(true, forKey: "jarvis.languageChosen")
    }

    /// Binding for controls that edit the language.
    public var binding: Binding<String> {
        Binding(get: { self.appLanguage }, set: { self.setLanguage($0) })
    }

    public static func normalize(_ value: String?) -> String {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else {
            return "en"
        }
        return v.hasPrefix("vi") ? "vi" : "en"
    }

    public var localeTag: String { appLanguage == "vi" ? "vi-VN" : "en-US" }
    public var isVietnamese: Bool { appLanguage == "vi" }

    public func toggle() {
        setLanguage(appLanguage == "vi" ? "en" : "vi")
    }
}
