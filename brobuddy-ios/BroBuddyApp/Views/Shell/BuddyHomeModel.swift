import SwiftUI

/// What BroBuddy is doing right now, as the mascot shows it.
enum BuddyMood: Equatable {
    case idle, listening, thinking, acting, speaking, done, error, sleepy, offline, approval

    static func resolve(connected: Bool, recording: Bool, playing: Bool, state: BroBuddyExecutionState,
                        approvalPending: Bool, celebrating: Bool, lastTurnFailed: Bool, hour: Int) -> BuddyMood {
        if approvalPending || state == .awaitingApproval { return .approval }
        if recording { return .listening }
        if playing { return .speaking }
        if !connected { return .offline }
        switch state {
        case .thinking: return .thinking
        case .executingTool: return .acting
        case .listening: return .listening
        case .speaking: return .speaking
        default: break
        }
        if celebrating { return .done }
        if lastTurnFailed { return .error }
        if hour >= 23 || hour < 6 { return .sleepy }
        return .idle
    }

    var pose: BuddyPose {
        switch self {
        case .idle, .listening, .speaking, .approval: return .normal
        case .thinking: return .working
        case .acting: return .typing
        case .done: return .success
        case .error: return .sad
        case .sleepy: return .sleeping
        case .offline: return .tired
        }
    }

    func caption(vi: Bool) -> String {
        let you = BuddyAddress.you()
        switch self {
        case .idle: return vi ? "Sẵn sàng giúp \(you)!" : "Ready when you are!"
        case .listening: return vi ? "Đang nghe nè…" : "I'm all ears…"
        case .thinking: return vi ? "Đang nghĩ chút…" : "Hmm, let me think…"
        case .acting: return vi ? "Đang làm đây!" : "On it!"
        case .speaking: return vi ? "Đang nói…" : "Talking…"
        case .done: return vi ? "Xong rồi nè!" : "All done!"
        case .error: return vi ? "Ối, có gì đó trục trặc." : "Oops, that didn't work."
        case .sleepy: return vi ? "Khuya rồi… BroBuddy vẫn ở đây." : "It's late… but I'm still here."
        case .offline: return vi ? "Chưa kết nối được máy chủ." : "I can't reach my server yet."
        case .approval: return vi ? "Cần \(you) đồng ý trước đã!" : "I need your OK first!"
        }
    }
}

/// The Vietnamese pronoun for "you" in BroBuddy's own lines: the one the user picked in setup
/// ("Anh Huy" → "anh"), else the neutral "bạn", so a greeting and a caption never mix the two.
enum BuddyAddress {
    static func you(defaults: UserDefaults = .standard) -> String {
        switch ProfilePreferences.normalizedViPrefix(defaults.string(forKey: ProfilePreferences.viAddressPrefixKey)) {
        case "Anh": return "anh"
        case "Chị": return "chị"
        default: return "bạn"
        }
    }
}

/// Time-of-day greeting in the user's language and form of address.
enum BuddyGreeting {
    static func title(vi: Bool, hour: Int, defaults: UserDefaults = .standard) -> String {
        // Same source as Settings → You: the friendly name (with the Vietnamese form of address in VI).
        let saved = ProfilePreferences.validatedName(defaults.string(forKey: ProfilePreferences.userNameKey))
        let name: String
        if vi {
            // Mid-sentence the pronoun is lowercase: "Chào buổi chiều, anh Huy!"
            let address = ProfilePreferences.vietnameseAddress(name: saved, prefix: defaults.string(forKey: ProfilePreferences.viAddressPrefixKey)) ?? ""
            let prefix = ProfilePreferences.normalizedViPrefix(defaults.string(forKey: ProfilePreferences.viAddressPrefixKey))
            name = prefix.isEmpty ? address : address.replacingOccurrences(of: prefix + " ", with: prefix.lowercased() + " ",
                                                                             options: .anchored)
        } else {
            name = englishName(defaults: defaults)
        }
        let who = name.trimmingCharacters(in: .whitespaces)
        let late = hour >= 22 || hour < 5
        if vi {
            let hello = late ? "Khuya rồi đó" : hour < 11 ? "Chào buổi sáng" : hour < 18 ? "Chào buổi chiều" : "Chào buổi tối"
            return who.isEmpty ? "\(hello)!" : "\(hello), \(who)!"
        }
        let hello = late ? "Still up" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        return who.isEmpty ? "\(hello)!" : "\(hello), \(who)\(late ? "?" : "!")"
    }

    /// The friendly name for English greetings; legacy "Sir"/"Ma'am" titles are dropped.
    static func englishName(defaults: UserDefaults = .standard) -> String {
        if let saved = ProfilePreferences.validatedName(defaults.string(forKey: ProfilePreferences.userNameKey)) { return saved }
        let legacy = defaults.string(forKey: ProfilePreferences.honorificKey) ?? ""
        return ["Sir", "Ma'am"].contains(legacy) ? "" : legacy
    }

    static func subtitle(vi: Bool) -> String {
        vi ? "Hôm nay làm gì nào?" : "What are we doing today?"
    }
}

/// Friendly one-line labels for tool steps; raw tool names and arguments never reach the chat.
/// Words come from the shared `BuddyToolLabel` table (island, menu bar and chat say the same thing).
enum BuddyActivity {
    static func toolName(from title: String) -> String { BuddyToolLabel.toolName(from: title) }

    static func label(for item: HUDFeedItem, vi: Bool) -> (icon: String, text: String) {
        switch item.kind {
        case .agentThought: return ("lightbulb.fill", vi ? "Đang suy nghĩ" : "Thinking it through")
        case .terminalOutput: return ("terminal.fill", vi ? "Đang chạy lệnh" : "Running a command")
        default: break
        }
        let name = toolName(from: item.title)
        let phase = BuddyToolLabel.phase(of: item) ?? .running
        let icon = phase == .done ? "checkmark.circle.fill" : phase == .failed ? "exclamationmark.circle.fill" : BuddyToolLabel.icon(for: name)
        return (icon, BuddyToolLabel.text(for: name, phase, vi: vi))
    }
}

/// Splits a reply into prose, fenced code and standalone images for the chat bubble.
enum BuddyMarkdown {
    enum Block: Equatable {
        case text(String)
        case code(language: String, code: String)
        case image(URL, alt: String)
    }

    static func blocks(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var prose: [String] = []
        var code: [String]? = nil
        var lang = ""
        func flushProse() {
            let text = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.text(text)) }
            prose.removeAll()
        }
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let open = code {
                    blocks.append(.code(language: lang, code: open.joined(separator: "\n")))
                    code = nil
                } else {
                    flushProse()
                    lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    code = []
                }
                continue
            }
            if code != nil { code?.append(line); continue }
            if let image = image(in: trimmed) {
                flushProse()
                blocks.append(image)
                continue
            }
            prose.append(line)
        }
        if let open = code { blocks.append(.code(language: lang, code: open.joined(separator: "\n"))) } // unterminated fence while streaming
        flushProse()
        return blocks
    }

    /// `![alt](https://…)` on its own line.
    private static func image(in line: String) -> Block? {
        guard line.hasPrefix("!["), line.hasSuffix(")"),
              let mid = line.range(of: "]("),
              let url = URL(string: String(line[mid.upperBound..<line.index(before: line.endIndex)])),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return .image(url, alt: String(line[line.index(line.startIndex, offsetBy: 2)..<mid.lowerBound]))
    }
}
