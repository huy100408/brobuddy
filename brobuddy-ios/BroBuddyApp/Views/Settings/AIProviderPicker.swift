#if os(macOS)
import SwiftUI
import AppKit

/// One shared view of `/api/settings/router` for onboarding, the AI tab and the router tiers,
/// so a choice made in one place shows everywhere. Keys are write-only: nothing here reads one back.
@MainActor
final class AIProviderStore: ObservableObject {
    static let shared = AIProviderStore()

    @Published var router: RouterPublic?
    @Published var busy = false
    @Published var error = ""
    @Published var info = ""
    @Published var testing: Set<String> = []
    @Published var testNotes: [String: RouterTestResult] = [:]
    /// Snapshot rendering: show seeded data and never touch the network.
    var frozen = false

    private let api = BroBuddyAPIClient()

    func load(_ settings: ServerConnectionSettings, vi: Bool) async {
        guard !frozen, router == nil else { return }
        await run(vi: vi) { try await self.api.getRouter(using: settings) }
    }

    func refresh(_ settings: ServerConnectionSettings, vi: Bool) async {
        guard !frozen else { return }
        await run(vi: vi) { try await self.api.refreshRouter(using: settings) }
    }

    func chooseAuto(_ settings: ServerConnectionSettings, vi: Bool) async {
        guard !frozen else { return }
        if await run(vi: vi, { try await self.api.autoRouter(using: settings) }) {
            info = Phase4.tr(vi, "BroBuddy picks the best AI it finds for every message.",
                             "BroBuddy tự chọn AI tốt nhất nó tìm thấy cho mỗi tin nhắn.")
        }
    }

    /// Puts every tier on `kind`. API kinds need a model, so their list is fetched first.
    @discardableResult
    func use(_ kind: String, _ settings: ServerConnectionSettings, vi: Bool) async -> Bool {
        guard !frozen else { return false }
        var models = router?.provider(kind)?.models.map(\.id) ?? []
        let needsModel = AIProviderKind(rawValue: kind)?.takesKey ?? false
        if models.isEmpty && needsModel {
            models = (try? await api.listRouterModels(kind, using: settings))?.models.map(\.id) ?? []
        }
        if models.isEmpty && needsModel {
            error = Phase4.tr(vi, "This provider listed no models. Type one under Model router below, then Save.",
                              "Nhà cung cấp này không liệt kê mô hình. Hãy nhập một mô hình ở mục Bộ định tuyến bên dưới rồi Lưu.")
            return false
        }
        let name = ProviderCopy.name(kind, vi: vi)
        if await run(vi: vi, { try await self.api.updateRouter(.useEverywhere(kind, models: models), using: settings) }) {
            info = Phase4.tr(vi, "\(name) now answers. The current chat was reset so older messages stay private.",
                             "\(name) sẽ trả lời từ giờ. Cuộc trò chuyện hiện tại đã được đặt lại để tin cũ vẫn riêng tư.")
            return true
        }
        return false
    }

    /// Saves (or removes) a provider key and, for "Other server", its address. Keychain only.
    func saveKey(_ kind: String, key: String, baseURL: String?, clear: Bool = false,
                 _ settings: ServerConnectionSettings, vi: Bool) async -> Bool {
        guard !frozen else { return false }
        let update = RouterUpdate(providers: [kind: RouterProviderUpdate(typedKey: key, clearKey: clear, baseURL: baseURL)])
        guard await run(vi: vi, { try await self.api.updateRouter(update, using: settings) }) else { return false }
        info = clear ? Phase4.tr(vi, "Key removed from this Mac.", "Đã xóa khóa khỏi máy này.")
                     : Phase4.tr(vi, "Saved in this Mac's Keychain.", "Đã lưu vào Keychain của máy này.")
        return true
    }

    func test(_ kind: String, model: String? = nil, _ settings: ServerConnectionSettings, vi: Bool) async {
        guard !frozen else { return }
        testing.insert(kind); defer { testing.remove(kind) }
        do { testNotes[kind] = try await api.testRouterProvider(kind, model: model, using: settings) }
        catch { testNotes[kind] = RouterTestResult(success: false, error: Phase4.message(error, vi: vi)) }
    }

    /// Applies a router answer from elsewhere (the tier editor) so every view agrees.
    func adopt(_ router: RouterPublic) { self.router = router }

    @discardableResult
    private func run(vi: Bool, _ work: @escaping () async throws -> RouterPublic) async -> Bool {
        busy = true; defer { busy = false }
        do {
            router = try await work()
            error = ""
            return true
        } catch {
            self.error = Phase4.message(error, vi: vi)
            info = ""
            return false
        }
    }
}

extension AIProviderStatus {
    /// Short status word for the card pill.
    func pill(vi: Bool) -> (String, Color) {
        switch status {
        case "ready": return (Phase4.tr(vi, "Ready", "Sẵn sàng"), Buddy.mint)
        case "not_signed_in": return (Phase4.tr(vi, "Sign in once", "Cần đăng nhập"), Buddy.sun)
        case "not_running": return (Phase4.tr(vi, "Not running", "Chưa chạy"), Buddy.sun)
        case "no_models": return (Phase4.tr(vi, "No model yet", "Chưa có mô hình"), Buddy.sun)
        case "needs_key": return (Phase4.tr(vi, "Needs a key", "Cần khóa"), Buddy.inkFaint)
        case "needs_url": return (Phase4.tr(vi, "Needs an address", "Cần địa chỉ"), Buddy.inkFaint)
        case "not_installed": return (Phase4.tr(vi, "Not installed", "Chưa cài"), Buddy.inkFaint)
        default: return (Phase4.tr(vi, "Unknown", "Chưa rõ"), Buddy.inkFaint)
        }
    }

    /// Ready, or a key kind whose key is saved: something the user can switch to right now.
    var usable: Bool { available || (keyConfigured && known?.takesKey == true && status != "needs_url") }
}

/// EN + VI words for what the server reports by code. The server's own `message`/`fix`/`reason`
/// are English only, so the app says it in the app language from the code instead.
enum ProviderCopy {
    static func name(_ kind: String, vi: Bool = false) -> String {
        guard let k = AIProviderKind(rawValue: kind) else { return kind }
        return k == .openaiCompatible && vi ? "Máy chủ khác" : k.title
    }

    /// One next step for a provider that isn't ready yet. Commands stay in `code font`.
    static func hint(kind: String, status: String, vi: Bool) -> String? {
        let t = { (en: String, vn: String) in vi ? vn : en }
        switch (status, AIProviderKind(rawValue: kind)) {
        case ("not_signed_in", .claudeCLI?):
            return t("Open Terminal and run `claude` once to sign in, then press Check again.",
                     "Mở Terminal, chạy `claude` một lần để đăng nhập, rồi bấm Kiểm tra lại.")
        case ("not_signed_in", .codexCLI?):
            return t("Open Terminal and run `codex login` once, then press Check again.",
                     "Mở Terminal, chạy `codex login` một lần, rồi bấm Kiểm tra lại.")
        case ("not_installed", .claudeCLI?):
            return t("Install Claude Code from claude.com/product/claude-code, then run `claude` once to sign in.",
                     "Cài Claude Code từ claude.com/product/claude-code, rồi chạy `claude` một lần để đăng nhập.")
        case ("not_installed", .codexCLI?):
            return t("Install Codex with `npm i -g @openai/codex`, then run `codex login` once.",
                     "Cài Codex bằng lệnh `npm i -g @openai/codex`, rồi chạy `codex login` một lần.")
        case ("not_installed", .ollama?):
            return t("Install Ollama from ollama.com, open it, then run `ollama pull qwen3` in Terminal.",
                     "Cài Ollama từ ollama.com, mở nó lên, rồi chạy `ollama pull qwen3` trong Terminal.")
        case ("not_installed", .lmstudio?):
            return t("Install LM Studio from lmstudio.ai, load a model, then start its local server.",
                     "Cài LM Studio từ lmstudio.ai, tải một mô hình, rồi bật máy chủ cục bộ của nó.")
        case ("not_running", .ollama?):
            return t("Open the Ollama app (or run `ollama serve`), then press Check again.",
                     "Mở ứng dụng Ollama (hoặc chạy `ollama serve`), rồi bấm Kiểm tra lại.")
        case ("not_running", .lmstudio?):
            return t("Open LM Studio and turn on its local server, then press Check again.",
                     "Mở LM Studio, bật máy chủ cục bộ của nó, rồi bấm Kiểm tra lại.")
        case ("not_running", _):
            return t("Start it, then press Check again.", "Bật nó lên, rồi bấm Kiểm tra lại.")
        case ("no_models", .ollama?), ("no_model", .ollama?):
            return t("Run `ollama pull qwen3` in Terminal.", "Chạy `ollama pull qwen3` trong Terminal.")
        case ("no_models", .lmstudio?), ("no_model", .lmstudio?):
            return t("Download a model in LM Studio and load it.", "Tải một mô hình trong LM Studio rồi mở nó.")
        case ("no_models", _), ("no_model", _):
            return t("Pick another model and try again.", "Chọn mô hình khác rồi thử lại.")
        case ("needs_key", _): return t("Add your API key to use this.", "Thêm khóa API để dùng cái này.")
        case ("needs_url", _): return t("Enter the server address to use this.", "Nhập địa chỉ máy chủ để dùng cái này.")
        case ("bad_key", _): return t("Check the key and save it again.", "Kiểm tra khóa rồi lưu lại.")
        case ("rate_limited", _): return t("Wait a bit, or pick another AI.", "Đợi một lát, hoặc chọn AI khác.")
        case ("timeout", _): return t("Try again, or pick a faster model.", "Thử lại, hoặc chọn mô hình nhanh hơn.")
        case ("empty_reply", _): return t("Try again or pick another model.", "Thử lại hoặc chọn mô hình khác.")
        case ("unsafe_cli", _): return t("Update BroBuddy, or use another AI.", "Cập nhật BroBuddy, hoặc dùng AI khác.")
        case ("cancelled", _): return nil
        default: return nil
        }
    }

    /// What went wrong in a test / "say hi", from its `error_code`.
    static func problem(code: String, kind: String, vi: Bool) -> String {
        let n = name(kind)
        let t = { (en: String, vn: String) in vi ? vn : en }
        switch code {
        case "not_installed": return t("\(n) isn't installed on this Mac.", "\(n) chưa được cài trên máy này.")
        case "not_signed_in": return t("\(n) isn't signed in yet.", "\(n) chưa đăng nhập.")
        case "not_running": return t("\(n) isn't running.", "\(n) chưa chạy.")
        case "no_models": return t("\(n) is running but has no chat model yet.", "\(n) đang chạy nhưng chưa có mô hình trò chuyện.")
        case "no_model": return t("\(n) can't find that model.", "\(n) không tìm thấy mô hình đó.")
        case "needs_key": return t("Add your API key to use this.", "Cần thêm khóa API để dùng.")
        case "bad_key": return t("The API key was rejected.", "Khóa API bị từ chối.")
        case "needs_url": return t("Enter the server address to use this.", "Cần nhập địa chỉ máy chủ.")
        case "rate_limited": return t("\(n) says you've used up your limit for now.", "\(n) báo bạn đã dùng hết lượt cho lúc này.")
        case "timeout": return t("\(n) took too long to answer.", "\(n) trả lời quá lâu.")
        case "empty_reply": return t("\(n) answered with nothing.", "\(n) trả lời trống trơn.")
        case "unsafe_cli": return t("\(n) turned on its own tools, so BroBuddy stopped it.", "\(n) tự bật công cụ riêng nên BroBuddy đã dừng nó.")
        case "cancelled": return t("Stopped.", "Đã dừng.")
        default: return t("\(n) didn't work this time.", "\(n) lần này chưa chạy được.")
        }
    }

    /// Error + next step for a failed test, in the app language.
    static func failure(_ r: RouterTestResult, kind: String, vi: Bool) -> (problem: String, fix: String?) {
        guard let code = r.errorCode, !code.isEmpty else {
            // No code: the app wrote this error itself (already localized), or an old server did.
            return (r.error ?? (vi ? "Không có câu trả lời." : "No answer."), vi ? nil : r.fix)
        }
        let who = r.provider ?? kind
        return (problem(code: code, kind: who, vi: vi),
                hint(kind: who, status: code, vi: vi) ?? (code == "failed" ? (vi ? "Bấm Thử để xem lỗi gì." : "Press Test to see what's wrong.") : nil))
    }

    /// Why Buddy recommends `kind`.
    static func reason(kind: String, vi: Bool) -> String {
        let t = { (en: String, vn: String) in vi ? vn : en }
        switch AIProviderKind(rawValue: kind) {
        case .claudeCLI?, .codexCLI?: return t("\(name(kind)) is installed and signed in.", "\(name(kind)) đã cài và đã đăng nhập.")
        case .ollama?: return t("Ollama is running with a chat model.", "Ollama đang chạy và có mô hình trò chuyện.")
        case .lmstudio?: return t("LM Studio is running with a model.", "LM Studio đang chạy và có mô hình.")
        default: return t("Your API key is saved.", "Khóa API của bạn đã được lưu.")
        }
    }

    /// Plain words for which kinds of messages a provider answers.
    static func uses(_ tiers: [RouterTier], vi: Bool) -> String {
        if Set(tiers) == Set(RouterTier.allCases) { return vi ? "Dùng cho mọi việc" : "Used for everything" }
        let words = tiers.map { tier -> String in
            switch tier {
            case .light: return vi ? "câu hỏi nhanh" : "quick questions"
            case .normal: return vi ? "việc hằng ngày" : "everyday chats"
            case .hard: return vi ? "việc khó" : "hard problems"
            case .veryHardFrontend: return vi ? "việc thiết kế lớn" : "big design jobs"
            }
        }
        return (vi ? "Dùng cho " : "Used for ") + words.joined(separator: vi ? ", " : ", ")
    }
}

/// "Pick your AI": provider cards with live detection, grouped the way people think about them.
struct AIProviderPicker: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    /// Onboarding shows fewer words and no Auto/refresh row header.
    var compact = false
    @ObservedObject var store = AIProviderStore.shared

    @State private var editing: String?
    @State private var typedKey = ""
    @State private var typedURL = ""
    @State private var confirmKey = false

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    private var groups: [(String, String, [AIProviderStatus])] {
        let rows = store.router?.providers ?? []
        return [
            ("subscription", t("Subscriptions you already have", "Gói bạn đang dùng"), rows.filter { $0.group == "subscription" }),
            ("local", t("Free, on this Mac", "Miễn phí, ngay trên máy này"), rows.filter { $0.group == "local" }),
            ("api_key", t("Your own API key", "Khóa API của bạn"), rows.filter { $0.group == "api_key" }),
        ].filter { !$0.2.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let router = store.router {
                header(router)
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        BuddyEyebrow(text: group.1)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: compact ? 2 : 3),
                                  alignment: .leading, spacing: 12) {
                            ForEach(group.2) { card($0, uses: uses($0.kind, router), primary: Self.primary(router) == $0.kind,
                                                    recommended: router.recommended?.provider == $0.kind) }
                        }
                    }
                }
            } else if store.busy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(t("Looking around this Mac for AI you already have…", "Đang tìm AI bạn đã có trên máy này…"))
                        .font(Buddy.text(13)).foregroundStyle(Buddy.inkSoft)
                }
                .padding(.vertical, 18)
            } else {
                HStack(spacing: 14) {
                    BuddyMascot(pose: .sad, size: 64, animated: false, portrait: true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(t("I can't reach BroBuddy on this Mac yet.", "Chưa kết nối được BroBuddy trên máy này."))
                            .font(Buddy.text(14, .bold)).foregroundStyle(Buddy.ink)
                        if !store.error.isEmpty { Text(store.error).font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft) }
                        Button(t("Try again", "Thử lại")) { Task { await store.refresh(settings, vi: vi) } }
                            .buttonStyle(BuddySoftButtonStyle())
                    }
                }
            }
            if !store.info.isEmpty {
                Label(store.info, systemImage: "checkmark.circle.fill").font(Buddy.text(12.5, .medium)).foregroundStyle(Buddy.mint)
            }
            if store.router != nil && !store.error.isEmpty {
                Label(store.error, systemImage: "exclamationmark.triangle.fill").font(Buddy.text(12.5, .medium)).foregroundStyle(Buddy.coral)
            }
        }
        .task { await store.load(settings, vi: vi) }
        .confirmationDialog(t("Save this key in the Keychain?", "Lưu khóa này vào Keychain?"), isPresented: $confirmKey) {
            Button(t("Save key", "Lưu khóa")) { Task { await saveTypedKey() } }
            Button(t("Cancel", "Hủy"), role: .cancel) {}
        } message: {
            Text(t("It stays in this Mac's Keychain and is sent only to that provider. BroBuddy never shows it again.",
                   "Khóa nằm trong Keychain của máy này và chỉ gửi tới nhà cung cấp đó. BroBuddy sẽ không hiện lại khóa."))
        }
    }

    // MARK: Header: Buddy's recommendation + Auto + Check again

    /// Tiers whose saved (or, for auto, resolved) provider is `kind`.
    private func uses(_ kind: String, _ router: RouterPublic) -> [RouterTier] {
        RouterTier.allCases.filter { tier in
            guard let s = router.tier(tier), s.enabled else { return false }
            return s.provider == kind || (s.provider == "auto" && s.resolved?.provider == kind)
        }
    }

    /// The one provider shown as selected: the one answering the most kinds of messages.
    static func primary(_ router: RouterPublic) -> String? {
        let counts = router.providers.map { p in
            (p.kind, RouterTier.allCases.filter { tier in
                guard let s = router.tier(tier), s.enabled else { return false }
                return s.provider == p.kind || (s.provider == "auto" && s.resolved?.provider == p.kind)
            }.count)
        }.filter { $0.1 > 0 }
        return counts.max { $0.1 < $1.1 }?.0
    }

    @ViewBuilder private func header(_ router: RouterPublic) -> some View {
        let rec = router.recommended?.provider.flatMap { router.provider($0) }
        let isAuto = router.chosenKind == "auto"
        let recInUse = rec.map { !uses($0.kind, router).isEmpty } ?? false
        HStack(alignment: .center, spacing: 12) {
            if !compact {
                BuddyMascot(pose: rec == nil ? .coffee : .success, size: 46, animated: false, portrait: true)
            }
            BuddySpeechBubble(tail: compact ? .none : .leading) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let rec {
                            Text(recInUse ? t("I'm thinking with \(rec.known?.title ?? rec.label). Nice pick!",
                                              "BroBuddy đang dùng \(rec.known?.title ?? rec.label) làm bộ não. Chọn chuẩn đấy!")
                                          : t("I found \(rec.known?.title ?? rec.label)! Want me to use it?",
                                              "Đã thấy \(rec.known?.title ?? rec.label) rồi! Dùng nó nhé?"))
                                .font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.ink)
                        } else {
                            Text(t("No AI found yet. Pick one below and I'll show you the one step to get it going.",
                                   "Chưa thấy AI nào. Chọn một cái bên dưới để xem bước cần làm."))
                                .font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.ink)
                        }
                        if !compact, let rec {
                            Text(ProviderCopy.reason(kind: rec.kind, vi: vi)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                        }
                    }
                    if let rec, !recInUse {
                        Button(t("Yes, use it", "Dùng luôn")) { Task { await store.use(rec.kind, settings, vi: vi) } }
                            .buttonStyle(BuddySoftButtonStyle(prominent: true)).disabled(store.busy)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                Task { await store.chooseAuto(settings, vi: vi) }
            } label: {
                Label(isAuto ? t("Auto is on", "Đang tự chọn") : t("Let BroBuddy choose", "Để BroBuddy tự chọn"),
                      systemImage: isAuto ? "checkmark.circle.fill" : "wand.and.stars")
            }
            .buttonStyle(BuddySoftButtonStyle())
            .disabled(store.busy || isAuto)
            .help(t("Each message goes to the best AI BroBuddy finds right then, so signing in later just works.",
                    "Mỗi tin nhắn đi tới AI tốt nhất BroBuddy tìm thấy lúc đó, nên đăng nhập sau vẫn tự chạy."))
            checkAgainButton(label: false)
        }
    }

    private func checkAgainButton(label: Bool) -> some View {
        Button {
            Task { await store.refresh(settings, vi: vi) }
        } label: {
            if store.busy { ProgressView().controlSize(.small) }
            else if label { Label(t("Check again", "Kiểm tra lại"), systemImage: "arrow.clockwise") }
            else { Image(systemName: "arrow.clockwise") }
        }
        .buttonStyle(BuddySoftButtonStyle())
        .disabled(store.busy)
        .help(t("Look for AI on this Mac again", "Tìm lại AI trên máy này"))
        .accessibilityLabel(t("Check again", "Kiểm tra lại"))
    }

    // MARK: Card

    @ViewBuilder private func card(_ p: AIProviderStatus, uses: [RouterTier], primary: Bool, recommended: Bool) -> some View {
        // One clear selected state: only the main provider is filled and checked; a helper that answers
        // a few kinds of messages just says so in plain words.
        let chosen = primary
        let kind = p.known
        let (pill, tint) = p.pill(vi: vi)
        let note = store.testNotes[p.kind]
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                BuddyIconBadge(icon: kind?.icon ?? "sparkle", tint: p.available ? Buddy.accent : Buddy.inkSoft, size: 34, filled: chosen)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ProviderCopy.name(p.kind, vi: vi)).font(Buddy.text(14.5, .bold)).foregroundStyle(Buddy.ink).lineLimit(1)
                    Text(kind?.blurb(vi: vi) ?? p.label).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if chosen {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(Buddy.accent)
                        .accessibilityLabel(t("In use", "Đang dùng"))
                } else if recommended && uses.isEmpty {
                    Text(t("Best pick", "Gợi ý")).font(Buddy.text(10.5, .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Buddy.mint))
                }
            }
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(pill).font(Buddy.text(11.5, .semibold)).foregroundStyle(Buddy.ink)
                if p.keyConfigured && !p.available { Text("· " + t("key saved", "đã lưu khóa")).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft) }
                if !p.models.isEmpty && p.group == "local" {
                    Text("· " + t("\(p.models.count) models", "\(p.models.count) mô hình")).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft)
                }
            }
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(tint.opacity(0.12)))
            if !p.available, let fix = ProviderCopy.hint(kind: p.kind, status: p.status, vi: vi) ?? (vi ? nil : p.fix) {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "lightbulb.fill").font(.system(size: 11)).foregroundStyle(Buddy.sun)
                    Text(.init(fix)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if !uses.isEmpty {
                Label(ProviderCopy.uses(uses, vi: vi), systemImage: chosen ? "checkmark" : "arrow.turn.down.right")
                    .font(Buddy.text(12, .semibold)).foregroundStyle(chosen ? Buddy.accentInk : Buddy.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if editing == p.kind { keyForm(p) }
            if let note { testLine(note, kind: p.kind) }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if p.usable && uses.count < RouterTier.allCases.count {
                    Button(uses.isEmpty ? t("Use this", "Dùng cái này") : t("Use for everything", "Dùng cho mọi việc")) {
                        Task { await store.use(p.kind, settings, vi: vi) }
                    }
                    .buttonStyle(BuddySoftButtonStyle(prominent: recommended && uses.isEmpty)).disabled(store.busy)
                }
                if kind?.takesKey == true && editing != p.kind {
                    Button(kind?.takesURL == true ? (p.keyConfigured || p.baseURL != nil ? t("Change address", "Đổi địa chỉ") : t("Add address", "Thêm địa chỉ"))
                                                  : (p.keyConfigured ? t("Change key", "Đổi khóa") : t("Add key", "Thêm khóa"))) {
                        editing = p.kind; typedKey = ""; typedURL = p.baseURL ?? ""
                    }
                    .buttonStyle(BuddySoftButtonStyle())
                }
                if p.status == "not_installed", let link = p.installURL, let url = URL(string: link), url.scheme == "https" {
                    Button(t("Get it", "Tải về")) { NSWorkspace.shared.open(url) }.buttonStyle(BuddySoftButtonStyle())
                }
                if ["not_signed_in", "not_running", "no_models", "not_installed"].contains(p.status) {
                    checkAgainButton(label: true)
                }
                if p.available || p.keyConfigured {
                    Button {
                        Task { await store.test(p.kind, settings, vi: vi) }
                    } label: {
                        if store.testing.contains(p.kind) { ProgressView().controlSize(.small) } else { Text(t("Test", "Thử")) }
                    }
                    .buttonStyle(BuddySoftButtonStyle())
                    .disabled(store.testing.contains(p.kind))
                    .accessibilityLabel(t("Test \(ProviderCopy.name(p.kind, vi: vi))", "Thử \(ProviderCopy.name(p.kind, vi: vi))"))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: compact ? 148 : 158, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous).fill(chosen ? Buddy.accentSoft : Buddy.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: Buddy.radius, style: .continuous)
            .strokeBorder(chosen ? Buddy.accent.opacity(0.7) : Buddy.line, lineWidth: chosen ? 2 : 1))
        .opacity(p.status == "not_installed" && !chosen ? 0.82 : 1)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func keyForm(_ p: AIProviderStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if p.known?.takesURL == true {
                TextField(t("Address, like https://my-server.example/v1", "Địa chỉ, ví dụ https://my-server.example/v1"), text: $typedURL)
                    .textFieldStyle(BuddyFieldStyle()).autocorrectionDisabled()
            }
            SecureField(p.keyConfigured ? t("New key (replaces the saved one)", "Khóa mới (thay khóa đã lưu)") : t("Paste your API key", "Dán khóa API"),
                        text: $typedKey)
                .textFieldStyle(BuddyFieldStyle())
                .accessibilityLabel(t("\(ProviderCopy.name(p.kind, vi: vi)) API key", "Khóa API \(ProviderCopy.name(p.kind, vi: vi))"))
            HStack(spacing: 8) {
                Button(t("Save", "Lưu")) { confirmKey = true }
                    .buttonStyle(BuddySoftButtonStyle(prominent: true))
                    .disabled(store.busy || (typedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                             && !(p.known?.takesURL == true && !typedURL.isEmpty)))
                if p.keyConfigured {
                    Button(t("Remove key", "Xóa khóa"), role: .destructive) {
                        Task { if await store.saveKey(p.kind, key: "", baseURL: nil, clear: true, settings, vi: vi) { closeEditor() } }
                    }
                    .buttonStyle(BuddySoftButtonStyle())
                }
                Button(t("Cancel", "Hủy")) { closeEditor() }.buttonStyle(.plain).foregroundStyle(Buddy.inkSoft)
            }
            Text(t("Stays in this Mac's Keychain.", "Nằm trong Keychain của máy này.")).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint)
        }
        .onDisappear { typedKey = "" }
    }

    @ViewBuilder private func testLine(_ r: RouterTestResult, kind: String) -> some View {
        if r.success {
            let ms = Phase4.number(r.latencyMs ?? 0, vi: vi)
            Label(t("It answered: “\(r.reply ?? "")” (\(ms) ms)", "Đã trả lời: “\(r.reply ?? "")” (\(ms) ms)"),
                  systemImage: "checkmark.seal.fill")
                .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.mint).lineLimit(2)
        } else {
            let failure = ProviderCopy.failure(r, kind: kind, vi: vi)
            VStack(alignment: .leading, spacing: 3) {
                Label(failure.problem, systemImage: "xmark.octagon.fill")
                    .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.coral)
                if let fix = failure.fix { Text(.init(fix)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).textSelection(.enabled) }
            }
        }
    }

    private func saveTypedKey() async {
        guard let kind = editing else { return }
        let key = typedKey
        typedKey = ""
        let url = AIProviderKind(rawValue: kind)?.takesURL == true ? typedURL : nil
        if await store.saveKey(kind, key: key, baseURL: url, settings, vi: vi) {
            closeEditor()
            // A freshly keyed provider is what the user wants to talk to.
            if store.router?.provider(kind)?.usable == true { await store.use(kind, settings, vi: vi) }
        }
    }

    private func closeEditor() { editing = nil; typedKey = ""; typedURL = "" }
}
#endif
