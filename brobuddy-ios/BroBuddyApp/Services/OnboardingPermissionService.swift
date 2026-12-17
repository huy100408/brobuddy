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
    static let permissions: [(id: String, title: String, reason: String)] = {
        var list: [(id: String, title: String, reason: String)] = [
            ("microphone", "Microphone", "Hear your spoken commands."),
            ("speech", "Speech Recognition", "Turn your speech into commands.")
        ]
        #if os(macOS)
        list.append(("accessibility", "Accessibility", "Let the computer server click and type for you."))
        list.append(("screen", "Screen Recording", "Let the computer server see your screen."))
        #endif
        list.append(("notifications", "Notifications", "Deliver approvals and important alerts."))
        #if os(macOS)
        list.append(("calendar", "Calendar", "Read your calendar for briefings."))
        list.append(("reminders", "Reminders", "Read and manage your reminders."))
        #endif
        return list
    }()

    func refresh(settings: ServerConnectionSettings) async {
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
