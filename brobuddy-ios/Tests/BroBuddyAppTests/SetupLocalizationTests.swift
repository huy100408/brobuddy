#if os(macOS)
import XCTest
@testable import BroBuddyApp

/// Setup, AI picker, demo, Check my setup and support bundle: nothing English may leak into
/// Vietnamese mode, and numbers follow the app language.
@MainActor
final class SetupLocalizationTests: XCTestCase {
    /// Proper nouns and tokens that read the same in both languages.
    private static let sameInBoth = ["Claude Code", "Claude", "Codex", "ChatGPT", "Ollama", "LM Studio", "BroBuddy",
                                     "Terminal", "Anthropic", "OpenAI", "Gemini", "OpenRouter", "Keychain", "Finder",
                                     "macOS", "Mac", "AI", "API", "SHA-256", "zip", "KB", "MB", "GB", "ms", "byte"]

    /// Letters left after dropping proper nouns, `code`, interpolations, URLs and digits.
    private static func words(_ s: String) -> String {
        var t = s
        for pattern in ["`[^`]*`", #"\\\([^)]*\)"#, #"[a-z0-9.-]+\.(ai|com|example)(/[^\s]*)?"#] {
            t = t.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        for noun in sameInBoth.sorted(by: { $0.count > $1.count }) { t = t.replacingOccurrences(of: noun, with: " ") }
        return t.filter(\.isLetter)
    }

    private func assertTranslated(_ en: String, _ vi: String, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        if en == vi && !Self.words(en).isEmpty {
            XCTFail("\(context): Vietnamese equals English: \(en)", file: file, line: line)
        }
    }

    // MARK: Models

    func testPermissionNamesReasonsAndStatusesAreTranslated() {
        let en = OnboardingPermissionService.list(vi: false), vi = OnboardingPermissionService.list(vi: true)
        XCTAssertEqual(en.map(\.id), vi.map(\.id))
        for (e, v) in zip(en, vi) {
            assertTranslated(e.title, v.title, "permission \(e.id)")
            assertTranslated(e.reason, v.reason, "reason \(e.id)")
        }
        XCTAssertFalse(en.contains { $0.reason.lowercased().contains("computer server") }, "plain words, no jargon")
        for raw in ["Granted", "Not granted", "Not requested", "Server unavailable", nil] as [String?] {
            assertTranslated(OnboardingPermissionService.statusText(raw, vi: false),
                             OnboardingPermissionService.statusText(raw, vi: true), "status \(raw ?? "nil")")
        }
        XCTAssertEqual(OnboardingPermissionService.access("Not granted"), .off)
        XCTAssertEqual(OnboardingPermissionService.access("Not requested"), .notAsked)
        XCTAssertEqual(OnboardingPermissionService.access("Server unavailable"), .checking)
    }

    func testProviderHintsProblemsAndReasonsAreTranslated() {
        let statuses = ["not_signed_in", "not_installed", "not_running", "no_models", "no_model", "needs_key", "needs_url",
                        "bad_key", "rate_limited", "timeout", "empty_reply", "unsafe_cli", "cancelled", "failed", "weird"]
        for kind in AIProviderKind.allCases.map(\.rawValue) + ["future_kind"] {
            assertTranslated(ProviderCopy.reason(kind: kind, vi: false), ProviderCopy.reason(kind: kind, vi: true), "reason \(kind)")
            for code in statuses {
                let en = ProviderCopy.hint(kind: kind, status: code, vi: false)
                let vi = ProviderCopy.hint(kind: kind, status: code, vi: true)
                XCTAssertEqual(en == nil, vi == nil, "\(kind)/\(code)")
                if let en, let vi { assertTranslated(en, vi, "hint \(kind)/\(code)") }
                assertTranslated(ProviderCopy.problem(code: code, kind: kind, vi: false),
                                 ProviderCopy.problem(code: code, kind: kind, vi: true), "problem \(kind)/\(code)")
            }
        }
        // The exact leak from the review, and the button it names exists in both languages.
        XCTAssertEqual(ProviderCopy.hint(kind: "codex_cli", status: "not_signed_in", vi: true),
                       "Mở Terminal, chạy `codex login` một lần, rồi bấm Kiểm tra lại.")
        // A server's English `fix` never shows in Vietnamese.
        let r = RouterTestResult(success: false, provider: "lmstudio", errorCode: "not_running",
                                 error: "LM Studio isn't running.", fix: "Open LM Studio and turn on the Local Server.")
        let vi = ProviderCopy.failure(r, kind: "lmstudio", vi: true)
        XCTAssertEqual(vi.problem, "LM Studio chưa chạy.")
        XCTAssertFalse(vi.fix?.contains("Open") ?? false)
        let old = RouterTestResult(success: false, error: "Đã có lỗi", fix: "English fix from an old server")
        XCTAssertNil(ProviderCopy.failure(old, kind: "x", vi: true).fix)
        XCTAssertEqual(ProviderCopy.name("openai_compatible", vi: true), "Máy chủ khác")
    }

    func testUsesLineIsPlainWords() {
        XCTAssertEqual(ProviderCopy.uses(RouterTier.allCases, vi: true), "Dùng cho mọi việc")
        XCTAssertEqual(ProviderCopy.uses(RouterTier.allCases, vi: false), "Used for everything")
        XCTAssertEqual(ProviderCopy.uses([.light], vi: true), "Dùng cho câu hỏi nhanh")
        XCTAssertFalse(ProviderCopy.uses([.normal, .hard, .veryHardFrontend], vi: true).contains("giao diện"))
    }

    func testOnlyOneProviderLooksSelected() {
        let tiers = ["light": RouterTierPublic(provider: "ollama"), "normal": RouterTierPublic(provider: "claude_cli"),
                     "hard": RouterTierPublic(provider: "claude_cli"), "very_hard_frontend": RouterTierPublic(provider: "claude_cli")]
        let router = RouterPublic(enabled: true, tiers: tiers,
                                  providers: [AIProviderStatus(kind: "ollama"), AIProviderStatus(kind: "claude_cli")])
        XCTAssertEqual(AIProviderPicker.primary(router), "claude_cli")
        XCTAssertNil(AIProviderPicker.primary(RouterPublic()))
    }

    func testStepsAndLocalDoctorRowsAreTranslated() {
        for step in SetupStep.allCases { assertTranslated(step.title(vi: false), step.title(vi: true), "step \(step)") }
        let rows = [LocalDoctor.microphone(.authorized), LocalDoctor.microphone(.notDetermined), LocalDoctor.microphone(.denied),
                    LocalDoctor.automation(noErr), LocalDoctor.automation(nil), LocalDoctor.serverDown(),
                    LocalDoctor.shortcuts(bindings: [:], unavailable: [])]
        for row in rows {
            assertTranslated(row.title, row.titleVi, "doctor \(row.id)")
            assertTranslated(row.detail, row.detailVi, "doctor \(row.id)")
            if let fix = row.fix { assertTranslated(fix.label, fix.labelVi, "fix \(row.id)") }
        }
    }

    func testNumbersFollowTheAppLanguageNotTheMac() {
        XCTAssertEqual(Phase4.number(1.24, digits: 1, vi: true), "1,2")
        XCTAssertEqual(Phase4.number(1.24, digits: 1, vi: false), "1.2")
        XCTAssertEqual(Phase4.bytes(4_810, vi: true), "4,8 KB")
        XCTAssertEqual(Phase4.bytes(4_810, vi: false), "4.8 KB")
        XCTAssertEqual(Phase4.bytes(201_377, vi: true), "201 KB")
        XCTAssertEqual(Phase4.bytes(96, vi: false), "96 bytes")
        XCTAssertEqual(Phase4.bytes(184_000_000, vi: true, binary: true), "175 MB")
    }

    // MARK: Source scan: every EN/VI pair on these screens really differs

    private static let screens = ["Views/MacOnboardingView.swift", "Views/BuddyDemoView.swift", "Views/Settings/AIProviderPicker.swift",
                                  "Views/Settings/CheckMySetupView.swift", "Services/SetupDoctor.swift",
                                  "Services/OnboardingPermissionService.swift", "Services/SetupJourney.swift"]

    func testEveryPairOnSetupScreensIsTranslatedAndNoBareEnglishText() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("BroBuddyApp")
        let lit = #""((?:[^"\\\n]|\\.)*)""#
        let pair = try NSRegularExpression(pattern: #"(?:\bt|Phase4\.tr)\(\s*(?:vi,\s*)?"# + lit + #"\s*,\s*"# + lit + #"\s*\)"#)
        let ternary = try NSRegularExpression(pattern: #"\bvi \? "# + lit + #" : "# + lit)
        let bare = try NSRegularExpression(pattern: #"\b(?:Text|Button|Label)\("# + lit)
        var pairs = 0
        for path in Self.screens {
            let source = try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
            let ns = source as NSString
            for regex in [pair, ternary] {
                for m in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                    let a = ns.substring(with: m.range(at: 1)), b = ns.substring(with: m.range(at: 2))
                    let (en, vi) = regex === ternary ? (b, a) : (a, b)
                    pairs += 1
                    assertTranslated(en, vi, path)
                }
            }
            for m in bare.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                let text = ns.substring(with: m.range(at: 1))
                XCTAssertTrue(Self.words(text).isEmpty, "\(path): untranslated literal \(text)")
            }
        }
        XCTAssertGreaterThan(pairs, 150, "the scan should see the screens' strings")
    }

    /// One Vietnamese spelling across the app: the modern tone placement (Hủy, Xóa, Tùy, hòa),
    /// never the old one (Huỷ, Xoá, Tuỳ, hoà). "quý"/"quỷ" are fine: there the u belongs to "qu".
    func testVietnameseUsesModernTonePlacementEverywhere() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("BroBuddyApp")
        let old = try NSRegularExpression(pattern: #"(?<![qQ])[uU][ỳýỷỹỵ](?!\w)|[oO][àáảãạèéẻẽẹ](?!\w)"#)
        let count = { (s: String) in old.numberOfMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) }
        XCTAssertEqual(count("Huỷ Xoá tuỳ hoà khoẻ"), 5)
        XCTAssertEqual(count("Hủy Xóa tùy hòa khỏe quý quỷ hoàn toán khoảng thuyền"), 0)
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertGreaterThan(files.count, 50)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let ns = source as NSString
            for m in old.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                let line = ns.substring(to: m.range.location).components(separatedBy: "\n").count
                XCTFail("\(file.lastPathComponent):\(line): old-style spelling “\(ns.substring(with: m.range))”")
            }
        }
    }
}
#endif
