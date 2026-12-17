#if os(macOS)
import Foundation

/// Draw frames have no chat id. Only accept them during the single in-flight question.
struct FindTracker {
    enum Phase { case idle, looking, found, circled, missed }
    private(set) var phase: Phase = .idle
    private(set) var question = ""
    private(set) var active = false
    private var circleID: String?

    mutating func begin(_ text: String) {
        self = FindTracker()
        question = text
        phase = .looking
        active = true
    }

    /// Returns a circle to finish after the companion's pen has traced its stroke.
    mutating func receive(_ event: CompanionEvent) -> String? {
        switch event {
        case .draw(let drawing) where active && phase != .circled:
            phase = .found
            if drawing.strokes.contains(where: { $0.kind == .circle }) {
                circleID = drawing.id
                return drawing.id
            }
        case .clear(let id) where id.isEmpty || id == circleID: circleID = nil
        default: break
        }
        return nil
    }

    mutating func finishDrawing(_ id: String) {
        guard circleID == id else { return }
        phase = .circled
        circleID = nil
    }

    mutating func finishTurn() {
        active = false
        if phase == .looking { phase = .missed }
    }
}
#endif
