import AVFoundation
import Speech
#if os(macOS)
import EventKit
#endif
import UserNotifications
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class OnboardingPermissionService: ObservableObject {
    @Published private(set) var statuses: [String: String] = [:]
    #if os(macOS)
    private let events = EKEventStore()
    let server = PermissionCheckService()
    #endif

    /// The iPhone asks only for what it uses: voice input and approval alerts. Calendar, Reminders,
    /// Accessibility and Screen Recording belong to the Mac app (the phone has no calendar feature,
    /// and App Store 5.1.1 asks apps not to request access they do not need).
    /// English list for the (frozen) iPhone onboarding, wording unchanged; the Mac uses `list(vi:)`.
    static var permissions: [(id: String, title: String, reason: String)] { list(vi: false) }

    /// Names match what System Settings shows in that language; reasons are plain words.
    static func list(vi: Bool) -> [(id: String, title: String, reason: String)] {
        let t = { (en: String, vn: String) in vi ? vn : en }
        var list: [(id: String, title: String, reason: String)] = [
            ("microphone", t("Microphone", "Micrô"), t("Hear your spoken commands.", "Nghe lệnh bạn nói.")),
            ("speech", t("Speech Recognition", "Nhận dạng giọng nói"), t("Turn your speech into commands.", "Đổi lời bạn nói thành lệnh."))
        ]
        #if os(macOS)
        list.append(("accessibility", t("Accessibility", "Trợ năng"),
                     t("Lets BroBuddy click and type for you when you say yes.", "Cho BroBuddy bấm và gõ giúp bạn, khi bạn đồng ý.")))
        list.append(("screen", t("Screen Recording", "Ghi màn hình"),
                     t("Lets BroBuddy see your screen so it can point at the right button.",
                       "Cho BroBuddy nhìn màn hình để chỉ đúng nút cần bấm.")))
        #endif
        list.append(("notifications", t("Notifications", "Thông báo"),
                     t("Deliver approvals and important alerts.", "Hỏi bạn trước việc nhạy cảm và báo tin quan trọng.")))
        #if os(macOS)
        list.append(("calendar", t("Calendar", "Lịch"), t("Read your calendar to tell you what's coming up.", "Đọc lịch để báo bạn sắp có gì.")))
        list.append(("reminders", t("Reminders", "Lời nhắc"), t("Read and add your reminders.", "Đọc và thêm lời nhắc của bạn.")))
        #endif
        return list
    }

    /// What a raw status word (kept in English: `SetupProgress.granted` parses it) means for the UI.
    enum Access { case granted, off, notAsked, checking }

    static func access(_ raw: String?) -> Access {
        switch raw {
        case "Granted"?: return .granted
        case "Not granted"?: return .off
        case "Not requested"?: return .notAsked
        default: return .checking // nil, "Server unavailable"
        }
    }

    /// The status the user reads, in the app language.
    static func statusText(_ raw: String?, vi: Bool) -> String {
        switch access(raw) {
        case .granted: return vi ? "Đã cho phép" : "Allowed"
        case .off: return vi ? "Đang tắt" : "Turned off"
        case .notAsked: return vi ? "Chưa bật" : "Not on yet"
        case .checking: return raw == "Server unavailable" ? (vi ? "Đang khởi động…" : "Starting up…") : (vi ? "Đang kiểm tra…" : "Checking…")
        }
    }

    #if DEBUG
    /// Snapshots: fixed statuses, no system calls.
    func seed(_ statuses: [String: String]) { self.statuses = statuses }
    /// Offscreen iPhone snapshots: skip system permission calls (they crash the unbundled binary).
    static var frozen = false
    #endif

    func refresh(settings: ServerConnectionSettings) async {
        #if DEBUG
        if Self.frozen { return }
        #endif
        statuses["microphone"] = label(AVCaptureDevice.authorizationStatus(for: .audio))
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: statuses["speech"] = "Granted"
        case .notDetermined: statuses["speech"] = "Not requested"
        default: statuses["speech"] = "Not granted"
        }
        let notification = await UNUserNotificationCenter.current().notificationSettings()
        statuses["notifications"] = notification.authorizationStatus == .authorized || notification.authorizationStatus == .provisional ? "Granted" : notification.authorizationStatus == .notDetermined ? "Not requested" : "Not granted"
        #if os(macOS)
        for (id, type) in [("calendar", EKEntityType.event), ("reminders", EKEntityType.reminder)] {
            let status = EKEventStore.authorizationStatus(for: type)
            statuses[id] = status == .authorized || status.rawValue == 3 ? "Granted" : status == .notDetermined ? "Not requested" : "Not granted"
        }
        await server.refresh(settings: settings)
        statuses["accessibility"] = server.status?.accessibility.map { $0 ? "Granted" : "Not granted" } ?? "Server unavailable"
        statuses["screen"] = server.status?.screenRecording.map { $0 ? "Granted" : "Not granted" } ?? "Server unavailable"
        #endif
    }

    func grant(_ id: String, settings: ServerConnectionSettings) async {
        switch id {
        case "microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else { openSettings(id) }
        case "speech":
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
                }
            } else { openSettings(id) }
        case "notifications":
            let status = await UNUserNotificationCenter.current().notificationSettings()
            if status.authorizationStatus == .notDetermined {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            } else { openSettings(id) }
        #if os(macOS)
        case "calendar", "reminders":
            let type: EKEntityType = id == "calendar" ? .event : .reminder
            if EKEventStore.authorizationStatus(for: type) == .notDetermined {
                if #available(macOS 14, iOS 17, *) {
                    if type == .event { _ = try? await events.requestFullAccessToEvents() }
                    else { _ = try? await events.requestFullAccessToReminders() }
                } else { _ = try? await events.requestAccess(to: type) }
            } else { openSettings(id) }
        #endif
        default: openSettings(id)
        }
        await refresh(settings: settings)
    }

    private func label(_ status: AVAuthorizationStatus) -> String {
        status == .authorized ? "Granted" : status == .notDetermined ? "Not requested" : "Not granted"
    }

    private func openSettings(_ id: String) {
        #if os(macOS)
        let panes = ["microphone": "Privacy_Microphone", "speech": "Privacy_SpeechRecognition", "accessibility": "Privacy_Accessibility", "screen": "Privacy_ScreenCapture", "calendar": "Privacy_Calendars", "reminders": "Privacy_Reminders"]
        let target = id == "notifications" ? "x-apple.systempreferences:com.apple.Notifications-Settings.extension" : "x-apple.systempreferences:com.apple.preference.security?\(panes[id] ?? "Privacy")"
        if let url = URL(string: target) { NSWorkspace.shared.open(url) }
        #else
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #endif
    }
}
