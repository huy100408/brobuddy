#if os(macOS)
import SwiftUI
import AppKit

/// Home: chat with BroBuddy, mascot front and centre.
struct BuddyHomeView: View {
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    @ObservedObject var language: LanguageManager
    @Binding var settings: ServerConnectionSettings
    let screenClient: ScreenWebSocketClient
    var onNavigate: (BuddyRoute) -> Void
    var onNewChat: () -> Void
    /// Snapshot rendering only: a canned conversation, shown as connected.
    var previewItems: [HUDFeedItem]? = nil
    var previewMood: BuddyMood? = nil

    @State private var input = ""
    @State private var attachments: [FileAttachment] = []
    /// Wave 3: dropped/picked documents, read by the server with page numbers.
    @State private var documents: [URL] = []
    @State private var dropping = false
    @State private var pttDownAt: Date?
    @State private var celebrateUntil: Date?
    @State private var lastState: BroBuddyExecutionState = .idle
    @State private var zoomed: ZoomedPicture?
    @StateObject private var permissions = PermissionCheckService()
    @FocusState private var composerFocused: Bool

    struct ZoomedPicture: Equatable { let url: URL; let title: String }

    private var vi: Bool { language.isVietnamese }
    private var items: [HUDFeedItem] { previewItems ?? agentClient.feedItems }
    private var connected: Bool { previewItems != nil || agentClient.isConnected }

    private var mood: BuddyMood {
        if let previewMood { return previewMood }
        let turnStart = items.lastIndex(where: { $0.kind == .userCommand }) ?? 0
        let failed = items.indices.contains(turnStart) && items[turnStart...].last?.kind == .error
        return BuddyMood.resolve(
            connected: connected, recording: speechRecognizer.isRecording, playing: audioPlayer.isPlaying,
            state: agentClient.executionState, approvalPending: agentClient.activeApprovalModal != nil,
            celebrating: (celebrateUntil ?? .distantPast) > Date(), lastTurnFailed: failed,
            hour: Calendar.current.component(.hour, from: Date()))
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 940
            let staged = wide && !items.isEmpty
            VStack(spacing: 0) {
                // Header spans the whole page so its controls sit at the window's right edge.
                topBar
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if items.isEmpty {
                            hero(height: geo.size.height)
                        } else {
                            // With the stage visible the mascot shows "thinking"; the chat skips its own dots.
                            BuddyChatList(items: items, mood: mood, vi: vi, showTools: settings.showTerminalInHUD,
                                          showTyping: !staged,
                                          screenClient: screenClient, agentClient: agentClient, settings: settings,
                                          audioPlayer: audioPlayer, onZoom: { zoomed = ZoomedPicture(url: $0, title: $1) })
                        }
                        composer(staged: staged)
                            .padding(.horizontal, 28)
                            .padding(.bottom, 20)
                            .frame(maxWidth: 820)
                    }
                    .frame(maxWidth: .infinity)
                    if staged {
                        stage.frame(width: 320)
                    }
                }
            }
        }
        .overlay { if dropping { DocumentDropOverlay(vi: vi) } }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            DocumentDrop.load(providers) { add($0) }
            return true
        }
        .overlay { if let zoomed { zoomOverlay(zoomed) } }
        .overlay(alignment: .top) {
            PermissionBanner(checker: permissions) { Task { await permissions.refresh(settings: settings) } }
                .padding(.top, 60)
        }
        .onAppear {
            syncLanguage()
            // Opening Home must not undo a skipped onboarding permission.
            if speechRecognizer.refreshPermissionStatus() && settings.handsFreeVoiceEnabled {
                speechRecognizer.setHandsFree(true)
            }
            Task { await permissions.refresh(settings: settings) }
            lastState = agentClient.executionState
        }
        .onChange(of: language.appLanguage) { _ in syncLanguage() }
        .onChange(of: audioPlayer.isPlaying) { playing in
            if playing { speechRecognizer.duckHandsFree() }
            else if settings.handsFreeVoiceEnabled { speechRecognizer.resumeHandsFree() }
        }
        .onChange(of: agentClient.executionState) { state in
            let wasBusy = [.thinking, .executingTool, .speaking].contains(lastState)
            lastState = state
            if wasBusy && state == .idle {
                let until = Date().addingTimeInterval(2.6)
                celebrateUntil = until
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.7) { if celebrateUntil == until { celebrateUntil = nil } }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permissions.refresh(settings: settings) }
        }
        .onChange(of: agentClient.isConnected) { up in
            if up { Task { await permissions.refresh(settings: settings) } }
        }
        .onExitCommand { zoomed = nil }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: chatTitle)
                        .font(Buddy.display(17, .bold)).foregroundStyle(Buddy.ink).lineLimit(1)
                    Text(threadMeta).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            statusPill
            Button { SettingsView.startCategory = .privacy; onNavigate(.settings) } label: {
                Image(systemName: "lock.shield").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Buddy.inkSoft)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Buddy.surface.opacity(0.9)))
                    .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1))
            }
            .buttonStyle(BuddyPressStyle())
            .help(vi ? "Quyền riêng tư: dữ liệu của bạn đi đâu" : "Privacy: where your data goes")
            .accessibilityLabel(vi ? "Quyền riêng tư" : "Privacy")
            Button(action: onNewChat) {
                Image(systemName: "square.and.pencil").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Buddy.inkSoft)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Buddy.surface.opacity(0.9)))
                    .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1))
            }
            .buttonStyle(BuddyPressStyle())
            .help(vi ? "Trò chuyện mới (⌘N)" : "New chat (⌘N)")
            .accessibilityLabel(vi ? "Trò chuyện mới" : "New chat")
        }
        .padding(.horizontal, 24)
        .frame(height: 58)
    }

    /// Named after what this chat is about: the first question (and its document), never a stale thread.
    private var chatTitle: String {
        let first = previewItems != nil
            ? items.first { $0.kind == .userCommand }?.detail
            : agentClient.activeThread?.messages.first { $0.role == "user" }?.text
        let title = ChatAttachmentText.title(first ?? agentClient.activeThread?.title ?? "")
        return title.isEmpty ? (vi ? "Trò chuyện" : "Chat") : title
    }

    /// The document the conversation is about (latest one read), for follow-up chips and the stage line.
    private var documentInChat: String? {
        for item in items.reversed() {
            if item.kind == .systemStatus, item.title == DocumentCard.feedTitle,
               let card = DocumentCard.decode(item.hudPayload?.data(using: .utf8)), !card.refused { return card.name }
            if item.kind == .userCommand, let doc = ChatAttachmentText.document(item.detail) { return doc }
        }
        return nil
    }

    /// "Today, 14:05" style stamp of the open chat (the greeting belongs to the empty Home, not a chat).
    private var threadMeta: String {
        let date = agentClient.activeThread.map { Date(timeIntervalSince1970: $0.updatedAt) } ?? Date()
        let time = date.formatted(.dateTime.hour().minute().locale(Locale(identifier: vi ? "vi_VN" : "en_US")))
        if Calendar.current.isDateInToday(date) { return (vi ? "Hôm nay, " : "Today, ") + time }
        if Calendar.current.isDateInYesterday(date) { return (vi ? "Hôm qua, " : "Yesterday, ") + time }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: vi ? "vi_VN" : "en_US")))
    }

    private var statusPill: some View {
        let pending = agentClient.pendingApprovals.count
        let handsFree = speechRecognizer.isHandsFreeMode || settings.handsFreeVoiceEnabled
        let (label, tint): (String, Color) = {
            if pending > 0 || mood == .approval { return (vi ? "Chờ bạn duyệt" : "Needs your OK", Buddy.coral) }
            switch mood {
            case .offline: return (vi ? "Ngoại tuyến" : "Offline", Buddy.inkFaint)
            case .listening: return (vi ? "Đang nghe" : "Listening", Buddy.mint)
            default: return (vi ? "Trực tuyến" : "Online", Buddy.mint)
            }
        }()
        return BuddyStatusPill(label: label, tint: tint, icon: handsFree ? "ear.fill" : nil, badge: pending,
                               pulsing: pending > 0 || mood == .listening)
            .help(handsFree ? (vi ? "Rảnh tay đang bật" : "Hands-free is on") : label)
    }

    // MARK: Empty hero

    private func hero(height: CGFloat) -> some View {
        // Rendered heroes leave headroom for props (desk, lightbulb): a bigger frame keeps him the same size.
        let mascotSide = BuddyMascot.heroSize
        return VStack(spacing: 0) {
            Spacer(minLength: 8)
            BuddySpeechBubble(tail: .bottom) {
                VStack(spacing: 4) {
                    Text(BuddyGreeting.title(vi: vi, hour: Calendar.current.component(.hour, from: Date())))
                        .font(Buddy.display(28)).foregroundStyle(Buddy.ink).multilineTextAlignment(.center)
                    Text(mood == .idle ? BuddyGreeting.subtitle(vi: vi) : mood.caption(vi: vi))
                        .font(Buddy.text(15, .medium)).foregroundStyle(Buddy.inkSoft)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
            }
            .padding(.bottom, 14)
            BuddyLevelMascot(speech: speechRecognizer.levelMeter, voice: audioPlayer.levelMeter,
                             pose: mood.pose, size: mascotSide, listening: mood == .listening, followsCursor: true)
                .buddyHeroInsets()
            Spacer(minLength: 8)
        }
        // Optical centre: the stills' soft floor and the chips make the lower half read emptier.
        .padding(.top, height * 0.07)
        .frame(maxWidth: .infinity)
    }

    // MARK: Stage (wide windows, during a conversation)

    private var stage: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 20)
            // While thinking the mascot's own "…" thought bubble says it; no second bubble.
            BuddySpeechBubble(tail: .bottom) {
                Text(stageLine).font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.ink)
                    .multilineTextAlignment(.center).frame(maxWidth: 200)
            }
            .opacity(mood == .thinking ? 0 : 1)
            .accessibilityHidden(mood == .thinking)
            BuddyLevelMascot(speech: speechRecognizer.levelMeter, voice: audioPlayer.levelMeter,
                             pose: mood.pose, size: BuddyMascot.heroSize, listening: mood == .listening, followsCursor: true)
                .buddyHeroInsets()
                .frame(width: 320) // same size as Home; the still's transparent margins overhang the rail
            VStack(spacing: 2) {
                BuddyToggleRow(title: vi ? "Rảnh tay" : "Hands-free",
                               subtitle: vi ? "Luôn lắng nghe" : "Always listening",
                               icon: "ear.fill", tint: Buddy.accent, isOn: handsFreeBinding)
                Divider().overlay(Buddy.line)
                BuddyToggleRow(title: vi ? "Đọc câu trả lời" : "Speak replies",
                               subtitle: vi ? "Trả lời thành tiếng" : "Answers out loud",
                               icon: "speaker.wave.2.fill", tint: Buddy.accent, isOn: speakBinding)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .buddySurface()
            .padding(.leading, 4).padding(.trailing, 24)
            Spacer(minLength: 20)
        }
        .frame(maxHeight: .infinity)
    }

    /// Mid-chat the idle "Ready when you are!" would ignore the answer on screen: invite a follow-up instead.
    private var stageLine: String {
        guard mood == .idle else { return mood.caption(vi: vi) }
        if let doc = documentInChat {
            // Never split a name like "Sinh học" across lines; long names are shortened instead.
            let base = (doc as NSString).deletingPathExtension
            let stem = (base.count > 24 ? String(base.prefix(23)) + "…" : base).replacingOccurrences(of: " ", with: "\u{00A0}")
            return vi ? "Hỏi thêm về \(stem) nhé!" : "Ask me more about your \(stem)!"
        }
        return vi ? "Hỏi tiếp đi, BroBuddy đang nghe!" : "Got a follow-up? Ask away!"
    }

    private var handsFreeBinding: Binding<Bool> {
        Binding(get: { speechRecognizer.isHandsFreeMode || settings.handsFreeVoiceEnabled }, set: { _ in toggleHandsFree() })
    }

    private var speakBinding: Binding<Bool> {
        Binding(get: { settings.autoPlayTTS }, set: { on in
            settings.autoPlayTTS = on
            KeychainHelper.saveConnectionSettings(settings)
        })
    }

    // MARK: Composer

    private struct QuickAction: Identifiable {
        let id: String, title: String, icon: String, tint: Color, run: () -> Void
    }

    private var quickActions: [QuickAction] {
        var list: [QuickAction] = []
        if FeatureDestination.allCases.contains(.findIt) {
            list.append(QuickAction(id: "find", title: vi ? "Tìm thứ trên màn hình" : "Find something on my screen",
                                    icon: "scope", tint: Buddy.accent) { onNavigate(.feature(.findIt)) })
        }
        list.append(QuickAction(id: "summary", title: vi ? "Tóm tắt trang này" : "Summarise this page",
                                icon: "doc.text.magnifyingglass", tint: Buddy.accent) {
            send(vi ? "Tóm tắt giúp tôi trang đang mở trên màn hình." : "Summarise the page that's open on my screen.")
        })
        if FeatureDestination.allCases.contains(.macros) {
            list.append(QuickAction(id: "macro", title: vi ? "Ghi một macro" : "Record a macro",
                                    icon: "record.circle", tint: Buddy.accent) { onNavigate(.feature(.macros)) })
        }
        list.append(QuickAction(id: "calendar", title: vi ? "Lịch hôm nay có gì?" : "What's on my calendar?",
                                icon: "calendar", tint: Buddy.accent) {
            send(vi ? "Hôm nay lịch của tôi có gì?" : "What's on my calendar today?")
        })
        return list
    }

    /// With a document attached (or just answered about): chips that make sense for it.
    private func documentActions(_ doc: String) -> [QuickAction] {
        let ask = { (text: String) in { self.askAboutDocument(text, name: doc) } }
        return [
            QuickAction(id: "doc-summary", title: vi ? "Tóm tắt" : "Summarize", icon: "text.alignleft", tint: Buddy.accent,
                        run: ask(vi ? "Tóm tắt tài liệu này, kèm số trang." : "Summarize this document with page numbers.")),
            QuickAction(id: "doc-points", title: vi ? "Ý chính" : "Key points", icon: "list.bullet", tint: Buddy.accent,
                        run: ask(vi ? "Những ý chính của tài liệu này là gì? Ghi số trang." : "What are the key points? Give page numbers.")),
            QuickAction(id: "doc-quiz", title: vi ? "Đố tôi" : "Quiz me", icon: "questionmark.bubble", tint: Buddy.accent,
                        run: ask(vi ? "Đố tôi 3 câu ngắn về tài liệu này, từng câu một." : "Quiz me with 3 short questions on this document, one at a time.")),
        ]
    }

    /// Sends with the attached documents; mid-chat, the same file again when this session still knows where it is.
    private func askAboutDocument(_ text: String, name: String) {
        if !documents.isEmpty { input = text; submit(); return }
        send(text, documents: DocumentLibrary.known[name].map { [$0] } ?? [])
    }

    private func composer(staged: Bool) -> some View {
        // Leading: the chips start on the pill's edge instead of floating centred above it.
        VStack(alignment: .leading, spacing: 10) {
            let doc = documents.first.map(\.lastPathComponent) ?? documentInChat
            let idle = items.isEmpty || mood == .idle || mood == .done
            if input.isEmpty && attachments.isEmpty && (!documents.isEmpty || idle) {
                let actions = doc.map(documentActions) ?? quickActions
                ViewThatFits(in: .horizontal) {
                    chipRow(actions)
                    chipRow(Array(actions.prefix(3)))
                    chipRow(Array(actions.prefix(2)))
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            GuideModeRow(vi: vi)
            if !attachments.isEmpty || !documents.isEmpty { attachmentTray }
            if let problem = speechRecognizer.errorMessage {
                Label(problem, systemImage: "mic.slash.fill")
                    .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.coral)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Buddy.coral.opacity(0.12)))
            }
            HStack(alignment: .bottom, spacing: 8) {
                circleButton("paperclip", tint: attachments.isEmpty && documents.isEmpty ? Buddy.inkSoft : Buddy.accent,
                             help: vi ? "Đính kèm tệp" : "Attach files", action: pickFiles)
                TextField(vi ? "Nhắn cho BroBuddy…" : "Message BroBuddy…", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Buddy.text(15))
                    .foregroundStyle(Buddy.ink)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .onSubmit(submit)
                    .padding(.vertical, 9)
                    .frame(minHeight: 38)
                // With the stage visible, hands-free lives on its toggle card instead.
                if !staged { hearButton }
                micButton
                Button(action: submit) {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(canSend ? Buddy.accent : Buddy.inkFaint.opacity(0.45)))
                        .shadow(color: canSend ? Buddy.accent.opacity(0.4) : .clear, radius: 8, y: 3)
                }
                .buttonStyle(BuddyPressStyle())
                .disabled(!canSend)
                .accessibilityLabel(vi ? "Gửi" : "Send")
            }
            .padding(.leading, 8).padding(.trailing, 8).padding(.vertical, 8)
            // Circular corners of half the single-line height: true round ends. Continuous corners left a
            // short flat vertical run at each end that read as a sliver.
            .background(RoundedRectangle(cornerRadius: 27, style: .circular).fill(Buddy.surface)
                .shadow(color: Buddy.shadow, radius: 8, y: 4))
            .overlay(RoundedRectangle(cornerRadius: 27, style: .circular)
                .strokeBorder(composerFocused ? Buddy.accent.opacity(0.55) : Buddy.line, lineWidth: composerFocused ? 1.5 : 1))
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: input.isEmpty)
    }

    private func chipRow(_ actions: [QuickAction]) -> some View {
        // Even 8 pt gaps from the composer's leading edge (justified rows left huge, uneven holes).
        HStack(spacing: 8) {
            ForEach(actions) { action in
                BuddyChip(title: action.title, icon: action.icon, tint: action.tint, action: action.run)
            }
        }
    }

    private var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty || !documents.isEmpty
    }

    private var attachmentTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(documents, id: \.self) { url in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass").font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.accent)
                        Text(url.lastPathComponent).font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.ink).lineLimit(1)
                        Text(vi ? "đọc" : "read").font(Buddy.mono(10, .bold)).foregroundStyle(Buddy.accentInk)
                        Button { documents.removeAll { $0 == url } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Buddy.inkFaint)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(vi ? "Bỏ \(url.lastPathComponent)" : "Remove \(url.lastPathComponent)")
                    }
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Capsule().fill(Buddy.accentSoft))
                    .overlay(Capsule().strokeBorder(Buddy.accent.opacity(0.4), lineWidth: 1))
                    .help(vi ? "BroBuddy sẽ đọc tệp này trên máy và gửi nội dung tới AI để trả lời" : "BroBuddy reads this on your Mac and sends its text to your AI to answer")
                }
                ForEach(attachments) { file in
                    HStack(spacing: 6) {
                        Image(systemName: file.iconName).font(.system(size: 11, weight: .semibold)).foregroundStyle(Buddy.accent)
                        Text(file.name).font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.ink).lineLimit(1)
                        Text(file.formattedSize).font(Buddy.mono(10)).foregroundStyle(Buddy.inkFaint)
                        Button { attachments.removeAll { $0.id == file.id } } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Buddy.inkFaint)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(vi ? "Bỏ \(file.name)" : "Remove \(file.name)")
                    }
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Capsule().fill(Buddy.surface))
                    .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
                }
            }
        }
    }

    private func circleButton(_ icon: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Buddy.surfaceSoft))
        }
        .buttonStyle(BuddyPressStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private var hearButton: some View {
        let on = speechRecognizer.isHandsFreeMode || settings.handsFreeVoiceEnabled
        return Button(action: toggleHandsFree) {
            Image(systemName: on ? "ear.fill" : "ear").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? .white : Buddy.inkSoft)
                .frame(width: 38, height: 38)
                .background(Circle().fill(on ? Buddy.mint : Buddy.surfaceSoft))
        }
        .buttonStyle(BuddyPressStyle())
        .help(vi ? "Rảnh tay: luôn lắng nghe" : "Hands-free: always listening")
        .accessibilityLabel("Hear Me")
        .accessibilityValue(on ? "On" : "Off")
    }

    /// Push-to-talk: hold to record, release to send.
    private var micButton: some View {
        let recording = speechRecognizer.isRecording
        return Image(systemName: recording ? "mic.fill" : "mic")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(recording ? .white : Buddy.inkSoft)
            .frame(width: 38, height: 38)
            .background(Circle().fill(recording ? Buddy.coral : Buddy.surfaceSoft))
            .scaleEffect(pttDownAt == nil ? 1 : 0.9)
            .animation(.spring(response: 0.22, dampingFraction: 0.55), value: pttDownAt == nil)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if pttDownAt == nil {
                            pttDownAt = Date()
                            speechRecognizer.startPushToTalk()
                        }
                    }
                    .onEnded { _ in
                        pttDownAt = nil
                        Task {
                            if let cmd = await speechRecognizer.finishPushToTalk(),
                               !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                send(cmd)
                            }
                        }
                    }
            )
            .help(speechRecognizer.errorMessage ?? (vi ? "Giữ để nói" : "Hold to talk"))
            .accessibilityLabel(vi ? "Giữ để nói" : "Hold to talk")
            .accessibilityAddTraits(.isButton)
    }

    // MARK: Actions

    private func toggleHandsFree() {
        settings.handsFreeVoiceEnabled.toggle()
        speechRecognizer.setHandsFree(settings.handsFreeVoiceEnabled)
        KeychainHelper.saveConnectionSettings(settings)
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty || !documents.isEmpty else { return }
        let files = attachments, docs = documents
        input = ""
        attachments.removeAll()
        documents.removeAll()
        send(text, attachments: files, documents: docs)
    }

    private func send(_ text: String, attachments: [FileAttachment] = [], documents: [URL] = []) {
        syncLanguage()
        DocumentLibrary.remember(documents)
        agentClient.sendCommand(text, attachments: attachments, documents: documents)
    }

    /// Pictures keep the picture path; everything else is read as a document (max 3).
    private func add(_ urls: [URL]) {
        for url in urls {
            if DocumentDrop.isPicture(url) {
                if let file = FileAttachment.from(url: url) { attachments.append(file) }
            } else if documents.count < 3, !documents.contains(url) {
                documents.append(url)
            }
        }
        composerFocused = true
    }

    private func syncLanguage() {
        let lang = language.appLanguage
        speechRecognizer.appLanguage = lang
        audioPlayer.appLanguage = lang
        agentClient.appLanguage = lang
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        add(panel.urls)
    }

    private func zoomOverlay(_ z: ZoomedPicture) -> some View {
        ZStack {
            Color.black.opacity(0.78).ignoresSafeArea().onTapGesture { zoomed = nil }
            HUDZoomImage(url: z.url).padding(56).allowsHitTesting(false)
            VStack {
                HStack {
                    Text(z.title).font(Buddy.text(14, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    BuddyButton(title: vi ? "Đóng" : "Close", icon: "xmark", style: .secondary) { zoomed = nil }
                }
                .padding(20)
                Spacer()
            }
        }
        .zIndex(90)
    }
}

/// Mascot that follows the live voice level meters without re-rendering its parent.
struct BuddyLevelMascot: View {
    @ObservedObject var speech: LevelMeter
    @ObservedObject var voice: LevelMeter
    var pose: BuddyPose
    var size: CGFloat
    var listening: Bool
    var followsCursor = false

    var body: some View {
        BuddyMascot(pose: pose, size: size, level: listening ? speech.level : voice.level,
                    listening: listening, followsCursor: followsCursor)
    }
}
#endif
