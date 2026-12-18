#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// A floating card that can take typing (Ask about this) without activating BroBuddy.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Presents the wave 2 floating surfaces and wires them to the companion, the event tap and the socket.
@MainActor
final class DesktopGuideSurfaces {
    private let session: GuideSession
    private let agent: AgentWebSocketClient
    private let companion: DesktopCompanion
    private let stopEverything: () -> Void
    private let watcher = UserInputWatcher.shared
    private var esc = EscTwice()
    private var lastEsc: TimeInterval = -1
    private var stepPoll: Timer?
    private var press = PressEdge()
    private var hintPanel: CompanionPanel?
    private var wasBusy = false
    private lazy var cardEsc: CardEscHotkey = {
        let manager = GlobalHotkeyManager.shared
        manager.onPress[CardEscHotkey.id] = { [weak self] in self?.handle(.escape) }
        return CardEscHotkey(register: { manager.register(id: CardEscHotkey.id, keyCode: 53, modifiers: 0) == noErr },
                             unregister: { manager.unregister(CardEscHotkey.id) })
    }()
    private var bubble: CompanionPanel?
    private var previewPanel: CompanionPanel?
    private var askPanel: KeyablePanel?
    private var ask: AskModel?
    private var askWatch: AnyCancellable?
    private var askTimeout: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var shownStep: WalkthroughStep?
    private var shownFinish: WalkthroughFinish?
    private var shownPreview: ActionPreview?
    private var vi: Bool { agent.appLanguage == "vi" }
    private static let walkID = "walkthrough", previewID = "preview"

    init(session: GuideSession? = nil, agent: AgentWebSocketClient, companion: DesktopCompanion, stopEverything: @escaping () -> Void) {
        let session = session ?? .shared
        self.session = session
        self.agent = agent
        self.companion = companion
        self.stopEverything = stopEverything
        session.send = { [weak agent] in agent?.sendJSON($0) }
        ApprovalModeStore.shared.send = { [weak agent] in agent?.sendJSON($0) }
        BroBuddyWindows.install()
        session.conversation = { [weak agent] in agent?.activeThreadId ?? "" }
        session.language = { [weak agent] in agent?.appLanguage ?? "en" }
        session.onChange = { [weak self] in self?.render() }
        agent.onGuideEvent = { [weak session] in session?.receive($0) }
        agent.$macLinked.removeDuplicates().filter { $0 }.sink { [weak session] _ in session?.linked() }.store(in: &subscriptions)
        agent.$executionState.removeDuplicates().sink { [weak self] _ in self?.armWatcher() }.store(in: &subscriptions)
        watcher.ownKeys = { Set(DesktopShortcuts.shared.bindings.values) }
        watcher.onSignal = { [weak self] in self?.handle($0) }
    }

    // MARK: Input

    private var taskRunning: Bool { [.thinking, .executingTool].contains(agent.executionState) }

    private func armWatcher() {
        watcher.setRunning(taskRunning || session.walkthroughActive || session.preview != nil || session.paused != nil)
        let busy = taskRunning || session.walkthroughActive
        if busy && !wasBusy && InputMonitoringNudge.take(allowed: UserInputWatcher.keyboardAllowed) { showHint() }
        wasBusy = busy
    }

    /// ~30 Hz while a step is shown: pressedMouseButtons needs no permission, unlike the event tap.
    private func syncStepPoll() {
        guard session.walkthroughActive else { stepPoll?.invalidate(); stepPoll = nil; return }
        guard stepPoll == nil else { return }
        press = PressEdge(wasDown: NSEvent.pressedMouseButtons & 1 != 0) // a press already held is not a click
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        stepPoll = timer
    }

    private func pollPress() {
        let p = quartzMouse
        guard press.update(down: NSEvent.pressedMouseButtons & 1 != 0, at: p, target: session.step?.target),
              !overOwnPanel(p), ProcessInfo.processInfo.systemUptime >= quietUntil else { return }
        session.userClicked(at: p)
    }

    private func handle(_ signal: UserInputWatcher.Signal) {
        switch signal {
        case .escape:
            // The card's Esc hot key and the tap (when allowed) can both hear one press.
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastEsc > 0.1 else { return }
            lastEsc = now
            if esc.press(at: ProcessInfo.processInfo.systemUptime) {
                stopEverything()
                buddyAnnounce(StopEverything.confirmation(vi: vi))
            } else if session.preview != nil {
                session.respond(now: false)
            } else if session.walkthroughActive {
                session.stopWalkthrough()
            }
        case .activity(let kind):
            // During a walkthrough or preview the user's hands are expected on the mouse.
            guard taskRunning, !session.walkthroughActive, session.preview == nil, !overOwnPanel(quartzMouse),
                  ProcessInfo.processInfo.systemUptime >= quietUntil else { return }
            session.send?(GuideWire.userActivity(kind))
        }
    }

    private var quartzMouse: CGPoint {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
    }

    /// Clicks on BroBuddy's own cards (Next, Now, Cancel) are not the user "using the mouse".
    private func overOwnPanel(_ quartz: CGPoint) -> Bool {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let p = CGPoint(x: quartz.x, y: top - quartz.y)
        return [bubble, previewPanel, askPanel, hintPanel].contains { $0?.isVisible == true && $0!.frame.contains(p) }
    }

    // MARK: Rendering

    /// Right after a preview card closes the hand is still on the mouse; that must not cancel the glide.
    private var quietUntil: TimeInterval = 0

    private func render() {
        if shownPreview != nil && session.preview == nil { quietUntil = ProcessInfo.processInfo.systemUptime + 1.5 }
        armWatcher()
        syncStepPoll()
        cardEsc.update(cardVisible: session.walkthroughActive || session.preview != nil)
        DesktopVoiceBridge.shared.setPaused(session.paused)
        if session.step != shownStep || session.finish != shownFinish { renderWalkthrough() }
        if session.preview != shownPreview { renderPreview() }
    }

    private func renderWalkthrough() {
        let wasFinish = shownFinish
        shownStep = session.step
        shownFinish = session.finish
        guard session.step != nil || session.finish != nil else {
            close(&bubble)
            companion.unmark(Self.walkID)
            return
        }
        if let finish = session.finish, finish != wasFinish {
            companion.unmark(Self.walkID)
            companion.celebrate()
            buddyAnnounce(finish.canSave ? (vi ? "Xong rồi! Giữ lại các bước này không?" : "You did it! Keep these steps?")
                                         : (vi ? "Xong rồi!" : "You did it!"))
            // No answer means Skip: the card leaves by itself (the server keeps it savable for 10 minutes).
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(finish.canSave ? 30 : 6))
                if self?.session.finish == finish { self?.session.keep(false) }
            }
        }
        let host = NSHostingView(rootView: WalkthroughBubble(session: session, vi: vi, avatar: !companion.isShown))
        let size = host.fittingSize
        let panel = bubble ?? CompanionPanel(frame: CGRect(origin: .zero, size: size))
        panel.contentView = host
        panel.setContentSize(size)
        panel.ignoresMouseEvents = false
        bubble = panel
        if let step = session.step {
            buddyAnnounce("\(step.heading(vi: vi)). \(step.instruction)")
            place(panel, near: step.target, markID: Self.walkID)
        } else if let home = companion.frame {
            // Finished: the card sits by his celebrating spot, wherever he is.
            let visible = NSScreen.screens.first { $0.frame.intersects(home) }?.visibleFrame ?? home
            panel.setFrameOrigin(WalkthroughLayout.bubble(size: size, target: home, companion: nil, visible: visible).origin)
        }
        panel.orderFrontRegardless()
    }

    private func renderPreview() {
        shownPreview = session.preview
        guard let preview = session.preview else {
            close(&previewPanel)
            companion.unmark(Self.previewID)
            return
        }
        let host = NSHostingView(rootView: PreviewCard(session: session, vi: vi))
        let size = host.fittingSize
        let panel = previewPanel ?? CompanionPanel(frame: CGRect(origin: .zero, size: size))
        panel.contentView = host
        panel.setContentSize(size)
        panel.ignoresMouseEvents = false
        previewPanel = panel
        place(panel, near: preview.target, markID: Self.previewID)
        panel.orderFrontRegardless()
        buddyAnnounce(preview.sentence(vi: vi))
    }

    /// Ring + strand around the target, companion pointing beside it, card where it covers neither.
    private func place(_ panel: NSPanel, near target: CGRect?, markID: String) {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let top = primary.frame.maxY
        guard let target else {
            // No spot to show: the card waits under the island.
            let f = primary.visibleFrame
            panel.setFrameOrigin(CGPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - panel.frame.height - 60))
            companion.unmark(markID)
            return
        }
        let display = CompanionDisplay(frame: primary.frame, primaryTop: top)
        let appTarget = display.appKit(target)
        let center = CGPoint(x: appTarget.midX, y: appTarget.midY)
        // Multi-display: the card stays on the display that holds the target.
        let screen = screens.first { $0.frame.contains(center) } ?? screens.first { $0.frame.intersects(appTarget) } ?? primary
        // He lands on the side where he hides no other control (AX neighbours, when we can see them).
        companion.neighbours = AskAboutThis.neighbours(of: target).map { display.appKit($0) }
        let plan = WalkthroughLayout.plan(target: target, panelSize: panel.frame.size, display: display, visible: screen.visibleFrame,
                                          companion: { [companion] in companion.landing(at: $0, in: screen.visibleFrame) },
                                          soft: session.step?.confidence == .bestGuess && markID == Self.walkID,
                                          neighbours: companion.neighbours)
        panel.setFrameOrigin(plan.bubble.origin)
        companion.mark(CompanionDrawing(id: markID, strokes: plan.strokes, autoFadeSeconds: 3600, mode: .coach))
    }

    /// One-time, friendly: Esc twice and pause-on-mouse need Input Monitoring.
    private func showHint() {
        let host = NSHostingView(rootView: InputMonitoringHintCard(vi: vi, open: { [weak self] in
            UserInputWatcher.requestKeyboard()
            NSWorkspace.shared.open(UserInputWatcher.inputMonitoringPane)
            self?.closeHint()
        }, dismiss: { [weak self] in self?.closeHint() }))
        let size = host.fittingSize
        let panel = CompanionPanel(frame: CGRect(origin: .zero, size: size))
        panel.contentView = host
        panel.setContentSize(size)
        panel.ignoresMouseEvents = false
        guard let f = NSScreen.screens.first?.visibleFrame else { return }
        panel.setFrameOrigin(CGPoint(x: f.midX - size.width / 2, y: f.maxY - size.height - 60))
        hintPanel = panel
        panel.orderFrontRegardless()
        buddyAnnounce(InputMonitoringHintCard.text(vi: vi))
        Task { [weak self] in try? await Task.sleep(for: .seconds(20)); self?.closeHint() }
    }

    private func closeHint() { close(&hintPanel) }

    private func close<P: NSPanel>(_ panel: inout P?) {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    func stopEverythingLocal() {
        session.clearAll()
        closeAsk()
        esc = EscTwice()
    }

    // MARK: Ask about this

    func askAboutThis() {
        let mouse = quartzMouse
        let trusted = AskAboutThis.trusted
        let element = trusted ? AskAboutThis.element(at: mouse) : nil
        let refusal = AskAboutThis.check(element, trusted: trusted, secureInput: IsSecureEventInputEnabled())
        let model = AskModel()
        model.element = element ?? PointedElement()
        model.phase = refusal.map(AskModel.Phase.refused) ?? .composing
        model.onClose = { [weak self] in self?.closeAsk() }
        model.onOpenSettings = { [weak self] in NSWorkspace.shared.open(AskAboutThis.accessibilityPane); self?.closeAsk() }
        model.onSend = { [weak self, weak model] question in
            guard let self, let model else { return }
            self.sendAsk(question, model: model)
        }
        if refusal == nil, let element { model.document = AskAboutThis.frontDocument(pid: element.pid) }
        model.onSummarize = { [weak self, weak model] in
            guard let self, let model, let document = model.document else { return }
            model.phase = .sending
            self.sendAsk("", model: model, document: document)
        }
        model.onWalk = { [weak self, weak model] question in
            guard let self, let model else { return }
            let goal = question.isEmpty ? model.element.name : "\(question) (\(model.element.name))"
            self.session.setMode(.guide)
            self.session.start(goal: goal)
            self.closeAsk()
        }
        if refusal == nil, let element {
            let rect = PointedElement.cropRect(element: element.frame, pointer: mouse)
            Task { [weak model] in model?.crop = await AskAboutThis.capture(rect) }
        }
        showAsk(model, near: element?.frame ?? CGRect(origin: mouse, size: .zero))
    }

    private func showAsk(_ model: AskModel, near quartz: CGRect) {
        closeAsk()
        ask = model
        let host = NSHostingView(rootView: AskComposerView(model: model, vi: vi))
        host.sizingOptions = [.preferredContentSize]
        let size = CGSize(width: host.fittingSize.width, height: max(host.fittingSize.height, 120))
        let panel = KeyablePanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
        panel.level = .floating
        panel.sharingType = .none // never in BroBuddy's own screenshots
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let target = CompanionDisplay(frame: primary.frame, primaryTop: primary.frame.maxY).appKit(quartz)
        let screen = screens.first { $0.frame.contains(CGPoint(x: target.midX, y: target.midY)) } ?? primary
        panel.setFrameOrigin(WalkthroughLayout.askCard(size: size, element: target, visible: screen.visibleFrame).origin)
        askPanel = panel
        panel.makeKeyAndOrderFront(nil)
        buddyAnnounce(vi ? "Hỏi về thứ này" : "Ask about this")
    }

    private func sendAsk(_ question: String, model: AskModel, document: URL? = nil) {
        guard agent.isConnected else {
            model.phase = .failed(vi ? "Chưa kết nối được BroBuddy." : "Can't reach BroBuddy right now."); return
        }
        let attachment = model.crop.map {
            FileAttachment(name: "around-pointer.png", sizeBytes: Int64($0.count), mimeType: "image/png", base64Data: $0.base64EncodedString())
        }
        let seen = Set(agent.feedItems.map(\.id))
        if let document {
            // An explicit click on "Summarize this document": the server reads it locally (no crop sent).
            agent.sendCommand("", documents: [document])
        } else {
            agent.sendCommand(AskAboutThis.command(question: question, element: model.element, vi: vi), attachments: attachment.map { [$0] } ?? [])
        }
        askWatch = agent.$feedItems.sink { [weak self, weak model] items in
            guard let model, let reply = items.first(where: { !seen.contains($0.id) && ($0.kind == .brobuddyVoice || $0.kind == .error
                                                              || ($0.kind == .systemStatus && $0.title == "TASK COMPLETE")
                                                              || DocumentCard.decode($0.hudPayload?.data(using: .utf8))?.refused == true) })
            else { return }
            let refusedDoc = DocumentCard.decode(reply.hudPayload?.data(using: .utf8)).flatMap { $0.refused ? $0.detail(vi: self?.vi ?? false) : nil }
            model.phase = reply.kind == .error ? .failed(reply.detail) : refusedDoc.map { .failed($0) } ?? .answer(reply.detail)
            self?.askWatch = nil
            self?.askTimeout?.cancel()
            self?.resizeAsk()
        }
        askTimeout = Task { [weak self, weak model] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self, let model, model.phase == .sending else { return }
            model.phase = .failed(self.vi ? "Lâu quá, thử lại nhé." : "That took too long. Try again?")
        }
    }

    private func resizeAsk() {
        guard let panel = askPanel, let host = panel.contentView else { return }
        DispatchQueue.main.async {
            let size = host.fittingSize
            var f = panel.frame
            f.origin.y += f.height - size.height // grow downward from the top edge
            f.size = size
            panel.setFrame(f, display: true)
        }
    }

    private func closeAsk() {
        askWatch = nil
        askTimeout?.cancel()
        ask = nil
        close(&askPanel)
    }
}
#endif
