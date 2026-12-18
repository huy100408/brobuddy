#if os(macOS)
import SwiftUI

struct MacroStudioScreen: View {
    let c: FeatureContext
    @Environment(\.featureStill) private var still
    @ObservedObject var stream: FeatureStream
    let connected: Bool
    let owner: String?
    var offerRecording = false
    @State var studio = MacroStudioState()
    @State var preview: LocalMacroFiles.Preview?
    @State var loaded = false
    @State private var busy = false
    @State private var message = ""
    @State private var error = ""
    @State private var parameters: MacroInfo?
    @State private var naming = false
    @State private var name = ""
    @State private var note = ""
    @State private var deleting = false
    @State private var discarding = false
    @State private var offered = false
    private var recording: Bool { studio.status.isRecording }
    private var local: Bool { OnboardingKeyDestination.isAllowed(host: c.settings.host, useTLS: false) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool { studio.macros.contains { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame } }

    var body: some View {
        FeaturePage { compact in
            FeatureHero(eyebrow: c.t("Watch & Learn", "Xem và học"), title: c.t("Macro studio", "Góc ghi macro"),
                        detail: c.t("Show BroBuddy a routine once, then replay it whenever you like.",
                                    "Chỉ BroBuddy làm một lần, rồi chạy lại bất cứ khi nào bạn muốn."),
                        pose: recording ? .typing : .working, prop: "record.circle.fill",
                        trailing: AnyView(FeatureReload(context: c) { Task { await reload() } }.disabled(busy)))
            recorder(compact)
            if !error.isEmpty { FeatureNotice(message: error, pose: .sad) }
            if !message.isEmpty { FeatureNotice(message: message, pose: busy ? .working : .success) }
            if !loaded && error.isEmpty {
                FeatureNotice(message: c.loading, pose: .working)
            } else if loaded && studio.macros.isEmpty {
                FeatureNotice(message: c.t("Show BroBuddy a routine, like opening your calendar. Saved macros will appear here.",
                                           "Thử mở lịch cho BroBuddy xem nhé. Macro đã lưu sẽ hiện ở đây."))
            } else if let selected = studio.selected {
                FeatureColumns(compact: compact, first: 0.3) {
                    library
                    details(selected)
                }
            }
            WalkthroughsSection(vi: c.vi)
        }
        .task(id: connected) {
            guard !still else { return }
            await reload()
            if offerRecording && connected && loaded && !recording && !offered {
                offered = true
                naming = true
            }
        }
        .onChange(of: stream.recording) { event in
            guard let event else { return }
            studio.receive(event, now: stream.recordingStarted ?? Date())
            if !recording && !busy {
                if case .recording(.discarded, _) = event {
                    message = c.t("Recording ended without saving.", "Đã dừng ghi mà không lưu.")
                }
                Task { await reload() }
            }
        }
        .sheet(item: $parameters) { item in
            MacroRunSheet(macro: item.forDisplay(vi: c.vi), vi: c.vi) { values in
                parameters = nil
                run(item, values)
            } onCancel: { parameters = nil }
        }
        .sheet(isPresented: $naming) { namingSheet }
        .confirmationDialog(c.t("Move this macro to Trash?", "Chuyển macro này vào Thùng rác?"),
                            isPresented: $deleting, titleVisibility: .visible) {
            if let item = studio.selected, let preview, preview.canDelete, local {
                Button(c.t("Move to Trash", "Chuyển vào Thùng rác"), role: .destructive) {
                    perform {
                        try LocalMacroFiles().trash(item, reviewed: preview)
                        return c.t("Moved to Trash.", "Đã chuyển vào Thùng rác.")
                    }
                }
            }
            Button(c.cancel, role: .cancel) {}
        } message: { Text(verbatim: studio.selected?.displayName ?? "") }
        .confirmationDialog(c.t("Discard this recording?", "Bỏ bản ghi này?"), isPresented: $discarding, titleVisibility: .visible) {
            Button(c.t("Discard", "Bỏ bản ghi"), role: .destructive) { stop(discard: true) }
            Button(c.cancel, role: .cancel) {}
        }
    }

    private func recorder(_ compact: Bool) -> some View {
        BuddyCard {
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 18))
            layout {
                HStack(alignment: .top, spacing: 14) {
                    BuddyIconBadge(icon: recording ? "record.circle.fill" : "eye", tint: recording ? Buddy.coral : Buddy.accent, size: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        if recording {
                            HStack(spacing: 10) {
                                if connected, let start = studio.started {
                                    TimelineView(.periodic(from: start, by: 1)) { tick in
                                        let seconds = max(0, Int(tick.date.timeIntervalSince(start)))
                                        Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).font(Buddy.mono(19, .bold))
                                    }
                                } else { Text(c.t("Recording", "Đang ghi")).font(Buddy.display(18)) }
                                Text(steps(studio.status.steps)).font(Buddy.display(18))
                            }
                            Text(c.t("Stops after five minutes. Save before then.", "Tự dừng sau 5 phút. Hãy lưu trước khi hết giờ.")).featureNote()
                        } else {
                            Text(c.t("Teach BroBuddy a routine", "Chỉ BroBuddy một thói quen")).font(Buddy.display(19))
                            // Exactly what macros/recorder.py captures: clicks, menu picks, shortcuts, scrolls and
                            // app switches; for text fields only the KIND of text, never the letters; no secure fields.
                            Text(c.t("While you record, BroBuddy watches your clicks, menu picks, shortcuts, scrolls and app switches, for up to five minutes. In text fields it keeps only the kind of text (name, email, number), never the letters you type, and it never reads password fields. Every step asks you to approve it on replay.",
                                     "Khi ghi, BroBuddy theo dõi các lần bấm, chọn menu, phím tắt, cuộn và chuyển ứng dụng, tối đa 5 phút. Với ô nhập chữ, BroBuddy chỉ lưu loại nội dung (tên, email, số), không lưu chữ bạn gõ, và không đọc ô mật khẩu. Khi chạy lại, từng bước đều cần bạn duyệt.")).featureNote()
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    if recording {
                        Button(c.t("Discard", "Bỏ bản ghi")) { discarding = true }.buttonStyle(FeatureActionStyle())
                        Button {
                            if MacroNameRule.isValid(trimmedName) && !duplicate { stop(discard: false) }
                            else { naming = true }
                        } label: { Label(c.t("Stop & save", "Dừng và lưu"), systemImage: "stop.fill") }
                        .buttonStyle(FeatureActionStyle(primary: true))
                        .disabled(studio.status.steps == 0)
                    } else {
                        // One primary action per view: Run leads once a macro is selected.
                        Button { naming = true } label: {
                            Label(c.t("Record macro", "Ghi macro"), systemImage: "record.circle")
                        }
                        .buttonStyle(FeatureActionStyle(primary: studio.macros.isEmpty))
                        .disabled(!loaded || !connected)
                    }
                }.disabled(busy)
            }
            if !connected {
                Text(c.t("Reconnect before starting a recording or replay. Refresh to check the step count.",
                         "Kết nối lại trước khi ghi hoặc chạy macro. Làm mới để xem số bước.")).featureNote()
            }
        }
    }

    private var namingSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(c.t("Name your macro", "Đặt tên macro")).font(Buddy.display(23))
            Text(c.t("Recording needs Accessibility and Input Monitoring in System Settings → Privacy & Security. BroBuddy asks first.",
                     "Để ghi, hãy cấp quyền Trợ năng và Giám sát đầu vào trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật. BroBuddy sẽ hỏi trước.")).featureNote()
            FeatureField(hint: c.t("Name", "Tên"), icon: "pencil", text: $name)
            Text(duplicate ? c.t("Choose a different name. This one is taken.", "Tên này đã có. Chọn tên khác nhé.") :
                    c.t("Start with A–Z or 0–9. Up to 64 letters, digits, spaces, dots, dashes or underscores.",
                        "Bắt đầu bằng chữ không dấu hoặc số. Tối đa 64 ký tự: chữ không dấu, số, khoảng trắng, dấu chấm, gạch ngang hoặc gạch dưới.")).featureNote()
            FeatureField(hint: c.t("What it does (optional)", "Mô tả (không bắt buộc)"), icon: "text.alignleft", text: $note)
            if note.unicodeScalars.count > 1024 {
                Text(c.t("Keep the description under 1,025 characters.", "Mô tả tối đa 1.024 ký tự.")).featureNote()
            }
            HStack {
                Spacer()
                Button(c.cancel) { naming = false }.keyboardShortcut(.cancelAction)
                Button(recording ? c.t("Stop & save", "Dừng và lưu") : c.t("Request recording", "Xin phép ghi")) {
                    naming = false
                    if recording { stop(discard: false) } else { start() }
                }
                .buttonStyle(FeatureActionStyle(primary: true))
                .disabled(!MacroNameRule.isValid(trimmedName) || duplicate || note.unicodeScalars.count > 1024 || busy || (!recording && !connected))
            }
        }.padding(24).frame(width: 460)
    }

    private var library: some View {
        FeaturePanel(title: c.t("Your macros", "Macro của bạn"), icon: "film.stack", trailing: String(studio.macros.count), spacing: 12) {
            ForEach(studio.macros) { item in
                let selected = studio.selected?.id == item.id
                Button {
                    studio.select(item.name)
                    loadPreview()
                } label: {
                    HStack(spacing: 11) {
                        BuddyIconBadge(icon: item.packID == nil ? "film.stack" : "shippingbox.fill",
                                       tint: selected ? Buddy.accent : Buddy.inkSoft, size: 34, filled: selected)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.displayName).font(Buddy.text(14.5, .bold)).lineLimit(2).multilineTextAlignment(.leading)
                            HStack(spacing: 6) {
                                Text(steps(item.steps)).font(Buddy.text(12, .medium)).foregroundStyle(Buddy.inkSoft)
                                if let badge = item.packBadge { FeatureChip(label: badge, icon: "shippingbox", tint: Buddy.sun) }
                            }
                        }
                        Spacer(minLength: 0)
                        if selected { Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Buddy.accentInk) }
                    }
                    .padding(11)
                    .background(selected ? Buddy.accentSoft : Buddy.surfaceSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(selected ? Buddy.accent.opacity(0.6) : Buddy.line, lineWidth: selected ? 1.5 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).disabled(busy)
            }
            Spacer(minLength: 0)
            if studio.macros.contains(where: { $0.packID != nil }) {
                Divider()
                Label(c.t("A badge means the macro came from an installed pack.", "Huy hiệu cho biết macro đến từ một gói đã cài."), systemImage: "shippingbox").featureNote()
            }
        }
    }

    private func tint(for step: PackStep) -> Color {
        switch step.studioIcon {
        case "macwindow.on.rectangle": return Buddy.accent
        case "keyboard": return Buddy.lilac
        case "text.cursor", "lock.fill": return Buddy.mint
        case "cursorarrow.click", "menubar.rectangle": return Buddy.sun
        default: return Buddy.inkSoft
        }
    }

    private func stepCard(_ index: Int, _ step: PackStep) -> some View {
        HStack(spacing: 12) {
            BuddyIconBadge(icon: step.studioIcon, tint: tint(for: step), size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.studioKind(vi: c.vi).uppercased()).font(Buddy.mono(10, .bold)).tracking(1.1).foregroundStyle(Buddy.inkSoft)
                Text(verbatim: step.studioLabel(vi: c.vi)).help(step.summary).font(Buddy.text(14.5, .semibold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Text(String(index + 1)).font(Buddy.mono(12, .bold)).foregroundStyle(Buddy.accentInk)
                .frame(width: 26, height: 26).background(Buddy.accentSoft, in: Circle())
        }
        .padding(.horizontal, 11).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Buddy.surfaceSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func details(_ source: MacroInfo) -> some View {
        let macro = source.forDisplay(vi: c.vi)
        return FeaturePanel(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: macro.name).font(Buddy.display(22)).fixedSize(horizontal: false, vertical: true)
                    if let badge = source.packBadge { FeatureChip(label: badge, icon: "shippingbox", tint: Buddy.sun) }
                }
                Spacer(minLength: 8)
                Button {
                    if source.parameters.isEmpty { run(source, [:]) } else { parameters = source }
                } label: { Label(c.t("Run", "Chạy"), systemImage: "play.fill") }
                .buttonStyle(FeatureActionStyle(primary: !recording))
                .disabled(!studio.canRun || busy || !connected)
                .accessibilityLabel(c.t("Run ", "Chạy ") + macro.name)
            }
            if !macro.description.isEmpty { Text(verbatim: macro.description).featureNote() }
            if let preview {
                VStack(spacing: 6) {
                    ForEach(Array(preview.steps.enumerated()), id: \.offset) { index, step in stepCard(index, step) }
                }
            } else {
                Text(c.t("Step details need a matching .buddy file on this Mac. You can still review each action during replay.",
                         "Cần đúng tệp .buddy trên máy Mac này để xem trước. Bạn vẫn có thể duyệt từng bước khi chạy.")).featureNote()
            }
            Spacer(minLength: 0)
            Divider()
            if source.packID != nil {
                Label(c.t("To remove this macro, manage its pack in Packs.", "Để gỡ macro này, hãy quản lý gói trong mục Gói .buddy."), systemImage: "shippingbox").featureNote()
            } else if preview?.canDelete == true && local {
                HStack {
                    Text(c.t("Saved on this Mac.", "Đã lưu trên máy Mac này.")).featureNote()
                    Spacer()
                    Button { deleting = true } label: { Label(c.t("Move to Trash", "Chuyển vào Thùng rác"), systemImage: "trash") }
                        .buttonStyle(FeatureDangerStyle()).disabled(busy || recording)
                        .accessibilityLabel(c.t("Move to Trash: ", "Chuyển vào Thùng rác: ") + macro.name)
                }
            }
        }
    }

    private func steps(_ count: Int) -> String { c.t(count == 1 ? "1 step" : "\(count) steps", "\(count) bước") }

    private func loadPreview() {
        preview = local ? studio.selected.flatMap { try? LocalMacroFiles().preview($0) } : nil
    }

    private func reload(select: String? = nil) async {
        let previous = stream.recording
        do {
            var catalog = try await c.api.listMacros(using: c.settings)
            guard !Task.isCancelled else { return }
            if previous != stream.recording { catalog.recording = studio.status }
            studio.update(catalog, observedStart: stream.recordingStarted)
            if let select { studio.select(select) }
            loadPreview()
            loaded = true
            error = ""
        } catch { if !Task.isCancelled { self.error = c.message(error) } }
    }

    private func perform(_ wait: String = "", select: String? = nil, work: @escaping @MainActor () async throws -> String) {
        guard !busy else { return }
        busy = true
        error = ""
        message = wait
        Task { @MainActor in
            defer { busy = false }
            do {
                message = try await work()
                await reload(select: select)
            } catch {
                message = ""
                await reload()
                self.error = c.message(error)
            }
        }
    }

    private func start() {
        perform(c.t("Waiting for recording approval…", "Đang chờ bạn duyệt ghi macro…")) {
            let status = try await c.api.startMacroRecording(using: c.settings)
            if status.isRecording && !recording { studio.receive(.recording(.recording, steps: status.steps)) }
            return ""
        }
    }

    private func stop(discard: Bool) {
        let saveAs = discard ? nil : trimmedName
        perform(select: saveAs) {
            try await c.api.stopMacroRecording(name: saveAs, description: note, using: c.settings)
            studio.receive(.recording(discard ? .discarded : .stopped, steps: 0))
            name = ""; note = ""
            return discard ? c.t("Recording discarded.", "Đã bỏ bản ghi.") : c.t("Macro saved.", "Đã lưu macro.")
        }
    }

    private func run(_ item: MacroInfo, _ values: [String: String]) {
        guard !recording && connected else { return }
        perform(c.t("Review each step when BroBuddy asks.", "Hãy duyệt từng bước khi BroBuddy hỏi.")) {
            let result = try await c.api.runMacro(name: item.name, params: values, using: c.settings)
            guard result.ok else { throw URLError(.badServerResponse) }
            stream.completed(item.displayName, for: owner)
            return c.t("Finished \(item.displayName).", "Đã chạy xong \(item.displayName).")
        }
    }
}
#endif
