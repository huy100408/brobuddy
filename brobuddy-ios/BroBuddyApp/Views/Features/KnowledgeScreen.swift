#if os(macOS)
import SwiftUI

extension KnowledgeGraph {
    func matches(_ text: String) -> [KnowledgeNode] {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return nodes.filter { node in
            key.isEmpty || node.label.range(of: key, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }.sorted { $0.lastSeen > $1.lastSeen }
    }
}

struct KnowledgeScreen: View {
    let c: FeatureContext
    @Environment(\.featureStill) private var still
    @State var graph: KnowledgeGraph?
    @State private var search = ""
    @State private var selection: String?
    @State private var error = ""
    @State private var map = false
    @State private var loading = false

    @Environment(\.featureNow) private var clock
    private var now: Date { clock ?? Date() }

    var body: some View {
        FeaturePage { compact in
            FeatureHero(eyebrow: c.t("Knowledge", "Kiến thức"), title: c.t("Your constellation", "Chòm sao của bạn"),
                        detail: c.t("Files and notes you use together are linked like stars. No file contents are stored here.",
                                    "Các tệp và ghi chú bạn dùng cùng nhau được nối như những vì sao. Nội dung tệp không được lưu ở đây."),
                        pose: .working, prop: "brain", tint: Buddy.lilac,
                        trailing: map ? nil : AnyView(FeatureReload(context: c) { Task { await load() } }.disabled(loading)))
            HStack(spacing: 12) {
                if !map {
                    FeatureField(hint: c.t("Search by name", "Tìm theo tên"), icon: "magnifyingglass", text: $search, height: 44)
                } else { Spacer(minLength: 0) }
                Button { map.toggle() } label: {
                    Label(map ? c.t("Back to recent items", "Về mục gần đây") : c.t("Open full map", "Mở toàn bộ bản đồ"),
                          systemImage: map ? "arrow.left" : "point.3.connected.trianglepath.dotted")
                }.buttonStyle(FeatureActionStyle(primary: true, height: 44))
            }
            if map {
                KnowledgeConstellationView(settings: c.settings, vi: c.vi, apiClient: c.api)
                    .frame(height: 500).buddySurface()
            } else {
                if !error.isEmpty { FeatureNotice(message: error, pose: .sad) }
                if let graph {
                    let matches = graph.matches(search)
                    if graph.nodes.isEmpty {
                        FeatureNotice(message: c.t("Ask BroBuddy to open a file. Its name will appear here as your first star.",
                                                   "Nhờ BroBuddy mở một tệp nhé. Tên tệp sẽ hiện ở đây như ngôi sao đầu tiên."))
                    } else if let node = matches.first(where: { $0.id == selection }) ?? matches.first {
                        FeatureColumns(compact: compact, first: 0.62) {
                            neighborhood(node, graph: graph)
                            recent(matches, selected: node.id)
                        }
                    } else {
                        FeatureNotice(message: c.t("No matches. Try a shorter name.", "Chưa tìm thấy. Thử rút ngắn tên nhé."), pose: .sad)
                    }
                } else if error.isEmpty { FeatureNotice(message: c.loading, pose: .working) }
            }
        }.task { if !still { await load() } }
    }

    /// One colour per kind, the same on the map and in the list.
    private var legend: some View {
        HStack(spacing: 12) {
            ForEach(KnowledgeKind.all, id: \.self) { kind in
                HStack(spacing: 5) {
                    Circle().fill(KnowledgeKind.color(kind)).frame(width: 8, height: 8)
                    Text(KnowledgeKind.label(kind, vi: c.vi)).font(Buddy.text(11, .semibold)).foregroundStyle(Buddy.inkSoft)
                }
            }
        }.accessibilityElement(children: .combine)
    }

    private func recent(_ nodes: [KnowledgeNode], selected: String) -> some View {
        let shown = Array(nodes.prefix(7))
        return FeaturePanel(title: search.isEmpty ? c.t("Recently seen", "Vừa xem") : c.t("Matches", "Kết quả"),
                            icon: "clock.arrow.circlepath",
                            trailing: nodes.count > shown.count ? "\(shown.count) / \(nodes.count)" : String(nodes.count), spacing: 6) {
            ForEach(shown) { node in
                let current = node.id == selected
                let tint = KnowledgeKind.color(node.kind)
                Button { selection = node.id } label: {
                    HStack(spacing: 10) {
                        BuddyIconBadge(icon: KnowledgeKind.symbol(node.kind), tint: tint, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: node.label).font(Buddy.text(14, .bold)).lineLimit(1).truncationMode(.middle)
                            Text(FeatureTime.relative(node.lastSeen, vi: c.vi, now: now)).featureNote()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(7)
                    .background(current ? Buddy.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(current ? Buddy.accent.opacity(0.5) : Color.clear, lineWidth: 1.2))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Divider()
            legend
        }
    }

    private func neighborhood(_ node: KnowledgeNode, graph: KnowledgeGraph) -> some View {
        let ids = Set(graph.edges.compactMap { edge in
            edge.target == node.id ? edge.source : edge.source == node.id ? edge.target : nil
        })
        let nearby = graph.nodes.filter { ids.contains($0.id) && node.id != $0.id }.sorted { $0.lastSeen > $1.lastSeen }
        return FeaturePanel(title: c.t("Used together", "Đã dùng cùng nhau"), icon: "point.3.connected.trianglepath.dotted",
                            trailing: c.t("\(nearby.count) linked", "\(nearby.count) liên kết"), spacing: 12) {
            if nearby.isEmpty {
                FeatureNotice(message: c.t("This one is flying solo. Use it with another file to make a link.",
                                           "Mục này đang đứng riêng. Dùng cùng một tệp khác để tạo liên kết nhé."))
            } else {
                orbit(node, Array(nearby.prefix(7)))
            }
            HStack(spacing: 8) {
                Text(verbatim: node.label).font(Buddy.display(17)).textSelection(.enabled).lineLimit(1)
                FeatureChip(label: KnowledgeKind.label(node.kind, vi: c.vi), icon: KnowledgeKind.symbol(node.kind), tint: KnowledgeKind.color(node.kind))
                Spacer(minLength: 0)
                legend
            }
            if let path = node.filePath {
                HStack {
                    Text(verbatim: path).font(Buddy.mono(11)).foregroundStyle(Buddy.inkSoft).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let url = KnowledgePath.revealable(path) {
                        Button(c.t("Reveal in Finder", "Hiện trong Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }.buttonStyle(FeatureActionStyle(height: 34))
                    }
                }
            }
        }
    }

    /// Stable 0…1 jitter per label so the map looks hand-placed but never shuffles between redraws.
    private func jitter(_ text: String, _ salt: Double) -> Double {
        let seed = text.unicodeScalars.reduce(0.0) { $0 + Double($1.value) } + salt * 17.31
        let v = sin(seed * 12.9898) * 43758.5453
        return v - v.rounded(.down)
    }

    private func glow(_ tint: Color, radius: CGFloat) -> some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0)], center: .center,
                                         startRadius: 0, endRadius: radius * 2.6))
                .frame(width: radius * 5.2, height: radius * 5.2)
            Circle().fill(RadialGradient(colors: [Color.white, tint], center: UnitPoint(x: 0.35, y: 0.3),
                                         startRadius: 0, endRadius: radius * 1.3))
                .frame(width: radius * 2, height: radius * 2)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.2))
        }.allowsHitTesting(false)
    }

    /// Bounded, static one-hop view of the selected item laid out like a constellation. The
    /// full pannable graph and its force layout are mounted only when Open full map is used.
    private func orbit(_ center: KnowledgeNode, _ neighbors: [KnowledgeNode]) -> some View {
        GeometryReader { geo in
            let mid = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2 - 8)
            let rx = max(80, geo.size.width / 2 - 78), ry = max(70, geo.size.height / 2 - 52)
            let points: [CGPoint] = neighbors.indices.map { i in
                let base = -Double.pi / 2 + (Double(i) + (jitter(neighbors[i].label, 1) - 0.5) * 0.55) * 2 * Double.pi / Double(neighbors.count)
                let reach = 0.52 + 0.48 * jitter(neighbors[i].label, 2)
                return CGPoint(x: mid.x + CGFloat(cos(base) * reach) * rx, y: mid.y + CGFloat(sin(base) * reach) * ry)
            }
            ZStack {
                ForEach(0..<26, id: \.self) { i in
                    Circle().fill(Buddy.accent.opacity(0.10 + 0.28 * jitter("star", Double(i) * 3)))
                        .frame(width: 1.5 + 2 * jitter("size", Double(i)), height: 1.5 + 2 * jitter("size", Double(i)))
                        .position(x: geo.size.width * jitter("x", Double(i)), y: geo.size.height * jitter("y", Double(i)))
                }
                ForEach(neighbors.indices, id: \.self) { i in
                    Path { path in
                        let end = points[i]
                        let bend = CGFloat(jitter(neighbors[i].label, 3) - 0.5) * 0.28
                        let control = CGPoint(x: (mid.x + end.x) / 2 - (end.y - mid.y) * bend, y: (mid.y + end.y) / 2 + (end.x - mid.x) * bend)
                        path.move(to: mid)
                        path.addQuadCurve(to: end, control: control)
                    }.stroke(KnowledgeKind.color(neighbors[i].kind).opacity(0.5), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                }
                glow(KnowledgeKind.color(center.kind), radius: 16).position(mid)
                Text(verbatim: center.label).font(Buddy.text(12.5, .heavy)).lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Buddy.surface, in: Capsule()).overlay(Capsule().strokeBorder(Buddy.line))
                    .position(x: mid.x, y: mid.y + 36)
                ForEach(neighbors.indices, id: \.self) { i in
                    let item = neighbors[i]
                    let radius = 6 + 5 * CGFloat(jitter(item.label, 4)) + min(4, CGFloat(item.weight))
                    Button {
                        search = ""; selection = item.id
                    } label: {
                        VStack(spacing: 2) {
                            glow(KnowledgeKind.color(item.kind), radius: radius)
                                .frame(width: radius * 3, height: radius * 3)
                            Text(verbatim: item.label).font(Buddy.text(11.5, .bold)).foregroundStyle(Buddy.ink)
                                .lineLimit(1).truncationMode(.middle).frame(width: 104)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.label).position(x: points[i].x, y: points[i].y + 8)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(minHeight: 280, maxHeight: .infinity)
        .background(LinearGradient(colors: [Buddy.accentSoft, Buddy.surfaceSoft], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            graph = try await c.api.getKnowledgeGraph(using: c.settings)
            error = ""
        } catch { if !Task.isCancelled { self.error = c.message(error) } }
    }
}
#endif
