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
        let name = AIProviderKind(rawValue: kind)?.title ?? kind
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
        info = clear ? Phase4.tr(vi, "Key removed from this Mac.", "Đã xoá khóa khỏi máy này.")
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
                            ForEach(group.2) { card($0, uses: uses($0.kind, router), recommended: router.recommended?.provider == $0.kind) }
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
                        Text(t("I can't reach BroBuddy on this Mac yet.", "Mình chưa kết nối được BroBuddy trên máy này."))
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
            Button(t("Cancel", "Huỷ"), role: .cancel) {}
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
                                              "Mình đang nghĩ bằng \(rec.known?.title ?? rec.label). Chọn hay đó!")
                                          : t("I found \(rec.known?.title ?? rec.label)! Want me to use it?",
                                              "Mình thấy \(rec.known?.title ?? rec.label) rồi! Dùng nó nhé?"))
                                .font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.ink)
                        } else {
                            Text(t("No AI found yet. Pick one below and I'll show you the one step to get it going.",
                                   "Chưa thấy AI nào. Chọn một cái bên dưới, mình chỉ bạn bước cần làm."))
                                .font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.ink)
                        }
                        if !compact, let reason = router.recommended?.reason, !reason.isEmpty, rec != nil {
                            Text(reason).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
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

    @ViewBuilder private func card(_ p: AIProviderStatus, uses: [RouterTier], recommended: Bool) -> some View {
        let chosen = !uses.isEmpty
        let kind = p.known
        let (pill, tint) = p.pill(vi: vi)
        let note = store.testNotes[p.kind]
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                BuddyIconBadge(icon: kind?.icon ?? "sparkle", tint: p.available ? Buddy.accent : Buddy.inkSoft, size: 34, filled: chosen)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind?.title ?? p.label).font(Buddy.text(14.5, .bold)).foregroundStyle(Buddy.ink).lineLimit(1)
                    Text(kind?.blurb(vi: vi) ?? p.label).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if chosen {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(Buddy.accent)
                        .accessibilityLabel(t("In use", "Đang dùng"))
                } else if recommended {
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
            if let fix = p.fix, !p.available {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "lightbulb.fill").font(.system(size: 11)).foregroundStyle(Buddy.sun)
                    Text(.init(fix)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if chosen {
                Label(uses.count == RouterTier.allCases.count ? t("Answering every message", "Đang trả lời mọi tin nhắn")
                      : t("Answering ", "Đang trả lời việc ") + uses.map { $0.title(vi: vi) }.joined(separator: ", ").lowercased()
                        + t(" tasks", ""),
                      systemImage: "checkmark")
                    .font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.accentInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if editing == p.kind { keyForm(p) }
            if let note { testLine(note) }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if p.usable && uses.count < RouterTier.allCases.count {
                    Button(chosen ? t("Use for all", "Dùng cho tất cả") : t("Use this", "Dùng cái này")) {
                        Task { await store.use(p.kind, settings, vi: vi) }
                    }
                    .buttonStyle(BuddySoftButtonStyle(prominent: recommended)).disabled(store.busy)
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
                    .accessibilityLabel(t("Test \(kind?.title ?? p.label)", "Thử \(kind?.title ?? p.label)"))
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
                .accessibilityLabel(t("\(p.known?.title ?? p.label) API key", "Khóa API \(p.known?.title ?? p.label)"))
            HStack(spacing: 8) {
                Button(t("Save", "Lưu")) { confirmKey = true }
                    .buttonStyle(BuddySoftButtonStyle(prominent: true))
                    .disabled(store.busy || (typedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                             && !(p.known?.takesURL == true && !typedURL.isEmpty)))
                if p.keyConfigured {
                    Button(t("Remove key", "Xoá khóa"), role: .destructive) {
                        Task { if await store.saveKey(p.kind, key: "", baseURL: nil, clear: true, settings, vi: vi) { closeEditor() } }
                    }
                    .buttonStyle(BuddySoftButtonStyle())
                }
                Button(t("Cancel", "Huỷ")) { closeEditor() }.buttonStyle(.plain).foregroundStyle(Buddy.inkSoft)
            }
            Text(t("Stays in this Mac's Keychain.", "Nằm trong Keychain của máy này.")).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint)
        }
        .onDisappear { typedKey = "" }
    }

    @ViewBuilder private func testLine(_ r: RouterTestResult) -> some View {
        if r.success {
            Label(t("It answered: “\(r.reply ?? "")” (\(Int(r.latencyMs ?? 0)) ms)", "Đã trả lời: “\(r.reply ?? "")” (\(Int(r.latencyMs ?? 0)) ms)"),
                  systemImage: "checkmark.seal.fill")
                .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.mint).lineLimit(2)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Label(r.error ?? t("No answer.", "Không có câu trả lời."), systemImage: "xmark.octagon.fill")
                    .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.coral)
                if let fix = r.fix { Text(.init(fix)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).textSelection(.enabled) }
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
