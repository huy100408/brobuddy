#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Mode picker

/// Three-way "how should BroBuddy help" switch. A sliding blue pill; compact shows icons only.
struct GuideModePicker: View {
    let mode: GuideMode
    let vi: Bool
    var compact = false
    /// Short labels in equal segments that share the available width (menu bar card).
    var fill = false
    let pick: (GuideMode) -> Void
    @Namespace private var slide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// White by day; a lifted brand blue at twilight so the pick reads at a glance.
    static let knob = Buddy.adaptive(0xFFFFFF, 0x3A5BB0)

    var body: some View {
        // Narrow cards (menu bar, long Vietnamese words) drop the icons before any label gets cut.
        if fill { ViewThatFits(in: .horizontal) { row(icons: true); row(icons: false) } } else { row(icons: true) }
    }

    private func row(icons: Bool) -> some View {
        HStack(spacing: fill ? 0 : 2) {
            ForEach(GuideMode.allCases) { m in
                let on = m == mode
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.72)) { pick(m) }
                } label: {
                    HStack(spacing: fill ? 4 : 5) {
                        if icons { Image(systemName: m.icon).font(.system(size: compact ? 11 : fill ? 10 : 11.5, weight: .bold)) }
                        if fill {
                            Text(m.title(vi: vi)).font(Buddy.text(11, .bold)).lineLimit(1).fixedSize()
                        } else if !compact {
                            Text(m.title(vi: vi)).font(Buddy.text(12.5, .bold)).lineLimit(1).fixedSize()
                        }
                    }
                    // A white knob that slides along a soft blue track: a setting, not a call to action.
                    .foregroundStyle(on ? Buddy.ink : Buddy.inkSoft)
                    .padding(.horizontal, compact ? 9 : fill ? 8 : 12)
                    .frame(maxWidth: fill ? .infinity : nil)
                    .frame(height: compact ? 24 : 30)
                    .background {
                        if on {
                            Capsule().fill(Self.knob)
                                .shadow(color: Buddy.shadow, radius: 3, y: 1.5)
                                .overlay(Capsule().strokeBorder(Buddy.accent.opacity(0.6), lineWidth: 1.5))
                                .matchedGeometryEffect(id: "pill", in: slide)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .help(m.blurb(vi: vi))
                .accessibilityLabel(m.title(vi: vi))
                .accessibilityHint(m.blurb(vi: vi))
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Buddy.accentSoft))
        .overlay(Capsule().strokeBorder(Buddy.line.opacity(0.8), lineWidth: 1))
        .fixedSize(horizontal: !fill, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(vi ? "Cách BroBuddy giúp" : "How BroBuddy helps")
    }
}

/// Picker plus BroBuddy's one-line explanation, for Home and the menu bar card.
struct GuideModeRow: View {
    @ObservedObject var session: GuideSession = .shared
    let vi: Bool
    var stacked = false

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            GuideModePicker(mode: session.mode, vi: vi, fill: stacked) { session.setMode($0) }
            Text(session.mode.blurb(vi: vi))
                .font(Buddy.text(11.5, .medium)).foregroundStyle(Buddy.inkSoft)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .id(session.mode).transition(.opacity)
        }
        .animation(.easeOut(duration: 0.18), value: session.mode)
    }
}

// MARK: - Little shared bits

/// The esc key cap (the same chip as Settings › Shortcuts) with a few words, for hints in floating cards.
struct EscHint: View {
    let text: String
    var twice = false
    static let esc = KeyCombo(keyCode: 53, modifiers: 0, key: "esc")
    var body: some View {
        HStack(spacing: 5) {
            KeyCaps(combo: Self.esc, small: true, tint: Buddy.inkSoft)
            if twice { Text("×2").font(Buddy.text(11, .bold)).foregroundStyle(Buddy.inkSoft).fixedSize() }
            Text(text).font(Buddy.text(11, .medium)).foregroundStyle(Buddy.inkHint).lineLimit(1)
        }
        .accessibilityHidden(true)
    }
}

/// BroBuddy's face for cards: a bright sky disc with a white ring, so his navy headphones never
/// melt into a twilight card. Outer size is `size + 6`.
private struct CardAvatar: View {
    var pose: BuddyPose = .normal
    var size: CGFloat = 28
    var body: some View {
        BuddyMascot(pose: pose, size: size, animated: false, portrait: true)
            .padding(3)
            .background(Circle().fill(Buddy.sky))
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

private struct CardButton: View {
    let title: String
    var icon: String? = nil
    var trailingIcon: String? = nil
    var primary = false
    var tint: Color? = nil
    var iconTint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .heavy)).foregroundStyle(iconTint ?? (primary ? Color.white : (tint ?? Buddy.ink))) }
                Text(title).font(Buddy.text(12.5, .bold)).lineLimit(1).fixedSize()
                if let trailingIcon { Image(systemName: trailingIcon).font(.system(size: 10.5, weight: .heavy)) }
            }
            .foregroundStyle(primary ? Color.white : (tint ?? Buddy.ink))
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(primary ? AnyShapeStyle(LinearGradient(colors: [Buddy.accent, Buddy.accentStrong], startPoint: .top, endPoint: .bottom))
                                               : AnyShapeStyle((tint ?? Buddy.ink).opacity(0.08))))
            .overlay(Capsule().strokeBorder(primary ? Color.white.opacity(0.3) : (tint ?? Buddy.line).opacity(primary ? 0 : 0.35), lineWidth: 1))
            .shadow(color: primary ? Buddy.accent.opacity(0.3) : .clear, radius: 5, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(BuddyPressStyle())
    }
}

/// Text-only button for the rare, deliberate choice (Stop): no fill, so it never reads as the next step.
private struct QuietButton: View {
    let title: String
    var icon: String? = nil
    var tint: Color = Buddy.inkSoft
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 9.5, weight: .heavy)) }
                Text(title).font(Buddy.text(12.5, .bold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6).frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(BuddyPressStyle())
    }
}

/// Floating card skin: the island's porcelain/twilight surface with a soft lift.
private struct FloatingCard: ViewModifier {
    var corner: CGFloat = 20
    func body(content: Content) -> some View {
        content
            .background(BuddyFloatingSurface(corner: corner))
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .shadow(color: Color.black.opacity(0.16), radius: 14, y: 6)
            .padding(16) // room for the shadow inside the transparent panel
    }
}

extension View {
    fileprivate func floatingCard(corner: CGFloat = 20) -> some View { modifier(FloatingCard(corner: corner)) }
}

// MARK: - Walkthrough bubble

struct WalkthroughBubble: View {
    @ObservedObject var session: GuideSession
    let vi: Bool
    /// False while the companion himself is on screen: one BroBuddy at a time.
    var avatar = true

    var body: some View {
        Group {
            if let step = session.step { stepCard(step) }
            else if let finish = session.finish { finishCard(finish) }
        }
        .frame(width: 300)
        .floatingCard()
    }

    private func stepCard(_ step: WalkthroughStep) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if avatar { CardAvatar() }
                (Text(step.heading(vi: vi)).font(Buddy.text(11.5, .heavy)).foregroundColor(Buddy.accentInk)
                    + Text(step.app.isEmpty ? "" : "  ·  \(step.app)").font(Buddy.text(11.5, .semibold)).foregroundColor(Buddy.inkFaint))
                    .lineLimit(1)
                if step.confidence == .bestGuess {
                    Label(vi ? "đoán thôi" : "best guess", systemImage: "questionmark.circle.fill")
                        .font(Buddy.text(10.5, .bold)).foregroundStyle(Buddy.adaptive(0x8A5300, 0xFFD27A))
                        .padding(.horizontal, 7).frame(height: 19)
                        .background(Capsule().fill(Buddy.sun.opacity(0.18)))
                        .help(vi ? "BroBuddy không chắc lắm chỗ này. Nhìn kỹ trước khi bấm nhé." : "I'm not totally sure this is the right spot. Have a look before you click.")
                }
                Spacer(minLength: 0)
            }
            Text(step.instruction)
                .font(Buddy.text(15, .semibold)).foregroundStyle(Buddy.ink)
                .fixedSize(horizontal: false, vertical: true)
            // The user does the click; BroBuddy only points.
            Label(vi ? "Tới lượt bạn — bấm vào đó, BroBuddy chờ" : "Your turn — click it, I'll wait", systemImage: "cursorarrow.click")
                .font(Buddy.text(11.5, .medium)).foregroundStyle(Buddy.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                // Stop sits alone on the far left as a quiet text button: never next to Back.
                QuietButton(title: vi ? "Dừng" : "Stop", icon: "xmark", tint: Buddy.coral) { session.stopWalkthrough() }
                    .padding(.leading, -6) // its text, not its hit area, lines up with the card's text
                Spacer(minLength: 16)
                if step.index > 1 { CardButton(title: vi ? "Lùi" : "Back", icon: "chevron.left") { session.back() } }
                CardButton(title: vi ? "Tiếp" : "Next", trailingIcon: "chevron.right", primary: true) { session.next() }
            }
            // Esc works while the card is up even without Input Monitoring (a temporary hot key).
            EscHint(text: vi ? "để dừng" : "to stop")
        }
        .padding(14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(step.heading(vi: vi)). \(step.instruction)")
    }

    private func finishCard(_ finish: WalkthroughFinish) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if avatar { CardAvatar(pose: .success, size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(vi ? "Xong rồi, giỏi quá!" : "You did it!").font(Buddy.display(17)).foregroundStyle(Buddy.ink)
                    Text(finish.summary.isEmpty ? (vi ? "\(finish.steps) bước, tự tay bạn bấm hết." : "\(finish.steps) steps, every click yours.")
                                                : finish.summary)
                        .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.ink.opacity(0.8)) // AA on the frosted card
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if finish.canSave {
                Text(vi ? "Giữ các bước này cho lần sau?" : "Keep these steps for next time?")
                    .font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                    .fixedSize(horizontal: false, vertical: true)
                // Keep is the one real choice; ignoring the card is Skip (nothing saved).
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    CardButton(title: vi ? "Bỏ qua" : "Skip") { session.keep(false) }
                    CardButton(title: vi ? "Giữ lại" : "Keep", icon: "bookmark.fill", primary: true) { session.keep(true) }
                }
            } else {
                HStack { Spacer(); CardButton(title: vi ? "Đóng" : "Close", primary: true) { session.keep(false) } }
            }
        }
        .padding(14)
        .accessibilityElement(children: .contain)
    }
}


// MARK: - Input Monitoring hint

/// Shown once, when a walkthrough or task starts without Input Monitoring.
struct InputMonitoringHintCard: View {
    let vi: Bool
    let open: () -> Void
    let dismiss: () -> Void
    static func text(vi: Bool) -> String {
        vi ? "Bật Theo dõi đầu vào để esc hai lần và tạm dừng khi bạn dùng chuột hoạt động."
           : "Allow Input Monitoring so esc twice and pause-on-mouse work."
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                CardAvatar()
                Text(Self.text(vi: vi)).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                CardButton(title: vi ? "Để sau" : "Not now") { dismiss() }
                CardButton(title: vi ? "Mở Cài đặt" : "Open Settings", primary: true) { open() }
            }
        }
        .padding(14)
        .frame(width: 300)
        .floatingCard()
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Preview card

struct PreviewCard: View {
    @ObservedObject var session: GuideSession
    let vi: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var frozenAt: TimeInterval? = nil // snapshots

    var body: some View {
        if let preview = session.preview {
            let hold = PreviewHold(start: session.previewStarted, holdMs: preview.holdMs)
            let tint = preview.loud ? Buddy.coral : Buddy.accent
            HStack(spacing: 12) {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: frozenAt != nil)) { tl in
                    let now = frozenAt ?? ProcessInfo.processInfo.systemUptime
                    let left = hold.remaining(at: now)
                    ZStack {
                        Circle().stroke(tint.opacity(0.18), lineWidth: 3.5)
                        Circle().trim(from: 0, to: left)
                            .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        CardAvatar(size: 34) // 40 pt outer: ~7 pt clear of the ring
                    }
                    .frame(width: 54, height: 54)
                    .onChange(of: hold.expired(at: now)) { done in
                        if done && frozenAt == nil { session.previewExpired(preview.id) }
                    }
                    .accessibilityLabel(vi ? "Còn \(Int((left * hold.duration).rounded(.up))) giây" : "\(Int((left * hold.duration).rounded(.up))) seconds left")
                }
                VStack(alignment: .leading, spacing: 6) {
                    if preview.loud {
                        // Full Control on something irreversible: louder, still 3 s and cancellable.
                        Label(vi ? "Không hoàn tác được" : "Can't undo", systemImage: "exclamationmark.triangle.fill")
                            .font(Buddy.text(11, .heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 8).frame(height: 20).background(Capsule().fill(ApprovalMode.coralFill))
                    }
                    Text(preview.sentence(vi: vi)).font(Buddy.text(14, .bold)).foregroundStyle(Buddy.ink)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if preview.loud {
                            // Can't undo: Cancel is the filled default; Now is a coral outline, never the inviting blue.
                            CardButton(title: vi ? "Hủy" : "Cancel", primary: true) { session.respond(now: false) }
                                .keyboardShortcut(.defaultAction)
                            CardButton(title: vi ? "Làm luôn" : "Now", icon: "bolt.fill", tint: Buddy.coral) { session.respond(now: true) }
                        } else {
                            CardButton(title: vi ? "Hủy" : "Cancel") { session.respond(now: false) }
                            CardButton(title: vi ? "Làm luôn" : "Now", icon: "bolt.fill", primary: true) { session.respond(now: true) }
                        }
                        EscHint(text: vi ? "để hủy" : "cancels").fixedSize()
                    }
                }
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
            .overlay {
                // On the card's own edge (inside floatingCard's shadow padding), not a frame floating around it.
                if preview.loud {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Buddy.coral, lineWidth: 2)
                }
            }
            .floatingCard()
            .accessibilityElement(children: .contain)
            .accessibilityLabel((preview.loud ? (vi ? "Không hoàn tác được. " : "Can't undo. ") : "") + preview.sentence(vi: vi))
        }
    }
}

// MARK: - Ask about this

@MainActor
final class AskModel: ObservableObject {
    enum Phase: Equatable { case composing, sending, answer(String), refused(AskRefusal), failed(String) }
    @Published var phase: Phase = .composing
    @Published var question = ""
    var element = PointedElement()
    var crop: Data?
    /// Wave 3: the document open in the pointed app's window, if any.
    var document: URL?
    var onSummarize: (() -> Void)?
    var onSend: ((String) -> Void)?
    var onWalk: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onOpenSettings: (() -> Void)?
}

struct AskComposerView: View {
    @ObservedObject var model: AskModel
    let vi: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CardAvatar(pose: pose, size: 30)
                Text(header).font(Buddy.text(12, .heavy)).foregroundStyle(Buddy.accentInk).lineLimit(1)
                Spacer(minLength: 0)
                Button { model.onClose?() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Buddy.inkSoft)
                        .frame(width: 22, height: 22).background(Circle().fill(Buddy.ink.opacity(0.06)))
                }
                .buttonStyle(.plain).accessibilityLabel(vi ? "Đóng" : "Close")
            }
            switch model.phase {
            case .composing, .sending:
                HStack(spacing: 8) {
                    TextField(vi ? "Hỏi về thứ này…" : "Ask about this…", text: $model.question)
                        .textFieldStyle(.plain).font(Buddy.text(14)).foregroundStyle(Buddy.ink)
                        .focused($focused)
                        .onSubmit(send)
                        .disabled(model.phase == .sending)
                    Button(action: send) {
                        Group {
                            if model.phase == .sending { BuddyBouncingDots(reduceMotion: false) }
                            else { Image(systemName: "arrow.up").font(.system(size: 13, weight: .heavy)).foregroundStyle(.white) }
                        }
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(model.phase == .sending ? Color.clear : Buddy.accent))
                    }
                    .buttonStyle(BuddyPressStyle()).disabled(model.phase == .sending)
                    .accessibilityLabel(vi ? "Gửi" : "Send")
                }
                .padding(.leading, 12).padding(.trailing, 4).frame(height: 38)
                .background(Capsule().fill(Buddy.surface))
                .overlay(Capsule().strokeBorder(Buddy.accent.opacity(0.5), lineWidth: 1.5))
                if model.phase == .composing, let document = model.document {
                    Button { model.onSummarize?() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text.magnifyingglass").font(.system(size: 13, weight: .bold))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(vi ? "Tóm tắt tài liệu này" : "Summarize this document").font(Buddy.text(13, .bold))
                                Text(document.lastPathComponent).font(Buddy.text(11, .medium)).opacity(0.85)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.accent))
                    }
                    .buttonStyle(BuddyPressStyle())
                    .help(vi ? "Nội dung tài liệu được gửi tới nhà cung cấp AI bạn đã chọn." : "The document's text goes to the AI provider you picked.")
                }
                if model.phase == .composing {
                    Text(vi ? "BroBuddy chỉ gửi một ảnh nhỏ quanh chỗ này, không gửi cả màn hình."
                            : "Only a small picture around this spot is sent, never your whole screen.")
                        .font(Buddy.text(11, .medium)).foregroundStyle(Buddy.inkHint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .answer(let text):
                let answer = Text(SpeechMarkup.strip(text)).font(Buddy.text(13.5)).foregroundStyle(Buddy.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                // ponytail: length heuristic instead of measuring; long answers scroll in a fixed box.
                if text.count > 420 { ScrollView { answer }.frame(height: 200) } else { answer }
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    CardButton(title: vi ? "Xong" : "Done") { model.onClose?() }
                    CardButton(title: vi ? "Chỉ từng bước" : "Walk me through it", icon: "hand.point.up.left.fill", primary: true) {
                        model.onWalk?(model.question)
                    }
                }
            case .refused(let why):
                Text(why.message(vi: vi)).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    if why == .noAccessibility {
                        CardButton(title: vi ? "Mở Cài đặt" : "Open Settings", icon: "gearshape.fill", primary: true) { model.onOpenSettings?() }
                    } else {
                        CardButton(title: vi ? "OK" : "Got it", primary: true) { model.onClose?() }
                    }
                }
            case .failed(let message):
                Text(message).font(Buddy.text(13, .medium)).foregroundStyle(Buddy.coral).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 330)
        .floatingCard()
        .onAppear {
            focused = true
            // Focusing selects the field's text; a grey selection box reads as a glitch. Caret to the end.
            for delay in [0.0, 0.15, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                for case let editor as NSTextView in NSApp.windows.compactMap(\.firstResponder)
                where editor.isFieldEditor && editor.string == model.question {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    editor.drawsBackground = false // its grey text background shows on the twilight card
                }
            } }
        }
        .onExitCommand { model.onClose?() }
    }

    private var pose: BuddyPose {
        switch model.phase {
        case .sending: return .working
        case .refused: return .angry
        case .failed: return .sad
        default: return .normal
        }
    }

    private var header: String {
        let name = model.element.name
        if case .refused = model.phase { return vi ? "Hỏi về thứ này" : "Ask about this" }
        return name.isEmpty ? (vi ? "Hỏi về thứ này" : "Ask about this") : (vi ? "Hỏi về \(name)" : "Ask about \(name)")
    }

    private func send() {
        guard model.phase == .composing else { return }
        model.phase = .sending
        model.onSend?(model.question)
    }
}

// MARK: - Saved walkthroughs (Macro Studio)

struct WalkthroughsSection: View {
    @ObservedObject var session: GuideSession = .shared
    let vi: Bool
    @State private var deleting: SavedWalkthrough?
    @State private var hovered: String?

    var body: some View {
        BuddyCard(title: vi ? "Hướng dẫn đã lưu" : "Walkthroughs", icon: "hand.point.up.left.fill") {
            if !session.saved.isEmpty {
                HStack(spacing: 8) {
                    BuddyMascot(pose: .success, size: 30, animated: false, portrait: true).accessibilityHidden(true)
                    Text(vi ? "Chạy lại một cái, BroBuddy chỉ từng chỗ để bấm." : "Run one and BroBuddy points at each spot again.")
                        .font(Buddy.text(12, .medium)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            if session.saved.isEmpty {
                HStack(spacing: 12) {
                    BuddyMascot(pose: .coffee, size: 40, animated: false, portrait: true).accessibilityHidden(true)
                    Text(vi ? "Chưa có hướng dẫn nào. Chọn “Chỉ hướng dẫn”, nhờ BroBuddy chỉ cách làm một việc, rồi bấm “Giữ lại” ở cuối."
                            : "No walkthroughs yet. Pick “Just guide me”, ask BroBuddy how to do something, then tap Keep at the end.")
                        .font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(newestFirst.enumerated()), id: \.element.id) { i, w in
                        if i > 0 { Divider().overlay(Buddy.line) }
                        row(w)
                    }
                }
            }
        }
        .confirmationDialog(vi ? "Xóa hướng dẫn này?" : "Delete this walkthrough?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { w in
            Button(vi ? "Xóa" : "Delete", role: .destructive) { session.delete(w) }
            Button(vi ? "Hủy" : "Cancel", role: .cancel) {}
        } message: { w in Text(verbatim: w.name) }
        .onAppear { if !session.savedLoaded { session.requestSaved() } }
    }

    private var newestFirst: [SavedWalkthrough] {
        session.saved.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
    }

    private func row(_ w: SavedWalkthrough) -> some View {
        HStack(spacing: 12) {
            AppIcon(bundleID: w.bundleID, name: w.app)
            VStack(alignment: .leading, spacing: 2) {
                Text(w.name).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink).lineLimit(1)
                Text(detail(w)).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkFaint).lineLimit(1)
            }
            Spacer(minLength: 8)
            // Quiet in every row; it turns into the filled button only on the row under the pointer.
            if hovered == w.id {
                CardButton(title: vi ? "Chạy hướng dẫn" : "Run as guide", icon: "play.fill", primary: true) { session.run(w) }
            } else {
                CardButton(title: vi ? "Chạy" : "Run", icon: "play.circle.fill", tint: Buddy.accentInk, iconTint: Buddy.accent) { session.run(w) }
                    .accessibilityLabel(vi ? "Chạy hướng dẫn \(w.name)" : "Run \(w.name) as a guide")
            }
            Button { deleting = w } label: {
                Image(systemName: "trash").font(.system(size: 12, weight: .semibold)).foregroundStyle(Buddy.inkFaint)
                    .frame(width: 28, height: 28).contentShape(Circle())
            }
            .buttonStyle(BuddyPressStyle())
            .help(vi ? "Xóa" : "Delete")
            .accessibilityLabel(vi ? "Xóa \(w.name)" : "Delete \(w.name)")
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside ? w.id : (hovered == w.id ? nil : hovered) }
    }

    private func detail(_ w: SavedWalkthrough) -> String {
        let steps = vi ? "\(w.steps) bước" : (w.steps == 1 ? "1 step" : "\(w.steps) steps")
        let app = w.app.isEmpty ? [] : [w.app]
        // The server keeps no last-used time yet; show when it was saved.
        let used = w.created.map { date -> String in
            let f = RelativeDateTimeFormatter()
            f.locale = Locale(identifier: vi ? "vi_VN" : "en_US")
            return (vi ? "lưu " : "saved ") + f.localizedString(for: date, relativeTo: Date())
        }
        return (app + [steps] + (used.map { [$0] } ?? [])).joined(separator: " · ")
    }
}

/// The app's real icon (NSWorkspace, by bundle id) when installed; else a clean sky tile with the
/// app's first letter (macOS's generic grid icon read as broken).
private struct AppIcon: View {
    let bundleID: String, name: String
    var body: some View {
        Group {
            if let icon = Self.icon(bundleID) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Buddy.sky).padding(2)
                    .overlay(Text(name.first.map { String($0).uppercased() } ?? "?")
                        .font(Buddy.display(15)).foregroundStyle(Color(red: 0x1F / 255, green: 0x4E / 255, blue: 0x8C / 255)))
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }

    static func icon(_ bundleID: String) -> NSImage? {
        guard !bundleID.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
#endif
