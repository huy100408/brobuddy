import Foundation
import CoreGraphics
import Combine

/// Manages the `/ws/screen` real-time binary screen streaming and remote input channel.
@MainActor
public final class ScreenWebSocketClient: ObservableObject {
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var currentFrame: CGImage?
    @Published public private(set) var remoteScreenSize: CGSize = CGSize(width: 1920, height: 1080)
    @Published public private(set) var targetFPS: Int = 20
    @Published public private(set) var measuredFPS: Double = 0.0
    @Published public private(set) var latencyMs: Int = 0
    @Published public private(set) var lastFrameBytes: Int = 0
    @Published public private(set) var lastError: String?

    private let urlSession: URLSession
    private let frameDecoder = ScreenFrameDecoder()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var currentSettings: ServerConnectionSettings?
    private var isManuallyDisconnected: Bool = false

    private var frameCountWindow: Int = 0
    private var windowStartTimestamp: TimeInterval = Date().timeIntervalSince1970

    public init(session: URLSession = .shared) {
        self.urlSession = session
    }

    public func connect(using settings: ServerConnectionSettings) {
        disconnect(manual: false)
        currentSettings = settings
        isManuallyDisconnected = false
        lastError = nil

        guard let wsURL = settings.screenWebSocketURL else {
            lastError = "Invalid screen WebSocket URL."
            return
        }

        var request = URLRequest(url: wsURL)
        request.timeoutInterval = 15
        settings.authorize(&request)

        let task = urlSession.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        self.webSocketTask = task
        task.resume()

        isConnected = true
        windowStartTimestamp = Date().timeIntervalSince1970
        frameCountWindow = 0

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
        isConnected = false
        measuredFPS = 0.0
    }

    // MARK: - Outbound Remote Touch & Keyboard Events

    public func sendPayload(_ payload: RemoteInputPayload) {
        guard let task = webSocketTask, isConnected else { return }
        guard let data = try? JSONEncoder().encode(payload),
              let jsonText = String(data: data, encoding: .utf8) else {
            return
        }

        task.send(.string(jsonText)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.handleConnectionFailure(error)
                }
            }
        }
    }

    public func sendTap(
        normalizedPoint: CGPoint,
        button: RemoteMouseButton = .left,
        doubleClick: Bool = false
    ) {
        sendPayload(
            .tap(
                normalizedX: Double(normalizedPoint.x),
                normalizedY: Double(normalizedPoint.y),
                button: button,
                doubleClick: doubleClick
            )
        )
    }

    public func sendRightClick(normalizedPoint: CGPoint) {
        sendPayload(
            .rightClick(
                normalizedX: Double(normalizedPoint.x),
                normalizedY: Double(normalizedPoint.y)
            )
        )
    }

    public func sendMove(normalizedPoint: CGPoint) {
        sendPayload(
            .move(
                normalizedX: Double(normalizedPoint.x),
                normalizedY: Double(normalizedPoint.y)
            )
        )
    }

    public func sendDrag(
        from startPoint: CGPoint,
        to endPoint: CGPoint,
        button: RemoteMouseButton = .left,
        duration: Double = 0.22
    ) {
        sendPayload(
            .drag(
                fromX: Double(startPoint.x),
                fromY: Double(startPoint.y),
                toX: Double(endPoint.x),
                toY: Double(endPoint.y),
                button: button,
                duration: duration
            )
        )
    }

    public func sendScroll(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        sendPayload(.scroll(dx: dx, dy: dy))
    }

    public func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        sendPayload(.typeText(text))
    }

    public func sendKey(_ key: String, modifiers: [String] = []) {
        sendPayload(.keyPress(key, modifiers: modifiers))
    }

    public func sendHotkey(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        sendPayload(.hotkey(keys))
    }

    public func sendPing() {
        sendPayload(.ping())
    }

    // MARK: - Internal Loops

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    switch message {
                    case .data(let binaryData):
                        await self.handleBinaryFrame(binaryData)
                    case .string(let text):
                        self.handleTextPacket(text)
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
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self, self.isConnected else { break }
                self.sendPing()
            }
        }
    }

    private func handleBinaryFrame(_ data: Data) async {
        guard let decoded = await frameDecoder.decodeFrame(data) else { return }
        currentFrame = decoded.image
        lastFrameBytes = decoded.byteSize
        if remoteScreenSize.width <= 1 || remoteScreenSize.height <= 1 {
            remoteScreenSize = CGSize(width: decoded.pixelWidth, height: decoded.pixelHeight)
        }

        frameCountWindow += 1
        let now = Date().timeIntervalSince1970
        let elapsed = now - windowStartTimestamp
        if elapsed >= 1.0 {
            measuredFPS = Double(frameCountWindow) / elapsed
            frameCountWindow = 0
            windowStartTimestamp = now
        }
    }

    private func handleTextPacket(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "init":
            if let initPacket = try? JSONDecoder().decode(ScreenInitPacket.self, from: data) {
                remoteScreenSize = CGSize(width: initPacket.width, height: initPacket.height)
                targetFPS = initPacket.fps
            }
        case "pong":
            if let sentTs = json["timestamp"] as? Double, sentTs > 0 {
                let rttMs = Int((Date().timeIntervalSince1970 - sentTs) * 1000.0)
                latencyMs = max(1, min(rttMs, 9999))
            }
        case "error":
            if let msg = json["error"] as? String {
                lastError = msg
            }
        default:
            break
        }
    }

    private func handleConnectionFailure(_ error: Error) {
        guard !isManuallyDisconnected else { return }
        isConnected = false
        measuredFPS = 0.0
        lastError = error.localizedDescription

        guard let settings = currentSettings, settings.autoReconnect else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, !self.isManuallyDisconnected else { return }
            self.connect(using: settings)
        }
    }
}
