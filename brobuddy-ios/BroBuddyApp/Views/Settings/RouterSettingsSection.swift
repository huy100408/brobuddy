#if os(macOS)
import SwiftUI

/// Mac settings: per-tier provider + model. Shares `AIProviderStore` with the AI picker above it.
struct RouterSettingsSection: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var apiClient = BroBuddyAPIClient()
    @ObservedObject var store = AIProviderStore.shared

    struct Draft: Equatable {
        var provider = "auto"
        var model = ""
        var enabled = true
    }

    @State private var routerOn = false
    @State private var classifierOn = false
    @State private var drafts: [RouterTier: Draft] = [:]
    @State private var saving = false
    @State private var error = ""
    @State private var info = ""
    @State private var testing: Set<RouterTier> = []
    @State private var testNote: [RouterTier: RouterTestResult] = [:]

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    private func dirty(_ tier: RouterTier) -> Bool {
        guard let saved = store.router?.tier(tier), let d = drafts[tier] else { return false }
        return d.provider != saved.provider || d.model != saved.model || d.enabled != saved.enabled
    }

    private var isDirty: Bool {
        guard let loaded = store.router else { return false }
        return routerOn != loaded.enabled || classifierOn != loaded.classifierEnabled || RouterTier.allCases.contains(where: dirty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $routerOn) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("Use a different AI for each kind of task", "Dùng AI khác nhau cho từng loại việc")).font(Buddy.text(13.5, .semibold))
                    Text(t("Simple commands like volume are answered on this Mac with no AI at all, harder tasks go to stronger models, and BroBuddy steps up by itself when a task keeps failing.",
                           "Lệnh đơn giản như âm lượng được xử lý ngay trên máy này mà không cần AI, việc khó hơn chuyển sang mô hình mạnh hơn, và BroBuddy tự nâng cấp khi việc cứ thất bại."))
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(store.router == nil || saving)
            .accessibilityIdentifier("routerToggle")

            Toggle(t("Let a light model judge unclear requests", "Để mô hình nhẹ đánh giá yêu cầu chưa rõ"), isOn: $classifierOn)
                .disabled(store.router == nil || saving)

            Label(t("If one AI is unavailable, BroBuddy tries the other enabled tiers. Any enabled tier can receive the current conversation and tool results.",
                    "Nếu một AI không dùng được, BroBuddy thử các bậc khác đang bật. Bậc nào đang bật cũng có thể nhận cuộc trò chuyện và kết quả công cụ hiện tại."),
                  systemImage: "exclamationmark.shield")
                .font(Buddy.text(12)).foregroundStyle(Buddy.sun)

            ForEach(RouterTier.allCases) { tierRow($0) }

            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(t("Save", "Lưu")) { Task { await save() } }
                    .buttonStyle(BuddySoftButtonStyle(prominent: true))
                    .disabled(!isDirty || saving)
                    .accessibilityIdentifier("routerSave")
            }
            if !info.isEmpty { Text(info).font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft) }
            if !error.isEmpty { Text(error).font(Buddy.text(12.5)).foregroundStyle(Buddy.coral) }
        }
        .task { await store.load(settings, vi: vi); adopt() }
        .onChange(of: store.router) { _ in adopt() }
    }

    // MARK: One tier

    private func binding(_ tier: RouterTier) -> Binding<Draft> {
        Binding(get: { drafts[tier] ?? Draft() }, set: { drafts[tier] = $0 })
    }

    private func providerTitle(_ kind: String) -> String {
        kind == "auto" ? t("Auto", "Tự chọn") : (AIProviderKind(rawValue: kind)?.title ?? kind)
    }

    @ViewBuilder private func tierRow(_ tier: RouterTier) -> some View {
        let draft = binding(tier)
        let kinds = ["auto"] + (store.router?.providers.map(\.kind) ?? [])
        let models = store.router?.provider(draft.wrappedValue.provider)?.models ?? []
        let resolved = store.router?.tier(tier)?.resolved
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(tier.title(vi: vi)).font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.ink).frame(width: 150, alignment: .leading)
                Picker(t("AI", "AI"), selection: draft.provider) {
                    ForEach(kinds, id: \.self) { kind in
                        let ok = kind == "auto" || store.router?.provider(kind)?.usable == true
                        Text(providerTitle(kind) + (ok ? "" : t(" (not ready)", " (chưa sẵn sàng)"))).tag(kind)
                    }
                }
                .labelsHidden().frame(maxWidth: 210)
                .accessibilityLabel(t("\(tier.title(vi: vi)) AI", "AI bậc \(tier.title(vi: vi))"))
                .onChange(of: draft.wrappedValue.provider) { _ in
                    if !models.map(\.id).contains(draft.wrappedValue.model) { drafts[tier]?.model = "" }
                }
                if draft.wrappedValue.provider != "auto" {
                    TextField(t("Model (blank = default)", "Mô hình (trống = mặc định)"), text: draft.model)
                        .textFieldStyle(BuddyFieldStyle()).autocorrectionDisabled().frame(maxWidth: 220)
                        .accessibilityLabel(t("\(tier.title(vi: vi)) model", "Mô hình bậc \(tier.title(vi: vi))"))
                    if !models.isEmpty {
                        Menu {
                            ForEach(models, id: \.id) { m in Button(m.name) { drafts[tier]?.model = m.id } }
                        } label: { Image(systemName: "list.bullet") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help(t("Pick a model", "Chọn mô hình"))
                    }
                }
                Spacer(minLength: 4)
                BuddySwitch(isOn: draft.enabled)
                    .accessibilityLabel(t("\(tier.title(vi: vi)) tier enabled", "Bậc \(tier.title(vi: vi)) đang bật"))
            }
            HStack(spacing: 8) {
                if let resolved, !dirty(tier) {
                    Text(t("Now: \(providerTitle(resolved.provider))", "Hiện tại: \(providerTitle(resolved.provider))")
                         + (resolved.model.isEmpty ? "" : " · \(resolved.model)"))
                        .font(Buddy.mono(11)).foregroundStyle(Buddy.inkFaint)
                } else if store.router?.tier(tier) != nil && resolved == nil && !dirty(tier) {
                    Text(t("Nothing usable yet", "Chưa có AI dùng được")).font(Buddy.text(11.5)).foregroundStyle(Buddy.sun)
                }
                Spacer()
                if dirty(tier) { Text(t("Save first", "Hãy lưu trước")).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint) }
                if let note = testNote[tier] {
                    Text(note.success ? t("Works (\(Int(note.latencyMs ?? 0)) ms)", "Dùng được (\(Int(note.latencyMs ?? 0)) ms)")
                                      : (note.error ?? t("No answer.", "Không có câu trả lời.")))
                        .font(Buddy.text(11.5)).foregroundStyle(note.success ? Buddy.mint : Buddy.coral).lineLimit(2)
                }
                Button {
                    Task { await test(tier) }
                } label: {
                    if testing.contains(tier) { ProgressView().controlSize(.small) } else { Text(t("Test", "Thử")) }
                }
                .buttonStyle(BuddySoftButtonStyle())
                .disabled(testing.contains(tier) || dirty(tier) || store.router == nil)
                .accessibilityLabel(t("Test \(tier.title(vi: vi)) tier", "Thử bậc \(tier.title(vi: vi))"))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }

    // MARK: Actions

    private func adopt() {
        guard let router = store.router else { return }
        routerOn = router.enabled
        classifierOn = router.classifierEnabled
        for tier in RouterTier.allCases {
            let s = router.tier(tier)
            drafts[tier] = Draft(provider: s?.provider ?? "auto", model: s?.model ?? "", enabled: s?.enabled ?? true)
        }
    }

    private func save() async {
        saving = true; defer { saving = false }
        var tiers: [String: RouterTierUpdate] = [:]
        for tier in RouterTier.allCases where dirty(tier) {
            guard let d = drafts[tier] else { continue }
            tiers[tier.rawValue] = RouterTierUpdate(provider: d.provider, model: d.model.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    enabled: d.enabled)
        }
        do {
            let saved = try await apiClient.updateRouter(
                RouterUpdate(enabled: routerOn, classifierEnabled: classifierOn, tiers: tiers.isEmpty ? nil : tiers), using: settings)
            store.adopt(saved)
            testNote = [:]
            error = ""
            info = t("Saved. The current chat was reset so earlier messages are not sent to the new models.",
                     "Đã lưu. Cuộc trò chuyện hiện tại đã được đặt lại để tin nhắn cũ không bị gửi tới mô hình mới.")
        } catch {
            self.error = Phase4.message(error, vi: vi)
        }
    }

    private func test(_ tier: RouterTier) async {
        testing.insert(tier); defer { testing.remove(tier) }
        do { testNote[tier] = try await apiClient.testRouterTier(tier, using: settings) }
        catch { testNote[tier] = RouterTestResult(success: false, error: Phase4.message(error, vi: vi)) }
    }
}
#endif
