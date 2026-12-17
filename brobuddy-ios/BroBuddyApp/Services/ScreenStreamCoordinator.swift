import Foundation
import Combine

/// Pure decision: should the `/ws/screen` socket be open right now?
/// The server captures and JPEG-encodes at up to 20 fps for as long as ANY client is
/// attached, and the HUD decodes every frame, so the socket must only exist while a
/// view that shows frames (or a point-and-ask capture) is on screen and visible.
public struct ScreenStreamGate: Equatable {
    public private(set) var consumers: Set<UUID> = []
    public var appLive: Bool

    public init(appLive: Bool = true) { self.appLive = appLive }

    public var shouldStream: Bool { appLive && !consumers.isEmpty }

    public mutating func acquire(_ id: UUID) { consumers.insert(id) }
    public mutating func release(_ id: UUID) { consumers.remove(id) }
}

/// What the coordinator drives. `ScreenWebSocketClient` conforms in an extension below,
/// tests use a fake.
@MainActor
public protocol ScreenStreamControlling: AnyObject {
    func startStreaming(using settings: ServerConnectionSettings)
    func stopStreaming()
}

extension ScreenWebSocketClient: ScreenStreamControlling {
    public func startStreaming(using settings: ServerConnectionSettings) { connect(using: settings) }
    public func stopStreaming() { disconnect() }
}

/// Connects the screen socket only while something is looking at it.
/// Views call `acquire` on appear and `release` on disappear (tab change, sheet close);
/// `AppVisibility` closes it when the app is inactive or fully occluded.
@MainActor
public final class ScreenStreamCoordinator {
    public static let shared = ScreenStreamCoordinator(visibility: .shared)

    private var gate: ScreenStreamGate
    private weak var client: ScreenStreamControlling?
    private var settings: ServerConnectionSettings?
    public private(set) var isStreaming = false
    private var cancellable: AnyCancellable?

    public init(visibility: AppVisibility) {
        gate = ScreenStreamGate(appLive: visibility.isLive)
        cancellable = visibility.$isLive.dropFirst().removeDuplicates().sink { [weak self] live in
            self?.gate.appLive = live
            self?.apply()
        }
    }

    public var consumerCount: Int { gate.consumers.count }

    public func acquire(_ id: UUID, client: ScreenStreamControlling, settings: ServerConnectionSettings) {
        self.client = client
        let changed = self.settings.map { !Self.sameEndpoint($0, settings) } ?? false
        self.settings = settings
        gate.acquire(id)
        apply(forceRestart: changed && isStreaming)
    }

    public func release(_ id: UUID) {
        gate.release(id)
        apply()
    }

    /// Settings changed (Save & Reconnect): re-dial only if somebody is watching.
    public func reconnect(client: ScreenStreamControlling, settings: ServerConnectionSettings) {
        self.client = client
        self.settings = settings
        apply(forceRestart: true)
    }

    /// Only a different socket target or credential justifies re-dialing (not a theme toggle).
    static func sameEndpoint(_ a: ServerConnectionSettings, _ b: ServerConnectionSettings) -> Bool {
        a.screenWebSocketURL == b.screenWebSocketURL && a.token == b.token
    }

    private func apply(forceRestart: Bool = false) {
        guard let client else { isStreaming = false; return }
        if gate.shouldStream, let settings {
            if forceRestart || !isStreaming {
                client.startStreaming(using: settings)
                isStreaming = true
            }
        } else if isStreaming || forceRestart {
            client.stopStreaming()
            isStreaming = false
        }
    }
}
