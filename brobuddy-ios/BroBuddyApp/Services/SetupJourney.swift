import Foundation

/// First-run setup that survives quit, restart and update: which steps are done, where to
/// resume, and whether the try-before-setup demo was seen. Stored in UserDefaults only
/// (no secrets, no Keychain).
enum SetupStep: String, CaseIterable, Codable, Comparable {
    case language, name, ai, permissions, voice, shortcuts, done

    static func < (a: Self, b: Self) -> Bool { a.index < b.index }
    var index: Int { Self.allCases.firstIndex(of: self)! }

    /// Short friendly names for the progress strip.
    func title(vi: Bool) -> String {
        switch self {
        case .language: return vi ? "Ngôn ngữ" : "Language"
        case .name: return vi ? "Tên bạn" : "Your name"
        case .ai: return vi ? "Bộ não" : "Brain"
        case .permissions: return vi ? "Quyền" : "Permissions"
        case .voice: return vi ? "Giọng nói" : "Voice"
        case .shortcuts: return vi ? "Phím tắt" : "Shortcuts"
        case .done: return vi ? "Xong" : "Done"
        }
    }

    var icon: String {
        switch self {
        case .language: return "globe"
        case .name: return "person.fill"
        case .ai: return "sparkles"
        case .permissions: return "lock.shield.fill"
        case .voice: return "waveform"
        case .shortcuts: return "keyboard"
        case .done: return "checkmark.seal.fill"
        }
    }
}

struct SetupProgress: Codable, Equatable {
    static let storageKey = "brobuddy.setupProgress.v1"
    /// Permissions setup needs before the step counts as done. The rest stay optional.
    static let requiredPermissions: Set<String> = ["accessibility", "screen"]

    var completed: Set<SetupStep> = []
    var demoSeen = false
    /// Provider that answered the real "say hi" test; the AI step counts only after one.
    var aiTestedProvider: String?
    var voiceSkipped = false

    /// The first unfinished step in order; `.done` when everything before it is finished.
    var resumeStep: SetupStep {
        SetupStep.allCases.first { $0 != .done && !completed.contains($0) } ?? .done
    }

    var finishedCount: Int { completed.subtracting([.done]).count }

    mutating func complete(_ step: SetupStep) {
        if step == .ai && aiTestedProvider == nil { return }
        completed.insert(step)
    }

    mutating func aiAnswered(_ provider: String) {
        aiTestedProvider = provider
        completed.insert(.ai)
    }

    /// A different provider was picked: it has to say hi again.
    mutating func aiChanged(to provider: String?) {
        guard provider != aiTestedProvider else { return }
        aiTestedProvider = nil
        completed.remove(.ai)
    }

    /// macOS can revoke access any time (System Settings, tccutil, an update): a required
    /// permission that is no longer granted reopens the step. Returns what to ask for.
    @discardableResult
    mutating func recheck(granted: [String: Bool]) -> [String] {
        let missing = granted.filter { !$0.value }.map(\.key).sorted()
        if missing.contains(where: Self.requiredPermissions.contains) { completed.remove(.permissions) }
        return missing
    }

    mutating func voiceReady(_ installed: Bool) {
        if installed { completed.insert(.voice) } else if !voiceSkipped { completed.remove(.voice) }
    }

    static func load(_ defaults: UserDefaults = .standard) -> SetupProgress {
        defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(SetupProgress.self, from: $0) } ?? SetupProgress()
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.storageKey)
    }

    /// Status words from OnboardingPermissionService -> granted flags.
    static func granted(_ statuses: [String: String]) -> [String: Bool] {
        statuses.compactMapValues { status in
            let s = status.lowercased()
            if s.hasPrefix("granted") || s.hasPrefix("authorized") { return true }
            if s.hasPrefix("not") { return false }
            return nil // "Checking…", "Server unavailable": unknown, never counts as revoked
        }
    }
}
