#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

// Wave 5 "like Skydive": speed setting, live step ticker, act while talking, Talk to BroBuddy hotkey.
// Wire names (docs/SETTINGS_CONTRACT.md, "Wave 5") live in `FastWire` only.

/// How fast BroBuddy acts. Every speed keeps every safety check; only the AI tier, steps per AI call
/// and how long it waits to see a change differ (server: brobuddy_core.fastloop.SPEEDS).
enum ActSpeed: String, CaseIterable, Identifiable {
    case careful, `default`, fastest
    var id: String { rawValue }

    func title(vi: Bool) -> String {
        switch self {
        case .careful: return vi ? "Cẩn thận" : "Careful"
        case .default: return vi ? "Vừa" : "Default"
        case .fastest: return vi ? "Nhanh nhất" : "Fastest"
        }
    }

    func blurb(vi: Bool) -> String {
        switch self {
        case .careful: return vi ? "Từng bước một, nhìn kỹ sau mỗi cú bấm." : "One step at a time, checks closely after every click."
        case .default: return vi ? "Vài bước liền một lúc, vẫn kiểm tra sau mỗi bước." : "A few steps in a row, still checks after each one."
        case .fastest: return vi ? "Nhiều bước liền, AI nhanh hơn. Việc quan trọng vẫn hỏi bạn trước."
                                  : "Many steps in a row on a quicker AI. Big things still ask you first."
        }
    }

    var icon: String {
        switch self {
        case .careful: return "tortoise.fill"
        case .default: return "figure.walk"
        case .fastest: return "hare.fill"
        }
    }
}

/// One `action_step` frame.
struct ActionStep: Equatable {
    enum State: String { case doing, done, failed }
    let runID: String
    let index: Int
    let state: State
    let labelEN: String
    let labelVI: String
    func label(vi: Bool) -> String { vi && !labelVI.isEmpty ? labelVI : labelEN }
}

/// The island's "Opening Safari → Typing “cats” → Pressing Return". Pure, unit-tested.
struct ActionTicker: Equatable {
    static let shown = 3
    private(set) var runID = ""
    private(set) var steps: [ActionStep] = []

    var isEmpty: Bool { steps.isEmpty }
    var current: ActionStep? { steps.last }

    /// A step of a newer run starts a fresh ticker; a state change updates its step in place.
    mutating func apply(_ step: ActionStep) {
        if step.runID != runID { runID = step.runID; steps = [] }
        if let i = steps.firstIndex(where: { $0.index == step.index }) { steps[i] = step } else {
            steps.append(step)
            steps.sort { $0.index < $1.index }
        }
        if steps.count > 20 { steps.removeFirst(steps.count - 20) }
    }

    mutating func clear() { steps = []; runID = "" }

    /// The last few labels, oldest first.
    func line(vi: Bool) -> String { steps.suffix(Self.shown).map { $0.label(vi: vi) }.joined(separator: " → ") }
}

/// Partial transcripts worth sending: changed, at least two words, at most every `interval` seconds.
struct PartialGate {
    var interval: TimeInterval = 0.35
    private var last = ""
    private var sentAt: TimeInterval?

    // Explicit: older Swift (CI) makes the memberwise init private because of the private vars.
    init(interval: TimeInterval = 0.35) { self.interval = interval }

    mutating func shouldSend(_ text: String, at t: TimeInterval) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.split(separator: " ").count >= 2, clean != last else { return false }
        if let sentAt, t - sentAt < interval, t >= sentAt { return false }
        last = clean
        sentAt = t
        return true
    }

    mutating func reset() { last = ""; sentAt = nil }
}

/// "Talk to BroBuddy" uses ctrl Space like Skydive only when macOS doesn't use it (input sources).
/// Otherwise push to talk (opt Space) does the job, and pressing it while BroBuddy acts stops the run.
enum TalkSessionKey {
    static let preferred = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: KeyCombo.control, key: "Space")

    /// Pure: whether the session hotkey should register, given the clash check for its binding.
    static func usable(_ clashes: [ShortcutClash.Clash]) -> Bool {
        !clashes.contains { $0.bindingID == ShortcutAction.talkSession.rawValue && $0.kind == .system }
    }

    /// What one press of the session hotkey does.
    enum Press: Equatable { case listen, send, stop }
    static func press(listening: Bool, busy: Bool) -> Press {
        if listening { return .send }
        return busy ? .stop : .listen
    }

    static func fallbackNote(vi: Bool, talkKey: String) -> String {
        vi ? "Mac này dùng ctrl Space để đổi bàn phím, nên tạm thời phím Giữ để nói (\(talkKey)) làm việc này."
           : "This Mac uses ctrl Space to switch keyboards, so push to talk (\(talkKey)) does this job for now."
    }
}

enum FastWire {
    static func parse(_ o: [String: Any]) -> ActionStep? {
        func text(_ k: String) -> String {
            let s = (o[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return s.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? "" : String(s.prefix(80))
        }
        guard o["type"] as? String == "action_step", let index = GuideWire.int(o["step"]), (1...500).contains(index),
              let state = ActionStep.State(rawValue: text("state")), !text("label_en").isEmpty else { return nil }
        return ActionStep(runID: String(text("run_id").prefix(64)), index: index, state: state,
                          labelEN: text("label_en"), labelVI: text("label_vi"))
    }

    static func config(speed: ActSpeed, actWhileTalking: Bool) -> [String: Any] {
        ["type": "fast_config", "speed": speed.rawValue, "enabled": true, "act_while_talking": actWhileTalking]
    }
    static func partial(_ text: String, language: String) -> [String: Any] {
        ["type": "speech_partial", "text": String(text.prefix(500)), "language": language]
    }
    static let partialCancel: [String: Any] = ["type": "speech_partial_cancel"]
}

/// Owns the speed setting, the ticker and the partial-transcript sends.
@MainActor
final class FastSession: ObservableObject {
    static let shared = FastSession()
    static let speedKey = "brobuddy.fast.speed"
    static let talkingKey = "brobuddy.fast.actWhileTalking"
    static let takeOverKey = "brobuddy.fast.takeOverHintShown"

    @Published private(set) var speed: ActSpeed
    @Published private(set) var actWhileTalking: Bool
    @Published private(set) var ticker = ActionTicker()
    /// First acting run ever: "You can take over anytime — move the mouse" for a few seconds.
    @Published private(set) var takeOverHint = false
    var send: (([String: Any]) -> Void)?
    var language: () -> String = { "en" }
    private var gate = PartialGate()
    private var hintTask: Task<Void, Never>?
    private let defaults: UserDefaults
    private var subscriptions: Set<AnyCancellable> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        speed = ActSpeed(rawValue: defaults.string(forKey: Self.speedKey) ?? "") ?? .default
        actWhileTalking = defaults.object(forKey: Self.talkingKey) as? Bool ?? true
    }

    func attach(_ agent: AgentWebSocketClient) {
        send = { [weak agent] in agent?.sendJSON($0) }
        language = { [weak agent] in agent?.appLanguage == "vi" ? "vi" : "en" }
        agent.$macLinked.removeDuplicates().filter { $0 }.sink { [weak self] _ in self?.sendConfig() }.store(in: &subscriptions)
        agent.$executionState.removeDuplicates().sink { [weak self] state in
            if state == .idle { self?.runEnded() }
        }.store(in: &subscriptions)
    }

    func setSpeed(_ s: ActSpeed) {
        guard s != speed else { return }
        speed = s
        defaults.set(s.rawValue, forKey: Self.speedKey)
        sendConfig()
    }

    func setActWhileTalking(_ on: Bool) {
        actWhileTalking = on
        defaults.set(on, forKey: Self.talkingKey)
        sendConfig()
    }

    private func sendConfig() { send?(FastWire.config(speed: speed, actWhileTalking: actWhileTalking)) }

    func receive(_ object: [String: Any]) {
        guard let step = FastWire.parse(object) else { return }
        if ticker.isEmpty { maybeShowTakeOverHint() }
        ticker.apply(step)
    }

    /// The ticker stays up a moment after the run so the last step can be read.
    private func runEnded() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            self?.ticker.clear()
        }
    }

    private func maybeShowTakeOverHint() {
        guard !defaults.bool(forKey: Self.takeOverKey) else { return }
        defaults.set(true, forKey: Self.takeOverKey)
        takeOverHint = true
        hintTask?.cancel()
        hintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.takeOverHint = false
        }
    }

    // Act while talking.
    func heard(_ partial: String) {
        guard actWhileTalking, gate.shouldSend(partial, at: ProcessInfo.processInfo.systemUptime) else { return }
        send?(FastWire.partial(partial, language: language()))
    }
    /// The utterance ended: sent (the command carries the rest) or dropped (undo the early step).
    func utteranceEnded(sent: Bool) {
        gate.reset()
        if !sent { send?(FastWire.partialCancel) }
    }

    static func takeOverText(vi: Bool) -> String {
        vi ? "Giành lại lúc nào cũng được — di chuột" : "Take over anytime — move the mouse"
    }

    #if DEBUG
    func snapshot(steps: [ActionStep], hint: Bool = false, speed: ActSpeed? = nil) {
        ticker.clear()
        steps.forEach { ticker.apply($0) }
        takeOverHint = hint
        if let speed { self.speed = speed }
    }
    #endif
}

// MARK: - Views

/// The trail under the island's title (which is the step happening now): the steps before it, each
/// with a tick. "✓ Opening Safari → ✓ Typing “cats”".
struct ActionTickerLine: View {
    let ticker: ActionTicker
    let vi: Bool

    var body: some View {
        let steps = Array(ticker.steps.dropLast().suffix(ActionTicker.shown - 1))
        HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                if i > 0 { Image(systemName: "arrow.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Buddy.inkFaint) }
                HStack(spacing: 3) {
                    Image(systemName: step.state == .failed ? "xmark" : "checkmark")
                        .font(.system(size: 8, weight: .heavy)).foregroundStyle(step.state == .failed ? Buddy.coral : Buddy.mint)
                    Text(step.label(vi: vi)).font(Buddy.text(11, .medium)).foregroundStyle(Buddy.inkSoft).lineLimit(1)
                }
                .layoutPriority(Double(i)) // the newest one keeps its words
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ticker.line(vi: vi))
    }
}

/// Settings › Shortcuts companion card: the speed picker and "start while I'm talking".
struct ActSpeedCard: View {
    @ObservedObject var session: FastSession = .shared
    let vi: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(ActSpeed.allCases) { s in
                    let on = s == session.speed
                    Button { session.setSpeed(s) } label: {
                        Label(s.title(vi: vi), systemImage: s.icon)
                            .font(Buddy.text(12.5, on ? .bold : .semibold))
                            .foregroundStyle(on ? Color.white : Buddy.ink)
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .background(Capsule().fill(on ? Buddy.accent : Color.clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? [.isSelected] : [])
                }
            }
            .padding(3)
            .background(Capsule().fill(Buddy.accentSoft))
            .overlay(Capsule().strokeBorder(Buddy.line.opacity(0.8), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(vi ? "Tốc độ" : "Speed")
            Text(session.speed.blurb(vi: vi))
                .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .id(session.speed).transition(.opacity)
            Toggle(isOn: Binding(get: { session.actWhileTalking }, set: { session.setActWhileTalking($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(vi ? "Bắt đầu khi bạn còn đang nói" : "Start while I'm still talking")
                        .font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                    Text(vi ? "“Mở Safari rồi…”: Safari mở ngay. Nếu bạn đổi ý, BroBuddy quay lại như cũ."
                            : "“Open Safari and…”: Safari opens right away. Change your mind and BroBuddy goes back.")
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .tint(Buddy.accent)
            HStack(spacing: 6) {
                Image(systemName: "computermouse.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Buddy.accent)
                Text(vi ? "Bạn có thể giành lại bất cứ lúc nào — chỉ cần di chuột." : "You can take over anytime — just move the mouse.").font(Buddy.text(12, .medium)).foregroundStyle(Buddy.inkSoft)
            }
            .accessibilityElement(children: .combine)
        }
        .animation(.easeOut(duration: 0.18), value: session.speed)
    }
}
#endif
