import SwiftUI
import XCTest
@testable import BroBuddyApp

final class SecurityApprovalModalTests: XCTestCase {
    private let shell = SecurityApprovalRequest(
        requestId: "4f2a9c1e-0000", toolName: "execute_shell",
        toolArgsSummary: #"{"command":"ls ~\/.claude\/projects\/ 2>\/dev\/null | head -40"}"#,
        severity: .critical,
        reason: "Destructive or elevated shell command detected: 'ls ~/.claude/projects/ 2>/dev/null | head -40'",
        matchedRule: "destructive_shell")

    func testShellRequestReadsPlainly() {
        let c = ApprovalContent(shell)
        XCTAssertEqual(c.title, "BroBuddy wants to run a command")
        XCTAssertEqual(c.fields.map(\.value), ["ls ~/.claude/projects/ 2>/dev/null | head -40"])
        XCTAssertEqual(c.reason, "Destructive or elevated shell command detected.")
        XCTAssertEqual(c.rule, "destructive_shell")
    }

    func testReasonWithoutQuotedCommandIsKept() {
        XCTAssertEqual(ApprovalContent.cleanReason("Typing into a password field"), "Typing into a password field")
    }

    func testPrimaryArgumentComesFirst() {
        let r = SecurityApprovalRequest(requestId: "x", toolName: "write_file",
                                        toolArgsSummary: #"{"content":"hi","path":"/tmp/a"}"#, severity: .high, reason: "r")
        XCTAssertEqual(ApprovalContent(r).fields.map(\.label), ["path", "content"])
    }

    func testSecretEntryOpensOnlyWhenPolicyAsks() {
        XCTAssertFalse(shell.requiresMaskedInput)
        let typing = SecurityApprovalRequest(requestId: "y", toolName: "type_text", toolArgsSummary: "{}",
                                             severity: .critical, reason: "Typing a secret", requiresMaskedInput: true)
        XCTAssertTrue(typing.requiresMaskedInput)
    }

    #if os(macOS)
    /// BROBUDDY_RENDER_DIR=/some/dir swift test --filter SecurityApprovalModalTests writes PNGs for review.
    @MainActor
    func testRenderForReview() throws {
        guard let dir = ProcessInfo.processInfo.environment["BROBUDDY_RENDER_DIR"] else { throw XCTSkip("render only on request") }
        let typing = SecurityApprovalRequest(requestId: "y", toolName: "type_text", toolArgsSummary: #"{"field":"Password"}"#,
                                             severity: .critical, reason: "Typing into a password field requires your secret.",
                                             matchedRule: "credential_typing", requiresMaskedInput: true)
        for (name, req) in [("shell", shell), ("secret", typing)] {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = NSHostingView(rootView: SecurityApprovalModal(request: req) { _, _, _ in }.frame(width: 900, height: 640))
                view.frame = NSRect(x: 0, y: 0, width: 900, height: 640)
                view.appearance = NSAppearance(named: appearance)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }
    }
    #endif
}
