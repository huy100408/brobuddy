import Foundation
import CoreGraphics
import ImageIO

/// Result of decoding a single compressed binary screen frame.
public struct DecodedScreenFrame: Sendable {
    public let image: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let byteSize: Int
    public let decodedAt: TimeInterval

    public init(
        image: CGImage,
        pixelWidth: Int,
        pixelHeight: Int,
        byteSize: Int,
        decodedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.image = image
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.byteSize = byteSize
        self.decodedAt = decodedAt
    }
}

/// High-throughput background actor that decodes compressed JPEG/WebP/PNG binary frames
/// from `/ws/screen` directly into `CGImage` off the main thread.
public actor ScreenFrameDecoder {
    private var totalDecodedCount: Int = 0
    private var droppedFrameCount: Int = 0
    private var isDecoding: Bool = false

    public init() {}

    /// Decodes a binary frame into a `CGImage` using `ImageIO` immediate hardware caching.
    public func decodeFrame(_ data: Data) -> DecodedScreenFrame? {
        guard !data.isEmpty else { return nil }
        if isDecoding {
            droppedFrameCount += 1
            return nil
        }
        isDecoding = true
        defer { isDecoding = false }

        guard let cgImage = Self.decodeCGImage(from: data) else {
            return nil
        }
        totalDecodedCount += 1
        return DecodedScreenFrame(
            image: cgImage,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            byteSize: data.count
        )
    }

    public func metrics() -> (decoded: Int, dropped: Int) {
        (totalDecodedCount, droppedFrameCount)
    }

    /// Synchronous static helper for decoding raw JPEG/PNG/WebP `Data` into a `CGImage`.
    public static func decodeCGImage(from data: Data) -> CGImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: false
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary)
    }

    /// Synchronous helper for decoding a Base64-encoded screenshot string (such as a Security Gatekeeper snapshot).
    public static func decodeBase64Image(_ base64String: String?) -> CGImage? {
        guard let base64String, !base64String.isEmpty else { return nil }
        let cleaned: String
        if let commaIndex = base64String.firstIndex(of: ",") {
            cleaned = String(base64String[base64String.index(after: commaIndex)...])
        } else {
            cleaned = base64String
        }
        guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return decodeCGImage(from: data)
    }

    /// Actor-isolated instance convenience wrapper for decoding Base64 images.
    public func decodeBase64Image(_ base64String: String?) -> CGImage? {
        Self.decodeBase64Image(base64String)
    }
}
