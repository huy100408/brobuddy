#if os(macOS)
import AppKit
import AVFoundation
import CoreServices
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Contract (GET /api/doctor, docs/SETTINGS_CONTRACT.md "Check my setup")

struct DoctorFix: Codable, Equatable {
    var action: String
    var label: String
    var labelVi: String
    var url: String?
    enum CodingKeys: String, CodingKey { case action, label, url, labelVi = "label_vi" }
}

struct DoctorCheck: Codable, Equatable, Identifiable {
    var id: String
    var status: String // ok | warn | fail | skip
    var title: String
    var titleVi: String
    var detail: String
    var detailVi: String
    var fix: DoctorFix?
    enum CodingKeys: String, CodingKey {
        case id, status, title, detail, fix, titleVi = "title_vi", detailVi = "detail_vi"
    }

    func title(vi: Bool) -> String { vi ? titleVi : title }
    func detail(vi: Bool) -> String { vi ? detailVi : detail }

    static func make(_ id: String, _ status: String, _ title: (String, String), _ detail: (String, String),
                     fix: DoctorFix? = nil) -> DoctorCheck {
        DoctorCheck(id: id, status: status, title: title.0, titleVi: title.1, detail: detail.0, detailVi: detail.1, fix: fix)
    }
}

struct DoctorReport: Codable, Equatable {
    var overall: String
    var checks: [DoctorCheck]

    static let order = ["fail": 0, "warn": 1, "skip": 2, "ok": 3]

    /// Server rows plus the app's own, worst first; overall recomputed.
    func merged(with local: [DoctorCheck]) -> DoctorReport {
        let all = (checks.filter { c in !local.contains { $0.id == c.id } } + local)
            .enumerated().sorted { (Self.order[$0.element.status] ?? 9, $0.offset) < (Self.order[$1.element.status] ?? 9, $1.offset) }
            .map(\.element)
        let overall = all.contains { $0.status == "fail" } ? "fail" : all.contains { $0.status == "warn" } ? "warn" : "ok"
        return DoctorReport(overall: overall, checks: all)
    }

    func count(_ status: String) -> Int { checks.filter { $0.status == status }.count }
}

struct SupportFile: Codable, Equatable, Identifiable {
    var name: String
    var bytes: Int
    var about: String
    var aboutVi: String
    var id: String { name }
    enum CodingKeys: String, CodingKey { case name, bytes, about, aboutVi = "about_vi" }
}

struct SupportPreview: Codable, Equatable {
    var files: [SupportFile]
    var summary: String
}

// MARK: - The app's own checks (things only the app process can see)

@MainActor
enum LocalDoctor {
    static let pane = "x-apple.systempreferences:com.apple.preference.security?"

    static func microphone(_ status: AVAuthorizationStatus) -> DoctorCheck {
        let t = ("Microphone", "Micrô")
        switch status {
        case .authorized: return .make("microphone", "ok", t, ("Allowed.", "Đã cho phép."))
        case .notDetermined:
            return .make("microphone", "warn", t, ("Not asked yet. Needed for push to talk.", "Chưa hỏi. Cần cho giữ để nói."),
                         fix: DoctorFix(action: "ask_microphone", label: "Allow microphone", labelVi: "Cho phép micrô"))
        default:
            return .make("microphone", "fail", t, ("Off: BroBuddy can't hear you.", "Đang tắt: BroBuddy không nghe được bạn."),
                         fix: DoctorFix(action: "open_pane", label: "Open System Settings", labelVi: "Mở Cài đặt hệ thống",
                                        url: pane + "Privacy_Microphone"))
        }
    }

    /// `AEDeterminePermissionToAutomateTarget(..., askUserIfNeeded: false)`: never prompts.
    static func automation(_ status: OSStatus?) -> DoctorCheck {
        let t = ("Automation", "Tự động hóa")
        let open = DoctorFix(action: "open_pane", label: "Open System Settings", labelVi: "Mở Cài đặt hệ thống", url: pane + "Privacy_Automation")
        switch status {
        case .some(noErr): return .make("automation", "ok", t, ("Allowed to control other apps.", "Được phép điều khiển ứng dụng khác."))
        case .some(OSStatus(errAEEventWouldRequireUserConsent)), .some(OSStatus(procNotFound)), .none:
            return .make("automation", "skip", t, ("macOS asks the first time BroBuddy controls an app.", "macOS sẽ hỏi lần đầu BroBuddy điều khiển một ứng dụng."))
        case .some(OSStatus(errAEEventNotPermitted)):
            return .make("automation", "warn", t, ("Off: BroBuddy can't control other apps for you.", "Đang tắt: BroBuddy không điều khiển ứng dụng khác được."), fix: open)
        default:
            return .make("automation", "skip", t, ("Couldn't check right now.", "Chưa kiểm tra được lúc này."))
        }
    }

    /// Wave 1 clash checker: combos macOS/another app holds, or that fail `DesktopShortcuts.problem`.
    static func shortcuts(bindings: [ShortcutAction: KeyCombo], unavailable: Set<ShortcutAction>, vi: Bool = false) -> DoctorCheck {
        let t = ("Shortcuts", "Phím tắt")
        let clashing = ShortcutAction.allCases.filter { a in
            unavailable.contains(a) || bindings[a].map { DesktopShortcuts.problem($0, for: a, in: bindings) != nil } == true
        }
        guard !clashing.isEmpty else { return .make("shortcuts", "ok", t, ("No clashes.", "Không trùng phím nào.")) }
        let en = clashing.map { "“\($0.title(vi: false))”" }.joined(separator: ", ")
        let vn = clashing.map { "“\($0.title(vi: true))”" }.joined(separator: ", ")
        return .make("shortcuts", "warn", t, ("Another app holds the keys for: \(en).", "Ứng dụng khác đang giữ phím của: \(vn)."),
                     fix: DoctorFix(action: "open_shortcuts", label: "Change shortcuts", labelVi: "Đổi phím tắt"))
    }

    static func serverDown() -> DoctorCheck {
        .make("server", "fail", ("BroBuddy server", "Máy chủ BroBuddy"),
              ("Not running, so BroBuddy can't think or act.", "Chưa chạy nên BroBuddy chưa nghĩ hay làm gì được."),
              fix: DoctorFix(action: "restart_server", label: "Start server", labelVi: "Bật máy chủ"))
    }

    static func automationStatus(bundleID: String = "com.apple.systemevents") -> OSStatus? {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first != nil else { return nil }
        var target = AEAddressDesc()
        let id = Array(bundleID.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), id, id.count, &target) == noErr else { return nil }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
    }
}

// MARK: - Model

@MainActor
final class SetupDoctorModel: ObservableObject {
    enum Phase: Equatable { case idle, checking, done }
    @Published var phase: Phase = .idle
    @Published var report: DoctorReport?
    @Published var preview: SupportPreview?
    @Published var includeCrashContents = false
    @Published var supportBusy = false
    @Published var note = ""
    @Published var fixing: String?

    static let shared = SetupDoctorModel()
    private let api: BroBuddyAPIClient
    /// Snapshot rendering: seeded data, no network or system calls.
    var frozen = false

    init(api: BroBuddyAPIClient = LocalServerRedirectBlocker.client) { self.api = api }

    var appVersion: String? { AppUpdateService.readInstalledVersion() }

    func localChecks() -> [DoctorCheck] {
        let s = DesktopShortcuts.shared
        return [LocalDoctor.microphone(AVCaptureDevice.authorizationStatus(for: .audio)),
                LocalDoctor.automation(LocalDoctor.automationStatus()),
                LocalDoctor.shortcuts(bindings: s.bindings, unavailable: s.unavailable)]
    }

    func run(_ settings: ServerConnectionSettings) async {
        guard !frozen, phase != .checking else { return }
        phase = .checking
        let local = localChecks()
        let version = await Task.detached { AppUpdateService.readInstalledVersion() }.value
        var query = "/api/doctor"
        if let version, let q = version.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: ".-"))) {
            query += "?app_version=\(q)"
        }
        do {
            let data = try await api.performRequest(path: query, method: "GET", timeout: 60, settings: settings)
            report = try JSONDecoder().decode(DoctorReport.self, from: data).merged(with: local)
        } catch {
            report = DoctorReport(overall: "fail", checks: []).merged(with: local + [LocalDoctor.serverDown()])
        }
        phase = .done
    }

    // MARK: One-click fixes

    func perform(_ fix: DoctorFix, settings: ServerConnectionSettings, vi: Bool = false, openSettings: (String) -> Void) async {
        fixing = fix.action
        defer { fixing = nil }
        switch fix.action {
        case "open_pane":
            if let s = fix.url, s.hasPrefix("x-apple.systempreferences:"), let url = URL(string: s) { NSWorkspace.shared.open(url) }
        case "ask_microphone":
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case "restart_server":
            let p = PermissionCheckService()
            if p.canRestartServer { p.restartServer() } else { ServerBootstrap.ensureBackend() }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        case "download_voice":
            note = ""
            if await WhisperEngine.downloadModel() == false {
                note = vi ? "Tải chưa xong. Thử lại khi có Wi-Fi: sẽ tải tiếp từ chỗ dừng."
                          : "Download didn't finish. Try again on Wi-Fi; it resumes where it stopped."
            }
        case "open_ai_settings", "open_remote_access", "open_shortcuts":
            openSettings(fix.action)
            return
        default:
            return
        }
        await run(settings)
    }

    // MARK: Support bundle (saved by the user; never uploaded)

    private func supportBody() throws -> Data {
        var body: [String: Any] = ["crash_contents": includeCrashContents,
                                   "app": ["version": appVersion ?? "unknown", "settings": Self.appSettings()]]
        if let report, let doc = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) { body["doctor"] = doc }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// Non-secret app preferences (no tokens, no keys); the server redacts again anyway.
    static func appSettings(_ d: UserDefaults = .standard) -> [String: String] {
        let progress = SetupProgress.load(d)
        return ["language": d.string(forKey: "jarvis.appLanguage") ?? "en",
                "onboarding_completed": String(d.bool(forKey: "jarvis.onboardingCompleted")),
                "setup_steps_done": progress.completed.map(\.rawValue).sorted().joined(separator: ","),
                "demo_seen": String(progress.demoSeen)]
    }

    func loadPreview(_ settings: ServerConnectionSettings, vi: Bool = false) async {
        guard !frozen else { return }
        supportBusy = true; defer { supportBusy = false }
        do {
            let data = try await api.performRequest(path: "/api/support/preview", method: "POST", body: try supportBody(), timeout: 60, settings: settings)
            preview = try JSONDecoder().decode(SupportPreview.self, from: data)
        } catch { note = vi ? "Chưa gom được thông tin hỗ trợ. BroBuddy đã chạy chưa?" : "Couldn't collect support info. Is BroBuddy running?" }
    }

    func copySummary(_ settings: ServerConnectionSettings, vi: Bool) async {
        if preview == nil { await loadPreview(settings, vi: vi) }
        guard let text = preview?.summary else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        note = vi ? "Đã chép thông tin hỗ trợ. Không có khóa hay mã nào." : "Support info copied. No keys or tokens in it."
    }

    func save(_ settings: ServerConnectionSettings, vi: Bool) async {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        panel.nameFieldStringValue = "BroBuddy-support-\(stamp).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        supportBusy = true; defer { supportBusy = false }
        do {
            let zip = try await api.performRequest(path: "/api/support/bundle", method: "POST", body: try supportBody(), timeout: 90, settings: settings)
            try zip.write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            note = vi ? "Đã lưu. BroBuddy không gửi tệp này đi đâu cả." : "Saved. BroBuddy never sends this file anywhere."
        } catch { note = vi ? "Chưa lưu được gói hỗ trợ." : "Couldn't save the support bundle." }
    }
}
#endif
