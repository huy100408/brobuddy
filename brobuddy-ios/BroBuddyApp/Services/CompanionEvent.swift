#if os(macOS)
import Foundation

enum CompanionPose: String, Decodable, CaseIterable {
    case normal, coffee, typing, working, sleeping, angry, sad, success, tired, artist, shield, listening, thinking
}

struct CompanionSuggestion: Decodable, Equatable {
    // Do not retain paths, terminal commands or tool arguments. Only IDs go back.
    struct Action: Decodable, Equatable, Identifiable {
        let id, label: String
    }
    let id, kind, title, body: String
    let actions: [Action]
}

struct CompanionDrawing: Decodable, Equatable {
    enum Mode: String, Decodable { case coach, background, full_hands }
    let id: String
    let strokes: [GuideStroke]
    let autoFadeSeconds: TimeInterval
    let mode: Mode
}

struct GuideStroke: Decodable, Equatable {
    enum Kind: String, Decodable { case circle, box, arrow, underline, numbered_pin, lasso, freehand }
    let kind: Kind
    /// Quartz points. Rectangles store the top-left and bottom-right corners.
    let points: [CGPoint]
    let caption: String
    let step: Int?
    /// Dashed ink: "I think it's here" (a best-guess walkthrough target).
    var soft = false

    /// App-made marks (walkthrough ring and strand), already validated by construction.
    init(kind: Kind, points: [CGPoint], caption: String = "", step: Int? = nil, soft: Bool = false) {
        self.kind = kind; self.points = points; self.caption = caption; self.step = step; self.soft = soft
    }

    private enum Key: CodingKey { case type, rect, point, from, to, points, label, text, step }
    private struct Point: Decodable {
        let x, y: CGFloat
        var cg: CGPoint { CGPoint(x: x, y: y) }
    }
    private struct Box: Decodable { let x, y, width, height: CGFloat }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        kind = try c.decode(Kind.self, forKey: .type)
        step = try c.decodeIfPresent(Int.self, forKey: .step)
        let label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        let text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        caption = [label, text].filter { !$0.isEmpty }.joined(separator: " · ")
        switch kind {
        case .circle, .box:
            let r = try c.decode(Box.self, forKey: .rect)
            guard r.width >= 0, r.height >= 0 else { throw CompanionEvent.Invalid.frame }
            points = [CGPoint(x: r.x, y: r.y), CGPoint(x: r.x + r.width, y: r.y + r.height)]
        case .arrow, .underline:
            points = try [c.decode(Point.self, forKey: .from).cg, c.decode(Point.self, forKey: .to).cg]
        case .numbered_pin:
            points = [try c.decode(Point.self, forKey: .point).cg]
        case .lasso, .freehand:
            points = try c.decode([Point].self, forKey: .points).map(\.cg)
            guard points.count >= (kind == .lasso ? 3 : 2) else { throw CompanionEvent.Invalid.frame }
        }
        guard (1...50).contains(step ?? 1), label.count <= 80, text.count <= 80,
              !caption.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              points.allSatisfy({ abs($0.x) <= 10_000_000 && abs($0.y) <= 10_000_000 })
        else { throw CompanionEvent.Invalid.frame }
    }
}

/// Presentation only. These frames never enter the chat/approval state machine.
enum CompanionEvent: Decodable, Equatable {
    enum Recording: String, Decodable { case recording, stopped, discarded }
    enum Invalid: Error { case frame }
    case pose(CompanionPose, reason: String)
    case draw(CompanionDrawing)
    case clear(String)
    case ambient(CompanionSuggestion)
    case shield(tool: String, reason: String, count: Int)
    case recording(Recording, steps: Int)

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 128 * 1024 else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Self.self, from: data)
    }

    private enum Key: CodingKey { case type, id, pose, reason, tool, blockedInjections, state, steps }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .type) {
        case "mascot_pose":
            self = try .pose(c.decode(CompanionPose.self, forKey: .pose), reason: c.decode(String.self, forKey: .reason))
        case "draw_strokes":
            let d = try CompanionDrawing(from: decoder)
            guard (1...64).contains(d.id.count), (0.5...15).contains(d.autoFadeSeconds),
                  (1...50).contains(d.strokes.count), d.strokes.reduce(0, { $0 + $1.points.count }) <= 500
            else { throw Invalid.frame }
            self = .draw(d)
        case "draw_clear": self = try .clear(c.decode(String.self, forKey: .id))
        case "ambient_suggestion":
            let s = try CompanionSuggestion(from: decoder)
            guard UUID(uuidString: s.id) != nil, (1...2).contains(s.actions.count),
                  s.actions.allSatisfy({ UUID(uuidString: $0.id) != nil && !$0.label.isEmpty }),
                  Set(s.actions.map(\.id)).count == s.actions.count else { throw Invalid.frame }
            self = .ambient(s)
        case "security_shield":
            let count = try c.decode(Int.self, forKey: .blockedInjections)
            guard count >= 0 else { throw Invalid.frame }
            self = try .shield(tool: c.decode(String.self, forKey: .tool), reason: c.decode(String.self, forKey: .reason), count: count)
        case "macro_recording":
            let steps = try c.decode(Int.self, forKey: .steps)
            guard steps >= 0 else { throw Invalid.frame }
            self = try .recording(c.decode(Recording.self, forKey: .state), steps: steps)
        default: throw Invalid.frame
        }
    }
}
#endif
