#if os(macOS)
import SwiftUI
import AppKit

/// Scrolling conversation: user bubbles right, BroBuddy left with a tiny mascot avatar,
/// rich tool cards (weather, pictures, charts, sites, files, globe, music, camera) inline.
struct BuddyChatList: View {
    let items: [HUDFeedItem]
    let mood: BuddyMood
    let vi: Bool
    let showTools: Bool
    var showTyping = true
    let screenClient: ScreenWebSocketClient
    let agentClient: AgentWebSocketClient
    let settings: ServerConnectionSettings
    let audioPlayer: AudioPlayerService
    var onZoom: (URL, String) -> Void

    private var visible: [HUDFeedItem] {
        items.filter { item in
            switch item.kind {
            case .toolCall, .toolResult, .terminalOutput, .agentThought: return showTools
            default: return true
            }
        }
    }

    private var busy: Bool { mood == .thinking || mood == .acting }

    /// Reading cards by file name (page counts for the user's chips) and, per reply, the document it
    /// answers about (the latest card before it), so "(p. 2)" can open that file.
    private var documentContext: (cards: [String: DocumentCard], about: [UUID: String]) {
        var cards: [String: DocumentCard] = [:], about: [UUID: String] = [:], current: String?
        for item in items {
            if item.kind == .userCommand {
                // Saved chats keep only the text, so the user's 📎 line still says which document it was.
                if let doc = ChatAttachmentText.document(item.detail) { current = doc }
            } else if item.kind == .systemStatus, item.title == DocumentCard.feedTitle,
               let card = DocumentCard.decode(item.hudPayload?.data(using: .utf8)), !card.refused {
                cards[card.name] = card
                current = card.name
            } else if item.kind == .brobuddyVoice, let current {
                about[item.id] = current
            }
        }
        return (cards, about)
    }

    var body: some View {
        let docs = documentContext
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(visible) { item in
                        BuddyMessageRow(item: item, vi: vi, screenClient: screenClient, agentClient: agentClient,
                                        settings: settings, audioPlayer: audioPlayer, onZoom: onZoom,
                                        documents: docs.cards, citesDocument: docs.about[item.id])
                            .id(item.id)
                    }
                    if busy && showTyping {
                        BuddyTypingRow().id("typing")
                            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomLeading)))
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 28)
                .padding(.top, 6)
                .padding(.bottom, 12)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: items.count) { _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: items.last?.detail) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: busy) { _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }
}

struct BuddyMessageRow: View {
    let item: HUDFeedItem
    let vi: Bool
    let screenClient: ScreenWebSocketClient
    let agentClient: AgentWebSocketClient
    let settings: ServerConnectionSettings
    let audioPlayer: AudioPlayerService
    var onZoom: (URL, String) -> Void
    /// Reading cards by name (for page counts on the user's file chips).
    var documents: [String: DocumentCard] = [:]
    /// The document this reply answers about: "(p. N)" turns into page chips.
    var citesDocument: String? = nil

    var body: some View {
        switch item.kind {
        case .userCommand:
            let line = ChatAttachmentText.split(item.detail)
            HStack {
                Spacer(minLength: 120)
                BuddySpeechBubble(tail: .trailing, fill: Buddy.accentStrong, stroke: .clear) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !line.text.isEmpty {
                            Text(verbatim: line.text)
                                .font(Buddy.text(14.5, .medium))
                                .foregroundStyle(.white)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(line.files, id: \.self) { fileChip($0) }
                    }
                }
                .contextMenu { copyButton(line.text.isEmpty ? item.detail : line.text) }
                // The tail pokes out 6 pt; inset so the bubble edge lines up with the composer.
                .padding(.trailing, 6)
            }
        case .brobuddyVoice:
            assistant(pose: .normal) {
                BuddySpeechBubble(tail: .leading) {
                    // Raw markdown: SpeechMarkup.strip is for TTS and collapses newlines and **bold**.
                    BuddyRichText(text: item.detail.trimmingCharacters(in: .whitespacesAndNewlines),
                                  citesDocument: citesDocument, vi: vi)
                }
                .contextMenu {
                    copyButton(SpeechMarkup.strip(item.detail))
                    Button { audioPlayer.speakWithLocalFallback(text: SpeechMarkup.strip(item.detail)) } label: {
                        Label(vi ? "Đọc lại" : "Read aloud", systemImage: "speaker.wave.2")
                    }
                }
            }
        case .error:
            assistant(pose: .sad) {
                BuddySpeechBubble(tail: .leading, fill: Buddy.coral.opacity(0.10), stroke: Buddy.coral.opacity(0.35)) {
                    Label { Text(item.detail).font(Buddy.text(13.5)).foregroundStyle(Buddy.ink).textSelection(.enabled) }
                        icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Buddy.coral) }
                }
            }
        case .securityAlert:
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Buddy.coral)
                Text(item.detail.isEmpty ? item.title : item.detail)
                    .font(Buddy.text(12.5, .semibold)).foregroundStyle(Buddy.ink).lineLimit(3)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Capsule().fill(Buddy.coral.opacity(0.10)))
            .overlay(Capsule().strokeBorder(Buddy.coral.opacity(0.35), lineWidth: 1))
            .frame(maxWidth: .infinity)
        case .systemStatus where item.title == DocumentCard.feedTitle:
            if let card = DocumentCard.decode(item.hudPayload?.data(using: .utf8)) {
                assistant(pose: nil) { DocumentReadingCardView(card: card, vi: vi) }
            }
        case .systemStatus:
            Text(item.detail.isEmpty ? item.title : item.detail)
                .font(Buddy.mono(11)).foregroundStyle(Buddy.inkFaint)
                .frame(maxWidth: .infinity)
        case .toolCall, .toolResult, .terminalOutput, .agentThought:
            assistant(pose: nil) {
                if let card = BuddyRichCard.card(for: item, screenClient: screenClient, agentClient: agentClient,
                                                 settings: settings, onZoom: onZoom) {
                    card
                } else {
                    BuddyActivityRow(item: item, vi: vi)
                }
            }
        }
    }

    /// A file the user attached, inside their bubble: icon, name, page count once BroBuddy read it.
    private func fileChip(_ name: String) -> some View {
        let picture = DocumentDrop.imageExtensions.contains((name as NSString).pathExtension.lowercased())
        let card = documents[name]
        let icon = picture ? "photo.fill" : (card?.icon ?? DocumentCard(status: "reading", name: name,
                                                                         kind: (name as NSString).pathExtension.lowercased()).icon)
        return HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Buddy.accentStrong)
                .frame(width: 30, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name.count > 36 ? String(name.prefix(22)) + "…" + String(name.suffix(12)) : name)
                    .font(Buddy.text(13, .bold)).foregroundStyle(.white).lineLimit(1)
                if let card { Text(verbatim: card.detail(vi: vi)).font(Buddy.text(11.5, .semibold)).foregroundStyle(.white) }
            }
        }
        .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 5)
        .fixedSize() // hugs the name; long names are shortened above
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.16)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel((vi ? "Tệp đính kèm: " : "Attached: ") + name)
    }

    /// Left column with the mini mascot (nil keeps the indent without a face).
    private func assistant<Content: View>(pose: BuddyPose?, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            Group {
                if let pose {
                    BuddyMascot(pose: pose, size: 34, animated: false, portrait: true)
                        .background(Circle().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 4, y: 2))
                } else {
                    Color.clear
                }
            }
            .frame(width: 34, height: 34)
            content()
                .frame(maxWidth: 600, alignment: .leading)
            Spacer(minLength: 40)
        }
    }

    private func copyButton(_ text: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: { Label(vi ? "Sao chép" : "Copy", systemImage: "doc.on.doc") }
    }
}

/// Markdown-ish reply: prose with inline styles, simple headings/bullets, code blocks, images.
struct BuddyRichText: View {
    let text: String
    /// Set when the reply is about a dropped document: "(p. 2)" becomes a link and a chip that opens that page.
    var citesDocument: String? = nil
    var vi = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(BuddyMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let prose):
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(prose.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            lineView(line)
                        }
                    }
                case .code(let language, let code):
                    // Copy only: running model-written code from chat would skip the approval gate.
                    BuddyCodeBlock(code: code, language: language)
                case .image(let url, let alt):
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        RoundedRectangle(cornerRadius: 14).fill(Buddy.surfaceSoft).frame(height: 160)
                            .overlay(ProgressView())
                    }
                    .frame(maxWidth: 420, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel(alt)
                }
            }
            if let citesDocument, !DocumentCitation.pages(text).isEmpty {
                CitationChips(document: citesDocument, pages: DocumentCitation.pages(text), vi: vi).padding(.top, 2)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            guard let page = DocumentCitation.page(from: url) else { return .systemAction }
            if let citesDocument { DocumentLibrary.open(citesDocument, page: page) }
            return .handled
        })
    }

    @ViewBuilder
    private func lineView(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Color.clear.frame(height: 2)
        } else if let heading = trimmed.range(of: #"^#{1,4}\s+"#, options: .regularExpression) {
            Text(inline(String(trimmed[heading.upperBound...]))).font(Buddy.display(15.5, .bold)).foregroundStyle(Buddy.ink)
        } else if let bullet = trimmed.range(of: #"^([-*•]|\d+[.)])\s+"#, options: .regularExpression) {
            let marker = trimmed[trimmed.startIndex..<bullet.upperBound].trimmingCharacters(in: .whitespaces)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(["-", "*", "•"].contains(marker) ? "•" : marker)
                    .font(Buddy.text(14.5, .bold)).foregroundStyle(Buddy.accent)
                Text(inline(String(trimmed[bullet.upperBound...]))).font(Buddy.text(14.5)).foregroundStyle(Buddy.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(inline(line)).font(Buddy.text(14.5)).foregroundStyle(Buddy.ink).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        let styled = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        guard let citesDocument else { return styled }
        return DocumentCitation.inline(in: styled, linked: DocumentLibrary.known[citesDocument] != nil)
    }
}

/// "📄 Biology essay.pdf  [p. 2] [p. 5] …" under an answer: tap a page to open the document there.
struct CitationChips: View {
    let document: String
    let pages: [Int]
    let vi: Bool

    var body: some View {
        let openable = DocumentLibrary.known[document] != nil
        HStack(spacing: 6) {
            Image(systemName: "doc.text.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.accentInk)
                .accessibilityHidden(true)
            Text(verbatim: (document as NSString).deletingPathExtension).font(Buddy.text(11.5, .semibold))
                .foregroundStyle(Buddy.inkSoft).lineLimit(1).truncationMode(.middle)
            ForEach(pages.prefix(8), id: \.self) { page in
                Button { DocumentLibrary.open(document, page: page) } label: {
                    Text(verbatim: (vi ? "tr. " : "p. ") + String(page)).font(Buddy.text(11.5, .bold)).lineLimit(1).fixedSize()
                        .foregroundStyle(Buddy.accentInk)
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(Capsule().fill(Buddy.accent.opacity(0.13)))
                        .overlay(Capsule().strokeBorder(Buddy.accent.opacity(0.35), lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .disabled(!openable)
                .help(openable ? (vi ? "Mở trang \(page)" : "Open page \(page)")
                               : (vi ? "Thả lại tệp để mở trang này" : "Drop the file again to open this page"))
                .accessibilityLabel(vi ? "Mở trang \(page) của \(document)" : "Open page \(page) of \(document)")
            }
        }
    }
}

/// Porcelain code card: language chip, copy button, horizontally scrolling monospace body.
struct BuddyCodeBlock: View {
    let code: String
    let language: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(Buddy.mono(10.5, .bold)).foregroundStyle(Buddy.accentInk)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(Buddy.accentSoft))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(Buddy.text(11.5, .semibold))
                        .foregroundStyle(copied ? Buddy.mint : Buddy.inkSoft)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Rectangle().fill(Buddy.line).frame(height: 1)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(Buddy.mono(12.5))
                    .foregroundStyle(Buddy.ink)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.surfaceSoft))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }
}

/// Tool step without a rich card: a quiet, expandable activity line.
struct BuddyActivityRow: View {
    let item: HUDFeedItem
    var vi = false
    @State private var expanded = false

    /// Raw tool arguments are never shown; only results, output and reasoning can be expanded.
    private var expandable: Bool { item.kind != .toolCall && !item.detail.isEmpty }

    var body: some View {
        let label = BuddyActivity.label(for: item, vi: vi)
        VStack(alignment: .leading, spacing: 6) {
            Button { if expandable { withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() } } } label: {
                HStack(spacing: 8) {
                    Image(systemName: label.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.accent)
                    Text(label.text).font(Buddy.text(12.5, .semibold)).foregroundStyle(Buddy.inkSoft).lineLimit(1)
                    if expandable {
                        Text(expanded ? (vi ? "Ẩn" : "Hide") : (vi ? "Chi tiết" : "Details"))
                            .font(Buddy.text(11.5, .medium)).foregroundStyle(Buddy.inkFaint)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Buddy.inkFaint)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(BuddyActivity.toolName(from: item.title))
            if expandable && expanded {
                Text(item.detail)
                    .font(item.kind == .terminalOutput ? Buddy.mono(11.5) : Buddy.text(12.5))
                    .foregroundStyle(Buddy.inkSoft)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Capsule(style: .continuous).fill(Buddy.surface.opacity(0.7)).opacity(expanded ? 0 : 1))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.surface.opacity(0.7)).opacity(expanded ? 1 : 0))
        .overlay(Group {
            if expanded { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1) }
            else { Capsule(style: .continuous).strokeBorder(Buddy.line, lineWidth: 1) }
        })
    }
}

/// BroBuddy is thinking: mascot avatar + bouncing dots bubble.
struct BuddyTypingRow: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            BuddyMascot(pose: .normal, size: 34, animated: false, portrait: true)
                .background(Circle().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 4, y: 2))
            BuddySpeechBubble(tail: .leading) { TypingDotsAnimation().tint(Buddy.accent).padding(.vertical, 4) }
            Spacer()
        }
    }
}

/// The existing HUD result cards, in porcelain frames.
enum BuddyRichCard {
    @MainActor
    static func card(for item: HUDFeedItem, screenClient: ScreenWebSocketClient, agentClient: AgentWebSocketClient,
                     settings: ServerConnectionSettings, onZoom: @escaping (URL, String) -> Void) -> AnyView? {
        guard let hud = item.hudPayload, !hud.isEmpty else { return nil }
        if let weather = WeatherPayload.decode(hud) {
            return framed(VStack(alignment: .leading, spacing: 10) {
                HUDWeatherCard(payload: weather)
                if let lat = weather.lat, let lon = weather.lon {
                    HUDMapCard(latitude: lat, longitude: lon, title: weather.city)
                }
            })
        }
        if let pics = PicturePayload.decode(hud) { return framed(HUDPictureStrip(payload: pics, onZoom: onZoom)) }
        if let video = YouTubePayload.decode(hud) { return framed(HUDYouTubeCard(payload: video)) }
        if let chart = ChartPayload.decode(hud) { return framed(HUDChartCard(payload: chart)) }
        if let site = WebsitePayload.decode(hud) { return framed(HUDWebsiteCard(payload: site)) }
        if let files = FilesPayload.decode(hud) { return framed(HUDFilesCard(payload: files)) }
        if let earth = EarthPayload.decode(hud) {
            let light = settings.isLightAppearance
            return framed(ZStack(alignment: .topTrailing) {
                HUDCesiumGlobe(payload: earth, light: light)
                    .id(HUDCesiumGlobe.routeId(payload: earth, light: light))
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HUDEarthCard(payload: earth).frame(maxWidth: 260).padding(10).allowsHitTesting(false)
            })
        }
        if let music = MusicPayload.decode(hud) { return framed(HUDMusicCard(payload: music)) }
        if hud.contains("\"type\":\"camera\"") {
            return framed(HUDCameraCard(screenClient: screenClient, agentClient: agentClient, settings: settings))
        }
        return nil
    }

    private static func framed<V: View>(_ view: V) -> AnyView {
        AnyView(view.padding(8).frame(maxWidth: 560, alignment: .leading).buddySurface(radius: 20))
    }
}
#endif
