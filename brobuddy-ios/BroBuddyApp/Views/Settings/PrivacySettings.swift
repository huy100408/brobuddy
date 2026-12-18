#if os(macOS)
import SwiftUI

// Contract: SETTINGS_CONTRACT.md "Privacy". Master token only; every fact comes from the running server.

struct PrivacyPicture: Decodable, Equatable {
    struct Provider: Decodable, Equatable { var kind: String; var label: String; var local: Bool }
    struct Providers: Decodable, Equatable { var providers: [Provider]; var allLocal: Bool
        enum CodingKeys: String, CodingKey { case providers, allLocal = "all_local" } }
    struct Voice: Decodable, Equatable {
        var stt: String
        var sttUploaded: Bool?
        var ttsEngine: String
        var ttsCloud: Bool
        var ttsCloudWhen: String
        var ttsCloudName: String?
        enum CodingKeys: String, CodingKey {
            case stt, sttUploaded = "stt_uploaded", ttsEngine = "tts_engine", ttsCloud = "tts_cloud"
            case ttsCloudWhen = "tts_cloud_when", ttsCloudName = "tts_cloud_name"
        }
    }
    struct Category: Decodable, Equatable, Identifiable {
        var id: String
        var paths: [String]
        var items: Int
        var bytes: Int
        var clientSide: Bool
        enum CodingKeys: String, CodingKey { case id, paths, items, bytes, clientSide = "client_side" }
    }
    var provider: Providers
    var voice: Voice
    var categories: [Category]
    var neverLeaves: [String]
    enum CodingKeys: String, CodingKey { case provider, voice, categories, neverLeaves = "never_leaves" }
}

extension PrivacyPicture {
    /// Fixed picture for snapshots and tests: local Whisper, Claude Code, Fish key saved.
    static let sample: PrivacyPicture = {
        let json = """
        {"provider":{"providers":[{"kind":"claude_cli","label":"Claude Code (your Claude subscription)","local":false}],"all_local":false},
         "voice":{"stt":"local-whisper","stt_uploaded":false,"tts_engine":"kokoro","tts_cloud":true,"tts_cloud_when":"vietnamese","tts_cloud_name":"Fish Audio"},
         "categories":[
          {"id":"chats","paths":[],"items":0,"bytes":0,"client_side":true},
          {"id":"memory","paths":["~/Library/Application Support/BroBuddy/core/memory.json"],"items":1,"bytes":2048,"client_side":false},
          {"id":"documents","paths":["~/.brobuddy/brobuddy.db"],"items":37,"bytes":0,"client_side":false},
          {"id":"reminders","paths":["~/Library/Application Support/BroBuddy/reminders"],"items":0,"bytes":0,"client_side":false},
          {"id":"macros","paths":["~/.brobuddy/macros","~/.brobuddy/packs"],"items":3,"bytes":5120,"client_side":false},
          {"id":"walkthroughs","paths":["~/.brobuddy/walkthroughs"],"items":2,"bytes":1800,"client_side":false},
          {"id":"logs","paths":["~/.brobuddy/audit.jsonl"],"items":2,"bytes":184000,"client_side":false},
          {"id":"voice_cache","paths":["~/Library/Application Support/BroBuddy/voice-cache"],"items":58,"bytes":9400000,"client_side":false}],
         "never_leaves":["passwords","keychain","secure_fields","api_keys"]}
        """
        return try! JSONDecoder().decode(PrivacyPicture.self, from: Data(json.utf8))
    }()
}

/// All the words, EN and VI, built from the live picture.
enum PrivacyText {
    static func tr(_ vi: Bool, _ en: String, _ vn: String) -> String { vi ? vn : en }

    /// The server's labels read like placeholders ("Claude Code (your Claude subscription)") and are English only:
    /// known kinds get a friendly line in the app's language, unknown ones keep the server's label.
    static func providerName(_ p: PrivacyPicture.Provider, vi: Bool) -> String {
        let names: [String: (String, String)] = [
            "claude_cli": ("Claude Code — on your Claude plan", "Claude Code — gói Claude của bạn"),
            "codex_cli": ("Codex — on your ChatGPT plan", "Codex — gói ChatGPT của bạn"),
            "ollama": ("Ollama — runs on this Mac", "Ollama — chạy trên máy này"),
            "lmstudio": ("LM Studio — runs on this Mac", "LM Studio — chạy trên máy này"),
            "anthropic_api": ("Anthropic — with your API key", "Anthropic — khóa API của bạn"),
            "openai_api": ("OpenAI — with your API key", "OpenAI — khóa API của bạn"),
            "gemini_api": ("Google Gemini — with your API key", "Google Gemini — khóa API của bạn"),
            "openrouter_api": ("OpenRouter — with your API key", "OpenRouter — khóa API của bạn"),
            "openai_compatible": ("Another OpenAI-compatible server", "Máy chủ tương thích OpenAI khác"),
            "auto": ("The best AI found on this Mac", "AI tốt nhất tìm thấy trên máy này"),
        ]
        guard let name = names[p.kind] else { return p.label }
        return vi ? name.1 : name.0
    }

    static func screen(_ p: PrivacyPicture, vi: Bool) -> String {
        let names = p.provider.providers.map { providerName($0, vi: vi) }.joined(separator: ", ")
        let who = names.isEmpty ? tr(vi, "the AI you pick", "AI bạn chọn") : names
        return p.provider.allLocal
            ? tr(vi, "Only while the eye badge shows. Pictures go to \(who), which runs on this Mac, so they never leave it.",
                 "Chỉ khi huy hiệu con mắt hiện. Ảnh đi tới \(who), chạy ngay trên máy Mac này nên không rời khỏi máy.")
            : tr(vi, "Only while the eye badge shows. Pictures go to one place: \(who). Not saved by BroBuddy.",
                 "Chỉ khi huy hiệu con mắt hiện. Ảnh chỉ đi tới một nơi: \(who). BroBuddy không lưu lại.")
    }

    static func listening(_ p: PrivacyPicture, vi: Bool) -> String {
        p.voice.stt == "local-whisper"
            ? tr(vi, "Whisper turns your voice into text on this Mac. Audio is never uploaded.",
                 "Whisper chuyển giọng nói thành chữ ngay trên máy Mac này. Âm thanh không bao giờ được tải lên.")
            : tr(vi, "The Whisper model is not installed yet, so the Mac may use Apple's speech recognition, which Apple can process.",
                 "Chưa cài mô hình Whisper nên máy Mac có thể dùng nhận dạng giọng nói của Apple, và Apple có thể xử lý.")
    }

    static func speaking(_ p: PrivacyPicture, vi: Bool) -> String {
        let v = p.voice
        guard v.ttsCloud else {
            return tr(vi, "Kokoro and VieNeu speak on this Mac. Nothing is sent. No Fish Audio key is saved.",
                      "Kokoro và VieNeu đọc ngay trên máy Mac này. Không gửi gì đi. Chưa lưu khóa Fish Audio.")
        }
        let name = v.ttsCloudName ?? "Fish Audio"
        return v.ttsCloudWhen == "always"
            ? tr(vi, "Text to be spoken goes to \(name), because you picked it as the voice.",
                 "Đoạn chữ cần đọc được gửi cho \(name) vì bạn đã chọn nó làm giọng đọc.")
            : tr(vi, "Vietnamese replies are spoken by \(name) in the cloud, because you saved its key. English stays on this Mac.",
                 "Câu trả lời tiếng Việt được \(name) đọc trên đám mây vì bạn đã lưu khóa. Tiếng Anh ở lại trên máy Mac này.")
    }

    static func title(_ id: String, vi: Bool) -> String {
        switch id {
        case "chats": return tr(vi, "Chats", "Cuộc trò chuyện")
        case "memory": return tr(vi, "Memory", "Bộ nhớ")
        case "documents": return tr(vi, "Documents", "Tài liệu")
        case "reminders": return tr(vi, "Reminders", "Lời nhắc")
        case "macros": return tr(vi, "Macros and packs", "Macro và gói")
        case "walkthroughs": return tr(vi, "Walkthroughs", "Hướng dẫn từng bước")
        case "logs": return tr(vi, "Logs", "Nhật ký")
        case "voice_cache": return tr(vi, "Spoken replies cache", "Bộ nhớ đệm giọng nói")
        default: return id
        }
    }

    static func detail(_ id: String, vi: Bool) -> String {
        switch id {
        case "chats": return tr(vi, "Your conversation list, kept by this app on this Mac.", "Danh sách trò chuyện, do ứng dụng này lưu trên máy Mac này.")
        case "memory": return tr(vi, "Facts you asked BroBuddy to remember.", "Điều bạn nhờ BroBuddy nhớ.")
        case "documents": return tr(vi, "Names and paths of files you opened with BroBuddy. Never their contents.", "Tên và đường dẫn tệp bạn đã mở bằng BroBuddy. Không bao giờ là nội dung.")
        case "reminders": return tr(vi, "Reminders you set.", "Lời nhắc bạn đã đặt.")
        case "macros": return tr(vi, "Recorded macros and installed packs.", "Macro đã ghi và gói đã cài.")
        case "walkthroughs": return tr(vi, "Step-by-step guides BroBuddy saved.", "Hướng dẫn từng bước BroBuddy đã lưu.")
        case "logs": return tr(vi, "What BroBuddy did and what you approved.", "BroBuddy đã làm gì và bạn đã duyệt gì.")
        case "voice_cache": return tr(vi, "Audio of replies already spoken.", "Âm thanh của những câu đã đọc.")
        default: return ""
        }
    }

    static func icon(_ id: String) -> String {
        ["chats": "bubble.left.and.bubble.right.fill", "memory": "brain.head.profile", "documents": "doc.text.fill",
         "reminders": "bell.fill", "macros": "record.circle", "walkthroughs": "figure.walk", "logs": "list.bullet.rectangle.fill",
         "voice_cache": "waveform"][id] ?? "folder.fill"
    }

    static func size(_ c: PrivacyPicture.Category, vi: Bool) -> String {
        if c.items == 0 { return tr(vi, "Empty", "Trống") }
        let n = c.items, s = n == 1 ? "" : "s"
        let items = c.id == "documents" ? tr(vi, "\(n) file\(s) noted", "\(n) tệp đã ghi") : tr(vi, "\(n) file\(s)", "\(n) tệp")
        if c.bytes == 0 { return items }
        return items + " · " + bytes(c.bytes, vi: vi)
    }

    /// File sizes with the app language's decimal mark (EN "9.4 MB", VI "9,4 MB"), not the Mac's region.
    static func bytes(_ count: Int, vi: Bool) -> String {
        let units = ["bytes", "KB", "MB", "GB", "TB"]
        var value = Double(count), unit = 0
        while value >= 1000, unit < units.count - 1 { value /= 1000; unit += 1 }
        let digits = unit >= 2 ? 0...1 : 0...0 // like Finder: "184 KB", "9.4 MB"
        let number = value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: vi ? "vi_VN" : "en_US")))
        return "\(number) \(units[unit])"
    }

    static func confirmTitle(_ id: String, vi: Bool) -> String {
        tr(vi, "Delete \(title(id, vi: false).lowercased())?", "Xóa \(title(id, vi: true).lowercased())?")
    }
}

extension BroBuddyAPIClient {
    func getPrivacy(using settings: ServerConnectionSettings) async throws -> PrivacyPicture {
        let data = try await performRequest(path: "/api/privacy", method: "GET", settings: settings)
        return try JSONDecoder().decode(PrivacyPicture.self, from: data)
    }

    func deletePrivacy(_ category: String, using settings: ServerConnectionSettings) async throws {
        _ = try await performRequest(path: "/api/privacy/\(category)?confirm=true", method: "DELETE", settings: settings)
    }
}

@MainActor
final class PrivacyModel: ObservableObject {
    @Published var picture: PrivacyPicture?
    @Published var failed = false
    @Published var busy: String?
    @Published var deleted: Set<String> = []
    private let api = BroBuddyAPIClient()

    func load(_ settings: ServerConnectionSettings) async {
        do { picture = try await api.getPrivacy(using: settings); failed = false } catch { failed = true }
    }

    /// Deletes one category: chats through the app, everything else through the server.
    func delete(_ id: String, settings: ServerConnectionSettings, clearChats: () -> Void) async {
        busy = id
        defer { busy = nil }
        if id == "chats" { clearChats(); deleted.insert(id); return }
        do { try await api.deletePrivacy(id, using: settings); deleted.insert(id); failed = false } catch { failed = true }
        await load(settings)
    }
}

/// The live page. Settings › Privacy.
struct PrivacySettingsView: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var chatCount = 0
    var clearChats: () -> Void = {}
    @StateObject private var model = PrivacyModel()

    var body: some View {
        PrivacyPanel(picture: model.picture, vi: vi, chatCount: chatCount, busy: model.busy, deleted: model.deleted,
                     failed: model.failed, onDelete: { id in
            Task { await model.delete(id, settings: settings, clearChats: clearChats) }
        })
        .task { await model.load(settings) }
    }
}

/// Pure view over a picture: the app and the snapshots draw the same thing.
struct PrivacyPanel: View {
    let picture: PrivacyPicture?
    let vi: Bool
    var chatCount = 0
    var busy: String?
    var deleted: Set<String> = []
    var failed = false
    var onDelete: (String) -> Void = { _ in }
    @State private var confirming: String?

    private func t(_ en: String, _ vn: String) -> String { PrivacyText.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let p = picture {
                SettingsCard(title: t("Where things go", "Dữ liệu đi đâu"), icon: "lock.shield.fill") {
                    fact("eye.fill", t("Screen pictures", "Ảnh màn hình"), PrivacyText.screen(p, vi: vi), tint: Buddy.accent)
                    Divider().overlay(Buddy.line)
                    fact("mic.fill", t("Listening", "Nghe"), PrivacyText.listening(p, vi: vi),
                         tint: p.voice.stt == "local-whisper" ? Buddy.mint : Buddy.sun)
                    Divider().overlay(Buddy.line)
                    fact("speaker.wave.2.fill", t("Speaking", "Nói"), PrivacyText.speaking(p, vi: vi),
                         tint: p.voice.ttsCloud ? Buddy.sun : Buddy.mint)
                    Divider().overlay(Buddy.line)
                    Text(t("No accounts, no analytics, no BroBuddy server. The only things that leave this Mac are what you send to your AI, and cloud voice if you added a key.",
                           "Không tài khoản, không phân tích dữ liệu, không máy chủ của BroBuddy. Thứ duy nhất rời khỏi máy Mac này là những gì bạn gửi cho AI của bạn, và giọng nói đám mây nếu bạn thêm khóa."))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                SettingsCard(title: t("Never leaves this Mac", "Không bao giờ rời khỏi máy"), icon: "lock.laptopcomputer") {
                    never("lock.fill", t("Passwords and your Keychain. BroBuddy stops and asks you first.", "Mật khẩu và Keychain của bạn. BroBuddy dừng lại và hỏi bạn trước."))
                    never("ellipsis.rectangle.fill", t("Fields macOS marks as secure, like password boxes.", "Các ô macOS đánh dấu là bảo mật, như ô nhập mật khẩu."))
                    never("key.fill", t("Your AI and Fish Audio keys. They sit in the Keychain: save or remove, never shown again.", "Khóa AI và khóa Fish Audio của bạn. Chúng nằm trong Keychain: lưu hoặc xóa, không bao giờ xem lại."))
                }
                SettingsCard(title: t("Delete my data", "Xóa dữ liệu của tôi"), icon: "trash.fill") {
                    Text(t("Each button deletes one kind of data from this Mac for good. Your settings, keys and token stay.",
                           "Mỗi nút xóa hẳn một loại dữ liệu khỏi máy Mac này. Cài đặt, khóa và token của bạn vẫn còn."))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                    ForEach(Array(p.categories.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { Divider().overlay(Buddy.line) }
                        category(c)
                    }
                }
            } else {
                SettingsCard(title: t("Privacy", "Quyền riêng tư"), icon: "lock.shield.fill") {
                    HStack(spacing: 12) {
                        BuddyMascot(pose: failed ? .sad : .normal, size: 40, animated: false, portrait: true).accessibilityHidden(true)
                        Text(failed ? t("Can't reach BroBuddy on this Mac, so I can't show the live picture. Start the server and open this page again.",
                                        "Không kết nối được BroBuddy trên máy Mac này nên chưa hiện được thông tin trực tiếp. Hãy khởi động máy chủ rồi mở lại trang này.")
                                    : t("Reading your settings…", "Đang đọc cài đặt của bạn…"))
                            .font(Buddy.text(13)).foregroundStyle(Buddy.inkSoft)
                    }
                }
            }
            Link(destination: URL(string: "https://huy100408.github.io/jarvis-install/\(vi ? "vi/quyen-rieng-tu.html" : "privacy.html")")!) {
                Label(t("Read the privacy page on the website", "Đọc trang quyền riêng tư trên website"), systemImage: "arrow.up.right.square")
                    .font(Buddy.text(12.5, .semibold))
            }
        }
        .confirmationDialog(confirming.map { PrivacyText.confirmTitle($0, vi: vi) } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible) {
            Button(t("Delete for good", "Xóa hẳn"), role: .destructive) { if let id = confirming { onDelete(id) }; confirming = nil }
            Button(t("Keep it", "Giữ lại"), role: .cancel) { confirming = nil }
        } message: { Text(t("This can't be undone.", "Không thể hoàn tác.")) }
    }

    private func fact(_ icon: String, _ title: String, _ text: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            BuddyIconBadge(icon: icon, tint: tint, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink)
                Text(text).font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Same badge as the rows above (one SF Symbol size, weight and mint tint), so the list reads as one set.
    private func never(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            BuddyIconBadge(icon: icon, tint: Buddy.mint, size: 30)
            Text(text).font(Buddy.text(12.5)).foregroundStyle(Buddy.ink).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func category(_ c: PrivacyPicture.Category) -> some View {
        let done = deleted.contains(c.id)
        let summary = c.clientSide ? t("\(chatCount) saved chat\(chatCount == 1 ? "" : "s")", "\(chatCount) cuộc trò chuyện") : PrivacyText.size(c, vi: vi)
        let empty = c.clientSide ? chatCount == 0 : c.items == 0
        return HStack(alignment: .top, spacing: 12) {
            BuddyIconBadge(icon: PrivacyText.icon(c.id), tint: Buddy.accent, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(PrivacyText.title(c.id, vi: vi)).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink)
                Text(PrivacyText.detail(c.id, vi: vi)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(c.paths, id: \.self) { path in
                    Text(path).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Buddy.inkFaint)
                        .textSelection(.enabled).lineLimit(2)
                }
            }
            Spacer(minLength: 10)
            VStack(alignment: .trailing, spacing: 6) {
                Text(done && empty ? t("Deleted", "Đã xóa") : summary).font(Buddy.text(11.5, .semibold)).foregroundStyle(done ? Buddy.mint : Buddy.inkSoft)
                // Always through the confirm dialog below; nothing is deleted on the first click.
                // Nothing to delete: no greyed-out button (unreadable), the summary already says "Empty".
                if !empty {
                    Button { confirming = c.id } label: { Text(t("Delete", "Xóa")).foregroundStyle(Buddy.coral) }
                        .buttonStyle(BuddySoftButtonStyle())
                        .disabled(busy != nil)
                        .accessibilityLabel(t("Delete \(PrivacyText.title(c.id, vi: false))", "Xóa \(PrivacyText.title(c.id, vi: true))"))
                }
            }
        }
    }
}
#endif
