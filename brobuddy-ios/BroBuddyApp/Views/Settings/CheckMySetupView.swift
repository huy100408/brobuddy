#if os(macOS)
import SwiftUI

/// Settings › General › "Check my setup" (also Help › Check My Setup…): one button, cute rows,
/// one-click fixes, and the support bundle (preview first, saved where the user picks).
struct CheckMySetupCard: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var openSettings: (String) -> Void = { _ in }
    @ObservedObject var model: SetupDoctorModel = .shared
    @State private var showPreview = false
    @State private var showPassing = false

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let report = model.report {
                // Problems first and always visible; the passing rows fold away once there are problems.
                let problems = report.checks.filter { $0.status == "fail" || $0.status == "warn" }
                let rest = report.checks.filter { !problems.contains($0) }
                VStack(spacing: 6) {
                    ForEach(problems) { row($0) }
                    if !problems.isEmpty && !rest.isEmpty {
                        Button { withAnimation(.easeOut(duration: 0.2)) { showPassing.toggle() } } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showPassing ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold))
                                Text(t("\(rest.count) other checks", "\(rest.count) mục khác")).font(Buddy.text(12.5, .semibold))
                                Spacer()
                            }
                            .foregroundStyle(Buddy.inkSoft).padding(.horizontal, 12).frame(height: 30).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if problems.isEmpty || showPassing { ForEach(rest) { row($0) } }
                }
            }
            Divider().overlay(Buddy.line)
            supportRow
            if !model.note.isEmpty {
                Text(model.note).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
            }
        }
        .sheet(isPresented: $showPreview) {
            SupportPreviewSheet(settings: settings, vi: vi, model: model) { showPreview = false }
        }
    }

    private func row(_ check: DoctorCheck) -> some View {
        DoctorRow(check: check, vi: vi, busy: model.fixing == check.fix?.action) { fix in
            Task { await model.perform(fix, settings: settings, vi: vi, openSettings: openSettings) }
        }
    }

    private var pose: BuddyPose {
        switch (model.phase, model.report?.overall) {
        case (.checking, _): return .working
        case (_, "fail"?): return .working // concerned but friendly: rolling up sleeves, never crying
        case (_, "warn"?): return .coffee
        case (_, "ok"?): return .success
        default: return .normal
        }
    }

    private var line: String {
        guard model.phase != .checking else { return t("Checking everything… one sec!", "Đang kiểm tra mọi thứ… chờ xíu!") }
        guard let r = model.report else {
            return t("One tap and I check the server, your AI, permissions, voice, disk, updates and more.",
                     "Bấm một lần, BroBuddy kiểm tra máy chủ, AI, quyền, giọng nói, ổ đĩa, cập nhật và nhiều thứ khác.")
        }
        let bad = r.count("fail") + r.count("warn")
        if bad == 0 { return t("Everything looks great! \(r.count("ok")) checks passed.", "Mọi thứ đều ổn! \(r.count("ok")) mục đạt.") }
        return t("\(bad) thing\(bad == 1 ? "" : "s") need\(bad == 1 ? "s" : "") a look. Click the button next to each one and I'll help.",
                 "Có \(bad) mục cần xem. Bấm nút cạnh từng mục để BroBuddy giúp nhé.")
    }

    /// Head-and-shoulders BroBuddy with room inside the ring, so the headphones are never clipped.
    private var avatar: some View {
        ZStack(alignment: .bottom) {
            Circle().fill(Buddy.accentSoft)
            if let art = BuddyArt.image("buddy-\(pose.rawValue)") {
                Image(nsImage: art).resizable().interpolation(.high).scaledToFit()
                    .padding(.horizontal, 7).padding(.top, 5)
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1.5))
        .accessibilityElement()
        .accessibilityLabel("BroBuddy")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 8) {
                Text(line).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        Task { await model.run(settings) }
                    } label: {
                        Label(model.report == nil ? t("Check my setup", "Kiểm tra thiết lập") : t("Check again", "Kiểm tra lại"),
                              systemImage: "stethoscope")
                    }
                    .buttonStyle(BuddySoftButtonStyle(prominent: model.report == nil))
                    .disabled(model.phase == .checking)
                    if model.phase == .checking { ProgressView().controlSize(.small) }
                    if let r = model.report, model.phase != .checking {
                        tally(r.count("ok"), Buddy.mint, "checkmark", t("passed", "đạt"))
                        tally(r.count("warn"), Buddy.sun, "exclamationmark", t("warnings", "cảnh báo"))
                        tally(r.count("fail"), Buddy.coral, "xmark", t("broken", "lỗi"))
                        // Skipped checks get words, not a bare "−1".
                        if r.count("skip") > 0 { tally(r.count("skip"), Buddy.inkSoft, "minus", t("skipped", "bỏ qua")) }
                    }
                }
            }
        }
    }

    private func tally(_ n: Int, _ tint: Color, _ icon: String, _ word: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .black)).foregroundStyle(n == 0 ? Buddy.inkFaint : tint)
            Text("\(n) \(word)").font(Buddy.text(11.5, .semibold))
        }
        .foregroundStyle(Buddy.ink)
        .padding(.horizontal, 8).frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n) \(word)")
        .background(Capsule().fill((n == 0 ? Buddy.inkFaint : tint).opacity(0.13)))
    }

    private var supportRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Need help? Make a support bundle. It stays on your Mac until you share it yourself.",
                   "Cần giúp? Tạo gói hỗ trợ. Gói chỉ nằm trên máy cho tới khi bạn tự chia sẻ."))
                .font(Buddy.text(12.5, .medium)).foregroundStyle(Buddy.ink)
            HStack(spacing: 8) {
                Button { Task { await model.copySummary(settings, vi: vi) } } label: {
                    Label(t("Copy support info", "Chép thông tin hỗ trợ"), systemImage: "doc.on.doc")
                }
                Button {
                    model.preview = nil
                    showPreview = true
                } label: { Label(t("Save support bundle…", "Lưu gói hỗ trợ…"), systemImage: "archivebox") }
                if model.supportBusy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(BuddySoftButtonStyle())
        }
    }
}

struct DoctorRow: View {
    let check: DoctorCheck
    let vi: Bool
    var busy = false
    var onFix: (DoctorFix) -> Void = { _ in }

    static func look(_ status: String) -> (String, Color) {
        switch status {
        case "ok": return ("checkmark", Buddy.mint)
        case "warn": return ("exclamationmark", Buddy.sun)
        case "fail": return ("xmark", Buddy.coral)
        default: return ("minus", Buddy.inkFaint)
        }
    }

    var body: some View {
        let (icon, tint) = Self.look(check.status)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.16)).frame(width: 30, height: 30)
                Image(systemName: icon).font(.system(size: 12, weight: .black)).foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(check.title(vi: vi)).font(Buddy.text(13, .bold)).foregroundStyle(Buddy.ink)
                Text(check.detail(vi: vi)).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let fix = check.fix, check.status == "warn" || check.status == "fail" {
                Button { onFix(fix) } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView().controlSize(.mini) }
                        Text(vi ? fix.labelVi : fix.label)
                    }
                }
                .buttonStyle(BuddySoftButtonStyle(prominent: check.status == "fail"))
                .disabled(busy)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(check.status == "ok" || check.status == "skip" ? Buddy.surfaceSoft.opacity(0.6) : tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(check.status == "fail" || check.status == "warn" ? tint.opacity(0.45) : Buddy.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(check.title(vi: vi)): \(check.detail(vi: vi))")
    }
}

/// What will be inside, before anything is written. The user picks the folder.
struct SupportPreviewSheet: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    @ObservedObject var model: SetupDoctorModel
    var close: () -> Void

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BuddyMascot(pose: .typing, size: 52, animated: false, portrait: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("Support bundle", "Gói hỗ trợ")).font(Buddy.display(20)).foregroundStyle(Buddy.ink)
                    Text(t("Here's everything that goes in the zip. Keys, tokens, e-mails and your user name are removed.",
                           "Đây là mọi thứ trong tệp zip. Khóa, mã, e-mail và tên người dùng đều đã được xóa."))
                        .font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                if let files = model.preview?.files {
                    ForEach(files) { f in
                        HStack(spacing: 10) {
                            Image(systemName: f.name.hasPrefix("logs/") ? "text.alignleft" : f.name.hasSuffix(".json") ? "curlybraces" : "doc.text")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Buddy.accent).frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.name).font(Buddy.mono(12, .semibold)).foregroundStyle(Buddy.ink)
                                Text(vi ? f.aboutVi : f.about).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft)
                            }
                            Spacer()
                            Text(Phase4.bytes(Int64(f.bytes), vi: vi))
                                .font(Buddy.mono(11)).foregroundStyle(Buddy.inkSoft)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        if f.id != files.last?.id { Divider().overlay(Buddy.line) }
                    }
                } else {
                    HStack { ProgressView().controlSize(.small); Text(t("Collecting…", "Đang gom…")).font(Buddy.text(12)) }
                        .frame(maxWidth: .infinity).padding(20)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.surfaceSoft.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
            Toggle(t("Include crash report contents (private info hidden)", "Kèm nội dung báo cáo lỗi (đã ẩn thông tin nhạy cảm)"), isOn: $model.includeCrashContents)
                .onChange(of: model.includeCrashContents) { _ in model.preview = nil; Task { await model.loadPreview(settings, vi: vi) } }
            Label(t("Nothing is uploaded. You choose where it's saved and who gets it.",
                    "Không tải lên đâu cả. Bạn chọn nơi lưu và gửi cho ai."), systemImage: "lock.shield.fill")
                .font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.mint)
            HStack {
                Spacer()
                Button(t("Cancel", "Hủy"), action: close).buttonStyle(BuddySoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(t("Save zip…", "Lưu zip…")) { Task { await model.save(settings, vi: vi); close() } }
                    .buttonStyle(BuddySoftButtonStyle(prominent: true))
                    .disabled(model.preview == nil || model.supportBusy)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        // The background fills whatever height the sheet gets (no bare bands above or below).
        .frame(maxHeight: .infinity, alignment: .top)
        .background(BuddySkyBackground())
        .toggleStyle(BuddySwitchStyle())
        .task { if model.preview == nil { await model.loadPreview(settings, vi: vi) } }
    }
}

// MARK: - Help menu

extension Notification.Name {
    /// object: HelpSheet raw value. Posted by the Help menu; MainTabView presents the sheet.
    static let brobuddyHelpSheet = Notification.Name("BroBuddyHelpSheet")
}

enum HelpSheet: String, Identifiable {
    case doctor, demo
    var id: String { rawValue }
}

struct BuddyHelpCommands: Commands {
    @AppStorage("jarvis.appLanguage") private var language = "en"

    var body: some Commands {
        let vi = language == "vi"
        CommandGroup(after: .help) {
            Button(vi ? "Kiểm tra thiết lập…" : "Check My Setup…") { NotificationCenter.default.post(name: .brobuddyHelpSheet, object: HelpSheet.doctor.rawValue) }
            Button(vi ? "Xem lại bản thử 60 giây" : "Replay the 60-Second Demo") { NotificationCenter.default.post(name: .brobuddyHelpSheet, object: HelpSheet.demo.rawValue) }
        }
    }
}

struct HelpSheetView: View {
    let sheet: HelpSheet
    let settings: ServerConnectionSettings
    let vi: Bool
    var close: () -> Void

    var body: some View {
        switch sheet {
        case .demo:
            BuddyDemoView(vi: vi, onFinish: close).frame(width: 980, height: 620)
        case .doctor:
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(vi ? "Kiểm tra thiết lập" : "Check my setup").font(Buddy.display(20)).foregroundStyle(Buddy.ink)
                    Spacer()
                    Button(vi ? "Xong" : "Done", action: close).buttonStyle(BuddySoftButtonStyle())
                }
                ScrollView { CheckMySetupCard(settings: settings, vi: vi).padding(.bottom, 8) }
            }
            .padding(22)
            .frame(width: 640, height: 680)
            .background(BuddySkyBackground())
            .task { if SetupDoctorModel.shared.report == nil { await SetupDoctorModel.shared.run(settings) } }
        }
    }
}
#endif
