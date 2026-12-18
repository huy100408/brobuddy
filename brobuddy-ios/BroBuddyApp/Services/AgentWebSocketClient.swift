import Foundation
import Combine

/// Manages the `/ws/agent` bidirectional channel for commands, live agent thoughts,
/// tool execution logs, Google TTS voice responses, and HITL Security Gatekeeper alerts.
@MainActor
public final class AgentWebSocketClient: ObservableObject {
    /// True when BroBuddy can take a message: the paired computer is linked, or (iPhone/iPad)
    /// the phone is signed in and can talk to BroBuddy cloud directly.
    @Published public private(set) var isConnected: Bool = false
    /// True only while the paired computer's agent link is live.
    @Published public private(set) var macLinked: Bool = false
    @Published public private(set) var executionState: BroBuddyExecutionState = .disconnected
    @Published public private(set) var feedItems: [HUDFeedItem] = []
    @Published public private(set) var pendingApprovals: [SecurityApprovalRequest] = []
    @Published public private(set) var activeApprovalModal: SecurityApprovalRequest?
    @Published public private(set) var serverName: String = "BroBuddy-Server"
    @Published public private(set) var lastError: String?

    public let audioPlayer: AudioPlayerService
    public var appLanguage: String = "en"
    public var userToken: String?
    /// Stable Supabase account id used to isolate local chat history between accounts.
    public private(set) var cloudAccountID: String?
    /// Speak standalone (on-phone) replies aloud. Mirrors the "play voice responses" setting.
    public var speakReplies: Bool = true
    /// Called after each on-phone turn so the account quota can refresh.
    public var onCloudTurnFinished: (() -> Void)?
    private var cloudReady = false
    private var cloudTask: Task<Void, Never>?

    /// Append-only per-session terminal output buffers, keyed by session id.
    @Published public private(set) var terminalBuffers: [String: String] = [:]
    private var lastSentCommandText: String = ""
    private var lastSentCommandAt: TimeInterval = 0

    // MARK: - Chat threads (persisted history)

    public struct ChatMessage: Codable, Equatable, Sendable {
        public let id: String
        public let role: String
        public let text: String
        public let timestamp: Double

        public init(id: String = UUID().uuidString, role: String, text: String, timestamp: Double = Date().timeIntervalSince1970) {
            self.id = id
            self.role = role
            self.text = text
            self.timestamp = timestamp
        }

        private enum CodingKeys: String, CodingKey { case id, role, text, timestamp }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            role = try c.decode(String.self, forKey: .role)
            text = try c.decode(String.self, forKey: .text)
            timestamp = try c.decode(Double.self, forKey: .timestamp)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        }
    }

    public struct ChatThread: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public var title: String
        public var messages: [ChatMessage]
        public var updatedAt: Double
        public var syncVersion: Int64
        public var syncDirty: Bool
        public var syncDeletedAt: Double?

        public init(id: String, title: String, messages: [ChatMessage], updatedAt: Double,
                    syncVersion: Int64 = 0, syncDirty: Bool = true, syncDeletedAt: Double? = nil) {
            self.id = id
            self.title = title
            self.messages = messages
            self.updatedAt = updatedAt
            self.syncVersion = syncVersion
            self.syncDirty = syncDirty
            self.syncDeletedAt = syncDeletedAt
        }

        private enum CodingKeys: String, CodingKey { case id, title, messages, updatedAt, syncVersion, syncDirty, syncDeletedAt }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            messages = try c.decode([ChatMessage].self, forKey: .messages)
            updatedAt = try c.decode(Double.self, forKey: .updatedAt)
            syncVersion = try c.decodeIfPresent(Int64.self, forKey: .syncVersion) ?? 0
            syncDirty = try c.decodeIfPresent(Bool.self, forKey: .syncDirty) ?? true
            syncDeletedAt = try c.decodeIfPresent(Double.self, forKey: .syncDeletedAt)
        }
    }

    @Published public private(set) var chatThreads: [ChatThread] = []
    @Published public var activeThreadId: String = ""
    private var chatStoreKey: String { "jarvis.chat.threads.v1.\(cloudAccountID ?? "local")" }

    public var activeThread: ChatThread? {
        chatThreads.first(where: { $0.id == activeThreadId })
    }

    public func setCloudAccountID(_ id: String?) {
        guard cloudAccountID != id else { return }
        cloudAccountID = id
        chatThreads = []
        feedItems = []
        activeThreadId = ""
        loadChatThreads()
    }

    public func loadChatThreads() {
        guard let data = UserDefaults.standard.data(forKey: chatStoreKey),
              let decoded = try? JSONDecoder().decode([ChatThread].self, from: data),
              !decoded.isEmpty else {
            startNewChat()
            return
        }
        chatThreads = decoded.sorted(by: { $0.updatedAt > $1.updatedAt })
        activeThreadId = chatThreads[0].id
        renderActiveThread()
        syncChats()
    }

    private func renderActiveThread() {
        guard let thread = chatThreads.first(where: { $0.id == activeThreadId }) else { return }
        feedItems = thread.messages.map { msg in
            HUDFeedItem(
                kind: msg.role == "user" ? .userCommand : .brobuddyVoice,
                title: msg.role == "user" ? "You" : "BroBuddy",
                detail: msg.text,
                timestamp: Date(timeIntervalSince1970: msg.timestamp)
            )
        }
    }

    private var syncCursorKey: String { "jarvis.chat.sync.cursor.\(cloudAccountID ?? "local")" }
    private var syncTask: Task<Void, Never>?

    public func syncChats() {
        #if os(iOS)
        guard cloudReady, userToken != nil else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in await self?.performChatSync() }
        #endif
    }

    #if os(iOS)
    private func performChatSync() async {
        do {
            let cursor = Int64(UserDefaults.standard.integer(forKey: syncCursorKey))
            let remote = try await ChatSyncService.pull(since: cursor)
            for row in remote { mergeRemote(row) }
            let newest = remote.map(\.seq).max() ?? cursor
            if newest > cursor { UserDefaults.standard.set(Int(newest), forKey: syncCursorKey) }
            var pending = chatThreads.filter { $0.syncDirty }.prefix(20).map(syncPayload)
            for _ in 0..<3 where !pending.isEmpty {
                let results = try await ChatSyncService.push(Array(pending))
                var retry: [[String: Any]] = []
                for result in results {
                    guard let index = chatThreads.firstIndex(where: { $0.id == result.threadId }) else { continue }
                    if result.status == "applied" {
                        chatThreads[index].syncDirty = false
                        if let version = result.version { chatThreads[index].syncVersion = version }
                    } else if result.status == "conflict", let server = result.server {
                        mergeRemote(server)
                        if let merged = chatThreads.first(where: { $0.id == result.threadId }) {
                            retry.append(syncPayload(merged))
                        }
                    }
                }
                pending = retry
            }
            persistThreadsImmediately()
        } catch { /* Offline is expected; dirty threads remain queued. */ }
    }

    private func syncPayload(_ thread: ChatThread) -> [String: Any] {
        let messages = thread.messages.filter { $0.role == "user" || $0.role == "jarvis" }.map {
            ["id": $0.id, "role": $0.role == "jarvis" ? "assistant" : "user", "text": $0.text, "timestamp": $0.timestamp] as [String: Any]
        }
        return ["thread_id": thread.id, "title": thread.title, "messages": messages,
                "client_updated_at": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: thread.updatedAt)),
                "base_version": thread.syncVersion, "deleted": thread.syncDeletedAt != nil]
    }

    private func mergeRemote(_ row: ChatSyncService.RemoteThread) {
        guard let id = UUID(uuidString: row.threadId) else { return }
        _ = id
        guard let index = chatThreads.firstIndex(where: { $0.id == row.threadId }) else {
            let messages = row.messages.map { ChatMessage(id: $0.id, role: $0.role == "assistant" ? "jarvis" : "user", text: $0.text, timestamp: $0.timestamp) }
            chatThreads.append(ChatThread(id: row.threadId, title: row.title, messages: messages, updatedAt: Date().timeIntervalSince1970, syncVersion: row.version, syncDirty: false, syncDeletedAt: row.deleted ? Date().timeIntervalSince1970 : nil))
            return
        }
        if chatThreads[index].syncDirty {
            let remoteMessages = row.messages.map { ChatMessage(id: $0.id, role: $0.role == "assistant" ? "jarvis" : "user", text: $0.text, timestamp: $0.timestamp) }
            chatThreads[index].messages = Self.mergeMessages(local: chatThreads[index].messages, remote: remoteMessages)
            chatThreads[index].syncVersion = row.version
        } else {
            chatThreads[index].title = row.title
            chatThreads[index].messages = row.messages.map { ChatMessage(id: $0.id, role: $0.role == "assistant" ? "jarvis" : "user", text: $0.text, timestamp: $0.timestamp) }
            chatThreads[index].syncVersion = row.version
        }
        chatThreads[index].syncDeletedAt = row.deleted ? Date().timeIntervalSince1970 : nil
        if row.deleted { chatThreads[index].syncDirty = false }
        if activeThreadId == row.threadId { renderActiveThread() }
    }
    #endif

    /// Union of local and remote messages by id; local wins. Duplicate ids on either side
    /// (possible in synced data) keep the last copy instead of crashing.
    nonisolated static func mergeMessages(local: [ChatMessage], remote: [ChatMessage]) -> [ChatMessage] {
        let localById = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let remoteById = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        return Array(remoteById.merging(localById) { _, local in local }.values)
            .sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
    }

    public func startNewChat() {
        saveChatThreads()
        let thread = ChatThread(
            id: UUID().uuidString,
            title: "Chat \(chatThreads.count + 1)",
            messages: [],
            updatedAt: Date().timeIntervalSince1970,
            syncVersion: 0,
            syncDirty: true
        )
        chatThreads.insert(thread, at: 0)
        activeThreadId = thread.id
        feedItems.removeAll()
        terminalBuffers.removeAll()
    }

    public func switchToThread(_ id: String) {
        saveChatThreads()
        guard let thread = chatThreads.first(where: { $0.id == id }) else { return }
        activeThreadId = id
        feedItems = thread.messages.map { msg in
            HUDFeedItem(
                kind: msg.role == "user" ? .userCommand : .brobuddyVoice,
                title: msg.role == "user" ? "You" : "BroBuddy",
                detail: msg.text,
                timestamp: Date(timeIntervalSince1970: msg.timestamp)
            )
        }
        terminalBuffers.removeAll()
    }

    public func persistChatMessage(role: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if chatThreads.isEmpty { startNewChat() }
        guard let idx = chatThreads.firstIndex(where: { $0.id == activeThreadId }) else { return }
        chatThreads[idx].messages.append(ChatMessage(role: role, text: trimmed, timestamp: Date().timeIntervalSince1970))
        chatThreads[idx].syncDirty = true
        chatThreads[idx].syncDeletedAt = nil
        if chatThreads[idx].messages.count == 1 {
            chatThreads[idx].title = String(trimmed.prefix(42))
        }
        chatThreads[idx].updatedAt = Date().timeIntervalSince1970
        saveChatThreads()
        syncChats()
    }

    public func deleteThread(_ id: String) {
        guard let index = chatThreads.firstIndex(where: { $0.id == id }) else { return }
        chatThreads[index].messages.removeAll()
        chatThreads[index].syncDeletedAt = Date().timeIntervalSince1970
        chatThreads[index].syncDirty = true
        if macLinked { sendPacket(.forgetConversation(id, userToken: userToken)) }
        if activeThreadId == id {
            if let first = chatThreads.first(where: { $0.id != id }) {
                switchToThread(first.id)
            } else {
                startNewChat()
            }
        }
        persistThreadsImmediately()
        syncChats()
    }

    private func persistThreadsImmediately() {
        var threads = chatThreads
        if threads.count > 30 { threads = Array(threads.prefix(30)) }
        if let data = try? JSONEncoder().encode(threads) {
            UserDefaults.standard.set(data, forKey: chatStoreKey)
        }
    }

    private func saveChatThreads() {
        // Debounce: rapid-fire messages during a task collapse into one write.
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            var threads = self.chatThreads
            if threads.count > 30 { threads = Array(threads.prefix(30)) }
            if let data = try? JSONEncoder().encode(threads) {
                UserDefaults.standard.set(data, forKey: self.chatStoreKey)
                #if os(iOS)
                self.syncChats()
                #endif
            }
        }
    }

    private let urlSession: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var currentSettings: ServerConnectionSettings?
    private var isManuallyDisconnected: Bool = false
    private var lastTerminalPaint: TimeInterval = 0
    private var saveTask: Task<Void, Never>?

    /// Voice packets sent before the server saw our interrupt are dropped until it confirms.
    private var awaitingInterruptAck = false
    private var interruptAckTask: Task<Void, Never>?

    public init(audioPlayer: AudioPlayerService, session: URLSession = .shared) {
        self.audioPlayer = audioPlayer
        self.urlSession = session
        audioPlayer.onInterrupt = { [weak self] wasPlaying in self?.sendInterrupt(wasPlaying: wasPlaying) }
    }

    /// Barge-in: ask the server to stop this run's speech. The task itself keeps running;
    /// a new command still cancels it through the normal path.
    private func sendInterrupt(wasPlaying: Bool) {
        let busy = executionState != .idle && executionState != .disconnected
        guard macLinked, webSocketTask != nil, wasPlaying || busy else { return }
        sendPacket(OutboundAgentPacket(type: "interrupt"))
        awaitingInterruptAck = true
        interruptAckTask?.cancel()
        interruptAckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)  // older servers never confirm
            guard !Task.isCancelled else { return }
            self?.awaitingInterruptAck = false
        }
    }

    public func connect(using settings: ServerConnectionSettings) {
        disconnect(manual: false)
        currentSettings = settings
        isManuallyDisconnected = false
        lastError = nil

        guard let wsURL = settings.agentWebSocketURL else {
            lastError = "Invalid agent WebSocket URL."
            return
        }

        var request = URLRequest(url: wsURL)
        request.timeoutInterval = 15
        settings.authorize(&request)

        let task = urlSession.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        self.webSocketTask = task
        task.resume()

        // The Mac and Windows apps trust the link right away. The phone waits for the
        // computer's welcome packet, and works on its own until then.
        #if os(iOS)
        macLinked = false
        #else
        macLinked = true
        #endif
        refreshLinkState()

        startReceiveLoop(for: task)
        startPingLoop()
    }

    public func disconnect(manual: Bool = true) {
        if manual {
            isManuallyDisconnected = true
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil

        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        macLinked = false
        refreshLinkState()
    }

    /// Tells the client whether the phone itself is signed in to BroBuddy cloud.
    public func setCloudReady(_ ready: Bool) {
        cloudReady = ready
        refreshLinkState()
        #if DEBUG
        if let scene = ScreenshotDemo.scene {
            let exchange = ScreenshotDemo.exchange(for: scene)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                feedItems.append(HUDFeedItem(kind: .userCommand, title: "You", detail: exchange.ask))
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                feedItems.append(HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: exchange.reply))
            }
            return
        }
        #endif
        if ready { syncChats() }
    }

    private var notReadyMessage: String {
        #if os(iOS)
        return "Sign in to chat on this phone, or connect your computer in Settings."
        #else
        return "Not connected to BroBuddy. Reconnect before sending a command."
        #endif
    }

    private func refreshLinkState() {
        #if os(iOS)
        isConnected = macLinked || cloudReady
        #else
        isConnected = macLinked
        #endif
        if isConnected {
            if executionState == .disconnected { executionState = .idle }
        } else {
            executionState = .disconnected
        }
    }

    #if os(iOS)
    /// One turn without a computer: ticket, then the cloud chat function. Text only.
    private func runCloudChat(text: String, attachments: [FileAttachment]) {
        var prompt = text.isEmpty ? "Please review the attached files." : text
        for file in attachments {
            guard let body = file.contentText, !body.isEmpty else { continue }
            prompt += "\n\n[Attached file: \(file.name)]\n" + String(body.prefix(12_000))
        }
        // Everything before this message in the active chat, then the message itself.
        var history: [CloudChatService.Turn] = []
        if let thread = activeThread {
            var past = thread.messages
            if past.last?.role == "user" { past.removeLast() }
            history = past.suffix(CloudChatService.maxTurns - 1).map {
                CloudChatService.Turn(role: $0.role == "user" ? "user" : "assistant", text: $0.text)
            }
        }
        history.append(CloudChatService.Turn(role: "user", text: prompt))
        let language = appLanguage

        executionState = .thinking
        cloudTask = Task { [weak self] in
            do {
                let reply = try await CloudChatService.reply(history: history, language: language)
                guard !Task.isCancelled else { return }
                self?.finishCloudTurn(reply: reply, error: nil)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finishCloudTurn(reply: nil, error: error.localizedDescription)
            }
        }
    }

    private func finishCloudTurn(reply: String?, error: String?) {
        cloudTask = nil
        executionState = .idle
        if let reply {
            lastError = nil
            persistChatMessage(role: "jarvis", text: reply)
            appendFeedItem(HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy", detail: reply))
            if speakReplies { audioPlayer.speakReply(reply) }
        } else if let error {
            lastError = error
            appendFeedItem(HUDFeedItem(kind: .error, title: "BroBuddy", detail: error))
        }
        onCloudTurnFinished?()
    }
    #endif

    // MARK: - Outbound Agent Commands & Security Gatekeeper Responses

    public func sendCommand(_ text: String, attachments: [FileAttachment] = [], documents: [URL] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty || !documents.isEmpty else { return }
        #if os(iOS)
        // One cloud turn at a time: a second send would cancel a turn whose quota is already spent.
        if cloudTask != nil && !macLinked {
            lastError = "BroBuddy is still answering. Wait a moment, then send again."
            return
        }
        #endif
        guard isConnected else {
            lastError = notReadyMessage
            executionState = .disconnected
            return
        }
        // De-dupe only the same-frame double dispatch (PTT stop fires both a
        // return value and the callback). A real repeat typed a moment later
        // must go through, so the window stays under a tenth of a second.
        let now = Date().timeIntervalSince1970
        if trimmed == lastSentCommandText, now - lastSentCommandAt < 0.1, attachments.isEmpty { return }
        audioPlayer.stopPlayback()
        #if os(macOS)
        voiceMutedUntil = 0
        #endif
        lastSentCommandText = trimmed
        lastSentCommandAt = now

        let files = attachments.map(\.name) + documents.map(\.lastPathComponent)
        let fallback = documents.isEmpty ? "Process attached file(s)" : (appLanguage == "vi" ? "Tóm tắt tài liệu này" : "Summarize this document")
        let displayCommand = files.isEmpty
            ? trimmed
            : (trimmed.isEmpty ? fallback : trimmed) + " 📎 [\(files.joined(separator: ", "))]"

        appendFeedItem(
            HUDFeedItem(
                kind: .userCommand,
                title: "You",
                detail: displayCommand
            )
        )
        persistChatMessage(role: "user", text: displayCommand)
        #if os(iOS)
        if !macLinked {
            runCloudChat(text: trimmed, attachments: attachments)
            return
        }
        #endif
        executionState = .thinking
        // With documents and no question the server picks the summary directive in the right language.
        let effectiveText = trimmed.isEmpty && documents.isEmpty ? "Please review and process the attached files." : trimmed
        var packet = OutboundAgentPacket.command(effectiveText, language: appLanguage, userToken: userToken,
                                                 attachments: attachments, conversationId: activeThreadId)
        #if os(macOS)
        packet.mode = GuideSession.shared.mode.rawValue
        if !documents.isEmpty { packet.documents = documents.prefix(3).map { .init(path: $0.path) } }
        #endif
        sendPacket(packet)
    }

    /// Sends an operator decision (`APPROVE`, `DENY`, or `SECURE_INPUT`) to resolve a paused HITL action.
    /// Note: `secretValue` is transmitted directly to `SecurityGatekeeper` and NEVER stored in HUD feed history.
    public func submitSecurityDecision(
        requestId: String,
        decision: SecurityApprovalDecision,
        secretValue: String? = nil,
        userNote: String = ""
    ) {
        let packet = OutboundAgentPacket.approvalResponse(
            requestId: requestId,
            decision: decision,
            secretValue: secretValue,
            userNote: userNote
        )
        sendPacket(packet)

        pendingApprovals.removeAll { $0.requestId == requestId }
        activeApprovalModal = pendingApprovals.first

        let redactedSummary: String
        switch decision {
        case .approve:
            redactedSummary = feedText("You said yes.", "Bạn đã đồng ý.")
        case .deny:
            redactedSummary = feedText("You said no.", "Bạn đã từ chối.")
        case .secureInput:
            redactedSummary = feedText("You typed the secret privately. The AI never sees it.", "Bạn đã nhập bí mật riêng tư. AI không bao giờ thấy nó.")
        }

        appendFeedItem(
            HUDFeedItem(
                kind: .securityAlert,
                title: "Your answer",
                detail: redactedSummary
            )
        )

        if pendingApprovals.isEmpty {
            executionState = .executingTool
        }
    }

    public func cancelCurrentTask() {
        if cloudTask != nil {
            cloudTask?.cancel()
            cloudTask = nil
            executionState = .idle
            appendStopped(feedText("Message cancelled.", "Đã hủy tin nhắn."))
            return
        }
        sendPacket(.cancel())
        appendFeedItem(
            HUDFeedItem(
                kind: .systemStatus,
                title: "Stopping",
                detail: feedText("Stopping now…", "Đang dừng…")
            )
        )
    }

    public func clearFeed() {
        feedItems.removeAll()
    }

    public func sendPacket(_ packet: OutboundAgentPacket) {
        guard let task = webSocketTask, macLinked else {
            lastError = "Not connected to /ws/agent."
            return
        }
        guard let data = try? JSONEncoder().encode(packet),
              let jsonString = String(data: data, encoding: .utf8) else {
            return
        }

        task.send(.string(jsonString)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.handleConnectionFailure(error)
                }
            }
        }
    }

    // MARK: - Inbound Event Handling

    /// Briefing and alert cards arrive outside any task; they must not touch executionState.
    static let passiveToolNames: Set<String> = [
        "jarvis_briefing", "jarvis_alert", "jarvis_card",
        "brobuddy_briefing", "brobuddy_alert", "brobuddy_card"
    ]

    #if os(macOS)
    var onCompanionEvent: ((CompanionEvent) -> Void)?
    /// Wave 3: a reminder rang (the desktop companion shows it).
    var onReminderDue: ((ReminderDue) -> Void)?

    /// Snooze / Done from the companion's reminder bubble.
    func reminderChoice(_ due: ReminderDue, _ choice: ReminderChoice) async {
        guard let settings = currentSettings else { return }
        let api = LocalServerRedirectBlocker.client
        switch choice {
        case .snooze(let minutes): _ = try? await api.snoozeReminder(due.id, minutes: minutes, using: settings)
        case .done: _ = try? await api.finishReminder(due.id, using: settings)
        case .dismiss: break
        }
    }
    /// Wave 2: modes, walkthroughs, previews, pause.
    var onGuideEvent: ((GuideEvent) -> Void)?

    /// Small JSON control frames (set_mode, walkthrough_*, preview_response, user_activity).
    /// Dropped silently when not linked: none of them is worth an error banner.
    func sendJSON(_ frame: [String: Any]) {
        guard let task = webSocketTask, macLinked, JSONSerialization.isValidJSONObject(frame),
              let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }
    /// Server-side "stop everything" (this Mac, the phone or any client). Argument: reason.
    var onStopAll: ((String) -> Void)?
    /// (true on start / false on end, source).
    var onScreenCapture: ((Bool, String) -> Void)?
    /// After a stop, replies already in flight stay silent until the next command.
    private var voiceMutedUntil: TimeInterval = 0
    private var voiceMuted: Bool { ProcessInfo.processInfo.systemUptime < voiceMutedUntil }

    /// Stop everything, local: silence now and keep replies already in flight silent.
    func silenceForStop() {
        audioPlayer.stopPlayback()
        voiceMutedUntil = ProcessInfo.processInfo.systemUptime + 5
    }

    /// Stop everything, local: the server denies pending approvals; the cards close as denied
    /// here without sending anything per card.
    func closeApprovalsAsDenied() {
        let denied = pendingApprovals.count
        pendingApprovals.removeAll()
        activeApprovalModal = nil
        if macLinked { executionState = .idle }
        appendFeedItem(HUDFeedItem(kind: denied > 0 ? .securityAlert : .systemStatus, title: "Stopped",
                                   detail: denied > 0 ? feedText("Stopped everything and said no to \(denied) waiting request(s).", "Đã dừng mọi việc và từ chối \(denied) yêu cầu đang chờ.")
                                                      : feedText("Stopped everything.", "Đã dừng mọi việc.")))
    }

    /// Tells the server: over the live socket when linked, else (or if that send fails) by HTTP.
    func sendStopAll() {
        let viaHTTP = { [weak self] in
            guard let self, let settings = self.currentSettings else { return }
            let token = self.userToken
            Task {
                _ = try? await LocalServerRedirectBlocker.client.performRequest(
                    path: "/api/agent/stop_all", method: "POST", body: Data("{}".utf8), userToken: token, settings: settings)
            }
        }
        guard macLinked, let task = webSocketTask,
              let data = try? JSONEncoder().encode(OutboundAgentPacket(type: "stop_all")),
              let text = String(data: data, encoding: .utf8) else { return viaHTTP() }
        task.send(.string(text)) { error in
            if error != nil { Task { @MainActor in viaHTTP() } }
        }
    }

    /// The ambient endpoint dispatches the chat turn with server-held context and
    /// taint. Never send a second command or trust a filename as user instructions.
    func sendSuggestion(_ suggestion: CompanionSuggestion, action: CompanionSuggestion.Action) async {
        guard let settings = currentSettings, macLinked, suggestion.actions.contains(action) else { return }
        let account = cloudAccountID
        do {
            try await LocalServerRedirectBlocker.client.acceptSuggestion(id: suggestion.id, action: action.id,
                                                                         userToken: userToken, using: settings)
            guard account == cloudAccountID, currentSettings == settings else { return }
            let text = "\(suggestion.title): \(action.label)"
            appendFeedItem(HUDFeedItem(kind: .userCommand, title: "You", detail: text))
            persistChatMessage(role: "user", text: text)
        } catch {
            guard account == cloudAccountID else { return }
            let message = Phase4.message(error, vi: appLanguage == "vi")
            lastError = message
            appendFeedItem(HUDFeedItem(kind: .error, title: "BroBuddy", detail: message))
        }
    }
    #else
    private var voiceMuted: Bool { false }
    #endif

    public func processInboundJSONData(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }
        #if os(macOS)
        if type == "connected" || type == "status" { ApprovalModeStore.shared.receive(object["approval_mode"]) }
        switch type {
        case "approval_mode":
            ApprovalModeStore.shared.receive(object["approval_mode"])
            return
        case "self_aside":
            // Wave 5: the agent is about to click or type under BroBuddy's windows.
            if object["focus_behind"] as? Bool == true { BroBuddyWindows.yieldFocus() }
            BroBuddyWindows.stepAside(object["hidden"] as? Bool == true, ttlMs: GuideWire.int(object["ttl_ms"]) ?? 0)
            return
        case "mascot_pose", "draw_strokes", "draw_clear", "ambient_suggestion", "security_shield", "macro_recording":
            if let event = CompanionEvent.decode(data) { onCompanionEvent?(event) }
            return
        case let t where GuideWire.inbound.contains(t):
            if let event = GuideWire.parse(object) { onGuideEvent?(event) }
            return
        case "action_step":
            FastSession.shared.receive(object) // wave 5 live step ticker
            return
        case "stop_all":
            onStopAll?(String((object["reason"] as? String ?? "").prefix(200)))
            return
        case "reminder_due":
            // Wave 3: the companion pops up; with no companion, a notification.
            if let due = ReminderDue.decode(data) {
                if let show = onReminderDue { show(due) } else { ReminderNotifier.post(due) }
            }
            return
        case "reminders_changed":
            NotificationCenter.default.post(name: .brobuddyRemindersChanged, object: nil)
            return
        case "document_reading":
            if let card = DocumentCard.decode(data) {
                appendFeedItem(HUDFeedItem(kind: .systemStatus, title: DocumentCard.feedTitle, detail: card.name,
                                           hudPayload: String(data: data, encoding: .utf8)))
            }
            return
        case "screen_capture":
            if let phase = object["phase"] as? String, phase == "start" || phase == "end" {
                onScreenCapture?(phase == "start", String((object["source"] as? String ?? "").prefix(64)))
            }
            return
        default: break
        }
        #endif
        if type == "pointer" {
            #if os(macOS)
            PointerOverlayController.shared.show(payload: object)
            #endif
            return
        }
        if type == "voice", object["passive"] as? Bool == true {
            // Speech outside a task (morning briefing): play it, but no busy state and no chat history.
            let text = object["text"] as? String ?? ""
            let audioBase64 = object["audio"] as? String ?? ""
            appendFeedItem(HUDFeedItem(kind: .brobuddyVoice, title: "BroBuddy",
                                       detail: text.isEmpty ? feedText("Speaking…", "Đang nói…") : text,
                                       audioBase64: audioBase64))
            if awaitingInterruptAck || voiceMuted { return }
            if !audioBase64.isEmpty {
                audioPlayer.playBase64Audio(audioBase64, text: text)
            } else {
                audioPlayer.enqueueSpeech(text)
            }
            return
        }
        if type == "voice_interrupted" {
            // The server stopped this reply (maybe for another device): flush local audio.
            awaitingInterruptAck = false
            interruptAckTask?.cancel()
            audioPlayer.stopPlayback()
            return
        }
        guard let event = InboundAgentEvent.parse(jsonData: data) else { return }
        handleInboundEvent(event)
    }

    public func handleInboundEvent(_ event: InboundAgentEvent) {
        switch event {
        case .connected(let server, _, _):
            serverName = server
            macLinked = true
            refreshLinkState()
            executionState = pendingApprovals.isEmpty ? .idle : .awaitingApproval
            // No chat bubble: the Online badge already says it, and every reconnect would add one.

        case .status(let status, let command):
            if command?.hasPrefix("Executing: ") == true {
                audioPlayer.stopPlayback()
            }
            switch status.lowercased() {
            case "running", "thinking":
                executionState = .thinking
            case "idle", "completed", "cancelled":
                executionState = pendingApprovals.isEmpty ? .idle : .awaitingApproval
            default:
                break
            }
            if let command, !command.isEmpty {
                appendFeedItem(
                    HUDFeedItem(
                        kind: .systemStatus,
                        title: feedText("Status", "Trạng thái"),
                        detail: command
                    )
                )
            }

        case .thought(let text):
            guard !text.isEmpty else { return }
            executionState = .thinking
            appendFeedItem(
                HUDFeedItem(
                    kind: .agentThought,
                    title: "Thinking",
                    detail: text
                )
            )

        case .toolCall(let toolName, let argsSummary):
            executionState = .executingTool
            appendFeedItem(
                HUDFeedItem(
                    kind: .toolCall,
                    title: "TOOL // \(toolName.uppercased())",
                    detail: argsSummary
                )
            )

        case .toolResult(let toolName, let success, let output, let hud):
            if !Self.passiveToolNames.contains(toolName) {
                executionState = pendingApprovals.isEmpty ? .thinking : .awaitingApproval
            }
            appendFeedItem(
                HUDFeedItem(
                    kind: success ? .toolResult : .error,
                    title: "\(success ? "OK" : "ERR") // \(toolName.uppercased())",
                    detail: Self.hudDisplayText(toolName: toolName, output: output, success: success),
                    hudPayload: hud ?? Self.hudPayload(toolName: toolName, output: output)
                )
            )

        case .voice(let text, let audioBase64, _):
            executionState = .speaking
            persistChatMessage(role: "jarvis", text: text)
            appendFeedItem(
                HUDFeedItem(
                    kind: .brobuddyVoice,
                    title: "BroBuddy",
                    detail: text.isEmpty ? feedText("Speaking…", "Đang nói…") : text,
                    audioBase64: audioBase64
                )
            )
            if awaitingInterruptAck || voiceMuted {
                break  // sent before the server saw our interrupt or stop; the text stays in the chat
            } else if !audioBase64.isEmpty {
                audioPlayer.playBase64Audio(audioBase64, text: text)
            } else {
                audioPlayer.enqueueSpeech(text)
            }

        case .terminalStream(let sessionId, let toolName, let stream, let text):
            guard !text.isEmpty else { break }
            executionState = .executingTool
            let key = sessionId.isEmpty ? toolName : sessionId
            let existing = terminalBuffers[key] ?? ""
            var combined = existing + text
            if combined.count > 20000 {
                combined = String(combined.suffix(20000))
            }
            terminalBuffers[key] = combined
            // Throttle UI rewrites: only refresh the visible card at most
            // ~4x/sec so a fast stream doesn't re-render the feed per chunk.
            let now = Date().timeIntervalSince1970
            if now - lastTerminalPaint >= 0.25 {
                lastTerminalPaint = now
                if let last = feedItems.last, last.kind == .terminalOutput, last.title.hasSuffix(key.suffix(8)) {
                    feedItems[feedItems.count - 1] = HUDFeedItem(
                        id: last.id,
                        kind: .terminalOutput,
                        title: "TERMINAL // \(key.suffix(8)) [\(stream)]",
                        detail: combined.suffix(1500).description,
                        timestamp: Date()
                    )
                } else {
                    appendFeedItem(
                        HUDFeedItem(
                            kind: .terminalOutput,
                            title: "TERMINAL // \(key.suffix(8)) [\(stream)]",
                            detail: text
                        )
                    )
                }
            }

        case .approvalRequired(let approvalRequest):
            executionState = .awaitingApproval
            if !pendingApprovals.contains(where: { $0.requestId == approvalRequest.requestId }) {
                pendingApprovals.append(approvalRequest)
            }
            activeApprovalModal = pendingApprovals.first
            appendFeedItem(
                HUDFeedItem(
                    kind: .securityAlert,
                    title: "Needs your OK",
                    detail: feedText("Waiting for your OK: ", "Đang chờ bạn đồng ý: ") + approvalRequest.reason
                )
            )

        case .approvalResolved(let requestId, let decision):
            pendingApprovals.removeAll { $0.requestId == requestId }
            activeApprovalModal = pendingApprovals.first
            if pendingApprovals.isEmpty && executionState == .awaitingApproval {
                executionState = .idle
            }
            appendFeedItem(
                HUDFeedItem(
                    kind: .securityAlert,
                    title: "Answered",
                    detail: Self.resolvedText(decision, vi: appLanguage == "vi")
                )
            )

        case .taskCompleted(let summary):
            executionState = .idle
            persistChatMessage(role: "jarvis", text: summary)
            appendFeedItem(
                HUDFeedItem(
                    kind: .systemStatus,
                    title: "TASK COMPLETE", // GuideSurfaces matches this key; the chat shows the detail
                    detail: summary.isEmpty ? feedText("All done!", "Xong rồi!") : summary
                )
            )

        case .taskCancelled:
            audioPlayer.stopPlayback()
            executionState = .idle
            appendStopped(feedText("Stopped.", "Đã dừng."))

        case .taskError(let message), .error(let message):
            lastError = message
            executionState = .idle
            appendFeedItem(
                HUDFeedItem(
                    kind: .error,
                    title: "BroBuddy",
                    detail: message
                )
            )

        case .pong:
            break
        }
    }

    /// Chat-feed copy in the app language (EN/VI); tool keys like "TOOL // NAME" stay machine-readable.
    private func feedText(_ en: String, _ vi: String) -> String { appLanguage == "vi" ? vi : en }

    nonisolated static func resolvedText(_ decision: String, vi: Bool) -> String {
        switch decision.lowercased() {
        case "approve", "approved", "allow", "allowed": return vi ? "Đã đồng ý." : "Approved."
        case "deny", "denied", "reject", "rejected": return vi ? "Đã từ chối." : "Declined."
        case "timeout", "expired": return vi ? "Hết thời gian chờ, BroBuddy không làm." : "Timed out, so BroBuddy didn't do it."
        default: return vi ? "Đã trả lời." : "Answered."
        }
    }

    // MARK: - Internal Loops

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            self.processInboundJSONData(data)
                        }
                    case .data(let binaryData):
                        self.processInboundJSONData(binaryData)
                    @unknown default:
                        break
                    }
                } catch {
                    if !Task.isCancelled {
                        self.handleConnectionFailure(error)
                    }
                    break
                }
            }
        }
    }

    private func startPingLoop() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, let self, self.macLinked else { break }
                self.sendPacket(.ping())
            }
        }
    }

    private static func hudDisplayText(toolName: String, output: String, success: Bool) -> String {
        guard success, !output.isEmpty,
              let data = output.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hud = obj["hud"] as? [String: Any],
              let type = hud["type"] as? String else {
            return output.isEmpty ? (success ? "Completed." : "Failed.") : output
        }
        switch type {
        case "weather":
            return (obj["summary"] as? String) ?? output
        case "pictures":
            return (obj["summary"] as? String) ?? output
        default:
            return (obj["summary"] as? String) ?? output
        }
    }

    /// Extract the raw `hud` object as a JSON string when present, else nil.
    private static func hudPayload(toolName: String, output: String) -> String? {
        guard !output.isEmpty,
              let data = output.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hud = obj["hud"],
              JSONSerialization.isValidJSONObject(hud),
              let hudData = try? JSONSerialization.data(withJSONObject: hud),
              let str = String(data: hudData, encoding: .utf8) else {
            return nil
        }
        return str
    }

    /// One friendly line per stop: "Stopping…" turns into the result, and a declined request that
    /// stopped the task says both in one line instead of three ("Declined" / "Stopped" / "Cancelled").
    func appendStopped(_ detail: String) {
        if let last = feedItems.last {
            if last.kind == .systemStatus, ["Stopping", "Stopped"].contains(last.title) {
                feedItems[feedItems.count - 1] = HUDFeedItem(kind: .systemStatus, title: "Stopped", detail: detail)
                return
            }
            if last.kind == .securityAlert, last.title == "Answered", last.detail == Self.resolvedText("deny", vi: appLanguage == "vi") {
                feedItems[feedItems.count - 1] = HUDFeedItem(kind: .securityAlert, title: "Answered",
                                                             detail: feedText("Declined, so BroBuddy stopped.", "Đã từ chối nên BroBuddy dừng lại."))
                return
            }
        }
        appendFeedItem(HUDFeedItem(kind: .systemStatus, title: "Stopped", detail: detail))
    }

    private func appendFeedItem(_ item: HUDFeedItem) {
        feedItems.append(item)
        if feedItems.count > 250 {
            feedItems.removeFirst(feedItems.count - 250)
        }
    }

    private func handleConnectionFailure(_ error: Error) {
        guard !isManuallyDisconnected else { return }
        macLinked = false
        refreshLinkState()
        // A computer that is off is not an error when the phone can still chat.
        if !isConnected {
            lastError = error.localizedDescription
        } else if cloudTask == nil {
            // The link dropped mid-task; the phone is idle and ready on its own.
            executionState = .idle
        }

        guard let settings = currentSettings, settings.autoReconnect else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, !self.isManuallyDisconnected else { return }
            self.connect(using: settings)
        }
    }
}
