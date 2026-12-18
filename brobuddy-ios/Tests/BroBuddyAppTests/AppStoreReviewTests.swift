import XCTest
import Foundation
@testable import BroBuddyApp

/// Guards for the App Store review audit: no plan/payment wording on the iPhone, an iPhone-only
/// Info.plist without unused permission strings, and the iPhone terms staying in step with the shared ones.
final class AppStoreReviewTests: XCTestCase {
    /// brobuddy-ios/, found from this file's path.
    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    private func plist(_ relative: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(relative))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    // MARK: - 3.1.1: the phone never shows an upgrade or plan

    func testLimitMessagesNeverMentionUpgradesOrPlans() {
        let cases: [(String, String)] = [
            ("Free plan used 5/5 today. Try again tomorrow or upgrade to Pro.", "You've used today's free messages. Try again tomorrow."),
            ("Free plan used 30/30 this month. Upgrade to Pro.", "You've used this month's free messages. Try again next month."),
            ("Family monthly pool reached (3000/3000).", "Family monthly pool reached (3000/3000)."),
            ("Sign in with Google first.", "Sign in first."),
            ("Too many requests. Try again in a few minutes.", "Too many requests. Try again in a few minutes."),
            ("This account is suspended. Reason: abuse", "This account is suspended. Reason: abuse")
        ]
        for (server, shown) in cases {
            XCTAssertEqual(CloudChatService.userFacingMessage(server), shown, server)
        }
        XCTAssertNil(CloudChatService.userFacingMessage(nil))
        XCTAssertNil(CloudChatService.userFacingMessage("  "))
        let steering = try! NSRegularExpression(pattern: #"\b(upgrade|pro|plan|premium|subscribe|pay)\b"#, options: .caseInsensitive)
        for (server, _) in cases {
            let shown = CloudChatService.userFacingMessage(server) ?? ""
            XCTAssertNil(steering.firstMatch(in: shown, range: NSRange(shown.startIndex..., in: shown)), shown)
        }
    }

    func testProviderWordIsNotTreatedAsPlanWording() {
        XCTAssertEqual(CloudChatService.userFacingMessage("AI provider unavailable. Try again."),
                       "AI provider unavailable. Try again.")
    }

    // MARK: - iPhone terms

    // The desktop terms are now local-only and versioned on their own; the iPhone keeps its cloud terms.
    func testIPhoneTermsKeepTheSharedSectionsWithTheirOwnVersion() throws {
        let shared = try read("BroBuddyApp/Resources/terms.md")
        let phone = try read("iOSOnly/terms.md")
        XCTAssertTrue(phone.hasPrefix("Version: "), "iOSOnly/terms.md must start with its own Version line")
        let numbered: (String) -> [String] = { text in
            text.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
                .map { String($0.dropFirst(3).prefix(while: { $0 != " " })) }
        }
        XCTAssertEqual(numbered(shared), numbered(phone), "section numbering drifted")
    }

    func testIPhoneTermsHaveNoPlanPricesBankTransfersOrOtherPlatforms() throws {
        let phone = try read("iOSOnly/terms.md")
            // The support link's address still carries the old repository name; only the visible text counts.
            .replacingOccurrences(of: #"\]\([^)]*\)"#, with: "]", options: .regularExpression)
        for banned in ["300.000", "Pro & Family", "payment details shown", "Windows", "Microsoft", "momo", "VietQR", "Jarvis", "J.A.R.V.I.S"] {
            XCTAssertFalse(phone.localizedCaseInsensitiveContains(banned), "iPhone terms still mention \(banned)")
        }
        XCTAssertTrue(phone.contains("The iPhone app does not sell anything"))
        // App Store 2.5.19: nothing about money, plans or family/referral features in the iPhone terms.
        for word in ["bank", "transfer", "payment", "billing", "invoice", "wallet", "withdraw", "subscription",
                     "upgrade", "reward", "family", "referral", "invite", "admin", "napas", "chuyển khoản", "thanh toán"] {
            XCTAssertFalse(phone.localizedCaseInsensitiveContains(word), "iPhone terms still mention \(word)")
        }
        for pattern in [#"\bplans?\b"#, #"\bpro\b"#, #"\bpay(s|ing)?\b"#, #"\bmoney\b"#] {
            XCTAssertNil(phone.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
                         "iPhone terms still match \(pattern)")
        }
    }

    // MARK: - Info.plist

    func testInfoPlistIsIPhoneOnlyWithoutUnusedPermissionStrings() throws {
        let info = try plist("BroBuddyApp/Info.plist")
        XCTAssertNil(info["UIDeviceFamily"], "device family comes from TARGETED_DEVICE_FAMILY = 1")
        XCTAssertNil(info["UISupportedInterfaceOrientations~ipad"])
        for key in ["NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription",
                    "NSRemindersUsageDescription", "NSRemindersFullAccessUsageDescription"] {
            XCTAssertNil(info[key], "\(key): the iPhone has no calendar or reminders feature")
        }
        for key in ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription",
                    "NSCameraUsageDescription", "NSLocalNetworkUsageDescription"] {
            let text = try XCTUnwrap(info[key] as? String, key)
            XCTAssertGreaterThan(text.split(separator: " ").count, 12, "\(key) should explain the use")
            XCTAssertFalse(text.localizedCaseInsensitiveContains("jarvis"), key)
        }
        XCTAssertEqual(info["ITSAppUsesNonExemptEncryption"] as? Bool, false)
        XCTAssertNil((info["NSAppTransportSecurity"] as? [String: Any])?["NSAllowsArbitraryLoads"])
    }

    func testProjectIsIPhoneOnlyAndKeepsPaymentResourcesOut() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("TARGETED_DEVICE_FAMILY: \"1\""))
        XCTAssertTrue(yml.contains("Resources/momo_vietqr.jpg"))
        XCTAssertTrue(yml.contains("- Resources/terms.md"), "the iPhone must ship iOSOnly/terms.md, not the shared terms")
    }

    func testPrivacyManifestDeclaresTheAPIsTheAppUses() throws {
        let manifest = try plist("BroBuddyApp/PrivacyInfo.xcprivacy")
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        let types = (manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []).compactMap { $0["NSPrivacyAccessedAPIType"] as? String }
        XCTAssertTrue(types.contains("NSPrivacyAccessedAPICategoryUserDefaults"))
        XCTAssertTrue(types.contains("NSPrivacyAccessedAPICategoryFileTimestamp"))
        XCTAssertTrue(types.contains("NSPrivacyAccessedAPICategorySystemBootTime"))
    }

    // MARK: - 1.0.1 audit: no dead or desktop-only controls on the iPhone

    /// Drops every `#if os(macOS)` ... `#endif` / `#else` region (one level, as these files use it).
    private func iOSVisible(_ source: String) -> String {
        var out: [Substring] = [], mac = false, depth = 0
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if mac {
                if t.hasPrefix("#if") { depth += 1 }
                else if t.hasPrefix("#endif") { if depth == 0 { mac = false } else { depth -= 1 } }
                else if t.hasPrefix("#else"), depth == 0 { mac = false }
                continue
            }
            if t == "#if os(macOS)" { mac = true; depth = 0; continue }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    func testIPhoneSettingsHaveNoRetiredAutonomyTogglesOrSudoPassword() throws {
        let provider = try read("BroBuddyApp/Views/Settings/ProviderSettingsSection.swift")
        XCTAssertFalse(provider.contains("Safe Turbo Mode"), "turbo_mode is retired; the server ignores it")
        XCTAssertFalse(provider.contains("Bypass Approvals"), "auto_approve is retired; the server ignores it")
        for file in ["BroBuddyApp/Views/Settings/ProviderSettingsSection.swift", "BroBuddyApp/Views/SettingsView.swift"] {
            XCTAssertFalse(iOSVisible(try read(file)).contains("Mac Administrator Password"),
                           "\(file): the sudo password is desktop-only (a paired phone gets 403)")
        }
    }

    func testIPhoneAccountShowsNoPlanBadge() throws {
        XCTAssertFalse(try read("BroBuddyApp/Views/AccountViews.swift").contains("Text(\"FREE"))
    }

    func testInfoPlistVersionFollowsTheProject() throws {
        let info = try plist("BroBuddyApp/Info.plist")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "$(MARKETING_VERSION)")
        XCTAssertEqual(info["CFBundleVersion"] as? String, "$(CURRENT_PROJECT_VERSION)")
    }

    // MARK: - BroBuddy wording in the chat feed (Mac and iPhone)

    func testChatFeedSpeaksBroBuddyNotTheOldHUD() throws {
        XCTAssertEqual(AgentWebSocketClient.resolvedText("deny", vi: false), "Declined.")
        XCTAssertEqual(AgentWebSocketClient.resolvedText("approve", vi: true), "Đã đồng ý.")
        let client = try read("BroBuddyApp/Services/AgentWebSocketClient.swift")
        for old in ["neural", "OPERATOR COMMAND", "VOICE SYNTHESIS", "GATEKEEPER", "EXECUTION FAULT", "ABORT SIGNAL",
                    "HITL DECISION", "BROBUDDY REASONING", "ONLINE //"] {
            XCTAssertFalse(client.contains(old), "chat feed still says \(old)")
        }
        XCTAssertFalse(PhoneLook.on, "the Mac keeps its own layouts unless a snapshot asks for the iPhone ones")
    }
}
