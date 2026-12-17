#if os(macOS)
import SwiftUI

extension PackReview: Identifiable { var id: String { reviewId } }

/// Mac settings: saved macros, recording, and community packs. Packs are untrusted until reviewed.
struct MacrosPacksSection: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var apiClient = BroBuddyAPIClient()

    @State private var catalog = MacroCatalog()
    @State private var packs: [PackInfo] = []
    @State private var loaded = false
    @State private var error = ""
    @State private var info = ""
    @State private var busy = false
    @State private var runningName: String?
    @State private var paramsFor: MacroInfo?
    @State private var showSaveRecording = false
    @State private var newMacroName = ""
    @State private var newMacroNote = ""
    @State private var addSource = ""
    @State private var review: PackReview?
    @State private var uninstalling: PackInfo?
    @ObservedObject private var visibility = AppVisibility.shared

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("A macro replays steps you recorded. Every single step still asks for your approval, and nothing runs while Safe Mode is on or Computer Access is off.",
                   "Macro phát lại các bước bạn đã ghi. Mỗi bước vẫn xin bạn duyệt, và không có gì chạy khi Chế độ an toàn đang bật hoặc Truy cập máy tính đang tắt."))
                .font(.subheadline).foregroundStyle(.secondary)

            recordingBlock
            macroList
            Divider()
            packBlock

            if !info.isEmpty { Text(info).font(.callout).foregroundStyle(.secondary) }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
        }
        .padding(.vertical, 4)
        .task { await reload() }
        .task(id: catalog.recording.isRecording) {
            // Recording is shown live; poll lightly only while it is on and the app is visible.
            while catalog.recording.isRecording, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if visibility.isLive { await reloadMacros() }
            }
        }
        .sheet(item: $paramsFor) { macro in
            MacroRunSheet(macro: macro, vi: vi) { values in
                paramsFor = nil
                Task { await run(macro, values) }
            } onCancel: { paramsFor = nil }
        }
        .sheet(item: $review) { current in
            PackReviewSheet(review: current, vi: vi, installed: packs.contains { $0.id == current.pack.id }) { sha in
                review = nil
                Task { await install(current, sha: sha) }
            } onCancel: { review = nil }
        }
        .sheet(isPresented: $showSaveRecording) { saveSheet }
        .confirmationDialog(
            t("Uninstall \(uninstalling?.name ?? "this pack")?", "Gỡ \(uninstalling?.name ?? "gói này")?"),
            isPresented: Binding(get: { uninstalling != nil }, set: { if !$0 { uninstalling = nil } })
        ) {
            Button(t("Uninstall", "Gỡ cài đặt"), role: .destructive) {
                guard let pack = uninstalling else { return }
                uninstalling = nil
                Task { await mutate { try await apiClient.uninstallPack(id: pack.id, using: settings) } }
            }
            Button(t("Cancel", "Hủy"), role: .cancel) { uninstalling = nil }
        } message: {
            Text(t("Its macros and prompts are removed from this Mac.", "Các macro và lời nhắc của gói sẽ bị xóa khỏi máy này."))
        }
    }

    // MARK: Recording

    private var recordingBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            if catalog.recording.isRecording {
                HStack(spacing: 10) {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    Text(t("Recording: \(catalog.recording.steps) steps so far (stops by itself after 5 minutes)",
                           "Đang ghi: đã có \(catalog.recording.steps) bước (tự dừng sau 5 phút)"))
                        .font(.body.weight(.medium))
                    Spacer()
                    Button(t("Stop and save", "Dừng và lưu")) { showSaveRecording = true }
                        .settingsPrimaryButton().disabled(busy)
                    Button(t("Discard", "Bỏ"), role: .destructive) {
                        Task { await mutate { try await apiClient.stopMacroRecording(name: nil, using: settings) } }
                    }
                    .disabled(busy)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(t("Recording in progress", "Đang ghi macro"))
            } else {
                HStack {
                    Button {
                        Task { await startRecording() }
                    } label: {
                        Label(t("Record a macro", "Ghi một macro"), systemImage: "record.circle")
                    }
                    .disabled(busy)
                    Spacer()
                }
                Text(t("Recording needs Accessibility and Input Monitoring permission (System Settings > Privacy & Security). BroBuddy asks you first, and saves only what kind of button or field you used, never what you type.",
                       "Ghi cần quyền Trợ năng và Giám sát đầu vào (Cài đặt hệ thống > Quyền riêng tư & Bảo mật). BroBuddy hỏi bạn trước, và chỉ lưu loại nút hay ô bạn dùng, không lưu nội dung bạn gõ."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var saveSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Save macro", "Lưu macro")).font(.headline)
            TextField(t("Name (letters, numbers, spaces, . _ -)", "Tên (chữ, số, khoảng trắng, . _ -)"), text: $newMacroName)
                .settingsField()
            TextField(t("What it does (optional)", "Làm gì (không bắt buộc)"), text: $newMacroNote)
                .settingsField()
            if !newMacroName.isEmpty && !MacroNameRule.isValid(newMacroName) {
                Text(t("Use up to 64 letters, numbers, spaces, dots, dashes or underscores, starting with a letter or number.",
                       "Dùng tối đa 64 chữ, số, khoảng trắng, dấu chấm, gạch ngang hoặc gạch dưới, bắt đầu bằng chữ hoặc số."))
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button(t("Cancel", "Hủy")) { showSaveRecording = false }
                Button(t("Save", "Lưu")) {
                    showSaveRecording = false
                    let name = newMacroName, note = newMacroNote
                    Task { await mutate { try await apiClient.stopMacroRecording(name: name, description: note, using: settings) } }
                }
                .settingsPrimaryButton()
                .disabled(!MacroNameRule.isValid(newMacroName))
            }
        }
        .padding(20).frame(width: 420)
    }

    // MARK: Macros

    private var macroList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t("Your macros", "Macro của bạn")).font(.subheadline.weight(.semibold))
            if loaded && catalog.macros.isEmpty {
                Text(t("No macros yet. Record one above or install a pack below.", "Chưa có macro nào. Hãy ghi một macro ở trên hoặc cài một gói bên dưới."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(catalog.macros) { macro in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: macro.name).font(.body.weight(.medium))
                        Text(verbatim: macro.description.isEmpty
                             ? t("\(macro.steps) steps", "\(macro.steps) bước")
                             : "\(macro.description) · " + t("\(macro.steps) steps", "\(macro.steps) bước"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if runningName == macro.name {
                        ProgressView().controlSize(.small)
                        Text(t("Waiting for your approvals", "Đang chờ bạn duyệt")).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(t("Run", "Chạy")) {
                        if macro.parameters.isEmpty { Task { await run(macro, [:]) } } else { paramsFor = macro }
                    }
                    .disabled(runningName != nil || catalog.recording.isRecording)
                    .accessibilityLabel(t("Run macro \(macro.name)", "Chạy macro \(macro.name)"))
                }
            }
        }
    }

    // MARK: Packs

    private var packBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Packs", "Gói macro")).font(.subheadline.weight(.semibold))
            Label(t("Packs come from other people and are untrusted. A pack can only hold macros and prompt text, and you review every step before it is installed.",
                    "Gói đến từ người khác và không đáng tin sẵn. Một gói chỉ chứa macro và lời nhắc, và bạn xem lại từng bước trước khi cài."),
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)

            if loaded && packs.isEmpty {
                Text(t("No packs installed.", "Chưa cài gói nào.")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(packs) { pack in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: pack.name).font(.body.weight(.medium))
                        if let problem = pack.error {
                            Text(verbatim: problem).font(.caption).foregroundStyle(.red)
                        } else {
                            Text(verbatim: "\(pack.id) · v\(pack.version) · \(pack.author)").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: "sha256 \(pack.sha256.prefix(12))…").font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if pack.error == nil {
                        Toggle(t("On", "Bật"), isOn: Binding(get: { pack.enabled }, set: { on in
                            Task { await mutate { try await apiClient.setPack(id: pack.id, enabled: on, using: settings) } }
                        }))
                        .toggleStyle(.switch).labelsHidden().disabled(busy)
                        .accessibilityLabel(t("Pack \(pack.name) enabled", "Gói \(pack.name) đang bật"))
                    }
                    Button(t("Uninstall", "Gỡ"), role: .destructive) { uninstalling = pack }
                        .buttonStyle(.borderless).disabled(busy)
                }
            }

            HStack {
                TextField(t("Path, https:// link or github:owner/repo", "Đường dẫn, liên kết https:// hoặc github:owner/repo"), text: $addSource)
                    .settingsField().autocorrectionDisabled()
                    .onSubmit { Task { await preview() } }
                Button(t("Add pack", "Thêm gói")) { Task { await preview() } }
                    .disabled(busy || !PackSource.isPlausible(addSource))
            }
            if !addSource.isEmpty && !PackSource.isPlausible(addSource) {
                Text(t("Use an absolute path, an https:// link, or github:owner/repo[@ref][/path.buddy].",
                       "Dùng đường dẫn tuyệt đối, liên kết https://, hoặc github:owner/repo[@ref][/path.buddy]."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Actions

    private func reloadMacros() async {
        do { catalog = try await apiClient.listMacros(using: settings) }
        catch { self.error = Phase4.message(error, vi: vi) }
    }

    private func reload() async {
        error = ""
        do {
            catalog = try await apiClient.listMacros(using: settings)
            packs = try await apiClient.listPacks(using: settings)
        } catch { self.error = Phase4.message(error, vi: vi) }
        loaded = true
    }

    /// Run a mutation then refresh both lists, with one error line.
    private func mutate(_ work: () async throws -> Void) async {
        busy = true; defer { busy = false }
        do { try await work(); error = "" } catch { self.error = Phase4.message(error, vi: vi) }
        await reload()
    }

    private func startRecording() async {
        busy = true; defer { busy = false }
        info = t("Approve the recording request when BroBuddy asks.", "Hãy duyệt yêu cầu ghi khi BroBuddy hỏi.")
        do { _ = try await apiClient.startMacroRecording(using: settings); error = "" }
        catch { self.error = Phase4.message(error, vi: vi) }
        info = ""
        await reload()
    }

    private func run(_ macro: MacroInfo, _ params: [String: String]) async {
        runningName = macro.name; defer { runningName = nil }
        info = t("Approve each step when BroBuddy asks.", "Hãy duyệt từng bước khi BroBuddy hỏi.")
        do {
            let r = try await apiClient.runMacro(name: macro.name, params: params, using: settings)
            info = r.ok ? t("Finished \(r.macro.isEmpty ? macro.name : r.macro).", "Đã chạy xong \(r.macro.isEmpty ? macro.name : r.macro).") : ""
            error = ""
        } catch {
            info = ""
            self.error = Phase4.message(error, vi: vi)
        }
    }

    private func preview() async {
        busy = true; defer { busy = false }
        do {
            review = try await apiClient.previewPack(source: addSource, using: settings)
            error = ""
        } catch { self.error = Phase4.message(error, vi: vi) }
    }

    private func install(_ current: PackReview, sha: String) async {
        busy = true; defer { busy = false }
        info = t("Approve the install in the approval window when BroBuddy asks.", "Hãy duyệt việc cài trong cửa sổ phê duyệt khi BroBuddy hỏi.")
        do {
            try await apiClient.confirmPack(reviewId: current.reviewId, sha256: sha, using: settings)
            addSource = ""; error = ""
            info = t("Installed \(current.pack.name).", "Đã cài \(current.pack.name).")
        } catch {
            info = ""
            self.error = Phase4.message(error, vi: vi)
        }
        await reload()
    }
}

// MARK: - Sheets

struct MacroRunSheet: View {
    let macro: MacroInfo
    let vi: Bool
    let onRun: ([String: String]) -> Void
    let onCancel: () -> Void
    @State private var values: [String: String] = [:]

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
    private var complete: Bool { macro.parameters.allSatisfy { !(values[$0.name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Run \(macro.name)", "Chạy \(macro.name)")).font(.headline)
            ForEach(macro.parameters, id: \.name) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: p.prompt).font(.callout)
                    TextField(p.name, text: Binding(get: { values[p.name] ?? "" }, set: { values[p.name] = $0 }))
                        .settingsField()
                        .accessibilityLabel(p.prompt)
                }
            }
            Text(t("Do not type passwords here. Every step will still ask for your approval, and password fields use a separate masked prompt.",
                   "Đừng gõ mật khẩu ở đây. Mỗi bước vẫn xin bạn duyệt, và ô mật khẩu dùng hộp nhập ẩn riêng."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(t("Cancel", "Hủy"), action: onCancel).keyboardShortcut(.cancelAction)
                Button(t("Run", "Chạy")) {
                    onRun(values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                }
                .settingsPrimaryButton().keyboardShortcut(.defaultAction).disabled(!complete)
            }
        }
        .padding(20).frame(width: 440)
    }
}

/// Everything the server will install, as untrusted plain text, plus the pin to confirm.
struct PackReviewSheet: View {
    let review: PackReview
    let vi: Bool
    let installed: Bool
    let onInstall: (String) -> Void
    let onCancel: () -> Void
    @State private var understood = false
    @State private var showRaw = false

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        let pack = review.pack
        VStack(alignment: .leading, spacing: 10) {
            Text(t("Review before installing", "Xem lại trước khi cài")).font(.headline)
            Label(t("Untrusted pack. Everything below was written by its author, not by BroBuddy. It expires in 5 minutes.",
                    "Gói không đáng tin sẵn. Mọi nội dung bên dưới do tác giả viết, không phải BroBuddy. Hết hạn sau 5 phút."),
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.orange)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "\(pack.name) v\(pack.version) · \(pack.author)").font(.body.weight(.semibold))
                    Text(verbatim: "id: \(pack.id)").font(.caption.monospaced())
                    Text(verbatim: pack.homepage).font(.caption).foregroundStyle(.secondary)
                    if !pack.description.isEmpty { Text(verbatim: pack.description).font(.callout) }
                    Text(verbatim: "sha256: \(pack.sha256)").font(.caption.monospaced()).textSelection(.enabled)

                    Text(t("Macros (\(pack.macros.count))", "Macro (\(pack.macros.count))")).font(.subheadline.weight(.semibold))
                    ForEach(pack.macros) { macro in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: macro.name).font(.body.weight(.medium))
                            if !macro.description.isEmpty { Text(verbatim: macro.description).font(.caption) }
                            ForEach(macro.parameters, id: \.name) { p in
                                Text(verbatim: t("Asks: ", "Hỏi: ") + "\(p.prompt) [\(p.name)]").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(Array(macro.steps.enumerated()), id: \.offset) { index, step in
                                Text(verbatim: "\(index + 1). [\(step.risk)] \(step.summary)").font(.caption.monospaced())
                            }
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    }

                    Text(t("Prompt text (\(pack.prompts.count))", "Lời nhắc (\(pack.prompts.count))")).font(.subheadline.weight(.semibold))
                    ForEach(pack.prompts) { prompt in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: prompt.name).font(.body.weight(.medium))
                            Text(verbatim: prompt.text).font(.caption).textSelection(.enabled)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    }

                    DisclosureGroup(t("Raw pack file", "Tệp gói nguyên bản"), isExpanded: $showRaw) {
                        Text(verbatim: review.rawJSON).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
            }
            .frame(minHeight: 260, maxHeight: 420)

            if installed {
                Text(t("A pack with this id is already installed. Uninstall it first; BroBuddy never replaces a pack silently.",
                       "Đã có gói cùng id. Hãy gỡ gói cũ trước; BroBuddy không bao giờ thay gói một cách âm thầm."))
                    .font(.caption).foregroundStyle(.orange)
            }
            Toggle(t("I read every step and prompt above", "Tôi đã đọc mọi bước và lời nhắc ở trên"), isOn: $understood)
            Text(t("The hash is an integrity check only, not proof of who wrote the pack. After you press Install, BroBuddy still asks for a separate approval.",
                   "Mã băm chỉ để kiểm tra toàn vẹn, không chứng minh ai là tác giả. Sau khi bấm Cài đặt, BroBuddy vẫn xin một phê duyệt riêng."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(t("Cancel", "Hủy"), action: onCancel).keyboardShortcut(.cancelAction)
                Button(t("Install", "Cài đặt")) { onInstall(review.pack.sha256) }
                    .settingsPrimaryButton().disabled(!understood || installed)
            }
        }
        .padding(20).frame(width: 560)
    }
}
#endif
