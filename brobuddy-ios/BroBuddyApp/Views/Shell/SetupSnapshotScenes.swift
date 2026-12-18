#if os(macOS) && DEBUG
import SwiftUI

/// Wave 3 surfaces for `--render-snapshots`: the try-before-setup demo, resumable setup with its
/// progress strip, Check my setup, and the support bundle preview. Never connects.
@MainActor
enum SetupSnapshotScenes {
    typealias Scene = (String, Bool, CGSize, () -> Void, AnyView)
    private static let wide = CGSize(width: 1100, height: 680)

    static func all() -> [Scene] {
        BuddySnapshotScenes.seedLocalAI()
        var scenes: [Scene] = []
        for dark in [false, true] {
            for vi in [false, true] {
                let tag = (vi ? "vi-" : "") + (dark ? "dark" : "light")
                let lang = { UserDefaults.standard.set(vi ? "vi" : "en", forKey: "jarvis.appLanguage") }
                // Demo: hello, the walkthrough before and after the click, an instant command, ready.
                for (name, stage, state) in [("hello", DemoStage.hello, BuddyDemoState()),
                                             ("walk", .walkthrough, BuddyDemoState(stage: .walkthrough)),
                                             ("walk-done", .walkthrough, BuddyDemoState(stage: .walkthrough, clickedTarget: true)),
                                             ("instant", .instant, BuddyDemoState(stage: .instant, ran: DemoCommand.all[0])),
                                             ("ready", .ready, BuddyDemoState(stage: .ready))] {
                    scenes.append(("wave3-demo-\(name)-\(tag)", dark, wide, { lang() },
                                   AnyView(BuddyDemoView(vi: vi, frozen: stage, seed: state) {})))
                }
                let language = LanguageManager(language: vi ? "vi" : "en", defaults: UserDefaults(suiteName: "buddy.snapshots.w3") ?? .standard)
                let made = SetupProgress(completed: [.language, .name], demoSeen: true)
                scenes.append(("wave3-setup-ai-hi-\(tag)", dark, CGSize(width: 1280, height: 1000), { lang() }, AnyView(
                    MacOnboardingView(settings: offline(dark), language: language, onComplete: {}, step: .ai, progress: made,
                                      sayHi: RouterTestResult(success: true, latencyMs: 1240, provider: "claude_cli",
                                                              reply: vi ? "Chào bạn mới, rất vui được gặp!" : "Hi new friend, so happy to meet you!")))))
                let perms: [String: String] = ["microphone": "Granted", "speech": "Granted", "notifications": "Granted",
                                               "accessibility": "Not granted", "screen": "Not granted", "calendar": "Not requested",
                                               "reminders": "Granted"]
                scenes.append(("wave3-setup-permissions-\(tag)", dark, CGSize(width: 1280, height: 800), { lang() }, AnyView(
                    MacOnboardingView(settings: offline(dark), language: language, onComplete: {}, step: .permissions,
                                      progress: SetupProgress(completed: [.language, .name, .ai], demoSeen: true, aiTestedProvider: "claude_cli"),
                                      permissionSeed: perms))))
                scenes.append(("wave3-setup-voice-\(tag)", dark, CGSize(width: 1280, height: 800), {
                    lang(); VoiceModelDownload.shared.snapshot(done: 184_000_000, total: 515_896_320, running: true)
                }, AnyView(MacOnboardingView(settings: offline(dark), language: language, onComplete: {}, step: .voice,
                                             progress: SetupProgress(completed: [.language, .name, .ai, .permissions], demoSeen: true,
                                                                     aiTestedProvider: "claude_cli")))))
                scenes.append(("wave3-doctor-\(tag)", dark, CGSize(width: 820, height: 480), { lang() }, AnyView(ZStack(alignment: .top) {
                    BuddySkyBackground()
                    SettingsCard(title: vi ? "Kiểm tra thiết lập" : "Check my setup", icon: "stethoscope") {
                        CheckMySetupCard(settings: offline(dark), vi: vi, model: doctor(mixed: true))
                    }
                    .padding(24)
                })))
                scenes.append(("wave3-support-\(tag)", dark, CGSize(width: 520, height: 600), { lang() },
                               AnyView(SupportPreviewSheet(settings: offline(dark), vi: vi, model: doctor(mixed: true)) {})))
            }
        }
        let en = LanguageManager(language: "en", defaults: UserDefaults(suiteName: "buddy.snapshots.w3") ?? .standard)
        let most = SetupProgress(completed: [.language, .name, .ai, .permissions, .voice], demoSeen: true, aiTestedProvider: "claude_cli")
        scenes.append(("wave3-setup-shortcuts-light", false, CGSize(width: 1280, height: 800), {
            UserDefaults.standard.set("en", forKey: "jarvis.appLanguage")
        }, AnyView(MacOnboardingView(settings: offline(false), language: en, onComplete: {}, step: .shortcuts, progress: most))))
        scenes.append(("wave3-setup-done-light", false, CGSize(width: 1280, height: 800), {
            VoiceModelDownload.shared.snapshot(done: 0, total: nil, running: false, installed: true)
        }, AnyView(MacOnboardingView(settings: offline(false), language: en, onComplete: {}, step: .done,
                                     progress: SetupProgress(completed: Set(SetupStep.allCases).subtracting([.done]), demoSeen: true,
                                                             aiTestedProvider: "claude_cli")))))
        scenes.append(("wave3-doctor-allgood-light", false, CGSize(width: 820, height: 1000), {
            UserDefaults.standard.set("en", forKey: "jarvis.appLanguage")
        }, AnyView(ZStack(alignment: .top) {
            BuddySkyBackground()
            SettingsCard(title: "Check my setup", icon: "stethoscope") {
                CheckMySetupCard(settings: offline(false), vi: false, model: doctor(mixed: false))
            }
            .padding(24)
        })))
        return scenes
    }

    private static func offline(_ dark: Bool) -> ServerConnectionSettings {
        ServerConnectionSettings(port: 9, appearance: dark ? "dark" : "light")
    }

    static func doctor(mixed: Bool) -> SetupDoctorModel {
        let m = SetupDoctorModel()
        m.frozen = true
        m.phase = .done
        let fix = { (a: String, en: String, vi: String) in DoctorFix(action: a, label: en, labelVi: vi) }
        var rows: [DoctorCheck] = [
            .make("server", "ok", ("BroBuddy server", "Máy chủ BroBuddy"), ("Running, version 2026.12.17.1151-1176342f.", "Đang chạy, phiên bản 2026.12.17.1151-1176342f.")),
            .make("loopback", "ok", ("Private to this Mac", "Chỉ trong máy này"), ("Only apps on this Mac can reach the server.", "Chỉ ứng dụng trên máy này kết nối được.")),
            .make("ai", "ok", ("AI brain answers", "Bộ não AI trả lời"), ("Claude Code said hi in 1240 ms.", "Claude Code chào lại sau 1240 ms.")),
            .make("screen_recording", "ok", ("Screen Recording", "Ghi màn hình"), ("Allowed.", "Đã cho phép.")),
            .make("accessibility", "ok", ("Accessibility", "Trợ năng"), ("Allowed.", "Đã cho phép.")),
            .make("input_monitoring", "ok", ("Input Monitoring", "Theo dõi đầu vào"), ("Allowed.", "Đã cho phép.")),
            .make("microphone", "ok", ("Microphone", "Micrô"), ("Allowed.", "Đã cho phép.")),
            .make("automation", "skip", ("Automation", "Tự động hóa"), ("macOS asks the first time BroBuddy controls an app.", "macOS sẽ hỏi lần đầu BroBuddy điều khiển một ứng dụng.")),
            .make("voice_model", "ok", ("Voice model", "Mô hình giọng nói"), ("Downloaded and checked.", "Đã tải và kiểm tra.")),
            .make("disk", "ok", ("Disk space", "Dung lượng ổ đĩa"), ("124.5 GB free.", "Còn trống 124,5 GB.")),
            .make("updates", "ok", ("Update channel", "Kênh cập nhật"), ("Reachable and signed. Latest: 2026.12.17.1151-1176342f.", "Kết nối được, có chữ ký. Mới nhất: 2026.12.17.1151-1176342f.")),
            .make("clock", "ok", ("Clock", "Đồng hồ"), ("On time.", "Đúng giờ.")),
            .make("keychain", "ok", ("Keychain", "Chuỗi khóa"), ("Reachable without asking.", "Truy cập được, không cần hỏi.")),
            .make("shortcuts", "ok", ("Shortcuts", "Phím tắt"), ("No clashes.", "Không trùng phím nào.")),
        ]
        if mixed {
            rows[3] = .make("screen_recording", "fail", ("Screen Recording", "Ghi màn hình"),
                            ("Off: turn it on so BroBuddy can see what you see.", "Đang tắt: bật lên để BroBuddy nhìn thấy màn hình."),
                            fix: fix("open_pane", "Open System Settings", "Mở Cài đặt hệ thống"))
            rows[8] = .make("voice_model", "warn", ("Voice model", "Mô hình giọng nói"),
                            ("Not downloaded yet (492 MB). Typing still works.", "Chưa tải (492 MB). Gõ chữ vẫn dùng được."),
                            fix: fix("download_voice", "Download voice model", "Tải mô hình giọng nói"))
            rows[13] = .make("shortcuts", "warn", ("Shortcuts", "Phím tắt"), ("Another app holds the keys for: “Ask about this”.", "Ứng dụng khác đang giữ phím của: “Hỏi về thứ này”."),
                             fix: fix("open_shortcuts", "Change shortcuts", "Đổi phím tắt"))
        }
        m.report = DoctorReport(overall: "ok", checks: []).merged(with: rows)
        m.preview = SupportPreview(files: [
            SupportFile(name: "README.txt", bytes: 402, about: "What this bundle is and what was removed", aboutVi: "Gói này là gì và đã bỏ những gì"),
            SupportFile(name: "crash-reports.txt", bytes: 96, about: "Names of crash reports only", aboutVi: "Chỉ tên các báo cáo lỗi"),
            SupportFile(name: "doctor.json", bytes: 4_810, about: "Check my setup results", aboutVi: "Kết quả Kiểm tra thiết lập"),
            SupportFile(name: "logs/app.log", bytes: 88_204, about: "Recent app log (last hour)", aboutVi: "Nhật ký ứng dụng gần đây (1 giờ)"),
            SupportFile(name: "logs/server.stderr.log", bytes: 201_377, about: "Server log (last 2000 lines)", aboutVi: "Nhật ký máy chủ (2000 dòng cuối)"),
            SupportFile(name: "settings.json", bytes: 1_920, about: "Settings, with keys, tokens and your name removed", aboutVi: "Cài đặt, đã bỏ khóa, mã và tên của bạn"),
            SupportFile(name: "versions.json", bytes: 280, about: "BroBuddy, macOS and Python versions", aboutVi: "Phiên bản BroBuddy, macOS và Python"),
        ], summary: "")
        return m
    }
}
#endif
