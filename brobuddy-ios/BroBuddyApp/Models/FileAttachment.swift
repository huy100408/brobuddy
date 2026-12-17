import Foundation
import UniformTypeIdentifiers

public struct FileAttachment: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let sizeBytes: Int64
    public let mimeType: String
    public let contentText: String?
    public let base64Data: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        sizeBytes: Int64,
        mimeType: String,
        contentText: String? = nil,
        base64Data: String? = nil
    ) {
        self.id = id
        self.name = name
        self.sizeBytes = sizeBytes
        self.mimeType = mimeType
        self.contentText = contentText
        self.base64Data = base64Data
    }

    public var formattedSize: String {
        let kb = Double(sizeBytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }

    public var iconName: String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "py", "js", "ts", "jsx", "tsx", "c", "cpp", "h", "rs", "go", "java", "kt", "rb", "php", "sh", "zsh", "bash":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "yaml", "yml", "xml", "toml", "plist":
            return "curlybraces"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg":
            return "photo.fill"
        case "pdf":
            return "doc.richtext.fill"
        case "csv", "tsv", "xlsx", "xls":
            return "tablecells.fill"
        case "md", "txt", "rtf", "log":
            return "doc.text.fill"
        case "zip", "tar", "gz":
            return "archivebox.fill"
        default:
            return "doc.fill"
        }
    }

    public static func from(url: URL) -> FileAttachment? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let name = url.lastPathComponent
        let size = Int64(data.count)

        let ext = url.pathExtension.lowercased()
        let textExtensions: Set<String> = [
            "txt", "md", "markdown", "py", "swift", "js", "ts", "json", "html",
            "css", "sh", "zsh", "bash", "yml", "yaml", "xml", "csv", "tsv",
            "c", "cpp", "h", "hpp", "rs", "go", "java", "kt", "rb", "php",
            "sql", "env", "gitignore", "log", "conf", "toml"
        ]

        let isText = textExtensions.contains(ext) || (UTType(filenameExtension: ext)?.conforms(to: .text) == true)

        let textContent: String? = isText ? String(data: data, encoding: .utf8) : nil
        let base64: String? = isText ? nil : data.base64EncodedString()
        let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? (isText ? "text/plain" : "application/octet-stream")

        return FileAttachment(
            name: name,
            sizeBytes: size,
            mimeType: mime,
            contentText: textContent,
            base64Data: base64
        )
    }
}
