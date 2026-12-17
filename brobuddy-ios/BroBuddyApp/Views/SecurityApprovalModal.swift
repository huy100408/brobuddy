import SwiftUI

/// Human-in-the-Loop approval sheet. Every sensitive action pauses here until the user
/// approves, denies, or (when a password/key/code is needed) types it through the masked
/// channel, which goes straight to the actuator and never into the model's history.
public struct SecurityApprovalModal: View {
    public let request: SecurityApprovalRequest
    public let onSubmitDecision: (SecurityApprovalDecision, String?, String) -> Void

    @State private var secretInput = ""
    @State private var userNote = ""
    @State private var revealSecret = false
    @State private var showSecretEntry: Bool
    @State private var showDetails = false
    @State private var snapshotCGImage: CGImage?
    /// When this request appeared. Approvals are ignored for a moment so a held or
    /// repeated ⌘↩ from the previous request cannot approve one the user has not read.
    @State private var shownAt = Date()
    private static let approveGrace: TimeInterval = 0.6

    private let decoder = ScreenFrameDecoder()

    public init(
        request: SecurityApprovalRequest,
        onSubmitDecision: @escaping (SecurityApprovalDecision, String?, String) -> Void
    ) {
        self.request = request
        self.onSubmitDecision = onSubmitDecision
        _showSecretEntry = State(initialValue: request.requiresMaskedInput)
    }

    private var tint: Color { BroBuddyTheme.colorForSeverity(request.severity) }
    private var content: ApprovalContent { ApprovalContent(request) }

    // Desktop wears the BroBuddy porcelain look; the iPhone keeps its existing style.
    #if os(macOS)
    private var scrim: Color { Buddy.scrim }
    private var cardFill: Color { Buddy.surface }
    private var cardStroke: Color { Buddy.accent.opacity(0.55) }
    private var insetFill: Color { Buddy.surfaceSoft }
    private var approveFill: Color { Buddy.accentStrong }
    private var approveText: Color { .white }
    private let cardRadius: CGFloat = 26
    #else
    private var scrim: Color { Color.black.opacity(0.55) }
    private var cardFill: Color { BroBuddyTheme.backgroundPanel }
    private var cardStroke: Color { BroBuddyTheme.border }
    private var insetFill: Color { BroBuddyTheme.backgroundDeep }
    // Every theme accent is bright, so near-black text stays readable in light and dark.
    private var approveFill: Color { BroBuddyTheme.cyanPrimary }
    private var approveText: Color { Color.black.opacity(0.85) }
    private let cardRadius: CGFloat = 20
    #endif

    public var body: some View {
        ZStack {
            scrim
                .ignoresSafeArea()
                .accessibilityHidden(true)

            GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    actionBlock
                    reasonBlock
                    if let snapshotCGImage { snapshot(snapshotCGImage) }
                    secretSection
                    detailsSection
                    noteField
                    buttons
                }
                .padding(22)
                .frame(maxWidth: 560)
                .background(
                    // Shadow on the card shape only, so it does not bleed through translucent children.
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .fill(cardFill)
                        .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
                )
                .overlay(RoundedRectangle(cornerRadius: cardRadius, style: .continuous).stroke(cardStroke, lineWidth: 1))
                .padding(.horizontal, 16)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
                #if os(macOS)
                // Vertically centred while it fits; scrolls when it does not.
                .frame(minHeight: geo.size.height)
                #endif
            }
            }
        }
        .accessibilityAddTraits(.isModal)
        .task {
            if let b64 = request.screenSnapshotBase64 {
                snapshotCGImage = await decoder.decodeBase64Image(b64)
            }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            #if os(macOS)
            BuddyMascot(pose: .working, size: 58, animated: false)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(tint))
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                        .offset(x: 4, y: 2)
                }
                .accessibilityHidden(true)
            #else
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            #endif

            VStack(alignment: .leading, spacing: 5) {
                Text(content.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(BroBuddyTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(request.severity.rawValue.capitalized)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.15), in: Capsule())
                    Text("Paused until you decide")
                        .font(.system(size: 12))
                        .foregroundStyle(BroBuddyTheme.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var actionBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(content.fields, id: \.label) { field in
                VStack(alignment: .leading, spacing: 4) {
                    if content.fields.count > 1 || field.label != "command" {
                        Text(field.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(BroBuddyTheme.textSecondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(field.value)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(BroBuddyTheme.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: field.value.count < 200, vertical: true)
                            .padding(.vertical, 1)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(insetFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BroBuddyTheme.border.opacity(0.7), lineWidth: 1))
    }

    private var reasonBlock: some View {
        Label {
            Text(content.reason)
                .font(.system(size: 13))
                .foregroundStyle(BroBuddyTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle").foregroundStyle(BroBuddyTheme.textSecondary)
        }
    }

    private func snapshot(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1.0, orientation: .up)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxHeight: 170)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tint.opacity(0.5), lineWidth: 1))
            .accessibilityLabel("Screen area this action targets")
    }

    @ViewBuilder
    private var secretSection: some View {
        if showSecretEntry {
            VStack(alignment: .leading, spacing: 10) {
                Label("Enter it here instead of telling BroBuddy. It goes straight to the action and is never saved in chat history.", systemImage: "lock.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(BroBuddyTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Group {
                        if revealSecret {
                            TextField("Password, API key or code", text: $secretInput)
                        } else {
                            SecureField("Password, API key or code", text: $secretInput)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, design: .monospaced))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(submitSecret)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(BroBuddyTheme.backgroundDeep, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(BroBuddyTheme.border, lineWidth: 1))

                    Button { revealSecret.toggle() } label: {
                        Image(systemName: revealSecret ? "eye.slash" : "eye")
                            .frame(width: 38, height: 38)
                            .background(BroBuddyTheme.backgroundElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(BroBuddyTheme.textSecondary)
                    .accessibilityLabel(revealSecret ? "Hide secret" : "Show secret")
                }

                Button(action: submitSecret) {
                    HStack(spacing: 8) {
                        Label("Send secret and approve", systemImage: "key.fill")
                        #if os(macOS)
                        Text("⌘↩").font(.system(size: 11)).opacity(0.6)
                        #endif
                    }
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(BroBuddyTheme.onAccent)
                        .background(BroBuddyTheme.emeraldReady.opacity(secretInput.isEmpty ? 0.35 : 1),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(secretInput.isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(14)
            .background(BroBuddyTheme.emeraldReady.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BroBuddyTheme.emeraldReady.opacity(0.35), lineWidth: 1))
        } else {
            Button { withAnimation(.easeOut(duration: 0.15)) { showSecretEntry = true } } label: {
                Label("Needs a password or code? Enter it securely", systemImage: "lock")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(BroBuddyTheme.textSecondary)
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { showDetails.toggle() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showDetails ? 90 : 0))
                    Text("Details")
                }
                .font(.system(size: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(BroBuddyTheme.textSecondary)
            .accessibilityValue(showDetails ? "Expanded" : "Collapsed")

            if showDetails {
                VStack(alignment: .leading, spacing: 6) {
                    detailRow("Tool", request.toolName)
                    detailRow("Rule", content.rule)
                    detailRow("Request", String(request.requestId.prefix(8)))
                }
                .padding(.leading, 14)
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(BroBuddyTheme.textSecondary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(BroBuddyTheme.textPrimary)
                .textSelection(.enabled)
        }
    }

    private var noteField: some View {
        TextField("Add a note for the audit log (optional)", text: $userNote)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(BroBuddyTheme.backgroundElevated.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: deny) {
                actionLabel("Deny", shortcut: "esc")
                    .foregroundStyle(BroBuddyTheme.crimsonAlert)
                    .background(BroBuddyTheme.crimsonAlert.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(BroBuddyTheme.crimsonAlert.opacity(0.45), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)

            if request.requiresMaskedInput {
                // The action needs a secret: ⌘↩ belongs to "Send secret and approve", and
                // approving without one takes a deliberate click.
                Button(action: approve) {
                    actionLabel("Approve without secret", shortcut: nil)
                        .foregroundStyle(BroBuddyTheme.textPrimary)
                        .background(BroBuddyTheme.backgroundElevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                // ⌘↩, not plain Return, so typing in a field can never approve by accident.
                Button(action: approve) {
                    actionLabel("Approve", shortcut: "⌘↩")
                        .foregroundStyle(approveText)
                        .background(approveFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func actionLabel(_ title: String, shortcut: String?) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold))
            #if os(macOS)
            if let shortcut { Text(shortcut).font(.system(size: 11)).opacity(0.6) }
            #endif
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    // MARK: Decisions

    private func deny() {
        secretInput = ""
        onSubmitDecision(.deny, nil, userNote)
    }

    private var armed: Bool { Date().timeIntervalSince(shownAt) >= Self.approveGrace }

    private func approve() {
        guard armed else { return }
        secretInput = ""
        onSubmitDecision(.approve, nil, userNote)
    }

    private func submitSecret() {
        guard armed, !secretInput.isEmpty else { return }
        let captured = secretInput
        secretInput = ""
        onSubmitDecision(.secureInput, captured, userNote)
    }
}

/// Plain-language text for an approval request: what will run and why it was paused.
struct ApprovalContent {
    struct Field { let label: String; let value: String }

    let title: String
    let fields: [Field]
    let reason: String
    let rule: String

    init(_ request: SecurityApprovalRequest) {
        title = Self.titles[request.toolName] ?? "BroBuddy wants to use \(request.toolName)"
        fields = Self.fields(request)
        reason = Self.cleanReason(request.reason)
        rule = request.matchedRule.isEmpty ? request.category.lowercased() : request.matchedRule
    }

    private static let titles: [String: String] = [
        "execute_shell": "BroBuddy wants to run a command",
        "run_bash": "BroBuddy wants to run a command",
        "shell": "BroBuddy wants to run a command",
        "run_terminal_command": "BroBuddy wants to run a command",
        "write_file": "BroBuddy wants to write a file",
        "edit_file": "BroBuddy wants to edit a file",
        "replace_file": "BroBuddy wants to replace a file",
        "delete_file": "BroBuddy wants to delete a file",
        "read_file": "BroBuddy wants to read a file",
        "type_text": "BroBuddy wants to type text",
        "click": "BroBuddy wants to click on screen",
        "run_applescript": "BroBuddy wants to run an AppleScript",
        "open_url": "BroBuddy wants to open a link",
        "web_interact": "BroBuddy wants to act on a web page",
    ]

    /// Arguments as readable lines: the gatekeeper's redacted copy when present,
    /// otherwise the JSON summary decoded (so "a\/b" shows as "a/b").
    private static func fields(_ request: SecurityApprovalRequest) -> [Field] {
        var args = request.redactedArguments
        if args.isEmpty,
           let data = request.toolArgsSummary.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            args = object.mapValues { value in
                if let s = value as? String { return s }
                if JSONSerialization.isValidJSONObject(value),
                   let d = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
                   let s = String(data: d, encoding: .utf8) { return s }
                return String(describing: value)
            }
        }
        if args.isEmpty {
            let raw = request.toolArgsSummary
            return [Field(label: "arguments", value: raw == "{}" || raw.isEmpty ? "(none)" : raw)]
        }
        let primary = ["command", "path", "url", "text", "script"]
        return args.keys.sorted { a, b in
            let ia = primary.firstIndex(of: a) ?? primary.count, ib = primary.firstIndex(of: b) ?? primary.count
            return ia == ib ? a < b : ia < ib
        }.map { Field(label: $0, value: args[$0] ?? "") }
    }

    /// Drops the quoted copy of the command the policy appends ("...detected: 'ls ...'"),
    /// since the command is already shown above.
    static func cleanReason(_ reason: String) -> String {
        guard let range = reason.range(of: #":\s*'.*'\s*$"#, options: .regularExpression) else { return reason }
        let trimmed = String(reason[..<range.lowerBound])
        return trimmed.isEmpty ? reason : trimmed + "."
    }
}
