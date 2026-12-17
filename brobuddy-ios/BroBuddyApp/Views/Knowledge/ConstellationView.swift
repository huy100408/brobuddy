import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Loads `GET /api/knowledge/graph`, lays it out with `ForceLayout` and keeps CPU at zero when idle:
/// stepping runs only while the layout is unsettled AND the app is visible AND motion is allowed.
@MainActor
final class ConstellationModel: ObservableObject {
    @Published private(set) var graph = KnowledgeGraph()
    @Published private(set) var layout: ForceLayout?
    @Published private(set) var loading = false
    @Published private(set) var error = ""
    @Published var selectedID: String?
    private(set) var loadedAt = Date()
    private(set) var indexByID: [String: Int] = [:]
    private(set) var edgeIndex: [(Int, Int)] = []
    private var loop: Task<Void, Never>?

    func load(settings: ServerConnectionSettings, client: BroBuddyAPIClient, vi: Bool, limit: Int = 200,
              reduceMotion: Bool, isLive: @escaping @MainActor () -> Bool) async {
        loading = true
        defer { loading = false }
        do {
            let fetched = try await client.getKnowledgeGraph(limit: limit, using: settings)
            apply(fetched)
            error = ""
            resume(reduceMotion: reduceMotion, isLive: isLive)
        } catch {
            self.error = Phase4.message(error, vi: vi)
        }
    }

    func apply(_ fetched: KnowledgeGraph) {
        loop?.cancel()
        graph = fetched
        loadedAt = Date()
        indexByID = Dictionary(fetched.nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pairs = fetched.edges.compactMap { e -> (Int, Int, Double)? in
            guard let a = indexByID[e.source], let b = indexByID[e.target] else { return nil }
            return (a, b, e.weight)
        }
        edgeIndex = pairs.map { ($0.0, $0.1) }
        layout = ForceLayout(weights: fetched.nodes.map(\.weight), edges: pairs)
        if let selectedID, indexByID[selectedID] == nil { self.selectedID = nil }
    }

    /// Start or continue stepping. No-op when settled; stops by itself when settled or hidden.
    func resume(reduceMotion: Bool, isLive: @escaping @MainActor () -> Bool) {
        loop?.cancel()
        guard let start = layout, !start.isSettled else { return }
        if reduceMotion {
            loop = Task { [weak self] in
                let done = await Task.detached(priority: .utility) { () -> ForceLayout in
                    var copy = start
                    copy.settle()
                    return copy
                }.value
                guard !Task.isCancelled else { return }
                self?.layout = done
            }
            return
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, isLive(), var current = self.layout, !current.isSettled else { return }
                current.step(ForceLayout.stepsPerTick(nodeCount: current.count))
                self.layout = current
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    func stop() { loop?.cancel() }
    deinit { loop?.cancel() }

    var selectedNode: KnowledgeNode? { selectedID.flatMap { indexByID[$0] }.map { graph.nodes[$0] } }
}

enum ConstellationStyle {
    static func radius(weight: Double) -> CGFloat { min(18, 4 + 3 * CGFloat(max(weight, 0)).squareRoot()) }

    /// 1 = seen just now, fading to ~0 over about a week.
    static func recency(lastSeen: Double, now: Date) -> Double {
        guard lastSeen > 0 else { return 0 }
        return exp(-max(0, now.timeIntervalSince1970 - lastSeen) / (7 * 86_400))
    }

    static func color(kind: String) -> Color {
        switch kind {
        case "image": return BroBuddyTheme.electricBlue
        case "note": return BroBuddyTheme.amberWarning
        case "task": return BroBuddyTheme.emeraldReady
        default: return BroBuddyTheme.cyanPrimary
        }
    }

    static func relative(_ seconds: Double, vi: Bool) -> String {
        guard seconds > 0 else { return Phase4.tr(vi, "never", "chưa bao giờ") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: vi ? "vi_VN" : "en_US")
        return formatter.localizedString(for: Date(timeIntervalSince1970: seconds), relativeTo: Date())
    }
}

/// HUD knowledge map. macOS: pannable, zoomable Canvas plus an accessible list. iOS: list only.
struct KnowledgeConstellationView: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    var apiClient = BroBuddyAPIClient()

    @StateObject private var model = ConstellationModel()
    @ObservedObject private var visibility = AppVisibility.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(macOS)
    @State private var scale: CGFloat = 1
    @State private var scaleBase: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var offsetBase: CGSize = .zero
    @State private var viewSize: CGSize = .zero
    @State private var hovering = false
    @State private var scrollMonitor: Any?
    #endif

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !model.error.isEmpty {
                Text(model.error).font(.callout).foregroundStyle(.red).padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.graph.nodes.isEmpty && !model.loading && model.error.isEmpty {
                Text(Phase4.tr(vi,
                               "Nothing here yet. Files BroBuddy reads or opens for you will appear as dots, joined when they are used in the same task.",
                               "Chưa có gì. Các tệp BroBuddy đọc hoặc mở giúp bạn sẽ hiện thành chấm, nối với nhau khi dùng trong cùng một tác vụ."))
                    .font(.callout).foregroundStyle(.secondary).padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            } else {
                content
            }
        }
        .task { await reload() }
        .onChange(of: visibility.isLive) { live in if live { resumeLayout() } }
        .onDisappear { model.stop(); removeScrollMonitor() }
    }

    private func resumeLayout() {
        model.resume(reduceMotion: reduceMotion, isLive: { AppVisibility.shared.isLive })
    }

    private func reload() async {
        await model.load(settings: settings, client: apiClient, vi: vi, reduceMotion: reduceMotion,
                         isLive: { AppVisibility.shared.isLive })
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Phase4.tr(vi, "Knowledge constellation", "Chòm sao tri thức")).font(.headline)
                Text(Phase4.tr(vi, "\(model.graph.nodes.count) items, \(model.graph.edges.count) links. Names and dates only; BroBuddy never stores file contents here.",
                               "\(model.graph.nodes.count) mục, \(model.graph.edges.count) liên kết. Chỉ lưu tên và ngày, không lưu nội dung tệp."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.loading { ProgressView().controlSize(.small) }
            #if os(macOS)
            Button { zoom(by: 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                .keyboardShortcut("+", modifiers: []).help(Phase4.tr(vi, "Zoom in", "Phóng to"))
                .accessibilityLabel(Phase4.tr(vi, "Zoom in", "Phóng to"))
            Button { zoom(by: 0.8) } label: { Image(systemName: "minus.magnifyingglass") }
                .keyboardShortcut("-", modifiers: []).help(Phase4.tr(vi, "Zoom out", "Thu nhỏ"))
                .accessibilityLabel(Phase4.tr(vi, "Zoom out", "Thu nhỏ"))
            Button { fit() } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                .keyboardShortcut("0", modifiers: []).help(Phase4.tr(vi, "Fit all", "Vừa khung"))
                .accessibilityLabel(Phase4.tr(vi, "Fit all items in view", "Vừa tất cả mục trong khung"))
            #endif
            Button { Task { await reload() } } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                .keyboardShortcut("r", modifiers: .command)
                .accessibilityLabel(Phase4.tr(vi, "Refresh knowledge map", "Làm mới bản đồ tri thức"))
        }
        .buttonStyle(.borderless)
        .padding(12)
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                canvas
                Divider()
                details.frame(height: 96)
            }
            Divider()
            nodeList.frame(width: 210)
        }
        #else
        VStack(spacing: 0) {
            nodeList
            Divider()
            details.frame(height: 96)
        }
        #endif
    }

    private var nodeList: some View {
        List(selection: $model.selectedID) {
            ForEach(model.graph.nodes.sorted { $0.lastSeen > $1.lastSeen }) { node in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: node.label).lineLimit(1)
                    Text(verbatim: "\(node.kind) · \(ConstellationStyle.relative(node.lastSeen, vi: vi))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .tag(node.id)
                .accessibilityElement(children: .combine)
            }
        }
        .listStyle(.plain)
        .accessibilityLabel(Phase4.tr(vi, "Knowledge items", "Các mục tri thức"))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let node = model.selectedNode {
                Text(verbatim: node.label).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(Phase4.tr(vi, "Last seen \(ConstellationStyle.relative(node.lastSeen, vi: vi)) · used \(Int(node.weight)) time(s)",
                               "Thấy lần cuối \(ConstellationStyle.relative(node.lastSeen, vi: vi)) · đã dùng \(Int(node.weight)) lần"))
                    .font(.caption).foregroundStyle(.secondary)
                if let path = node.filePath {
                    Text(verbatim: path).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                #if os(macOS)
                if let url = KnowledgePath.revealable(node.filePath) {
                    Button(Phase4.tr(vi, "Reveal in Finder", "Hiện trong Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .controlSize(.small)
                } else if node.filePath != nil {
                    Text(Phase4.tr(vi, "Cannot reveal: the file is gone or outside your home folder.",
                                   "Không hiện được: tệp đã mất hoặc nằm ngoài thư mục cá nhân."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                #endif
            } else {
                Text(Phase4.tr(vi, "Pick a dot or an item in the list.", "Chọn một chấm hoặc một mục trong danh sách."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if os(macOS)
    private var canvas: some View {
        GeometryReader { proxy in
            Canvas { context, size in draw(&context, size: size) }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(BroBuddyTheme.backgroundDeep)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { offset = CGSize(width: offsetBase.width + $0.translation.width, height: offsetBase.height + $0.translation.height) }
                        .onEnded { _ in offsetBase = offset }
                        .simultaneously(with: MagnificationGesture()
                            .onChanged { scale = clamp(scaleBase * $0) }
                            .onEnded { _ in scaleBase = scale })
                )
                .simultaneousGesture(SpatialTapGesture().onEnded { select(at: $0.location, size: proxy.size) })
                .onHover { hovering = $0 }
                .onAppear { viewSize = proxy.size; installScrollMonitor() }
                .onChange(of: proxy.size) { viewSize = $0 }
                .onChange(of: model.layout?.isSettled ?? true) { settled in if settled { fit() } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Phase4.tr(vi, "Knowledge map with \(model.graph.nodes.count) items. Use the list to browse and select.",
                                              "Bản đồ tri thức có \(model.graph.nodes.count) mục. Dùng danh sách để duyệt và chọn."))
        }
    }

    private func clamp(_ s: CGFloat) -> CGFloat { min(6, max(0.2, s)) }

    private func zoom(by factor: CGFloat) {
        scale = clamp(scale * factor); scaleBase = scale
        offset = CGSize(width: offset.width * factor, height: offset.height * factor); offsetBase = offset
    }

    private func fit() {
        guard let layout = model.layout, layout.count > 0, viewSize.width > 0 else { return }
        let b = layout.bounds
        let w = max(b.max.x - b.min.x, 1) + 90, h = max(b.max.y - b.min.y, 1) + 90
        scale = clamp(min(viewSize.width / w, viewSize.height / h, 2.5)); scaleBase = scale
        offset = CGSize(width: -(b.min.x + b.max.x) / 2 * scale, height: -(b.min.y + b.max.y) / 2 * scale)
        offsetBase = offset
    }

    private func point(_ p: SIMD2<Double>, size: CGSize) -> CGPoint {
        CGPoint(x: size.width / 2 + offset.width + p.x * scale, y: size.height / 2 + offset.height + p.y * scale)
    }

    private func nodeRadius(_ weight: Double) -> CGFloat { ConstellationStyle.radius(weight: weight) * scale.squareRoot() }

    private func select(at location: CGPoint, size: CGSize) {
        guard let layout = model.layout else { return }
        var best: (String, CGFloat)?
        for (i, node) in model.graph.nodes.enumerated() where i < layout.count {
            let c = point(layout.positions[i], size: size)
            let d = hypot(c.x - location.x, c.y - location.y)
            if d <= nodeRadius(node.weight) + 6, d < (best?.1 ?? .infinity) { best = (node.id, d) }
        }
        model.selectedID = best?.0
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        guard let layout = model.layout, layout.count == model.graph.nodes.count else { return }
        var edges = Path()
        for (a, b) in model.edgeIndex {
            edges.move(to: point(layout.positions[a], size: size))
            edges.addLine(to: point(layout.positions[b], size: size))
        }
        context.stroke(edges, with: .color(BroBuddyTheme.textSecondary.opacity(0.3)), lineWidth: 1)
        for (i, node) in model.graph.nodes.enumerated() {
            let c = point(layout.positions[i], size: size)
            guard c.x > -40, c.y > -40, c.x < size.width + 40, c.y < size.height + 40 else { continue }
            let r = nodeRadius(node.weight)
            let color = ConstellationStyle.color(kind: node.kind)
            let glow = ConstellationStyle.recency(lastSeen: node.lastSeen, now: model.loadedAt)
            if glow > 0.05 {
                let halo = r * 2.6
                context.fill(Path(ellipseIn: CGRect(x: c.x - halo, y: c.y - halo, width: halo * 2, height: halo * 2)),
                             with: .radialGradient(Gradient(colors: [color.opacity(0.55 * glow), color.opacity(0)]),
                                                   center: c, startRadius: r * 0.5, endRadius: halo))
            }
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(color))
            if node.id == model.selectedID {
                context.stroke(Path(ellipseIn: CGRect(x: c.x - r - 3, y: c.y - r - 3, width: r * 2 + 6, height: r * 2 + 6)),
                               with: .color(.primary), lineWidth: 2)
            }
            if node.id == model.selectedID || (r > 9 && scale > 0.8) {
                context.draw(Text(verbatim: node.label).font(.caption2).foregroundColor(.primary),
                             at: CGPoint(x: c.x, y: c.y + r + 8))
            }
        }
    }

    /// SwiftUI has no scroll-wheel gesture on macOS 13, so listen only while the pointer is over the map.
    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard hovering else { return event }
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.05
            zoom(by: CGFloat(exp(dy)))
            return nil
        }
    }

    private func removeScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }
    #else
    private func removeScrollMonitor() {}
    #endif
}
