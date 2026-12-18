import SwiftUI
import UniformTypeIdentifiers

// iPhone Home: BroBuddy hero + greeting when the chat is empty, the desktop chat bubbles after,
// a porcelain composer and a big hold-to-talk button. Data in, actions out (no services), so the
// same view runs on the phone and in the Mac snapshot harness.

struct PhoneHomeView: View {
    let items: [HUDFeedItem]
    let mood: BuddyMood
    let vi: Bool
    let status: PhoneLinkStatus
    let showTools: Bool
    let listening: Bool
    let handsFree: Bool
    var micProblem: String? = nil
    var suggestions: [String] = []
    var hour: Int = Calendar.current.component(.hour, from: Date())
    @Binding var draft: String
    @Binding var attachments: [FileAttachment]
    /// Weather, pictures, sites… for tool results (needs the live clients, so the caller builds it).
    var richCard: (HUDFeedItem) -> AnyView? = { _ in nil }
    var onSend: () -> Void = {}
    var onSuggestion: (String) -> Void = { _ in }
    var onTalkStart: () -> Void = {}
    var onTalkEnd: () -> Void = {}
    var onHandsFree: () -> Void = {}
    var onStatus: () -> Void = {}
    var onNewChat: () -> Void = {}
    /// Opens the saved chats (nil hides the button).
    var onHistory: (() -> Void)? = nil
    var onReadAloud: (String) -> Void = { _ in }

    private var busy: Bool { mood == .thinking || mood == .acting }

    private var visible: [HUDFeedItem] {
        items.filter { item in
            switch item.kind {
            case .toolCall, .toolResult, .terminalOutput, .agentThought:
                return showTools || item.hudPayload?.isEmpty == false
            default: return true
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if visible.isEmpty { welcome } else {
                // While he works the "thinking" line sits under the newest message instead (one indicator).
                if !busy { moodStrip }
                chat
            }
            dock
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Text("BroBuddy").font(Buddy.display(21)).foregroundStyle(Buddy.ink)
                .lineLimit(1).fixedSize().layoutPriority(2)
            Spacer(minLength: 4)
            Button(action: onStatus) {
                BuddyStatusPill(label: status.shortLabel(vi: vi), tint: status.tint).fixedSize()
            }
            .buttonStyle(BuddyPressStyle())
            .frame(minHeight: 44)
            .accessibilityLabel(status == .connected ? (vi ? "Đã nối với máy tính" : "Connected to your computer")
                                : (vi ? "Trên iPhone này. Kết nối với máy tính" : "On this phone. Connect to your computer"))
            if let onHistory {
                circleButton("clock.arrow.circlepath", label: vi ? "Các cuộc trò chuyện" : "Chats", action: onHistory)
            }
            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil").font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Buddy.accentInk)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 6, y: 2))
                    .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1))
            }
            .buttonStyle(BuddyPressStyle())
            .disabled(busy)
            .accessibilityLabel(vi ? "Cuộc trò chuyện mới" : "New chat")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func circleButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .bold))
                .foregroundStyle(Buddy.accentInk)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 6, y: 2))
                .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1))
        }
        .buttonStyle(BuddyPressStyle())
        .accessibilityLabel(label)
    }

    /// With messages on screen BroBuddy stays present: his face follows the mood, with a short caption.
    private var moodStrip: some View {
        HStack(spacing: 8) {
            BuddyMascot(pose: mood.pose, size: 52, listening: listening, animated: false, portrait: true)
                .shadow(color: Buddy.shadow, radius: 6, y: 2)
            BuddySpeechBubble(tail: .leading) {
                Text(mood.caption(vi: vi)).font(Buddy.text(14, .bold)).foregroundStyle(Buddy.ink).lineLimit(1)
            }
            .padding(.leading, 4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Empty chat: the hero

    private var welcome: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                BuddySpeechBubble(tail: .bottom) {
                    Text(mood.caption(vi: vi)).font(Buddy.text(16, .bold)).foregroundStyle(Buddy.ink)
                }
                .padding(.top, 6)
                .padding(.bottom, 22) // the tail must clear his headphones (the hero still keeps headroom)
                BuddyMascot(pose: mood.pose, size: 230, listening: listening)
                    .buddyHeroInsets(230)
                Text(BuddyGreeting.title(vi: vi, hour: hour))
                    .font(Buddy.display(28)).foregroundStyle(Buddy.ink)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)
                Text(vi ? "Gõ, hoặc giữ nút để nói." : "Type, or hold the button to talk.")
                    .font(Buddy.text(16)).foregroundStyle(Buddy.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                VStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { idea in
                        Button { onSuggestion(idea) } label: {
                            HStack(spacing: 10) {
                                Text(idea).font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.ink)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16).frame(minHeight: 46)
                            .background(Capsule().fill(Buddy.surface.opacity(0.9)))
                            .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(BuddyPressStyle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 12)
        }
    }

    // MARK: Conversation

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(visible) { item in
                        PhoneMessageRow(item: item, vi: vi, richCard: richCard, onReadAloud: onReadAloud).id(item.id)
                    }
                    if busy {
                        PhoneTypingRow(caption: mood.caption(vi: vi)).id("typing")
                    }
                    Color.clear.frame(height: 2).id("bottom")
                }
                .padding(.leading, 14)
                .padding(.trailing, 20)
                .padding(.vertical, 10)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: items.count) { _ in withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: items.last?.detail) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: busy) { _ in withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }

    // MARK: Composer + talk

    private var dock: some View {
        VStack(spacing: 10) {
            if let micProblem {
                Label(micProblem, systemImage: "mic.slash.fill")
                    .font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.coral)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(Buddy.coral.opacity(0.12)))
            }
            if visible.isEmpty {
                // Room to spare: the composer, then the big friendly talk button.
                PhoneComposer(text: $draft, attachments: $attachments, vi: vi, handsFree: handsFree,
                              onHandsFree: onHandsFree, onSubmit: onSend)
                PhoneTalkButton(listening: listening, vi: vi, onStart: onTalkStart, onEnd: onTalkEnd)
            } else {
                // Mid-chat: one slim row so the conversation gets the space.
                HStack(alignment: .bottom, spacing: 8) {
                    PhoneComposer(text: $draft, attachments: $attachments, vi: vi, handsFree: handsFree,
                                  onHandsFree: onHandsFree, onSubmit: onSend)
                    PhoneTalkButton(listening: listening, vi: vi, compact: true, onStart: onTalkStart, onEnd: onTalkEnd)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

/// Big friendly push-to-talk: hold to speak, let go to send.
struct PhoneTalkButton: View {
    let listening: Bool
    let vi: Bool
    /// Round mic next to the composer (mid-chat) instead of the full-width pill.
    var compact = false
    var onStart: () -> Void
    var onEnd: () -> Void
    @State private var down = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: listening ? "waveform" : "mic.fill").font(.system(size: 20, weight: .bold))
            if !compact {
                Text(listening ? (vi ? "Đang nghe… thả ra để gửi" : "Listening… let go to send")
                               : (vi ? "Giữ để nói" : "Hold to talk"))
                    .font(Buddy.text(18, .heavy)).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: compact ? 52 : .infinity, minHeight: compact ? 52 : 56)
        .frame(width: compact ? 52 : nil)
        .background(Capsule().fill(listening ? Buddy.coral : Buddy.accentStrong)
            .shadow(color: (listening ? Buddy.coral : Buddy.accent).opacity(0.35), radius: 14, y: 6))
        .scaleEffect(down ? 0.96 : 1)
        .animation(.spring(response: 0.22, dampingFraction: 0.6), value: down)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !down { down = true; onStart() }
                }
                .onEnded { _ in
                    down = false
                    onEnd()
                }
        )
        .accessibilityElement()
        .accessibilityLabel(vi ? "Giữ để nói" : "Hold to talk")
        .accessibilityIdentifier("Hold to talk")
        .accessibilityAddTraits(.isButton)
    }
}

/// Porcelain message field with attachments, like the desktop composer.
struct PhoneComposer: View {
    @Binding var text: String
    @Binding var attachments: [FileAttachment]
    let vi: Bool
    var handsFree = false
    var onHandsFree: () -> Void = {}
    var onSubmit: () -> Void
    @State private var picking = false
    @FocusState private var focused: Bool

    private var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { file in
                            HStack(spacing: 6) {
                                Image(systemName: file.iconName).foregroundStyle(Buddy.accentInk)
                                Text(file.name).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink).lineLimit(1)
                                Button { attachments.removeAll { $0.id == file.id } } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(Buddy.inkFaint)
                                        .frame(width: 30, height: 30)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(vi ? "Bỏ \(file.name)" : "Remove \(file.name)")
                            }
                            .padding(.leading, 12)
                            .background(Capsule().fill(Buddy.surface))
                            .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                Button { picking = true } label: {
                    Image(systemName: "paperclip").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Buddy.inkSoft)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Buddy.surfaceSoft))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(vi ? "Đính kèm tệp" : "Attach a file")
                TextField("", text: $text, prompt: Text(vi ? "Nhắn cho BroBuddy…" : "Message BroBuddy…")
                    .foregroundColor(Buddy.inkFaint))
                    .font(Buddy.text(16))
                    .foregroundStyle(Buddy.ink)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(onSubmit)
                    #if os(iOS)
                    .textInputAutocapitalization(.sentences)
                    #endif
                Button(action: onHandsFree) {
                    Image(systemName: handsFree ? "ear.fill" : "ear").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(handsFree ? Color.white : Buddy.inkSoft)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(handsFree ? Buddy.mint : Buddy.surfaceSoft))
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityLabel(vi ? "Rảnh tay" : "Hands-free")
                .accessibilityValue(handsFree ? (vi ? "Bật" : "On") : (vi ? "Tắt" : "Off"))
                .accessibilityIdentifier("Hear Me")
                Button(action: onSubmit) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(hasContent ? Color.white : Buddy.inkSoft)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(hasContent ? Buddy.accentStrong : Buddy.surfaceSoft))
                        .overlay(Circle().strokeBorder(hasContent ? .clear : Buddy.line, lineWidth: 1))
                }
                .buttonStyle(BuddyPressStyle())
                .disabled(!hasContent)
                .accessibilityLabel(vi ? "Gửi" : "Send")
            }
            .padding(6)
            .background(Capsule().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 12, y: 5))
            .overlay(Capsule().strokeBorder(focused ? Buddy.accent.opacity(0.6) : Buddy.line, lineWidth: 1))
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .content, .data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let file = FileAttachment.from(url: url) { attachments.append(file) }
            }
        }
    }
}

/// One chat line in the desktop style: user bubbles right, BroBuddy left with his face.
struct PhoneMessageRow: View {
    let item: HUDFeedItem
    let vi: Bool
    var richCard: (HUDFeedItem) -> AnyView? = { _ in nil }
    var onReadAloud: (String) -> Void = { _ in }

    var body: some View {
        switch item.kind {
        case .userCommand:
            HStack {
                Spacer(minLength: 56)
                BuddySpeechBubble(tail: .trailing, fill: Buddy.accentStrong, stroke: .clear) {
                    Text(verbatim: item.detail).font(Buddy.text(16, .medium)).foregroundStyle(.white)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contextMenu { copy(item.detail) }
                .padding(.trailing, 6)
            }
        case .brobuddyVoice:
            assistant(.normal) {
                BuddySpeechBubble(tail: .leading) { PhoneRichText(text: item.detail) }
                    .contextMenu {
                        copy(SpeechMarkup.strip(item.detail))
                        Button { onReadAloud(SpeechMarkup.strip(item.detail)) } label: {
                            Label(vi ? "Đọc lại" : "Read aloud", systemImage: "speaker.wave.2")
                        }
                    }
            }
        case .error:
            assistant(.sad) {
                BuddySpeechBubble(tail: .leading, fill: Buddy.coral.opacity(0.10), stroke: Buddy.coral.opacity(0.35)) {
                    Text(item.detail).font(Buddy.text(15)).foregroundStyle(Buddy.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .securityAlert:
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Buddy.coral)
                Text(item.detail.isEmpty ? item.title : item.detail)
                    .font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.ink).lineLimit(4)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Capsule().fill(Buddy.coral.opacity(0.10)))
            .overlay(Capsule().strokeBorder(Buddy.coral.opacity(0.35), lineWidth: 1))
            .frame(maxWidth: .infinity)
        case .systemStatus:
            Text(item.detail.isEmpty ? item.title : item.detail)
                .font(Buddy.text(13, .medium)).foregroundStyle(Buddy.inkFaint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        case .toolCall, .toolResult, .terminalOutput, .agentThought:
            assistant(nil) {
                if let card = richCard(item) {
                    card
                } else {
                    let label = BuddyActivity.label(for: item, vi: vi)
                    Label(label.text, systemImage: label.icon)
                        .font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.inkSoft)
                        .lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Capsule().fill(Buddy.surface.opacity(0.75)))
                        .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
                }
            }
        }
    }

    private func assistant<Content: View>(_ pose: BuddyPose?, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            Group {
                if let pose {
                    BuddyMascot(pose: pose, size: 34, animated: false, portrait: true)
                } else {
                    Color.clear
                }
            }
            .frame(width: 34, height: 34)
            content()
            Spacer(minLength: 24)
        }
    }

    private func copy(_ text: String) -> some View {
        Button { PhonePasteboard.copy(text) } label: { Label(vi ? "Sao chép" : "Copy", systemImage: "doc.on.doc") }
    }
}

/// Markdown-ish reply: prose with inline styles, bullets, code and pictures.
struct PhoneRichText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(BuddyMarkdown.blocks(text.trimmingCharacters(in: .whitespacesAndNewlines)).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let prose):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(prose.components(separatedBy: "\n").enumerated()), id: \.offset) { _, row in
                            lineView(row)
                        }
                    }
                case .code(_, let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code).font(Buddy.mono(13)).foregroundStyle(Buddy.ink).textSelection(.enabled).padding(10)
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Buddy.surfaceSoft))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
                case .image(let url, let alt):
                    AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: {
                        RoundedRectangle(cornerRadius: 12).fill(Buddy.surfaceSoft).frame(height: 140)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel(alt)
                }
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func lineView(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Color.clear.frame(height: 2)
        } else if let bullet = trimmed.range(of: #"^([-*•]|\d+[.)])\s+"#, options: .regularExpression) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•").font(Buddy.text(16, .bold)).foregroundStyle(Buddy.accent)
                Text(inline(String(trimmed[bullet.upperBound...]))).font(Buddy.text(16)).foregroundStyle(Buddy.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let heading = trimmed.range(of: #"^#{1,4}\s+"#, options: .regularExpression) {
            Text(inline(String(trimmed[heading.upperBound...]))).font(Buddy.display(17, .bold)).foregroundStyle(Buddy.ink)
        } else {
            Text(inline(line)).font(Buddy.text(16)).foregroundStyle(Buddy.ink).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// BroBuddy is working: his face and bouncing dots.
struct PhoneTypingRow: View {
    var caption: String
    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            BuddyMascot(pose: .normal, size: 34, animated: false, portrait: true)
            BuddySpeechBubble(tail: .leading) {
                Text(caption).font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.inkSoft)
            }
            Spacer(minLength: 24)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Saved chats: tap to open, swipe or tap the bin to delete.
struct PhoneChatHistory: View {
    struct Row: Identifiable { let id: String; let title: String }
    let rows: [Row]
    let activeID: String?
    let vi: Bool
    var locked = false
    var onPick: (String) -> Void = { _ in }
    var onDelete: (String) -> Void = { _ in }
    var onNew: () -> Void = {}
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(vi ? "Các cuộc trò chuyện" : "Chats").font(Buddy.display(24)).foregroundStyle(Buddy.ink)
                Spacer()
                Button(vi ? "Xong" : "Done", action: onClose)
                    .font(Buddy.text(16, .bold)).foregroundStyle(Buddy.accentInk).frame(minHeight: 44)
            }
            .padding(.horizontal, 18).padding(.top, 14)
            ScrollView {
                VStack(spacing: 10) {
                    PhoneButton(title: vi ? "Cuộc trò chuyện mới" : "New chat", icon: "square.and.pencil", action: onNew)
                        .disabled(locked)
                    if rows.isEmpty {
                        BuddyEmptyState(pose: .sleeping, title: vi ? "Chưa có cuộc trò chuyện nào" : "No chats yet",
                                        message: vi ? "Những gì \(BuddyAddress.you()) hỏi sẽ được lưu ở đây." : "What you ask BroBuddy shows up here.")
                            .frame(height: 300)
                    }
                    ForEach(rows) { row in
                        let on = row.id == activeID
                        HStack(spacing: 10) {
                            Button { onPick(row.id) } label: {
                                HStack(spacing: 10) {
                                    Circle().fill(on ? Buddy.accent : Buddy.line).frame(width: 9, height: 9)
                                    Text(row.title.isEmpty ? (vi ? "Cuộc trò chuyện mới" : "New conversation") : row.title)
                                        .font(Buddy.text(16, on ? .bold : .medium)).foregroundStyle(Buddy.ink).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .frame(minHeight: 48).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(locked)
                            Button { onDelete(row.id) } label: {
                                Image(systemName: "trash").foregroundStyle(Buddy.inkFaint).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(vi ? "Xóa cuộc trò chuyện" : "Delete chat")
                        }
                        .padding(.horizontal, 14)
                        .buddySurface(radius: 16, fill: on ? Buddy.accentSoft : Buddy.surface)
                    }
                }
                .padding(16)
            }
        }
        .background(BuddySkyBackground())
    }
}
