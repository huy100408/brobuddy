import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// In-HUD picture strip. Stable ids (thumb URL) so SwiftUI does not rebuild
/// AsyncImage on every HUD refresh. Hover/tap zooms full HUD via callback.
struct HUDPictureStrip: View {
    let payload: PicturePayload
    var onZoom: (URL, String) -> Void = { _, _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("IMAGERY // \(payload.query.uppercased())")
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(payload.items) { item in
                        PictureThumb(item: item) {
                            if let url = URL(string: item.thumb) {
                                onZoom(url, item.title)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(BroBuddyHUD.void.opacity(0.6))
        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.4), lineWidth: 1))
    }
}

private struct PictureThumb: View {
    let item: PicturePayload.Item
    let onZoom: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                HUDCachedImage(url: URL(string: item.thumb), width: 160, height: 100)
                if hovering {
                    Color.black.opacity(0.35)
                    Text("ZOOM")
                        .font(BroBuddyHUD.mono(10))
                        .tracking(2)
                        .foregroundColor(BroBuddyHUD.ice)
                }
            }
            .frame(width: 160, height: 100)
            .clipped()
            .onHover { hovering = $0 }
            .onTapGesture(perform: onZoom)
            #if os(macOS)
            .onChange(of: hovering) { on in
                if on { onZoom() }
            }
            #endif
            Text(item.title.uppercased())
                .font(BroBuddyHUD.mono(8))
                .foregroundColor(BroBuddyHUD.text)
                .lineLimit(2)
                .frame(width: 160, alignment: .leading)
        }
    }
}

struct HUDZoomImage: View {
    let url: URL
    @StateObject private var loader = HUDImageLoader()

    var body: some View {
        Group {
            if let img = loader.image {
                img.resizable().scaledToFit()
            } else if loader.failed {
                Text("NO SIGNAL")
                    .font(BroBuddyHUD.mono(12))
                    .foregroundColor(BroBuddyHUD.muted)
            } else {
                ProgressView().tint(BroBuddyHUD.cyan)
            }
        }
        .onAppear { loader.load(url) }
        .onChange(of: url) { loader.load($0) }
    }
}

/// One load per URL, kept in a process cache so parent redraws do not flash.
struct HUDCachedImage: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    @StateObject private var loader = HUDImageLoader()

    var body: some View {
        Group {
            if let img = loader.image {
                img.resizable().aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height).clipped()
            } else if loader.failed {
                Rectangle().fill(BroBuddyHUD.void)
                    .frame(width: width, height: height)
                    .overlay(
                        Text("NO SIGNAL")
                            .font(BroBuddyHUD.mono(8))
                            .foregroundColor(BroBuddyHUD.muted)
                    )
            } else {
                Rectangle().fill(BroBuddyHUD.blue.opacity(0.25))
                    .frame(width: width, height: height)
                    .overlay(ProgressView().tint(BroBuddyHUD.cyan))
            }
        }
        .onAppear { loader.load(url) }
        .onChange(of: url) { loader.load($0) }
    }
}

@MainActor
final class HUDImageLoader: ObservableObject {
    @Published var image: Image?
    @Published var failed = false
    private var loaded: URL?

    func load(_ url: URL?) {
        guard let url else { failed = true; return }
        if loaded == url, image != nil { return }
        if let cached = HUDImageStore.shared.image(for: url) {
            image = cached
            failed = false
            loaded = url
            return
        }
        failed = false
        image = nil
        loaded = url
        Task {
            var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
            req.setValue("BroBuddyHUD/1.0", forHTTPHeaderField: "User-Agent")
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                guard let img = HUDImageStore.shared.store(data, for: url) else {
                    failed = true
                    return
                }
                image = img
            } catch {
                failed = true
            }
        }
    }
}

final class HUDImageStore {
    static let shared = HUDImageStore()
    private let cache = NSCache<NSURL, HUDPlatformImage>()
    private init() { cache.countLimit = 64 }

    func image(for url: URL) -> Image? {
        guard let p = cache.object(forKey: url as NSURL) else { return nil }
        return Image(hudPlatform: p)
    }

    func store(_ data: Data, for url: URL) -> Image? {
        guard let p = HUDPlatformImage(data: data) else { return nil }
        cache.setObject(p, forKey: url as NSURL)
        return Image(hudPlatform: p)
    }
}

#if os(macOS)
private typealias HUDPlatformImage = NSImage
private extension Image {
    init(hudPlatform: NSImage) { self.init(nsImage: hudPlatform) }
}
#else
private typealias HUDPlatformImage = UIImage
private extension Image {
    init(hudPlatform: UIImage) { self.init(uiImage: hudPlatform) }
}
#endif

struct PicturePayload {
    struct Item: Identifiable {
        var id: String { thumb }
        let title: String
        let thumb: String
        let page: String
    }
    let query: String
    let items: [Item]

    static func decode(_ json: String) -> PicturePayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "pictures",
              let raw = obj["items"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        let items = raw.prefix(10).compactMap { d -> Item? in
            guard let thumb = d["thumb"] as? String, !thumb.isEmpty, seen.insert(thumb).inserted else { return nil }
            return Item(
                title: (d["title"] as? String) ?? "UNTITLED",
                thumb: thumb,
                page: (d["page"] as? String) ?? ""
            )
        }
        guard !items.isEmpty else { return nil }
        return PicturePayload(query: (obj["query"] as? String) ?? "IMAGERY", items: items)
    }
}
