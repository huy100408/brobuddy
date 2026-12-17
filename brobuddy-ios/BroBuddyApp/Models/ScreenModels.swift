import Foundation
import CoreGraphics

/// Initial metadata packet sent by `/ws/screen` upon WebSocket handshake.
public struct ScreenInitPacket: Codable, Equatable, Sendable {
    public let type: String
    public let width: Int
    public let height: Int
    public let fps: Int
    public let scale: Double

    public init(type: String = "init", width: Int, height: Int, fps: Int, scale: Double) {
        self.type = type
        self.width = width
        self.height = height
        self.fps = fps
        self.scale = scale
    }
}

/// Mouse button selector for remote macOS input events.
public enum RemoteMouseButton: String, Codable, CaseIterable, Sendable {
    case left = "left"
    case right = "right"
    case middle = "middle"
}

/// Interaction mode in the Live Mac Screen viewer.
public enum ScreenInteractionMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case leftTap = "Left Click"
    case doubleTap = "Double Click"
    case rightClick = "Right Click"
    case drag = "Drag / Select"
    case scroll = "Trackpad Scroll"
    case panZoom = "Pan & Zoom"

    public static var tap: ScreenInteractionMode { .leftTap }

    public var id: String { rawValue }

    public var systemIcon: String {
        switch self {
        case .leftTap:
            return "hand.tap.fill"
        case .doubleTap:
            return "hand.tap"
        case .rightClick:
            return "contextualmenu.and.cursorarrow"
        case .drag:
            return "hand.draw.fill"
        case .scroll:
            return "arrow.up.and.down.and.arrow.left.and.right"
        case .panZoom:
            return "plus.magnifyingglass"
        }
    }

    public var iconName: String { systemIcon }

    public var shortLabel: String {
        switch self {
        case .leftTap:
            return "Left Click"
        case .doubleTap:
            return "Double Click"
        case .rightClick:
            return "Right Click"
        case .drag:
            return "Drag"
        case .scroll:
            return "Scroll"
        case .panZoom:
            return "Pan & Zoom"
        }
    }
}

/// Outbound JSON message sent from iPhone to `/ws/screen`.
public struct RemoteInputPayload: Codable, Equatable, Sendable {
    public let type: String
    public var x: Double?
    public var y: Double?
    public var fromX: Double?
    public var fromY: Double?
    public var toX: Double?
    public var toY: Double?
    public var normalized: Bool?
    public var button: String?
    public var double: Bool?
    public var duration: Double?
    public var dx: Int?
    public var dy: Int?
    public var text: String?
    public var key: String?
    public var modifiers: [String]?
    public var keys: [String]?
    public var timestamp: Double?

    enum CodingKeys: String, CodingKey {
        case type, x, y
        case fromX = "from_x"
        case fromY = "from_y"
        case toX = "to_x"
        case toY = "to_y"
        case normalized, button, double, duration
        case dx, dy, text, key, modifiers, keys, timestamp
    }

    public static func tap(
        normalizedX: Double,
        normalizedY: Double,
        button: RemoteMouseButton = .left,
        doubleClick: Bool = false
    ) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "tap",
            x: Self.clamp01(normalizedX),
            y: Self.clamp01(normalizedY),
            normalized: true,
            button: button.rawValue,
            double: doubleClick
        )
    }

    public static func rightClick(normalizedX: Double, normalizedY: Double) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "click",
            x: Self.clamp01(normalizedX),
            y: Self.clamp01(normalizedY),
            normalized: true,
            button: RemoteMouseButton.right.rawValue
        )
    }

    public static func move(normalizedX: Double, normalizedY: Double) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "move",
            x: Self.clamp01(normalizedX),
            y: Self.clamp01(normalizedY),
            normalized: true
        )
    }

    public static func drag(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        button: RemoteMouseButton = .left,
        duration: Double = 0.25
    ) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "drag",
            fromX: Self.clamp01(fromX),
            fromY: Self.clamp01(fromY),
            toX: Self.clamp01(toX),
            toY: Self.clamp01(toY),
            normalized: true,
            button: button.rawValue,
            duration: duration
        )
    }

    public static func scroll(dx: Int, dy: Int) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "scroll",
            dx: dx,
            dy: dy
        )
    }

    public static func typeText(_ text: String) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "type_text",
            text: text
        )
    }

    public static func keyPress(_ key: String, modifiers: [String] = []) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "key",
            key: key,
            modifiers: modifiers.isEmpty ? nil : modifiers
        )
    }

    public static func hotkey(_ keys: [String]) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "hotkey",
            keys: keys
        )
    }

    public static func ping(timestamp: Double = Date().timeIntervalSince1970) -> RemoteInputPayload {
        RemoteInputPayload(
            type: "ping",
            timestamp: timestamp
        )
    }

    private static func clamp01(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }
}

/// Utility for converting touch coordinates inside a fitted aspect-ratio viewport into normalized [0, 1] Mac screen coordinates.
public enum ViewportCoordinateMapper {
    /// Calculates the rendered aspect-fit frame of a remote display inside a container of size `containerSize`.
    public static func fittedRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let widthRatio = containerSize.width / imageSize.width
        let heightRatio = containerSize.height / imageSize.height
        let scale = min(widthRatio, heightRatio)
        let scaledWidth = imageSize.width * scale
        let scaledHeight = imageSize.height * scale
        let originX = (containerSize.width - scaledWidth) / 2.0
        let originY = (containerSize.height - scaledHeight) / 2.0
        return CGRect(x: originX, y: originY, width: scaledWidth, height: scaledHeight)
    }

    /// Convenience alias for `fittedRect(imageSize:in:)`.
    public static func fittedRect(for remoteScreenSize: CGSize, in containerSize: CGSize) -> CGRect {
        fittedRect(imageSize: remoteScreenSize, in: containerSize)
    }

    /// Maps a local point inside `containerSize` (accounting for zoom `scale` and pan `offset`) to normalized `(0...1, 0...1)` Mac coordinates.
    public static func normalizedPoint(
        localPoint: CGPoint,
        containerSize: CGSize,
        imageSize: CGSize,
        zoomScale: CGFloat = 1.0,
        panOffset: CGSize = .zero
    ) -> CGPoint? {
        let baseRect = fittedRect(imageSize: imageSize, in: containerSize)
        guard baseRect.width > 0, baseRect.height > 0 else { return nil }

        let center = CGPoint(x: containerSize.width / 2.0, y: containerSize.height / 2.0)
        let unpannedX = localPoint.x - panOffset.width
        let unpannedY = localPoint.y - panOffset.height

        let safeScale = max(zoomScale, 0.1)
        let unzoomedX = center.x + (unpannedX - center.x) / safeScale
        let unzoomedY = center.y + (unpannedY - center.y) / safeScale

        let normX = (unzoomedX - baseRect.minX) / baseRect.width
        let normY = (unzoomedY - baseRect.minY) / baseRect.height

        guard normX >= -0.02, normX <= 1.02, normY >= -0.02, normY <= 1.02 else {
            return nil
        }

        return CGPoint(
            x: min(max(normX, 0.0), 1.0),
            y: min(max(normY, 0.0), 1.0)
        )
    }

    /// Convenience overload matching `LiveScreenView` call sites.
    public static func normalizedPoint(
        from localPoint: CGPoint,
        in containerSize: CGSize,
        remoteScreenSize: CGSize,
        zoomScale: CGFloat = 1.0,
        panOffset: CGSize = .zero
    ) -> CGPoint? {
        normalizedPoint(
            localPoint: localPoint,
            containerSize: containerSize,
            imageSize: remoteScreenSize,
            zoomScale: zoomScale,
            panOffset: panOffset
        )
    }
}

/// Represents a visual ripple animation where the user tapped on the live screen.
public struct TapRippleMarker: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let position: CGPoint
    public let isRightClick: Bool
    public let createdAt: Date

    public init(id: UUID = UUID(), position: CGPoint, isRightClick: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.position = position
        self.isRightClick = isRightClick
        self.createdAt = createdAt
    }
}
