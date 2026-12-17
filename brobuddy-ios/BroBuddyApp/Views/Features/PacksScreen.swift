#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

struct PacksScreen: View {
    let c: FeatureContext
    @Environment(\.featureStill) private var still
    let connected: Bool
    @State var packs: [PackInfo]?
    @State var details: [String: PackSummary] = [:]
    @State private var busy = false
    @State private var source = ""
    @State private var filePicker = false
    @State private var review: PackReview?
    @State private var removing: PackInfo?
    @State private var error = ""
    @State private var status = ""

    var body: some View {
        FeaturePage { compact in
            FeatureHero(eyebrow: c.t(".buddy gallery", "Bộ sưu tập .buddy"), title: c.t("Packs", "Gói .buddy"),
                        detail: c.t("Bring in a set of macros and prompts, or put a pack on pause.",
                                    "Thêm macro và lời nhắc theo bộ. Tắt từng gói khi chưa cần dùng."),
                        pose: .success, prop: "shippingbox.fill", tint: Buddy.sun,
                        trailing: AnyView(FeatureReload(context: c) { Task { await load() } }.disabled(busy)))
            VStack(alignment: .leading, spacing: 10) {
                let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    FeatureField(hint: c.t("Path, https:// link or github:owner/repo", "Đường dẫn, https:// hoặc github:owner/repo"),
                                 icon: "link", text: $source, submit: preview)
                    HStack {
                        if OnboardingKeyDestination.isAllowed(host: c.settings.host, useTLS: false) {
                            Button { filePicker = true } label: {
                                Image(systemName: "folder").frame(width: 12)
                            }.buttonStyle(FeatureActionStyle(height: 44)).accessibilityLabel(c.t("Choose a .buddy file", "Chọn tệp .buddy"))
                        }
                        Button(action: preview) { Label(c.t("Add pack", "Thêm gói"), systemImage: "plus") }
                            .buttonStyle(FeatureActionStyle(primary: true, height: 44)).disabled(!canPreview)
                    }
                }.disabled(busy)
                if !source.isEmpty && !PackSource.isPlausible(source) {
                    Text(c.t("Use an absolute path, an https:// link or github:owner/repo[@ref][/path.buddy].",
                             "Dùng đường dẫn tuyệt đối, liên kết https:// hoặc github:owner/repo[@ref][/path.buddy].")).featureNote()
                }
                Label(c.t("Packs come from other people. Add opens a review, not an install. Read every step and prompt before approving.",
                          "Gói do người khác tạo. Bấm Thêm để xem trước, chưa cài ngay. Hãy đọc từng bước và lời nhắc trước khi duyệt."),
                      systemImage: "checkmark.shield").featureNote()
                if !connected {
                    Text(c.t("Reconnect to receive the installation approval request.", "Kết nối lại để nhận yêu cầu duyệt cài đặt.")).featureNote()
                }
                if !status.isEmpty { FeatureNotice(message: status, pose: busy ? .working : .success) }
                if !error.isEmpty { FeatureNotice(message: error, pose: .sad) }
            }
            if let packs {
                Text(c.t("Installed", "Đã cài")).font(Buddy.display(20)).accessibilityAddTraits(.isHeader)
                if packs.isEmpty {
                    FeatureNotice(message: c.t("No packs yet. Choose a .buddy file or paste a link above to see what’s inside.",
                                               "Chưa có gói nào. Chọn tệp .buddy hoặc dán liên kết ở trên để xem nội dung nhé."))
                } else {
                    PackGrid(spacing: 18) {
                        ForEach(Array(packs.enumerated()), id: \.element.id) { index, pack in
                            tile(pack, tint: [Buddy.sun, Buddy.lilac, Buddy.mint, Buddy.accent][index % 4])
                        }
                    }
                }
            } else if error.isEmpty {
                FeatureNotice(message: c.loading, pose: .working)
            }
        }
        .task { if !still { await load() } }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [UTType(filenameExtension: "buddy") ?? .data]) { result in
            switch result {
            case .success(let url): source = url.path
            case .failure(let issue): error = c.message(issue)
            }
        }
        .sheet(item: $review) { current in
            PackReviewSheet(review: current, vi: c.vi, installed: packs?.contains { $0.id == current.pack.id } != false) { pin in
                guard review == current, let packs, connected, current.accepts(confirmation: pin, installed: packs.map(\.id)) else {
                    review = nil
                    error = c.t("This review is no longer valid. Reconnect and review the pack again.",
                                "Lượt xem trước này không còn hợp lệ. Kết nối lại và xem lại gói nhé.")
                    return
                }
                review = nil
                change(c.t("Waiting for installation approval…", "Đang chờ duyệt cài đặt…")) {
                    try await c.api.confirmPack(reviewId: current.reviewId, sha256: pin, using: c.settings)
                    source = ""
                    status = c.t("Installed \(current.pack.name).", "Đã cài \(current.pack.name).")
                }
            } onCancel: { review = nil }
            .id(current.reviewId)
        }
        .confirmationDialog(c.t("Remove this pack and its macros and prompts?", "Gỡ gói này cùng macro và lời nhắc?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { item in
            Button(c.t("Uninstall", "Gỡ cài đặt"), role: .destructive) {
                change { try await c.api.uninstallPack(id: item.id, using: c.settings) }
            }
            Button(c.cancel, role: .cancel) {}
        } message: { item in Text(verbatim: "\(item.name) · \(item.id)") }
    }

    private func count(_ n: Int, _ en: String, _ enPlural: String, _ vn: String) -> String {
        c.vi ? "\(n) \(vn)" : "\(n) \(n == 1 ? en : enPlural)"
    }

    private func tile(_ pack: PackInfo, tint: Color) -> some View {
        let info = details[pack.id]
        return FeaturePanel(spacing: 10) {
            HStack(spacing: 12) {
                BuddyIconBadge(icon: pack.error == nil ? "shippingbox.fill" : "exclamationmark.triangle.fill",
                               tint: pack.error == nil ? tint : Buddy.coral, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: pack.name).font(Buddy.display(17)).lineLimit(2)
                    if pack.error == nil { Text(verbatim: "v\(pack.version) · \(pack.author)").lineLimit(1).featureNote() }
                }
            }
            if let problem = pack.error { Text(verbatim: problem).featureNote() }
            else if let info {
                if !info.description.isEmpty {
                    Text(verbatim: info.description).featureNote().lineLimit(3)
                }
                HStack(spacing: 8) {
                    FeatureChip(label: count(info.macros, "macro", "macros", "macro"), icon: "film.stack", tint: Buddy.accent)
                    FeatureChip(label: count(info.prompts, "prompt", "prompts", "lời nhắc"), icon: "text.bubble", tint: Buddy.lilac)
                }
            }
            Spacer(minLength: 0)
            if pack.error == nil {
                Text(verbatim: "\(pack.id)  ·  SHA \(pack.sha256.prefix(10))…")
                    .font(Buddy.mono(11)).lineLimit(1).foregroundStyle(Buddy.inkSoft).help(pack.sha256)
            }
            Divider()
            HStack(spacing: 18) {
                if pack.error == nil {
                    Toggle(isOn: Binding(get: { pack.enabled }, set: { value in
                        change { try await c.api.setPack(id: pack.id, enabled: value, using: c.settings) }
                    })) {
                        Text(pack.enabled ? c.t("Enabled", "Đang bật") : c.t("Paused", "Đang tắt")).font(Buddy.text(13, .bold))
                    }.toggleStyle(FeatureSwitch()).accessibilityLabel(c.t("Enable ", "Bật ") + pack.name)
                }
                Spacer()
                Button { removing = pack } label: { Label(c.t("Uninstall", "Gỡ"), systemImage: "trash") }
                    .buttonStyle(FeatureDangerStyle())
                    .accessibilityLabel(c.t("Uninstall ", "Gỡ ") + pack.name)
            }.disabled(busy)
        }
    }

    private var canPreview: Bool { !busy && connected && packs != nil && PackSource.isPlausible(source) }

    private func load() async {
        do {
            let list = try await c.api.listPacks(using: c.settings)
            packs = list
            error = ""
            // Description and counts come from the verified pack file, only on this Mac.
            if OnboardingKeyDestination.isAllowed(host: c.settings.host, useTLS: false) {
                let files = LocalMacroFiles()
                details = Dictionary(uniqueKeysWithValues: list.compactMap { pack in
                    files.summary(packID: pack.id).map { (pack.id, $0) }
                })
            } else { details = [:] }
        } catch { if !Task.isCancelled { self.error = c.message(error) } }
    }

    private func preview() {
        guard canPreview else { return }
        busy = true; error = ""; status = c.t("Opening the pack for review…", "Đang mở gói để xem trước…")
        Task { @MainActor in
            defer { busy = false; status = "" }
            do { review = try await c.api.previewPack(source: source, using: c.settings) }
            catch { self.error = c.message(error) }
        }
    }

    private func change(_ wait: String = "", work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; error = ""; status = wait
        Task { @MainActor in
            defer { busy = false }
            do { try await work(); await load() }
            catch { status = ""; self.error = c.message(error) }
        }
    }
}
#endif
