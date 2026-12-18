#if os(macOS)
import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// One `document_reading` frame (contract "Wave 3: read my documents"). Never any text or folder.
struct DocumentCard: Decodable, Equatable {
    static let feedTitle = "DOCUMENT_READING"
    let status: String
    let name: String
    var kind: String?
    var pages: Int?
    var paginated: Bool?
    var code: String?
    var message: String?

    var refused: Bool { status == "refused" }

    static func decode(_ data: Data?) -> DocumentCard? {
        guard let data, data.count <= 8 * 1024, let card = try? JSONDecoder().decode(Self.self, from: data),
              ["reading", "refused"].contains(card.status), card.name.count <= 200 else { return nil }
        return card
    }

    /// Friendly words for the server's refusal codes (its own message is English only).
    static func reason(_ code: String?, vi: Bool) -> String? {
        switch code {
        case "sensitive": return vi ? "Tệp này chứa mật khẩu, khóa hoặc dữ liệu riêng tư, nên BroBuddy không mở."
                                    : "That file holds passwords, keys or private app data, so BroBuddy won't open it."
        case "too_large": return vi ? "Tệp lớn hơn 50 MB, BroBuddy chưa đọc được." : "It's bigger than 50 MB, too big to read."
        case "empty": return vi ? "Không thấy chữ nào trong tệp. Nếu là PDF scan, hãy mở nó trên màn hình rồi hỏi."
                                : "There's no text in it. If it's a scanned PDF, open it on screen and ask me about it."
        case "locked": return vi ? "PDF này có mật khẩu. Mở nó trong Preview trước nhé." : "This PDF has a password. Open it in Preview first."
        case "not_found": return vi ? "Không tìm thấy tệp này nữa." : "I can't find that file anymore."
        case "unsupported": return vi ? "BroBuddy đọc được PDF, Word, văn bản, Markdown và RTF. Tệp Pages/Keynote: xuất ra PDF trước."
                                      : "I can read PDF, Word, text, Markdown and RTF. For Pages or Keynote, export a PDF first."
        case "unreadable": return vi ? "Tệp này bị hỏng hoặc không mở được." : "That file is damaged or can't be opened."
        default: return nil
        }
    }

    var icon: String {
        if refused { return code == "sensitive" ? "lock.doc.fill" : "doc.badge.ellipsis" }
        switch kind {
        case "pdf": return "doc.richtext.fill"
        case "docx", "rich": return "doc.text.fill"
        default: return "doc.plaintext.fill"
        }
    }

    func detail(vi: Bool) -> String {
        if refused { return Self.reason(code, vi: vi) ?? message ?? (vi ? "Không đọc được tệp này." : "I couldn't read this file.") }
        let n = pages ?? 0
        let type = kind == "pdf" ? "PDF" : kind == "docx" ? "Word" : (vi ? "Văn bản" : "Text")
        if paginated ?? true { return vi ? "\(type) · \(n) trang" : "\(type) · \(n) page\(n == 1 ? "" : "s")" }
        return vi ? "\(type) · \(n) phần" : "\(type) · \(n) part\(n == 1 ? "" : "s")"
    }
}

/// "Reading…" card in the chat: file icon, page count, and where the text goes.
struct DocumentReadingCardView: View {
    let card: DocumentCard
    let vi: Bool

    var body: some View {
        let tint = card.refused ? Buddy.coral : Buddy.accent
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: card.icon).font(.system(size: 30, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 58, height: 66)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.13)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.refused ? (vi ? "ĐÃ BỎ QUA" : "SKIPPED") : (vi ? "TÀI LIỆU" : "DOCUMENT"))
                    .font(Buddy.mono(10.5, .bold)).tracking(1).foregroundStyle(card.refused ? Buddy.coral : Buddy.accentInk)
                Text(verbatim: card.name).font(Buddy.display(16, .bold)).foregroundStyle(Buddy.ink).lineLimit(1).truncationMode(.middle)
                Text(verbatim: card.detail(vi: vi)).font(Buddy.text(12.5, .semibold)).foregroundStyle(Buddy.ink.opacity(0.8))
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if !card.refused {
                    Label(vi ? "BroBuddy gửi nội dung này cho AI bạn chọn để trả lời." : "BroBuddy sends its text to the AI you picked to answer.",
                          systemImage: "info.circle")
                        .font(Buddy.text(11.5, .medium)).foregroundStyle(Buddy.inkHint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Buddy.surface)
            .shadow(color: Buddy.shadow, radius: 10, y: 4))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(tint.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// The stored user line is "question 📎 [a.pdf, b.png]" (what the server and chat history keep).
/// The chat shows the question and turns the bracket into file chips; titles come from it too.
enum ChatAttachmentText {
    static func split(_ line: String) -> (text: String, files: [String]) {
        guard let mark = line.range(of: "📎 [", options: .backwards) else {
            return (line.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        var list = line[mark.upperBound...]
        if list.hasSuffix("]") { list = list.dropLast() }
        // ponytail: a file name containing ", " splits in two; fine for chips, upgrade to a JSON field if it bites.
        let files = list.components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (String(line[..<mark.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines), files)
    }

    /// The first attached file that is a document (not a picture), if any.
    static func document(_ line: String) -> String? {
        split(line).files.first { !DocumentDrop.imageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// "Biology essay · What's the main argument?" for a document chat, else the question itself.
    static func title(_ firstMessage: String) -> String {
        let (text, files) = split(firstMessage)
        guard let doc = files.first else { return text }
        let stem = (doc as NSString).deletingPathExtension
        return text.isEmpty ? stem : "\(stem) · \(text)"
    }
}

/// "(p. 2)" / "(tr. 2)" / "(part 3)" citations in an answer about a document.
enum DocumentCitation {
    static let scheme = "brobuddy-cite"
    private static let pattern = try! NSRegularExpression(pattern: #"\((p|pp|tr|trang|part|phần)\.?\s*(\d{1,4})(?:\s*[-–]\s*\d{1,4})?\)"#,
                                                          options: [.caseInsensitive])

    /// Every citation as (literal, label, page), in reading order.
    static func find(_ text: String) -> [(literal: String, label: String, page: Int)] {
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let page = Int(ns.substring(with: m.range(at: 2))) else { return nil }
            let literal = ns.substring(with: m.range)
            return (literal, String(literal.dropFirst().dropLast()), page)
        }
    }

    static func url(page: Int) -> URL { URL(string: "\(scheme)://page/\(page)")! }
    static func page(from url: URL) -> Int? { url.scheme == scheme ? Int(url.lastPathComponent) : nil }

    /// Inline, each citation becomes a bold accent "p. 2" glued to the word before it (never orphaned on its
    /// own line) and linked so the chat's openURL handler opens that page. The real chips sit under the reply.
    static func inline(in text: AttributedString, linked: Bool) -> AttributedString {
        var out = text
        for cite in find(String(text.characters)) {
            var chip = AttributedString("\u{00A0}" + cite.label.replacingOccurrences(of: " ", with: "\u{00A0}"))
            chip.font = Buddy.text(12.5, .bold)
            chip.foregroundColor = Buddy.accentInk
            if linked { chip.link = url(page: cite.page) }
            while let range = out.range(of: " " + cite.literal) ?? out.range(of: cite.literal) { out.replaceSubrange(range, with: chip) }
        }
        return out
    }

    /// Unique cited pages in order, for the chip row.
    static func pages(_ text: String) -> [Int] {
        var seen = Set<Int>()
        return find(text).map(\.page).filter { seen.insert($0).inserted }.sorted()
    }
}

/// Local files the user dropped this session, so a page chip can open the right one.
/// ponytail: in memory only; after a relaunch chips still show but don't open. Persist name→bookmark if wanted.
@MainActor
enum DocumentLibrary {
    private(set) static var known: [String: URL] = [:]
    private static var windows: [NSWindow] = []

    static func remember(_ urls: [URL]) { for url in urls { known[url.lastPathComponent] = url } }

    /// PDFs open in a small BroBuddy window on that page; anything else opens in its own app.
    static func open(_ name: String, page: Int) {
        guard let url = known[name] else { return }
        guard url.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: url) else {
            NSWorkspace.shared.open(url); return
        }
        let view = PDFView()
        view.document = doc
        view.autoScales = true
        if let target = doc.page(at: max(0, min(page - 1, doc.pageCount - 1))) { view.go(to: target) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 820),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.sharingType = .none // never in BroBuddy's own screenshots
        window.title = "\(name) · p. \(page)"
        window.contentView = view
        window.center()
        windows = windows.filter(\.isVisible) + [window]
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Which dropped / picked files are read as documents (server-side, with page numbers) and which go
/// to the picture path. Everything that is not a picture is a document: the server decides and says no
/// with a card for anything it can't or won't read.
enum DocumentDrop {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"]

    static func isPicture(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }

    /// File URLs from a drop, in order. Non-file URLs are ignored.
    static func load(_ providers: [NSItemProvider], done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls = [Int: URL]()
        let lock = NSLock()
        for (index, provider) in providers.prefix(6).enumerated() where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    lock.lock(); urls[index] = url; lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let ordered = urls.keys.sorted().compactMap { urls[$0] }
            Task { @MainActor in done(ordered) }
        }
    }
}

/// Shown over Home while a file is dragged over it.
struct DocumentDropOverlay: View {
    let vi: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Buddy.accent.opacity(0.10))
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Buddy.accent, style: StrokeStyle(lineWidth: 2.5, dash: [10, 7]))
            VStack(spacing: 12) {
                BuddyMascot(pose: .working, size: 120, animated: false)
                Text(vi ? "Thả vào đây, BroBuddy đọc giúp" : "Drop it here and I'll read it")
                    .font(Buddy.display(22, .bold)).foregroundStyle(Buddy.ink)
                Text(vi ? "PDF, Word, văn bản, Markdown, RTF · có ghi số trang" : "PDF, Word, text, Markdown, RTF · with page numbers")
                    .font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.inkSoft)
            }
        }
        .padding(18)
        .allowsHitTesting(false)
    }
}
#endif
