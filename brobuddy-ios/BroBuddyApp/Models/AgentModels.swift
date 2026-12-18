import Foundation
import CoreGraphics

/// Decision types supported by the Human-in-the-Loop (HITL) Security Gatekeeper.
public enum SecurityApprovalDecision: String, Codable, CaseIterable, Sendable {
    case approve = "APPROVE"
    case deny = "DENY"
    case secureInput = "SECURE_INPUT"
}

/// Severity level for a Security Gatekeeper interception.
public enum SecuritySeverityLevel: String, Codable, CaseIterable, Sendable {
    case low = "LOW"
    case medium = "MEDIUM"
    case high = "HIGH"
    case critical = "CRITICAL"

    public static func from(raw: String) -> SecuritySeverityLevel {
        SecuritySeverityLevel(rawValue: raw.uppercased()) ?? .high
    }
}

/// Optional bounding box highlighting the sensitive UI element on the Mac display.
public struct HighlightBoundingBox: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Represents a paused HITL Security Gatekeeper request requiring real-time operator authorization.
public struct SecurityApprovalRequest: Identifiable, Codable, Equatable, Sendable {
    public let requestId: String
    public let toolName: String
    public let toolArgsSummary: String
    public let severity: SecuritySeverityLevel
    public let reason: String
    public let matchedRule: String
    public let createdAt: Double
    public let highlightBox: HighlightBoundingBox?
    public let screenSnapshotBase64: String?
    public let category: String
    public let actionSummary: String
    public let redactedArguments: [String: String]
    /// The policy wants a password, key or code typed through the masked channel.
    public let requiresMaskedInput: Bool

    public var id: String { requestId }

    public init(
        requestId: String,
        toolName: String,
        toolArgsSummary: String,
        severity: SecuritySeverityLevel,
        reason: String,
        matchedRule: String = "",
        createdAt: Double = Date().timeIntervalSince1970,
        highlightBox: HighlightBoundingBox? = nil,
        screenSnapshotBase64: String? = nil,
        category: String? = nil,
        actionSummary: String? = nil,
        redactedArguments: [String: String] = [:],
        requiresMaskedInput: Bool = false
    ) {
        self.requestId = requestId
        self.requiresMaskedInput = requiresMaskedInput
        self.toolName = toolName
        self.toolArgsSummary = toolArgsSummary
        self.severity = severity
        self.reason = reason
        self.matchedRule = matchedRule
        self.createdAt = createdAt
        self.highlightBox = highlightBox
        self.screenSnapshotBase64 = screenSnapshotBase64
        self.category = category ?? (matchedRule.isEmpty ? "SENSITIVE_ACTION" : matchedRule.uppercased())
        self.actionSummary = actionSummary ?? "\(toolName)(\(toolArgsSummary))"
        self.redactedArguments = redactedArguments
    }
}

/// Entry kind in the BroBuddy Voice & Chat HUD live feed.
public enum HUDFeedItemKind: String, Codable, Equatable, Sendable {
    case userCommand = "USER_COMMAND"
    case agentThought = "AGENT_THOUGHT"
    case toolCall = "TOOL_CALL"
    case toolResult = "TOOL_RESULT"
    case terminalOutput = "TERMINAL_OUTPUT"
    case brobuddyVoice = "JARVIS_VOICE"
    case securityAlert = "SECURITY_ALERT"
    case systemStatus = "SYSTEM_STATUS"
    case error = "ERROR"

    public static var voiceResponse: HUDFeedItemKind { .brobuddyVoice }
    public static var systemNotice: HUDFeedItemKind { .systemStatus }
}

/// Represents a chronological event in the BroBuddy HUD stream.
public struct HUDFeedItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: HUDFeedItemKind
    public let title: String
    public let detail: String
    public let timestamp: Date
    public let audioBase64: String?
    /// Machine-readable render payload from in-HUD tools (weather/pictures).
    /// Carried as a raw JSON string so the item stays Codable-light.
    public let hudPayload: String?

    public init(
        id: UUID = UUID(),
        kind: HUDFeedItemKind,
        title: String,
        detail: String,
        timestamp: Date = Date(),
        audioBase64: String? = nil,
        hudPayload: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.timestamp = timestamp
        self.audioBase64 = audioBase64
        self.hudPayload = hudPayload
    }
}

/// Current execution status of the macOS BroBuddy autonomous core.
public enum BroBuddyExecutionState: String, Codable, Equatable, Sendable {
    case disconnected = "DISCONNECTED"
    case idle = "IDLE"
    case listening = "LISTENING"
    case thinking = "THINKING"
    case executingTool = "EXECUTING_TOOL"
    case awaitingApproval = "AWAITING_APPROVAL"
    case speaking = "SPEAKING"
}

/// Outbound JSON packet sent from iPhone to `/ws/agent`.
public struct OutboundAgentPacket: Codable, Equatable, Sendable {
    public let type: String
    public var text: String?
    public var language: String?
    public var requestId: String?
    public var decision: String?
    public var secretValue: String?
    public var userNote: String?
    public var timestamp: Double?
    /// Google-login session token (`jarvis-u-*`), sent with commands for quota.
    public var userToken: String?
    /// Uploaded file attachments (documents, code, images, data)
    public var attachments: [FileAttachment]?
    /// Chat thread id; the server keeps a separate assistant memory per chat.
    public var conversationId: String?
    /// Wave 2 (Mac only): "act" | "preview" | "guide" for this one command. Nil is omitted.
    public var mode: String?
    /// Wave 3 (Mac app only): files the user dropped, read locally by the server with page numbers.
    public var documents: [DocumentRef]?

    public struct DocumentRef: Codable, Equatable, Sendable {
        public let path: String
        public init(path: String) { self.path = path }
    }

    enum CodingKeys: String, CodingKey {
        case type, text, language, mode, documents
        case requestId = "request_id"
        case decision
        case secretValue = "secret_value"
        case userNote = "user_note"
        case timestamp
        case userToken = "user_token"
        case attachments
        case conversationId = "conversation_id"
    }

    public static func command(
        _ text: String,
        language: String = "en",
        userToken: String? = nil,
        attachments: [FileAttachment] = [],
        conversationId: String = ""
    ) -> OutboundAgentPacket {
        OutboundAgentPacket(
            type: "command",
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            language: language,
            userToken: (userToken?.isEmpty == false) ? userToken : nil,
            attachments: attachments.isEmpty ? nil : attachments,
            conversationId: conversationId.isEmpty ? nil : conversationId
        )
    }

    public static func forgetConversation(_ id: String, userToken: String?) -> OutboundAgentPacket {
        OutboundAgentPacket(type: "forget_conversation", userToken: (userToken?.isEmpty == false) ? userToken : nil, conversationId: id)
    }

    public static func approvalResponse(
        requestId: String,
        decision: SecurityApprovalDecision,
        secretValue: String? = nil,
        userNote: String = ""
    ) -> OutboundAgentPacket {
        OutboundAgentPacket(
            type: "approval_response",
            requestId: requestId,
            decision: decision.rawValue,
            secretValue: (secretValue?.isEmpty == false) ? secretValue : nil,
            userNote: userNote
        )
    }

    public static func cancel() -> OutboundAgentPacket {
        OutboundAgentPacket(type: "cancel")
    }

    public static func ping(timestamp: Double = Date().timeIntervalSince1970) -> OutboundAgentPacket {
        OutboundAgentPacket(type: "ping", timestamp: timestamp)
    }
}

/// Parser for inbound JSON packets broadcast by `/ws/agent`.
public enum InboundAgentEvent: Equatable, Sendable {
    case connected(serverName: String, agentReady: Bool, pendingApprovals: Int)
    case status(status: String, command: String?)
    case thought(text: String)
    case toolCall(toolName: String, argsSummary: String)
    case toolResult(toolName: String, success: Bool, output: String, hud: String?)
    case voice(text: String, audioBase64: String, format: String)
    case terminalStream(sessionId: String, toolName: String, stream: String, text: String)
    case approvalRequired(SecurityApprovalRequest)
    case approvalResolved(requestId: String, decision: String)
    case taskCompleted(summary: String)
    case taskCancelled
    case taskError(message: String)
    case pong(timestamp: Double)
    case error(message: String)

    public static func parse(jsonData: Data) -> InboundAgentEvent? {
        guard let rawObject = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let type = rawObject["type"] as? String else {
            return nil
        }

        switch type {
        case "connected":
            let server = rawObject["server"] as? String ?? "BroBuddy-Server"
            let ready = rawObject["agent_ready"] as? Bool ?? true
            let pending = rawObject["pending_approvals"] as? Int ?? 0
            return .connected(serverName: server, agentReady: ready, pendingApprovals: pending)

        case "status":
            let status = rawObject["status"] as? String ?? "idle"
            let command = rawObject["command"] as? String
            return .status(status: status, command: command)

        case "thought":
            let text = (rawObject["thought"] as? String) ?? (rawObject["text"] as? String) ?? ""
            return .thought(text: text)

        case "tool_call":
            let toolName = rawObject["tool_name"] as? String ?? "unknown_tool"
            let argsSummary = Self.formatDictionarySummary(rawObject["args"] ?? rawObject["tool_args"])
            return .toolCall(toolName: toolName, argsSummary: argsSummary)

        case "tool_result":
            let toolName = rawObject["tool_name"] as? String ?? "tool"
            let success = rawObject["success"] as? Bool ?? true
            let output = rawObject["output"] as? String ?? ""
            let hud = rawObject["hud"] as? String
            return .toolResult(toolName: toolName, success: success, output: output, hud: hud)

        case "voice":
            let text = rawObject["text"] as? String ?? ""
            let audioBase64 = rawObject["audio"] as? String ?? ""
            let format = rawObject["format"] as? String ?? "mp3"
            return .voice(text: text, audioBase64: audioBase64, format: format)

        case "terminal_stream":
            let sessionId = rawObject["session_id"] as? String ?? ""
            let toolName = rawObject["tool_name"] as? String ?? "terminal"
            let stream = rawObject["stream"] as? String ?? "stdout"
            let text = rawObject["text"] as? String ?? ""
            return .terminalStream(sessionId: sessionId, toolName: toolName, stream: stream, text: text)

        case "approval_required":
            let requestId = rawObject["request_id"] as? String ?? UUID().uuidString
            let toolName = rawObject["tool_name"] as? String ?? "unknown_tool"
            let argsSummary = Self.formatDictionarySummary(rawObject["tool_args"] ?? rawObject["args"])
            let severityRaw = rawObject["severity"] as? String ?? "HIGH"
            let reason = rawObject["reason"] as? String ?? "Sensitive action requires confirmation."
            let matchedRule = rawObject["matched_rule"] as? String ?? ""
            let createdAt = rawObject["created_at"] as? Double ?? Date().timeIntervalSince1970
            let snapshot = rawObject["screen_snapshot"] as? String

            var highlightBox: HighlightBoundingBox?
            if let boxDict = rawObject["highlight_box"] as? [String: Any],
               let x = Self.asDouble(boxDict["x"]),
               let y = Self.asDouble(boxDict["y"]),
               let w = Self.asDouble(boxDict["width"]),
               let h = Self.asDouble(boxDict["height"]) {
                highlightBox = HighlightBoundingBox(x: x, y: y, width: w, height: h)
            }

            let req = SecurityApprovalRequest(
                requestId: requestId,
                toolName: toolName,
                toolArgsSummary: argsSummary,
                severity: SecuritySeverityLevel.from(raw: severityRaw),
                reason: reason,
                matchedRule: matchedRule,
                createdAt: createdAt,
                highlightBox: highlightBox,
                screenSnapshotBase64: snapshot,
                requiresMaskedInput: rawObject["requires_masked_input"] as? Bool ?? false
            )
            return .approvalRequired(req)

        case "approval_resolved":
            let requestId = rawObject["request_id"] as? String ?? ""
            let decision = rawObject["decision"] as? String ?? "RESOLVED"
            return .approvalResolved(requestId: requestId, decision: decision)

        case "task_completed":
            let summary = rawObject["summary"] as? String ?? "Task completed."
            return .taskCompleted(summary: summary)

        case "task_cancelled":
            return .taskCancelled

        case "task_error":
            let errorMsg = rawObject["error"] as? String ?? "Unknown agent error"
            return .taskError(message: errorMsg)

        case "pong":
            let ts = Self.asDouble(rawObject["timestamp"]) ?? Date().timeIntervalSince1970
            return .pong(timestamp: ts)

        case "error":
            let errorMsg = rawObject["error"] as? String ?? rawObject["message"] as? String ?? "Server error"
            return .error(message: errorMsg)

        default:
            return nil
        }
    }

    private static func asDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    private static func formatDictionarySummary(_ raw: Any?) -> String {
        guard let raw else { return "{}" }
        if let str = raw as? String { return str }
        if JSONSerialization.isValidJSONObject(raw),
           let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return String(describing: raw)
    }
}
