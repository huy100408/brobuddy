import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Shows the Terms of Service and Privacy Policy (Resources/terms.md) until the current
/// version is accepted, then shows `content`. Mirrors terms.js in the Windows HUD.
public struct TermsGate<Content: View>: View {
    @AppStorage("jarvis.termsAcceptedVersion") private var accepted = ""
    private let terms = TermsDocument.bundled
    private let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        if let terms, accepted != terms.version {
            TermsGateView(terms: terms) { accepted = terms.version }
        } else {
            content
        }
    }
}

struct TermsDocument {
    let version: String
    let lines: [String]

    static let bundled: TermsDocument? = {
        guard let url = Bundle.main.url(forResource: "terms", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: .newlines)
        guard let first = lines.first, first.hasPrefix("Version:") else { return nil }
        lines.removeFirst()
        return TermsDocument(version: first.dropFirst("Version:".count).trimmingCharacters(in: .whitespaces), lines: lines)
    }()
}

struct TermsGateView: View {
    let terms: TermsDocument
    let onAccept: () -> Void
    @State private var agreed = false
    @State private var aiSharing = false
    /// App Store rule 5.1.2(i): says who gets the data. The phone sends text only; screenshots belong to the Mac app.
    static let phoneConsentText = "I allow BroBuddy to send my messages, recent chat history and any text files I attach to third-party AI providers, through BroBuddy's cloud service, so they can write the replies (see sections 8 and 19). Web searches the assistant runs for me are sent to a search service."
    static var aiConsentText: String {
        #if os(iOS)
        return phoneConsentText
        #else
        return "I allow BroBuddy to send my messages, and screenshots when I ask about my screen, to third-party AI providers so they can write the replies."
        #endif
    }

    /// Vietnamese wording of the same two consents (the legal document itself is English only).
    static let agreeTextVI = "Tôi đã đọc và đồng ý với Điều khoản dịch vụ và Chính sách quyền riêng tư."
    static let phoneConsentTextVI = "Tôi cho phép BroBuddy gửi tin nhắn, lịch sử trò chuyện gần đây và các tệp văn bản tôi đính kèm tới các nhà cung cấp AI bên thứ ba, qua dịch vụ đám mây của BroBuddy, để họ viết câu trả lời (xem mục 8 và 19). Các lượt tìm kiếm web trợ lý chạy cho tôi được gửi tới một dịch vụ tìm kiếm."
    /// Both consents are required before the button is usable (and stays readable).
    private var ready: Bool { agreed && aiSharing }

    var body: some View {
        if PhoneLook.on { phoneBody } else { desktopBody }
    }

    private var vi: Bool { UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" }

    /// iPhone: BroBuddy asks, the terms sit in a porcelain card, two switches, one big button.
    /// The terms text and the consent wording stay in English: they are the legal document.
    private var phoneBody: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                BuddyMascot(pose: .normal, size: 56, animated: false, portrait: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vi ? "Trước khi bắt đầu" : "Before we start")
                        .font(Buddy.display(26)).foregroundStyle(Buddy.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(vi ? "Điều khoản và quyền riêng tư" : "Terms and privacy")
                        .font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.inkSoft)
                    Text((vi ? "Phiên bản " : "Version ") + terms.version).font(Buddy.text(12)).foregroundStyle(Buddy.inkFaint)
                }
                Spacer(minLength: 0)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if vi {
                        Label("Bản đầy đủ bằng tiếng Anh.", systemImage: "globe")
                            .font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.accentInk)
                    }
                    TermsTextView(lines: terms.lines)
                }
                .padding(16)
                .padding(.bottom, 24)
            }
            // Scroll cue: the last visible line fades out and a hint says there is more below.
            .mask(VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 64)
            })
            .buddySurface(radius: 22)
            Label(vi ? "Kéo để đọc tiếp" : "Scroll to read more", systemImage: "chevron.down")
                .font(Buddy.text(13, .bold)).foregroundStyle(Buddy.accentInk)
                .padding(.top, -4)
            VStack(spacing: 0) {
                consent($agreed, vi ? Self.agreeTextVI : "I have read and agree to the Terms of Service and Privacy Policy.", id: "termsAgree")
                Divider().overlay(Buddy.line)
                // App Store rule 5.1.2(i): explicit permission before personal data goes to third-party AI.
                consent($aiSharing, vi ? Self.phoneConsentTextVI : Self.phoneConsentText, id: "termsAiSharing")
            }
            .padding(.horizontal, 14)
            .buddySurface(radius: 22)
            PhoneButton(title: vi ? "Tôi đồng ý" : "I agree", action: onAccept)
                .disabled(!ready)
                .accessibilityIdentifier("termsContinue")
            Text(vi ? "Nếu không đồng ý, hãy đóng và xóa ứng dụng." : "If you do not agree, close and delete the app.")
                .font(Buddy.text(12.5)).foregroundStyle(Buddy.inkFaint)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(BuddySkyBackground())
        .fontDesign(.rounded)
    }

    private func consent(_ isOn: Binding<Bool>, _ text: String, id: String) -> some View {
        Toggle(isOn: isOn) {
            Text(text).font(Buddy.text(14)).foregroundStyle(Buddy.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .phoneToggle()
        .padding(.vertical, 10)
        .accessibilityIdentifier(id)
    }

    private var desktopBody: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("BEFORE YOU START")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .tracking(3.2)
                    .foregroundColor(BroBuddyTheme.cyanPrimary)
                Text("Terms of Service and Privacy Policy")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(BroBuddyTheme.textPrimary)
                    .multilineTextAlignment(.center)
                Text("Version \(terms.version)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(BroBuddyTheme.textPrimary.opacity(0.55))
            }
            .padding(.vertical, 20)

            ScrollView {
                TermsTextView(lines: terms.lines)
                .frame(maxWidth: 720, alignment: .leading)
                .padding(20)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity)
            }
            .background(BroBuddyTheme.backgroundElevated)
            .cornerRadius(14)

            Toggle(isOn: $agreed) {
                Text("I have read and agree to the Terms of Service and Privacy Policy.")
                    .font(.system(size: 14))
                    .foregroundColor(BroBuddyTheme.textPrimary)
            }
            #if os(macOS)
            .toggleStyle(.checkbox)
            #endif
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.top, 16)
            .accessibilityIdentifier("termsAgree")

            // App Store rule 5.1.2(i): explicit permission before personal data goes to third-party AI.
            Toggle(isOn: $aiSharing) {
                Text(Self.aiConsentText)
                    .font(.system(size: 14))
                    .foregroundColor(BroBuddyTheme.textPrimary)
            }
            #if os(macOS)
            .toggleStyle(.checkbox)
            #endif
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.top, 8)
            .accessibilityIdentifier("termsAiSharing")

            HStack(spacing: 12) {
                #if os(macOS)
                Button("Decline and Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .foregroundColor(BroBuddyTheme.textPrimary.opacity(0.7))
                    .frame(height: 52)
                    .padding(.horizontal, 16)
                #endif
                Button(action: onAccept) {
                    Text("I AGREE")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .tracking(3)
                        .foregroundColor(ready ? BroBuddyTheme.backgroundDeep : BroBuddyTheme.textPrimary.opacity(0.92))
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(ready ? BroBuddyTheme.cyanPrimary : BroBuddyTheme.backgroundElevated)
                        .cornerRadius(14)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("termsContinue")
                .disabled(!ready)
            }
            .frame(maxWidth: 720)
            .padding(.vertical, 16)

            #if !os(macOS)
            Text("If you do not agree, close and delete the app.")
                .font(.system(size: 12))
                .foregroundColor(BroBuddyTheme.textPrimary.opacity(0.55))
                .padding(.bottom, 8)
            #endif
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BroBuddyTheme.backgroundDeep.ignoresSafeArea())
    }
}

/// The terms as formatted text: headings, bullets, paragraphs, inline links.
struct TermsTextView: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                row(line)
            }
        }
    }

    @ViewBuilder fileprivate func row(_ line: String) -> some View {
        if line.hasPrefix("# ") {
            styled(String(line.dropFirst(2))).font(.system(size: 20, weight: .bold))
        } else if line.hasPrefix("## ") {
            styled(String(line.dropFirst(3))).font(.system(size: 16, weight: .semibold)).padding(.top, 10)
        } else if line.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundColor(PhoneLook.on ? Buddy.accent : BroBuddyTheme.cyanPrimary)
                styled(String(line.dropFirst(2))).font(.system(size: 14))
            }
        } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
            styled(line).font(.system(size: 14))
        }
    }

    fileprivate func styled(_ text: String) -> Text {
        let attr = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        return Text(attr).foregroundColor(PhoneLook.on ? Buddy.ink : BroBuddyTheme.textPrimary)
    }
}

/// Read-only Terms of Service and Privacy Policy. App Store 5.1.1(i): the privacy policy has to stay
/// reachable inside the app after the first-launch gate has been accepted.
struct TermsReaderView: View {
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Terms of Service and Privacy Policy")
                        .font(.headline)
                        .foregroundColor(BroBuddyTheme.textPrimary)
                    if let terms = TermsDocument.bundled {
                        Text("Version \(terms.version)")
                            .font(.caption)
                            .foregroundColor(BroBuddyTheme.textPrimary.opacity(0.6))
                    }
                }
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .tint(PhoneLook.on ? Buddy.accentStrong : nil)
                    .accessibilityIdentifier("termsReaderDone")
            }
            .padding(16)
            Divider()
            ScrollView {
                if let terms = TermsDocument.bundled {
                    VStack(alignment: .leading, spacing: 16) {
                        TermsTextView(lines: terms.lines)
                        Text("Open-source notices")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(BroBuddyTheme.textPrimary)
                        Text("Speech recognition on this device uses whisper.cpp (MIT License, © The ggml authors) and the Whisper model by OpenAI (MIT License, © 2022 OpenAI).")
                            .font(.system(size: 14))
                            .foregroundColor(BroBuddyTheme.textPrimary)
                    }
                    .padding(20)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                } else {
                    Text("The terms could not be loaded. Please reinstall BroBuddy.")
                        .padding(20)
                }
            }
        }
        .background((PhoneLook.on ? Buddy.canvasBottom : BroBuddyTheme.backgroundDeep).ignoresSafeArea())
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
    }
}

/// A button that opens `TermsReaderView` in a sheet.
struct TermsReaderButton<Label: View>: View {
    @State private var show = false
    private let label: Label

    init(@ViewBuilder label: () -> Label) { self.label = label() }

    var body: some View {
        Button { show = true } label: { label }
            .sheet(isPresented: $show) { TermsReaderView { show = false } }
    }
}
