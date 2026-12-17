#if os(macOS)
import SwiftUI

/// Cards side by side with one shared height. A tall viewport stretches the row, so a
/// screen never ends in a blank band. `thirds` lines the two-up row up with a three-up
/// row above it. In stacked (compact) mode every card keeps its own height.
struct FeatureColumns: Layout {
    var compact: Bool
    var first: CGFloat = 0.5
    var spacing: CGFloat = 18
    var thirds = false
    var fill = true

    private func frames(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        guard !views.isEmpty else { return [] }
        let available = max(0, width - spacing * CGFloat(views.count - 1))
        var widths = views.count == 2 ? [available * first, available * (1 - first)]
                                      : Array(repeating: available / CGFloat(views.count), count: views.count)
        if thirds, views.count == 2 {
            let one = max(0, (width - spacing * 2) / 3)
            widths = [one, max(0, width - spacing - one)]
        }
        var offset: CGFloat = 0
        var row = [CGRect]()
        for (view, columnWidth) in zip(views, widths) {
            let w = compact ? width : columnWidth
            let h = view.sizeThatFits(.init(width: w, height: nil)).height
            row.append(.init(x: compact ? 0 : offset, y: compact ? offset : 0, width: w, height: h))
            offset += (compact ? h : w) + spacing
        }
        if !compact {
            let height = row.map(\.height).max() ?? 0
            for i in row.indices { row[i].size.height = height }
        }
        return row
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 960
        let natural = frames(w, subviews).last?.maxY ?? 0
        guard fill, !compact else { return CGSize(width: w, height: natural) }
        switch proposal.height {
        case nil: return CGSize(width: w, height: natural)
        case let h? where h.isFinite: return CGSize(width: w, height: max(natural, h))
        default: return CGSize(width: w, height: natural + 4000)   // "can grow"; never used as-is
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rects = frames(bounds.width, subviews)
        if fill, !compact {
            for i in rects.indices { rects[i].size.height = max(rects[i].height, bounds.height) }
        }
        for (view, frame) in zip(subviews, rects) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Balanced rows of equal-width cards (7 packs → 3+2+2, never 3+3+1). Each row's cards
/// share one height.
struct PackGrid: Layout {
    var spacing: CGFloat = 18

    private struct Row { var indices: Range<Int>; var y: CGFloat; var height: CGFloat; var cell: CGFloat }

    private func rows(_ width: CGFloat, _ views: Subviews) -> [Row] {
        var result = [Row]()
        var start = 0, y: CGFloat = 0
        for count in PackRows.groups(count: views.count, width: width) {
            let cell = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
            let height = views[start..<start + count].map { $0.sizeThatFits(.init(width: cell, height: nil)).height }.max() ?? 0
            result.append(Row(indices: start..<start + count, y: y, height: height, cell: cell))
            start += count
            y += height + spacing
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 960
        return CGSize(width: w, height: rows(w, subviews).last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in rows(bounds.width, subviews) {
            for (n, index) in row.indices.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(n) * (row.cell + spacing), y: bounds.minY + row.y),
                                      anchor: .topLeading, proposal: ProposedViewSize(width: row.cell, height: row.height))
            }
        }
    }
}

enum PackRows {
    /// Balance rows, e.g. 7 → 3+2+2 rather than 3+3+1. Each row fills its width.
    static func groups(count: Int, width: CGFloat) -> [Int] {
        guard count > 0 else { return [] }
        let columns = width >= 900 ? 3 : width >= 590 ? 2 : 1
        let rows = (count + columns - 1) / columns
        return (0..<rows).map { count / rows + ($0 < count % rows ? 1 : 0) }
    }
}

struct FeaturePanel<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    var trailing: String? = nil
    var spacing: CGFloat = 14
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title {
                HStack(spacing: 10) {
                    if let icon { BuddyIconBadge(icon: icon, tint: Buddy.accent, size: 30) }
                    Text(title).font(Buddy.display(17, .bold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if let trailing { Text(verbatim: trailing).font(Buddy.mono(12, .semibold)).foregroundStyle(Buddy.inkSoft) }
                }
            }
            content()
        }
        .padding(19)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .buddySurface()
    }
}

/// Destructive action: coral text on a soft coral fill, never the primary blue.
struct FeatureDangerStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Buddy.text(13, .bold)).lineLimit(1).fixedSize()
            .foregroundStyle(Buddy.coral)
            .padding(.horizontal, 14).frame(height: 34)
            .background(Capsule().fill(Buddy.coral.opacity(0.12)))
            .overlay(Capsule().strokeBorder(Buddy.coral.opacity(0.35), lineWidth: 1))
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Small labelled capsule. Meaning is always carried by the words and glyph, never by colour alone.
struct FeatureChip: View {
    let label: String
    var icon: String? = nil
    var tint: Color = Buddy.accent
    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .bold)).foregroundStyle(tint).accessibilityHidden(true) }
            Text(verbatim: label).font(Buddy.text(11.5, .bold)).foregroundStyle(Buddy.ink).lineLimit(1)
        }
        .padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(tint.opacity(0.15)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 1))
    }
}

/// One colour per kind of knowledge item, shared by the map and the lists.
enum KnowledgeKind {
    static let all = ["file", "note", "image", "task"]

    static func color(_ kind: String) -> Color {
        switch kind {
        case "note": return Buddy.sun
        case "image": return Buddy.lilac
        case "task": return Buddy.mint
        default: return Buddy.accent
        }
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "image": return "photo"
        case "note": return "note.text"
        case "task": return "checklist"
        default: return "doc.text"
        }
    }

    static func label(_ kind: String, vi: Bool) -> String {
        switch kind {
        case "note": return Phase4.tr(vi, "Note", "Ghi chú")
        case "image": return Phase4.tr(vi, "Image", "Ảnh")
        case "task": return Phase4.tr(vi, "Task", "Tác vụ")
        default: return Phase4.tr(vi, "File", "Tệp")
        }
    }
}

/// The same header on every screen: eyebrow, one title size, a subtitle, and BroBuddy on the
/// right at one size, holding a prop that says what the screen is about.
struct FeatureHero: View {
    let eyebrow: String
    let title: String
    let detail: String
    let pose: BuddyPose
    var prop: String? = nil
    var tint: Color = Buddy.accent
    var trailing: AnyView? = nil
    var below: AnyView? = nil
    @Environment(\.featureNarrow) private var narrow

    var body: some View {
        let size: CGFloat = narrow ? 88 : 112
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                FeatureTitle(eyebrow: eyebrow, title: title, detail: detail)
                if let below { below }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let trailing { trailing.frame(height: size, alignment: .top) }
            ZStack {
                BuddyMascot(pose: pose, size: size, animated: false)
                if let prop {
                    Image(systemName: prop).font(.system(size: size * 0.20, weight: .bold)).foregroundStyle(.white)
                        .frame(width: size * 0.36, height: size * 0.36)
                        .background(Circle().fill(tint))
                        .overlay(Circle().stroke(Buddy.surface, lineWidth: 2.5))
                        .shadow(color: Buddy.shadow, radius: 5, y: 3)
                        .offset(x: size * 0.36, y: size * 0.30)
                }
            }
            .frame(width: size * 1.2, height: size)
            .accessibilityHidden(true)
        }
    }
}
#endif
