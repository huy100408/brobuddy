#if os(macOS)
import AppKit
import Combine

// Wave 2 "Talk, it clicks": modes, walkthroughs, previews, pause on user input.
// Wire names live in `GuideWire` only, so a contract change is a one-place edit.

/// How BroBuddy helps: act, preview each action first, or only point while you click.
enum GuideMode: String, CaseIterable, Identifiable {
    case act, preview, guide
    var id: String { rawValue }

    /// Accepts the documented value plus the obvious spellings.
    init?(wire: String) {
        switch wire.lowercased() {
        case "do", "do_it", "act", "auto": self = .act
        case "preview", "show_first", "show_me_first", "confirm": self = .preview
        case "guide", "guide_only", "just_guide", "teach": self = .guide
        default: return nil
        }
    }

    func title(vi: Bool) -> String {
        switch self {
        case .act: return vi ? "Làm luôn" : "Do it"
        case .preview: return vi ? "Cho xem trước" : "Show me first"
        case .guide: return vi ? "Chỉ hướng dẫn" : "Just guide me"
        }
    }

    /// One line under the picker, in BroBuddy's voice.
    func blurb(vi: Bool) -> String {
        switch self {
        case .act: return vi ? "BroBuddy tự bấm giúp bạn (việc quan trọng vẫn hỏi trước)." : "I'll do the clicking (I still ask before anything big)."
        case .preview: return vi ? "Trước mỗi cú bấm, BroBuddy chỉ cho bạn xem đã." : "Before each click I'll show you where, so you can stop me."
        case .guide: return vi ? "BroBuddy chỉ chỗ, bạn tự bấm. Không đụng vào chuột." : "I point, you click. I never touch your mouse."
        }
    }

    var icon: String {
        switch self {
        case .act: return "wand.and.stars"
        case .preview: return "eye.fill"
        case .guide: return "hand.point.up.left.fill"
        }
    }
}

enum GuideConfidence: String { case confirmed, bestGuess }

struct WalkthroughStep: Equatable {
    let walkID: String
    let index: Int
    let generation: Int
    let instruction: String
    /// Quartz points (top-left origin), global desktop space. Nil: instruction-only step.
    let target: CGRect?
    let label: String
    let confidence: GuideConfidence
    let app: String
    let saved: Bool
    /// Known only for saved walkthroughs; live ones have just a cap (`total_max`), not a length.
    var total: Int? = nil

    /// "Step 2 of 5" only when the length is known; else just "Step 2", no implied progress.
    func heading(vi: Bool) -> String {
        guard let total, total >= index else { return vi ? "Bước \(index)" : "Step \(index)" }
        return vi ? "Bước \(index)/\(total)" : "Step \(index) of \(total)"
    }
}

struct WalkthroughFinish: Equatable {
    let walkID: String
    let steps: Int
    let canSave: Bool
    let summary: String
}

struct ActionPreview: Equatable {
    let id: String
    let tool: String
    /// Server-written, e.g. "Click “Send” in Mail".
    let label: String
    /// Quartz points; nil when the server only knows screenshot pixels or a label.
    let target: CGRect?
    let holdMs: Int
    /// Full Control, can't be undone (empty Trash, send, log out…): the card turns coral.
    var loud = false

    func sentence(vi: Bool) -> String {
        guard !label.isEmpty else { return vi ? "Sắp làm bước tiếp theo" : "About to do the next step" }
        guard vi else { return "About to " + label.prefix(1).lowercased() + label.dropFirst() }
        if let v = Self.vietnamese(label) { return "Sắp " + v.prefix(1).lowercased() + v.dropFirst() }
        // An unknown English label must not leak into Vietnamese; a server-written Vietnamese one may.
        return label.unicodeScalars.contains { $0.value > 0x7F && $0.value != 0x201C && $0.value != 0x201D && $0.value != 0x2026 }
            ? "Sắp làm: \(label)" : "Sắp làm bước tiếp theo"
    }

    /// The server writes `friendly_label` in English (brobuddy_core.preview.friendly_label); Vietnamese
    /// gets the same verbs, "Bấm" for every click as in the walkthrough steps.
    static func vietnamese(_ label: String) -> String? {
        let verbs = [("Double-click", "Bấm đúp"), ("Right-click", "Bấm chuột phải"), ("Click", "Bấm"), ("Press", "Nhấn"),
                     ("Type", "Gõ"), ("Scroll up", "Cuộn lên"), ("Scroll down", "Cuộn xuống"), ("Drag", "Kéo"),
                     ("Open a web page", "Mở một trang web"), ("Open an app", "Mở một ứng dụng"), ("Open", "Mở"),
                     ("Volume", "Âm lượng")]
        guard let (en, vi) = verbs.first(where: { label == $0.0 || label.hasPrefix($0.0 + " ") }) else { return nil }
        var rest = String(label.dropFirst(en.count))
        // " in <app>" comes last, after any quoted text (which may itself contain " in ").
        if let r = rest.range(of: "\u{201D} in ", options: .backwards) {
            rest.replaceSubrange(r, with: "\u{201D} trong ")
        } else if rest.hasPrefix(" in ") {
            rest = " trong " + rest.dropFirst(4)
        }
        return vi + rest
    }
}

struct SavedWalkthrough: Equatable, Identifiable {
    let id: String
    let name: String
    let app: String
    let bundleID: String
    let steps: Int
    let created: Date?
}

enum PauseKind: String { case mouse, keyboard }

/// Everything the server sends for wave 2 (docs/SETTINGS_CONTRACT.md, "Wave 2"), parsed
/// defensively: a bad frame is dropped, never half-shown.
enum GuideEvent: Equatable {
    case mode(GuideMode, conversation: String)
    case step(WalkthroughStep)
    case done(WalkthroughFinish)
    case abandoned(walkID: String, reason: String)
    case preview(ActionPreview)
    case paused(PauseKind)
    case resumed
    case saved([SavedWalkthrough])
    case savedChanged
}

enum GuideWire {
    static let inbound: Set<String> = ["mode", "walkthrough_step", "walkthrough_back", "walkthrough_done", "walkthrough_abandoned",
                                       "action_preview", "paused", "resumed", "walkthroughs", "walkthrough_saved",
                                       "walkthrough_deleted"]

    static func parse(_ o: [String: Any]) -> GuideEvent? {
        func text(_ d: [String: Any], _ k: String, _ max: Int = 200) -> String {
            let s = (d[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return s.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? "" : String(s.prefix(max))
        }
        switch o["type"] as? String ?? "" {
        case "mode":
            return GuideMode(wire: text(o, "mode")).map { .mode($0, conversation: text(o, "conversation_id", 128)) }
        case "walkthrough_step":
            let walk = text(o, "walk_id", 64), instruction = text(o, "instruction", 240)
            guard !walk.isEmpty, !instruction.isEmpty, let step = int(o["step"]), (1...50).contains(step) else { return nil }
            let target = o["target"] as? [String: Any] ?? [:]
            return .step(WalkthroughStep(walkID: walk, index: step, generation: int(o["generation"]) ?? 0, instruction: instruction,
                                         target: area(target), label: text(target, "label", 80),
                                         confidence: text(target, "confidence") == "best_guess" ? .bestGuess : .confirmed,
                                         app: text(o, "app", 80), saved: text(o, "source") == "saved"))
        case "walkthrough_done":
            let walk = text(o, "walk_id", 64)
            guard !walk.isEmpty else { return nil }
            return .done(WalkthroughFinish(walkID: walk, steps: max(0, int(o["steps"]) ?? 0),
                                           canSave: o["can_save"] as? Bool ?? false, summary: text(o, "summary", 200)))
        case "walkthrough_abandoned":
            return .abandoned(walkID: text(o, "walk_id", 64), reason: text(o, "reason", 40))
        case "action_preview":
            // hold_ms 0 is informational (other modes): nothing waits, so no card.
            let id = text(o, "preview_id", 64)
            guard !id.isEmpty, let hold = int(o["hold_ms"]), (1...30_000).contains(hold) else { return nil }
            let target = o["target"] as? [String: Any] ?? [:]
            let screen = (target["space"] as? String ?? "screen") == "screen"
            return .preview(ActionPreview(id: id, tool: text(o, "tool", 40), label: text(o, "friendly_label", 120),
                                          target: screen ? area(target) : nil, holdMs: hold,
                                          loud: isBool(o["loud"]) && o["loud"] as? Bool == true))
        case "paused":
            return .paused(PauseKind(rawValue: text(o, "kind")) ?? .mouse)
        case "resumed":
            return .resumed
        case "walkthroughs":
            guard let items = o["walkthroughs"] as? [[String: Any]] else { return nil }
            return .saved(items.prefix(200).compactMap(savedItem))
        case "walkthrough_saved", "walkthrough_deleted":
            return .savedChanged
        default:
            return nil // walkthrough_back: a fresh walkthrough_step follows
        }
    }

    private static func savedItem(_ o: [String: Any]) -> SavedWalkthrough? {
        guard let id = o["id"] as? String, !id.isEmpty, id.count <= 64, let name = o["name"] as? String, !name.isEmpty else { return nil }
        let created = (o["created_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return SavedWalkthrough(id: id, name: String(name.prefix(80)), app: String((o["app"] as? String ?? "").prefix(60)),
                                bundleID: String((o["app_bundle_id"] as? String ?? "").prefix(120)),
                                steps: max(0, int(o["steps"]) ?? 0), created: created)
    }

    /// JSON `true`/`false` only. `v is Bool` also matches every NSNumber 0 or 1 (step 1, y 0.0), so it can't be used.
    static func isBool(_ v: Any?) -> Bool {
        guard let v else { return false }
        return CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID()
    }

    static func int(_ v: Any?) -> Int? {
        if isBool(v) { return nil }
        if let i = v as? Int { return i }
        if let d = v as? Double, d.isFinite, abs(d) < 1e9 { return Int(d) }
        return nil
    }

    /// `rect`, else a 24 pt square around `point`. Symmetric bounds keep displays left of/above main.
    static func area(_ target: [String: Any]) -> CGRect? {
        func nums(_ v: Any?, _ keys: [String]) -> [Double]? {
            guard let d = v as? [String: Any] else { return nil }
            let n = keys.compactMap { k -> Double? in
                guard !isBool(d[k]) else { return nil }
                return (d[k] as? NSNumber)?.doubleValue
            }
            return n.count == keys.count && n.allSatisfy({ $0.isFinite && abs($0) <= 1e7 }) ? n : nil
        }
        if let r = nums(target["rect"], ["x", "y", "width", "height"]), r[2] >= 0, r[3] >= 0, r[2] * r[3] > 0 || r[2] + r[3] > 0 {
            return CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        }
        if let p = nums(target["point"], ["x", "y"]) { return CGRect(x: p[0] - 12, y: p[1] - 12, width: 24, height: 24) }
        return nil
    }

    // Outbound frames.
    static func setMode(_ m: GuideMode, conversation: String) -> [String: Any] {
        ["type": "set_mode", "mode": m.rawValue, "conversation_id": conversation]
    }
    static func guideMe(goal: String, language: String, conversation: String) -> [String: Any] {
        ["type": "guide_me", "goal": goal, "language": language, "conversation_id": conversation]
    }
    static func advance(_ s: WalkthroughStep, click: CGPoint? = nil) -> [String: Any] {
        var f: [String: Any] = ["type": "walkthrough_advance", "walk_id": s.walkID, "generation": s.generation,
                                "reason": click == nil ? "next" : "user_click"]
        if let click { f["x"] = Double(click.x); f["y"] = Double(click.y) }
        return f
    }
    static func back(_ s: WalkthroughStep) -> [String: Any] {
        ["type": "walkthrough_back", "walk_id": s.walkID, "generation": s.generation]
    }
    static func stop(walkID: String) -> [String: Any] { ["type": "walkthrough_stop", "walk_id": walkID] }
    static func save(walkID: String, name: String) -> [String: Any] { ["type": "save_walkthrough", "walk_id": walkID, "name": name] }
    static func previewResponse(_ id: String, now: Bool) -> [String: Any] {
        ["type": "preview_response", "preview_id": id, "decision": now ? "now" : "cancel"]
    }
    static func userActivity(_ kind: PauseKind, distance: Double? = nil) -> [String: Any] {
        var f: [String: Any] = ["type": "user_activity", "kind": kind.rawValue]
        if let distance { f["distance"] = distance }
        return f
    }

    /// A user click counts for the step when it lands on the target, with the contract's 8 pt slack.
    static func hits(_ target: CGRect?, _ p: CGPoint) -> Bool { target?.insetBy(dx: -8, dy: -8).contains(p) ?? false }

    /// "turn on dark mode" -> "Turn on dark mode", at most 40 characters.
    static func saveName(goal: String, summary: String, app: String) -> String {
        let base = [goal, app, summary].first { !$0.isEmpty } ?? "Walkthrough"
        let short = base.count > 40 ? String(base.prefix(39)) + "…" : base
        return short.prefix(1).uppercased() + short.dropFirst()
    }
}

// MARK: - Pure logic (unit-tested)

/// Esc twice within `window` seconds stops everything. A third press starts over.
struct EscTwice {
    var window: TimeInterval = 1
    private var last: TimeInterval?
    mutating func press(at t: TimeInterval) -> Bool {
        if let last, t - last <= window, t >= last { self.last = nil; return true }
        last = t
        return false
    }
}

/// Permission-free walkthrough clicks: a left-button press edge from polling `NSEvent.pressedMouseButtons`.
struct PressEdge {
    var wasDown = false
    /// True once per press, when it starts on `target` (Quartz).
    mutating func update(down: Bool, at p: CGPoint, target: CGRect?) -> Bool {
        defer { wasDown = down }
        return down && !wasDown && GuideWire.hits(target, p)
    }
}

/// Plain Esc as a Carbon hot key (no permission), held only while a step or preview card is up:
/// a global Esc at any other time would steal it from the user's apps.
struct CardEscHotkey {
    static let id: UInt32 = 0xE5C
    let register: () -> Bool
    let unregister: () -> Void
    private(set) var on = false
    mutating func update(cardVisible: Bool) {
        guard cardVisible != on else { return }
        if cardVisible { on = register() } else { unregister(); on = false }
    }
}

/// The "allow Input Monitoring" hint shows once ever, only when it is missing.
enum InputMonitoringNudge {
    static let key = "brobuddy.inputMonitoringHintShown"
    static func take(allowed: Bool, defaults: UserDefaults = .standard) -> Bool {
        guard !allowed, !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }
}

/// Which tapped events count as the user's own hands.
enum InputOrigin {
    /// BroBuddy tags what it posts with this user-data value ('BBDY').
    static let marker: Int64 = 0x4242_4459

    /// Real hardware input comes from the HID system with no posting process. Anything another
    /// process posted (BroBuddy's server, pyautogui, our own taps), anything carrying our marker,
    /// and anything within `grace` seconds after BroBuddy said it acted is ignored.
    static func isUser(sourcePID: Int64, userData: Int64, stateID: Int64, at t: TimeInterval,
                       lastSyntheticAt: TimeInterval?, grace: TimeInterval = 0.25) -> Bool {
        if userData == marker || sourcePID != 0 { return false }
        if stateID == -1 /* kCGEventSourceStatePrivate */ { return false }
        if let s = lastSyntheticAt, t >= s, t - s < grace { return false }
        return true
    }
}

/// Mouse jitter tolerance and send throttle for `user_activity`.
struct ActivityGate {
    var minInterval: TimeInterval = 1
    var jitter: CGFloat = 6
    private var lastSent: TimeInterval?
    private var anchor: CGPoint?

    /// Moves only count once the pointer drifts past `jitter` points from where it rested.
    mutating func move(to p: CGPoint) -> Bool {
        guard let a = anchor else { anchor = p; return false }
        guard hypot(p.x - a.x, p.y - a.y) > jitter else { return false }
        anchor = p
        return true
    }

    mutating func shouldSend(at t: TimeInterval) -> Bool {
        if let lastSent, t - lastSent < minInterval, t >= lastSent { return false }
        lastSent = t
        return true
    }

    mutating func reset() { lastSent = nil; anchor = nil }
}

/// The preview card's hold ring: full at start, empty at `holdMs`.
struct PreviewHold {
    let start: TimeInterval
    let holdMs: Int
    var duration: TimeInterval { Double(holdMs) / 1000 }
    func remaining(at t: TimeInterval) -> Double { max(0, min(1, 1 - (t - start) / duration)) }
    func expired(at t: TimeInterval) -> Bool { t - start >= duration }
}

/// Where the step bubble goes (AppKit coordinates): beside the target and the companion,
/// never over either, inside the visible frame of the display that holds the target.
enum WalkthroughLayout {
    static let gap: CGFloat = 14

    /// `neighbours` (AppKit) are other controls near the target: a spot clear of them wins when one exists.
    static func bubble(size: CGSize, target: CGRect, companion: CGRect?, visible: CGRect, neighbours: [CGRect] = []) -> CGRect {
        let avoid = [target.insetBy(dx: -8, dy: -8)] + (companion.map { [$0] } ?? [])
        let union = avoid.reduce(CGRect.null) { $0.union($1) }
        let x = target.midX - size.width / 2, y = target.midY - size.height / 2
        let candidates = [
            CGRect(x: x, y: union.maxY + gap, width: size.width, height: size.height),             // above
            CGRect(x: x, y: union.minY - gap - size.height, width: size.width, height: size.height), // below
            CGRect(x: union.maxX + gap, y: y, width: size.width, height: size.height),             // right
            CGRect(x: union.minX - gap - size.width, y: y, width: size.width, height: size.height), // left
            CGRect(x: x, y: target.maxY + gap, width: size.width, height: size.height),            // above target only
            CGRect(x: x, y: target.minY - gap - size.height, width: size.width, height: size.height),
        ].map { CompanionDisplay.fit($0, in: visible) }
        let card = { (c: CGRect) in c.insetBy(dx: 16, dy: 16) } // the shadow margin may overlap neighbours
        if let roomy = candidates.first(where: { c in avoid.allSatisfy { !c.intersects($0) } && neighbours.allSatisfy { !card(c).intersects($0) } }) {
            return roomy
        }
        if let clean = candidates.first(where: { c in avoid.allSatisfy { !c.intersects($0) } }) { return clean }
        // Tiny screens: the target itself is what must stay visible.
        let keep = target.insetBy(dx: -2, dy: -2)
        return candidates.min { overlap($0, keep) < overlap($1, keep) } ?? candidates[0]
    }

    /// The Ask about this card (AppKit; `size` includes the 16 pt shadow margin). It never covers the
    /// element being asked about, nor a band above it (its label or heading usually sits there):
    /// snug under it first, flush with one of its edges, then beside it, then above.
    static func askCard(size: CGSize, element: CGRect, visible: CGRect, pad: CGFloat = 16) -> CGRect {
        let el = element.isNull ? CGRect(origin: CGPoint(x: visible.midX, y: visible.midY), size: .zero) : element
        let keep = CGRect(x: el.minX - 10, y: el.minY - 10, width: el.width + 20, height: el.height + 20 + 40)
        let w = size.width, h = size.height
        let candidates = [
            CGRect(x: el.minX - pad, y: keep.minY - h + pad - 4, width: w, height: h),          // below, left edges flush
            CGRect(x: el.maxX + pad - w, y: keep.minY - h + pad - 4, width: w, height: h),      // below, right edges flush
            CGRect(x: keep.maxX - pad + 4, y: el.maxY + pad - h, width: w, height: h),          // right, tops flush
            CGRect(x: keep.minX - w + pad - 4, y: el.maxY + pad - h, width: w, height: h),      // left, tops flush
            CGRect(x: el.minX - pad, y: keep.maxY - pad + 4, width: w, height: h),              // above the band
        ].map { CompanionDisplay.fit($0, in: visible) }
        let card = { (r: CGRect) in r.insetBy(dx: pad, dy: pad) }
        if let clean = candidates.first(where: { !card($0).intersects(keep) }) { return clean }
        return candidates.min { overlap(card($0), el) < overlap(card($1), el) } ?? candidates[0]
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    struct Plan {
        /// AppKit frames.
        let bubble: CGRect
        let companion: CGRect?
        /// Quartz ink: the hugging ring, then the strand from the card to the ring (when not touching).
        let strokes: [GuideStroke]
    }

    /// Everything for one marked control. `target` is Quartz; `visible` is the AppKit visible frame of
    /// the display holding it; `panelSize` includes the card's 16 pt shadow margin.
    static func plan(target: CGRect, panelSize: CGSize, display: CompanionDisplay, visible: CGRect,
                     companion: ((CGRect) -> CGRect?)?, soft: Bool = false, neighbours: [CGRect] = []) -> Plan {
        let ring = display.appKit(GuideInk.ring(around: target))
        let landing = companion?(ring)
        let frame = bubble(size: panelSize, target: ring, companion: landing, visible: visible, neighbours: neighbours)
        let card = frame.insetBy(dx: 16, dy: 16)
        let start = strandStart(bubble: card, target: ring)
        let end = CGPoint(x: min(max(start.x, ring.minX + 6), ring.maxX - 6),
                          y: start.y >= ring.maxY ? ring.maxY + 5 : start.y <= ring.minY ? ring.minY - 5 : ring.midY)
        let q = { (p: CGPoint) in display.appKit(p) } // the y flip is its own inverse
        var strokes = [GuideStroke(kind: .circle, points: [target.origin, CGPoint(x: target.maxX, y: target.maxY)], soft: soft)]
        if hypot(end.x - start.x, end.y - start.y) > 18 { strokes.append(GuideStroke(kind: .arrow, points: [q(start), q(end)])) }
        return Plan(bubble: frame, companion: landing, strokes: strokes)
    }

    /// The point on `bubble`'s edge closest to `target`'s centre, for the ink strand.
    static func strandStart(bubble: CGRect, target: CGRect) -> CGPoint {
        CGPoint(x: min(max(target.midX, bubble.minX + 18), bubble.maxX - 18),
                y: target.midY > bubble.maxY ? bubble.maxY : target.midY < bubble.minY ? bubble.minY : bubble.midY)
    }
}

// MARK: - Store

/// Single source of truth for the wave 2 desktop surfaces. Sends through `send`.
@MainActor
final class GuideSession: ObservableObject {
    static let shared = GuideSession()
    static let modeKey = "brobuddy.guide.mode"

    @Published private(set) var mode: GuideMode
    @Published private(set) var step: WalkthroughStep?
    @Published private(set) var finish: WalkthroughFinish?
    @Published private(set) var preview: ActionPreview?
    @Published private(set) var previewStarted: TimeInterval = 0
    @Published private(set) var paused: PauseKind?
    @Published private(set) var saved: [SavedWalkthrough] = []
    @Published private(set) var savedLoaded = false

    var send: (([String: Any]) -> Void)?
    /// The chat whose mode the server should follow ("" = default chat) and the reply language.
    var conversation: () -> String = { "" }
    var language: () -> String = { "en" }
    /// Presentation hook (DesktopGuideSurfaces).
    var onChange: (() -> Void)?
    private var goal = ""
    private var runTotal: Int?
    private var clickedStep: String?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = GuideMode(wire: defaults.string(forKey: Self.modeKey) ?? "") ?? .act
    }

    var walkthroughActive: Bool { step != nil }

    func setMode(_ m: GuideMode) {
        guard m != mode else { return }
        mode = m
        defaults.set(m.rawValue, forKey: Self.modeKey)
        sendMode()
    }

    /// The default chat and the open one both follow the picker; every command also carries it.
    private func sendMode() {
        send?(GuideWire.setMode(mode, conversation: ""))
        let chat = conversation()
        if !chat.isEmpty { send?(GuideWire.setMode(mode, conversation: chat)) }
    }

    /// Re-announce the remembered mode once the socket links.
    func linked() { sendMode(); requestSaved() }

    func receive(_ event: GuideEvent) {
        switch event {
        case .mode(let m, let chat):
            guard chat.isEmpty || chat == conversation() else { return }
            mode = m; defaults.set(m.rawValue, forKey: Self.modeKey)
        case .step(let s):
            // Older generations lose (the server bumps it on every step, back and stop).
            if let step, step.walkID == s.walkID, s.generation < step.generation { return }
            finish = nil; step = s
            if s.saved, s.total == nil { step?.total = runTotal }
        case .done(let f): step = nil; finish = f
        case .abandoned(let walk, _): if walk.isEmpty || walk == step?.walkID || walk == finish?.walkID { step = nil; finish = nil }
        case .preview(let p): preview = p; previewStarted = ProcessInfo.processInfo.systemUptime
        case .paused(let k): paused = k
        case .resumed: paused = nil
        case .saved(let list): saved = list; savedLoaded = true
        case .savedChanged: requestSaved()
        }
        onChange?()
    }

    // Walkthrough controls.
    func next() { if let step { send?(GuideWire.advance(step)) } }
    func back() { if let step, step.index > 1 { send?(GuideWire.back(step)) } }
    /// The user clicked; only a click on the target counts. Returns true when it was sent.
    @discardableResult
    func userClicked(at p: CGPoint) -> Bool {
        guard let step, GuideWire.hits(step.target, p) else { return false }
        // One advance per step generation, however many presses land on it.
        let key = "\(step.walkID)#\(step.generation)"
        guard key != clickedStep else { return false }
        clickedStep = key
        send?(GuideWire.advance(step, click: p))
        return true
    }
    func stopWalkthrough() {
        if let step { send?(GuideWire.stop(walkID: step.walkID)) }
        step = nil; finish = nil; onChange?()
    }
    /// Keep sends save_walkthrough; Skip sends nothing (contract: "no message for Skip").
    func keep(_ yes: Bool) {
        guard let finish else { return }
        if yes { send?(GuideWire.save(walkID: finish.walkID, name: GuideWire.saveName(goal: goal, summary: finish.summary, app: ""))) }
        self.finish = nil
        onChange?()
    }
    func start(goal: String) {
        let goal = String(goal.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !goal.isEmpty else { return }
        self.goal = goal
        runTotal = nil
        send?(GuideWire.guideMe(goal: goal, language: language(), conversation: conversation()))
    }

    // Preview.
    func respond(now: Bool) {
        guard let preview else { return }
        send?(GuideWire.previewResponse(preview.id, now: now))
        self.preview = nil
        onChange?()
    }
    /// The hold ran out: the server decides (safe actions go ahead, others ask); the card just leaves.
    func previewExpired(_ id: String) { if preview?.id == id { preview = nil; onChange?() } }

    func resume() { send?(["type": "resume"]) }

    // Saved walkthroughs.
    func requestSaved() { send?(["type": "list_walkthroughs"]) }
    func run(_ w: SavedWalkthrough) { goal = w.name; runTotal = w.steps > 0 ? w.steps : nil; send?(["type": "run_walkthrough", "id": w.id]) }
    func delete(_ w: SavedWalkthrough) {
        send?(["type": "delete_walkthrough", "id": w.id])
        saved.removeAll { $0.id == w.id }
    }

    /// Stop everything: local state only; the server already hears stop_all (which ends walkthroughs).
    func clearAll() {
        step = nil; finish = nil; preview = nil; paused = nil
        onChange?()
    }

    #if DEBUG
    func snapshot(mode: GuideMode = .act, step: WalkthroughStep? = nil, finish: WalkthroughFinish? = nil,
                  preview: ActionPreview? = nil, paused: PauseKind? = nil, saved: [SavedWalkthrough]? = nil) {
        self.mode = mode; self.step = step; self.finish = finish; self.preview = preview; self.paused = paused
        previewStarted = ProcessInfo.processInfo.systemUptime - 0.9
        if let saved { self.saved = saved; savedLoaded = true }
    }
    #endif
}
#endif
