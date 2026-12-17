import SwiftUI
import MapKit
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// In-app MapKit zoom for any city. Pinch/drag stay inside the HUD.
struct HUDMapCard: View {
    let latitude: Double
    let longitude: Double
    let title: String

    @State private var region: MKCoordinateRegion

    init(latitude: Double, longitude: Double, title: String) {
        self.latitude = latitude
        self.longitude = longitude
        self.title = title
        _region = State(initialValue: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.18, longitudeDelta: 0.18)
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
            HUDResizablePreview(height: 200) {
                Map(coordinateRegion: $region, annotationItems: [HUDMapPin(coord: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))]) { pin in
                    MapMarker(coordinate: pin.coord, tint: Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255))
                }
                .clipShape(Rectangle())
                .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.35), lineWidth: 1))
                .colorScheme(.dark)
            }
        }
        .hudGlass()
        .onChange(of: latitude) { _ in
            region.center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }
}

private struct HUDMapPin: Identifiable {
    var id: String { "pin" }
    let coord: CLLocationCoordinate2D
}

func hudOpenURL(_ url: URL) {
    // Agent output is untrusted: only web pages and mail links may leave the HUD.
    guard URLSchemePolicy.canOpen(url) else { return }
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
}

func hudRevealPath(_ path: String) {
    #if os(macOS)
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    #else
    if let url = URL(string: path), URLSchemePolicy.isWeb(url) {
        UIApplication.shared.open(url)
    }
    #endif
}

struct YouTubePayload {
    let videoId: String
    let query: String
    let url: String
    let title: String

    static func decode(_ json: String) -> YouTubePayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "youtube" else { return nil }
        return YouTubePayload(
            videoId: (obj["video_id"] as? String) ?? "",
            query: (obj["query"] as? String) ?? "",
            url: (obj["url"] as? String) ?? "",
            title: (obj["title"] as? String) ?? ""
        )
    }
}

struct HUDYouTubeCard: View {
    let payload: YouTubePayload

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text((payload.title.isEmpty ? (payload.query.isEmpty ? payload.videoId : payload.query) : payload.title).uppercased())
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
                .lineLimit(1)
            if !payload.videoId.isEmpty {
                HUDResizablePreview(height: 240) {
                    HUDYouTubeEmbed(videoId: payload.videoId)
                        .clipShape(Rectangle())
                        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.35), lineWidth: 1))
                }
            } else {
                Text("NO VIDEO ID")
                    .font(BroBuddyHUD.mono(11))
                    .foregroundColor(BroBuddyHUD.muted)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .hudGlass()
    }
}

struct HUDCameraCard: View {
    let screenClient: ScreenWebSocketClient
    @ObservedObject var agentClient: AgentWebSocketClient
    let settings: ServerConnectionSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MAC FEED")
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
            HUDResizablePreview(height: 240) {
                LiveScreenView(
                    screenClient: screenClient,
                    agentClient: agentClient,
                    settings: settings
                )
                .clipShape(Rectangle())
                .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.35), lineWidth: 1))
            }
        }
        .padding(12)
        .background(BroBuddyHUD.void.opacity(0.6))
        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.4), lineWidth: 1))
    }
}

struct ChartPayload {
    let title: String
    let kind: String
    let labels: [String]
    let values: [Double]

    static func decode(_ json: String) -> ChartPayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "chart",
              let labels = obj["labels"] as? [String] else { return nil }
        let values: [Double]
        if let nums = obj["values"] as? [Double] {
            values = nums
        } else if let nums = obj["values"] as? [NSNumber] {
            values = nums.map { $0.doubleValue }
        } else {
            return nil
        }
        let n = min(labels.count, values.count)
        guard n >= 2 else { return nil }
        return ChartPayload(
            title: (obj["title"] as? String) ?? "CHART",
            kind: (obj["kind"] as? String) ?? "bar",
            labels: Array(labels.prefix(n)),
            values: Array(values.prefix(n))
        )
    }
}

struct HUDChartCard: View {
    let payload: ChartPayload
    @State private var drawn: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(payload.title.uppercased())
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
                .lineLimit(2)
            Canvas { context, size in
                let vals = payload.values
                guard let maxV = vals.max(), maxV > 0, size.width > 8, size.height > 8 else { return }
                let n = vals.count
                let gap: CGFloat = 6
                let barW = max(4, (size.width - gap * CGFloat(n + 1)) / CGFloat(n))
                let grow = drawn
                if payload.kind == "line" {
                    var path = Path()
                    for (i, v) in vals.enumerated() {
                        let x = gap + CGFloat(i) * (barW + gap) + barW / 2
                        let y = size.height - CGFloat(v / maxV) * (size.height - 10) * grow - 2
                        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    context.stroke(path, with: .color(BroBuddyHUD.cyan), lineWidth: 2)
                    for (i, v) in vals.enumerated() {
                        let x = gap + CGFloat(i) * (barW + gap) + barW / 2
                        let y = size.height - CGFloat(v / maxV) * (size.height - 10) * grow - 2
                        let r: CGFloat = 3
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                            with: .color(BroBuddyHUD.ice)
                        )
                    }
                } else {
                    for (i, v) in vals.enumerated() {
                        let h = max(2, CGFloat(v / maxV) * (size.height - 8) * grow)
                        let x = gap + CGFloat(i) * (barW + gap)
                        let rect = CGRect(x: x, y: size.height - h, width: barW, height: h)
                        context.fill(Path(rect), with: .color(BroBuddyHUD.cyan.opacity(0.85)))
                    }
                }
            }
            .frame(height: 160)
            .animation(.easeOut(duration: 0.7), value: drawn)
            .onAppear { drawn = 1 }
            HStack(spacing: 4) {
                ForEach(Array(payload.labels.enumerated()), id: \.offset) { _, lab in
                    Text(lab.uppercased())
                        .font(BroBuddyHUD.mono(7))
                        .foregroundColor(BroBuddyHUD.muted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .hudGlass()
    }
}

struct WebsitePayload {
    let url: String
    let title: String

    /// http(s) only: the payload is untrusted agent output (see `URLSchemePolicy`).
    var parsedURL: URL? {
        URLSchemePolicy.webURL(from: url)
    }

    static func decode(_ json: String) -> WebsitePayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "website",
              let url = obj["url"] as? String, !url.isEmpty else { return nil }
        return WebsitePayload(url: url, title: (obj["title"] as? String) ?? url)
    }
}

struct HUDWebsiteCard: View {
    let payload: WebsitePayload
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(payload.title.uppercased())
                    .font(BroBuddyHUD.mono(10))
                    .tracking(2.4)
                    .foregroundColor(BroBuddyHUD.cyan)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("OPEN") {
                    if let url = payload.parsedURL { hudOpenURL(url) }
                }
                .font(BroBuddyHUD.mono(10))
                .foregroundColor(hovering ? BroBuddyHUD.void : BroBuddyHUD.cyan)
                .frame(height: 28)
                .padding(.horizontal, 10)
                .background(hovering ? BroBuddyHUD.cyan : Color.clear)
                .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.6), lineWidth: 1))
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
            }
            if let url = payload.parsedURL {
                HUDResizablePreview(height: 220) {
                    HUDWebPreview(url: url)
                        .clipShape(Rectangle())
                        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.35), lineWidth: 1))
                }
            }
        }
        .padding(12)
        .background(BroBuddyHUD.void.opacity(0.6))
        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.4), lineWidth: 1))
    }
}

struct FilesPayload {
    struct Item: Identifiable {
        var id: String { path }
        let name: String
        let path: String
        let isDir: Bool
        let size: Int
    }
    let query: String
    let items: [Item]

    static func decode(_ json: String) -> FilesPayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "files",
              let raw = obj["items"] as? [[String: Any]] else { return nil }
        let items = raw.prefix(16).compactMap { d -> Item? in
            guard let path = d["path"] as? String, !path.isEmpty else { return nil }
            return Item(
                name: (d["name"] as? String) ?? (path as NSString).lastPathComponent,
                path: path,
                isDir: d["is_dir"] as? Bool ?? false,
                size: d["size"] as? Int ?? 0
            )
        }
        guard !items.isEmpty else { return nil }
        return FilesPayload(query: (obj["query"] as? String) ?? "FILES", items: items)
    }
}

struct HUDFilesCard: View {
    let payload: FilesPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FILES // \(payload.query.uppercased())")
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
            ForEach(payload.items) { item in
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name.uppercased())
                            .font(BroBuddyHUD.mono(10))
                            .foregroundColor(BroBuddyHUD.text)
                            .lineLimit(1)
                        Text(item.path)
                            .font(BroBuddyHUD.mono(8))
                            .foregroundColor(BroBuddyHUD.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("JUMP") { hudRevealPath(item.path) }
                        .font(BroBuddyHUD.mono(10))
                        .foregroundColor(BroBuddyHUD.cyan)
                        .frame(height: 28)
                        .padding(.horizontal, 10)
                        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.6), lineWidth: 1))
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(BroBuddyHUD.void.opacity(0.6))
        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.4), lineWidth: 1))
    }
}

enum HUDWebKit {
    static let chromeUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"

    static func youtubeURL(_ id: String) -> URL {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return URL(string: "https://www.youtube.com/embed/\(safe)?playsinline=1&rel=0")!
    }

    static func youtubeRequest(_ id: String) -> URLRequest {
        var req = URLRequest(url: youtubeURL(id))
        req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        return req
    }

    static func configure(_ view: WKWebView) {
        view.customUserAgent = chromeUA
        #if os(iOS)
        view.scrollView.isScrollEnabled = true
        view.scrollView.bounces = true
        view.backgroundColor = .black
        view.isOpaque = false
        #else
        view.setValue(false, forKey: "drawsBackground")
        #endif
    }
}

struct HUDResizablePreview<Content: View>: View {
    @State private var height: CGFloat
    @State private var dragOrigin: CGFloat?
    private let minH: CGFloat
    private let maxH: CGFloat
    private let content: Content

    init(height: CGFloat = 220, minHeight: CGFloat = 140, maxHeight: CGFloat = 560, @ViewBuilder content: () -> Content) {
        _height = State(initialValue: height)
        self.minH = minHeight
        self.maxH = maxHeight
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(height: height)
                .frame(maxWidth: .infinity)
            Rectangle()
                .fill(BroBuddyHUD.cyan.opacity(0.28))
                .frame(height: 12)
                .overlay(
                    Capsule()
                        .fill(BroBuddyHUD.cyan)
                        .frame(width: 36, height: 3)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            if dragOrigin == nil { dragOrigin = height }
                            height = min(maxH, max(minH, (dragOrigin ?? height) + value.translation.height))
                        }
                        .onEnded { _ in dragOrigin = nil }
                )
                .accessibilityLabel("Resize preview")
        }
    }
}

struct EarthPayload {
    struct Place {
        let name: String
        let lat: Double
        let lon: Double
        let elevM: Double?
    }
    struct Sample {
        let lat: Double
        let lon: Double
        let km: Double
        let elevM: Double?
    }
    let origin: Place
    let dest: Place
    let distanceKm: Double
    let distanceMi: Double
    let profile: [Sample]

    static func place(_ raw: Any?) -> Place? {
        guard let d = raw as? [String: Any],
              let lat = (d["lat"] as? NSNumber)?.doubleValue,
              let lon = (d["lon"] as? NSNumber)?.doubleValue else { return nil }
        let elev = (d["elev_m"] as? NSNumber)?.doubleValue
        return Place(name: (d["name"] as? String) ?? "", lat: lat, lon: lon, elevM: elev)
    }

    static func decode(_ json: String) -> EarthPayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "earth",
              let origin = place(obj["origin"]),
              let dest = place(obj["dest"]) else { return nil }
        let km = (obj["distance_km"] as? NSNumber)?.doubleValue ?? 0
        let mi = (obj["distance_mi"] as? NSNumber)?.doubleValue ?? km * 0.621371
        let profile = ((obj["profile"] as? [[String: Any]]) ?? []).compactMap { d -> Sample? in
            guard let lat = (d["lat"] as? NSNumber)?.doubleValue,
                  let lon = (d["lon"] as? NSNumber)?.doubleValue else { return nil }
            let elev: Double?
            if d["elev_m"] is NSNull { elev = nil }
            else { elev = (d["elev_m"] as? NSNumber)?.doubleValue }
            return Sample(lat: lat, lon: lon, km: (d["km"] as? NSNumber)?.doubleValue ?? 0, elevM: elev)
        }
        return EarthPayload(origin: origin, dest: dest, distanceKm: km, distanceMi: mi, profile: profile)
    }
}

struct HUDEarthCard: View {
    let payload: EarthPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("EARTH // \(payload.origin.name.uppercased()) → \(payload.dest.name.uppercased())")
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
                .lineLimit(2)
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%.0f KM", payload.distanceKm))
                        .font(BroBuddyHUD.mono(18))
                        .foregroundColor(BroBuddyHUD.ice)
                    Text(String(format: "%.0f MI", payload.distanceMi))
                        .font(BroBuddyHUD.mono(11))
                        .foregroundColor(BroBuddyHUD.muted)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(elevLabel("HERE", payload.origin.elevM))
                    Text(elevLabel("DEST", payload.dest.elevM))
                }
                .font(BroBuddyHUD.mono(9))
                .foregroundColor(BroBuddyHUD.text)
            }
        }
        .padding(12)
        .background(BroBuddyHUD.void.opacity(0.6))
        .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.4), lineWidth: 1))
    }

    private func elevLabel(_ tag: String, _ m: Double?) -> String {
        guard let m else { return "\(tag)  —" }
        return String(format: "%@  %.0f M", tag, m)
    }
}

struct MusicPayload {
    let app: String
    let artist: String
    let track: String
    let state: String

    static func decode(_ json: String) -> MusicPayload? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "music" else { return nil }
        return MusicPayload(
            app: (obj["app"] as? String) ?? "Spotify",
            artist: (obj["artist"] as? String) ?? "",
            track: (obj["track"] as? String) ?? "",
            state: (obj["state"] as? String) ?? ""
        )
    }
}

struct HUDMusicCard: View {
    let payload: MusicPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("MUSIC // \(payload.app.uppercased())")
                .font(BroBuddyHUD.mono(10))
                .tracking(2.4)
                .foregroundColor(BroBuddyHUD.cyan)
            if !payload.track.isEmpty {
                Text(payload.track.uppercased())
                    .font(BroBuddyHUD.mono(14))
                    .foregroundColor(BroBuddyHUD.ice)
                    .lineLimit(2)
            }
            if !payload.artist.isEmpty {
                Text(payload.artist.uppercased())
                    .font(BroBuddyHUD.mono(10))
                    .foregroundColor(BroBuddyHUD.text)
                    .lineLimit(1)
            }
            if !payload.state.isEmpty {
                Text(payload.state.uppercased())
                    .font(BroBuddyHUD.mono(9))
                    .foregroundColor(BroBuddyHUD.muted)
            }
        }
        .hudGlass()
    }
}

#if os(iOS)
struct HUDYouTubeEmbed: UIViewRepresentable {
    let videoId: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: cfg)
        HUDWebKit.configure(view)
        view.load(HUDWebKit.youtubeRequest(videoId))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.loaded != videoId {
            context.coordinator.loaded = videoId
            uiView.load(HUDWebKit.youtubeRequest(videoId))
        }
    }

    func makeCoordinator() -> Coord { Coord(videoId) }
    final class Coord { var loaded: String; init(_ id: String) { loaded = id } }
}

struct HUDWebPreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        HUDWebKit.configure(view)
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url?.absoluteString != url.absoluteString {
            uiView.load(URLRequest(url: url))
        }
    }
}

struct HUDHTMLPreview: UIViewRepresentable {
    let html: String
    let baseURL: URL
    /// Pages may define `window.__setLive(Bool)` to stop drawing while hidden (Cesium globe).
    var live: Bool = true

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        HUDWebKit.configure(view)
        view.loadHTMLString(html, baseURL: baseURL)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            context.coordinator.live = true
            uiView.loadHTMLString(html, baseURL: baseURL)
        } else if context.coordinator.live != live {
            context.coordinator.live = live
            uiView.evaluateJavaScript("window.__setLive && window.__setLive(\(live))", completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coord { Coord(html) }
    final class Coord { var loaded: String; var live = true; init(_ html: String) { loaded = html } }
}
#else
struct HUDYouTubeEmbed: NSViewRepresentable {
    let videoId: String

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: cfg)
        HUDWebKit.configure(view)
        view.load(HUDWebKit.youtubeRequest(videoId))
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if context.coordinator.loaded != videoId {
            context.coordinator.loaded = videoId
            nsView.load(HUDWebKit.youtubeRequest(videoId))
        }
    }

    func makeCoordinator() -> Coord { Coord(videoId) }
    final class Coord { var loaded: String; init(_ id: String) { loaded = id } }
}

struct HUDWebPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        HUDWebKit.configure(view)
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if nsView.url?.absoluteString != url.absoluteString {
            nsView.load(URLRequest(url: url))
        }
    }
}

struct HUDHTMLPreview: NSViewRepresentable {
    let html: String
    let baseURL: URL
    /// Pages may define `window.__setLive(Bool)` to stop drawing while hidden (Cesium globe).
    var live: Bool = true

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        HUDWebKit.configure(view)
        view.loadHTMLString(html, baseURL: baseURL)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            context.coordinator.live = true
            nsView.loadHTMLString(html, baseURL: baseURL)
        } else if context.coordinator.live != live {
            context.coordinator.live = live
            nsView.evaluateJavaScript("window.__setLive && window.__setLive(\(live))", completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coord { Coord(html) }
    final class Coord { var loaded: String; var live = true; init(_ html: String) { loaded = html } }
}
#endif
