#if os(macOS)
import AppKit
import Combine
import SwiftUI

private extension NSScreen {
    var companionID: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// Session-owned, independent of the main window, microphone and screen socket.
@MainActor
final class DesktopCompanion: NSObject {
    nonisolated static let enabledKey = "brobuddy.companion.enabled"
    private static let hiddenKey = "brobuddy.companion.hiddenUntil"
    let model = CompanionModel()
    private(set) var panel: CompanionPanel?
    private weak var client: AgentWebSocketClient?
    private let defaults: UserDefaults
    private let positions: CompanionPositions
    private let present: @MainActor (NSPanel) -> Void
    private let overlay: GuideOverlay
    private let slot = SuggestionSlot()
    private var bubble: CompanionPanel?
    private var reminderBubble: CompanionPanel?
    private var reminderExpiry: Task<Void, Never>?
    private var moveMonitors: [Any] = []
    private var subscriptions = Set<AnyCancellable>()
    private var wake: Task<Void, Never>?
    private var flight: Task<Void, Never>?
    private var panelSubscriptions = Set<AnyCancellable>()
    private var doze: Task<Void, Never>?
    private var dragging = false
    private var visiting = false
    private var started = false
    private var screensAsleep = false
    private var host: CompanionHost? { panel?.contentView as? CompanionHost }
    var vi: Bool { client?.appLanguage == "vi" }
    var showWindow: (() -> Void)?
    @Published var settingsRequested = false

    init(client: AgentWebSocketClient, defaults: UserDefaults = .standard,
         present: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.client = client
        self.defaults = defaults
        self.present = present
        positions = CompanionPositions(defaults: defaults)
        overlay = GuideOverlay(present: present)
        super.init()
        defaults.register(defaults: [Self.enabledKey: true])
        client.onCompanionEvent = { [weak self] in self?.receive($0) }
        client.onReminderDue = { [weak self] in self?.showReminder($0) }
        slot.changed = { [weak self] in self?.displaySuggestion($0) }
        overlay.onEmpty = { [weak self] in self?.returnHome() }
        client.$macLinked.removeDuplicates().dropFirst().filter { !$0 }.sink { [weak self] _ in
            self?.resetSession()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self, self.started else { return }
                self.dismiss()
                self.start()
            }.store(in: &subscriptions)
    }

    func start() {
        started = true
        guard defaults.bool(forKey: Self.enabledKey), panel == nil else { return }
        wake?.cancel()
        if let until = defaults.object(forKey: Self.hiddenKey) as? Date, until > Date() {
            let delay = min(3600, until.timeIntervalSinceNow)
            wake = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.start()
            }
            return
        }
        guard let home else { return }
        let window = CompanionPanel(frame: home)
        let host = CompanionHost(model: model)
        host.owner = self
        window.contentView = host
        window.acceptsMouseMovedEvents = true
        panel = window
        present(window)
        observeRendering(window, host.render)
        // No cursor polling, key monitor, input synthesis or accessibility permission.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            self?.updateHit()
        }) { moveMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            self?.updateHit()
            return event
        }) { moveMonitors.append(local) }
        updateHit()
    }

    private var home: CGRect? {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.companionID == positions.preferred }) ?? screens.first else { return nil }
        return positions.home(display: screen.companionID, visible: screen.visibleFrame)
    }

    func setEnabled(_ value: Bool) {
        defaults.set(value, forKey: Self.enabledKey)
        defaults.removeObject(forKey: Self.hiddenKey)
        if value { start() } else { dismiss() }
    }

    /// Show/hide hotkey: the same remembered switch as Settings. Hidden tears the renderer down
    /// (no WebGL context, no frames). Returns true when he is now shown.
    @discardableResult
    func toggleShown() -> Bool {
        let show = panel == nil
        setEnabled(show)
        return show
    }

    /// Stop everything: no marks, no bubble, idle pose, back home.
    func stopEverything() {
        overlay.clear("") // also flies home when he was visiting a mark
        slot.show(nil)
        closeReminder()
        poseBeforeLooking = nil
        model.pose = .normal
        returnHome()
        updateHit()
    }

    /// Brief "looking" pose while the screen is captured; the previous pose comes back after.
    private var poseBeforeLooking: CompanionPose?
    func setLooking(_ looking: Bool) {
        if looking {
            guard poseBeforeLooking == nil else { return }
            poseBeforeLooking = model.pose
            model.pose = .listening
        } else if let before = poseBeforeLooking {
            poseBeforeLooking = nil
            if model.pose == .listening { model.pose = before }
        }
    }

    @objc func hideForHour() {
        defaults.set(Date().addingTimeInterval(3600), forKey: Self.hiddenKey)
        dismiss()
        start() // schedule a single wake, including after a relaunch
    }

    @objc func openSettings() {
        settingsRequested = true
        if NSApp.windows.contains(where: { $0.canBecomeMain }) { DesktopVoiceBridge.shared.openMainWindow() }
        else { showWindow?(); NSApp.activate(ignoringOtherApps: true) }
    }

    private func dismiss() {
        wake?.cancel()
        flight?.cancel()
        visiting = false
        dragging = false
        model.moving = false
        overlay.clear("")
        slot.show(nil)
        closeReminder()
        moveMonitors.forEach { NSEvent.removeMonitor($0) }
        moveMonitors.removeAll()
        panelSubscriptions.removeAll()
        doze?.cancel()
        host?.render.tearDown() // release the WebGL context and web process with the window
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func resetSession() {
        slot.show(nil)
        overlay.clear("")
        model.pose = .normal
        model.recording = nil
        model.blocked = nil
        updateHit()
    }

    func hit(at location: CGPoint) -> Bool {
        guard let window = panel, let host, window.frame.contains(location) else { return false }
        let f = window.frame
        return host.render.mask.contains(CGPoint(x: (location.x - f.minX) / f.width, y: (f.maxY - location.y) / f.height))
    }

    /// Clip follows pose + agent state; rendering pauses whenever nobody can see it.
    private func observeRendering(_ window: NSPanel, _ render: Companion3DView) {
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        let apply = { [weak self, weak window, weak render] in
            guard let self, let window, let render else { return }
            render.play(self.model.clip)
            render.setMoving(self.model.moving)
            render.setReduced(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            render.setPaused(!window.occlusionState.contains(.visible) || self.screensAsleep)
            render.setFPS(CompanionDisplay.fps(clip: self.model.clip, moving: self.model.moving || self.pointing != 0,
                                               active: NSApp.isActive, dozing: self.dozing))
        }
        model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in apply(); self?.rearmDoze(apply) }
            .store(in: &panelSubscriptions)
        client?.$executionState.removeDuplicates().sink { [weak self] in self?.model.state = $0 }.store(in: &panelSubscriptions)
        Publishers.MergeMany(
            center.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window),
            center.publisher(for: NSApplication.didBecomeActiveNotification),
            center.publisher(for: NSApplication.didResignActiveNotification),
            workspace.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        ).sink { _ in apply() }.store(in: &panelSubscriptions)
        Publishers.Merge(workspace.publisher(for: NSWorkspace.screensDidSleepNotification).map { _ in true },
                         workspace.publisher(for: NSWorkspace.screensDidWakeNotification).map { _ in false })
            .sink { [weak self] in self?.screensAsleep = $0; apply() }.store(in: &panelSubscriptions)
        apply()
        rearmDoze(apply)
    }

    /// After two quiet minutes in idle while BroBuddy is in the background, breathe slower.
    private var dozing = false
    private func rearmDoze(_ apply: @escaping () -> Void) {
        doze?.cancel()
        if dozing { dozing = false; apply() }
        doze = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                guard let self else { return }
                if self.model.clip == "01_idle_normal", !NSApp.isActive { self.dozing = true; apply(); return }
            }
        }
    }

    private func updateHit() {
        guard let panel, !dragging else { return }
        let ignore = model.moving || !hit(at: NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    func drag(to origin: CGPoint) {
        guard let panel else { return }
        dragging = true
        visiting = false
        flight?.cancel()
        pointing = 0
        model.moving = true
        panel.setFrameOrigin(origin)
        placeBubble()
    }

    func endDrag() {
        guard dragging, let panel else { return }
        dragging = false
        model.moving = false
        if let screen = panel.screen ?? NSScreen.screens.first {
            let frame = CompanionDisplay.fit(panel.frame, in: screen.visibleFrame)
            panel.setFrameOrigin(frame.origin)
            positions.save(origin: frame.origin, display: screen.companionID, visible: screen.visibleFrame)
        }
        updateHit()
        placeBubble()
    }

    private func receive(_ event: CompanionEvent) {
        switch event {
        case .pose(let pose, _): model.pose = pose; updateHit()
        case .recording(let state, let steps): model.recording = state == .recording ? steps : nil
        case .shield(_, _, let count): model.blocked = count; model.pulse += 1
        case .ambient(let suggestion): if panel != nil { slot.show(suggestion) }
        case .draw(let drawing):
            // Marks captioned as a password/card/code field are refused, the rest still draw.
            let strokes = drawing.strokes.filter { !SensitiveFields.isSensitiveElement(title: $0.caption) }
            if panel != nil, !strokes.isEmpty {
                guide(CompanionDrawing(id: drawing.id, strokes: strokes, autoFadeSeconds: drawing.autoFadeSeconds, mode: drawing.mode))
            }
        case .clear(let id): overlay.clear(id)
        }
    }

    // MARK: Walkthrough and preview marks

    var frame: CGRect? { panel?.frame }
    var isShown: Bool { panel?.isVisible == true }

    /// Ring (and strand) around a control; he flies over and points. Lives until `unmark`.
    func mark(_ drawing: CompanionDrawing) { guide(drawing) }
    func unmark(_ id: String) { overlay.clear(id); neighbours = [] }

    /// Where he would stand to point at an AppKit `ring`, or nil while he is hidden.
    func landing(at ring: CGRect, in visible: CGRect) -> CGRect? {
        guard panel != nil else { return nil }
        return CompanionDisplay.pointing(at: ring, anchors: host?.render.anchors ?? CompanionDisplay.fallbackAnchors, in: visible,
                                         avoid: neighbours).frame
    }

    /// Controls next to the next marked target (AppKit): he lands where he covers none of them.
    /// Set right before `mark`; used by `landing` and the flight, cleared by `unmark`.
    var neighbours: [CGRect] = []

    /// Walkthrough finished: the happy clip for a few seconds, then back to normal.
    func celebrate() {
        model.pose = .success
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            if self?.model.pose == .success { self?.model.pose = .normal }
        }
    }

    private func guide(_ drawing: CompanionDrawing) {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let displays = screens.map { CompanionDisplay(frame: $0.frame, primaryTop: primary.frame.maxY) }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var arrival: Task<Void, Never>?
        if !dragging {
            for stroke in drawing.strokes {
                let box = stroke.target
                let center = CGPoint(x: box.midX, y: box.midY)
                guard let index = displays.firstIndex(where: { $0.quartz.contains(center) })
                        ?? displays.firstIndex(where: { $0.quartz.intersects(box) }) else { continue }
                // The hand's visible tip, not the window centre, goes next to the marker.
                let ring = displays[index].appKit(box)
                let anchors = host?.render.anchors ?? CompanionDisplay.fallbackAnchors
                let landing = CompanionDisplay.pointing(at: ring, anchors: anchors, in: screens[index].visibleFrame, avoid: neighbours)
                visiting = true
                pointing = landing.side
                aim = CompanionDisplay.aim(frame: landing.frame, side: landing.side,
                                           anchor: anchors[landing.side] ?? CompanionDisplay.fallbackAnchors[landing.side]!, at: ring)
                arrival = fly(to: landing.frame.origin, reduced: reduced)
                break
            }
        }
        overlay.show(drawing, displays: displays, after: arrival, reduceMotion: reduced)
    }

    /// Arm raised toward the marker only once he has landed beside it.
    private var pointing = 0 {
        didSet { if pointing == 0 { host?.render.point(0) } }
    }
    /// Screen direction from his shoulder to the marker (`CompanionDisplay.aim`).
    private var aim = CGVector.zero

    private func returnHome() {
        guard visiting, !dragging, let home else { return }
        visiting = false
        pointing = 0
        _ = fly(to: home.origin, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func fly(to end: CGPoint, reduced: Bool) -> Task<Void, Never>? {
        flight?.cancel()
        guard let panel else { return nil }
        let start = panel.frame.origin
        guard !reduced, start != end else {
            panel.setFrameOrigin(end)
            model.moving = false
            host?.render.point(pointing, aim: aim)
            updateHit()
            placeBubble()
            return nil
        }
        model.moving = true
        panel.ignoresMouseEvents = true
        let began = ProcessInfo.processInfo.systemUptime
        flight = Task { [weak self, weak panel] in
            while !Task.isCancelled, let self, let panel {
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                panel.setFrameOrigin(CompanionFlight.point(from: start, to: end, elapsed: elapsed))
                self.placeBubble()
                if elapsed >= CompanionFlight.duration {
                    self.model.moving = false
                    self.host?.render.point(self.pointing, aim: self.aim)
                    self.updateHit()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        return flight
    }

    private func displaySuggestion(_ suggestion: CompanionSuggestion?) {
        bubble?.orderOut(nil)
        bubble = nil
        guard panel != nil, let suggestion else { return }
        let content = CompanionSuggestionView(suggestion: suggestion, vi: vi) { [weak self] action in
            guard let self, self.slot.consume(suggestion), let action, let client = self.client else { return }
            Task { await client.sendSuggestion(suggestion, action: action) }
        }
        let host = NSHostingView(rootView: content)
        let window = CompanionPanel(frame: CGRect(origin: .zero, size: host.fittingSize))
        window.contentView = host
        window.ignoresMouseEvents = false
        bubble = window
        placeBubble()
        present(window)
    }

    private func placeBubble() {
        guard let panel, let visible = panel.screen?.visibleFrame else { return }
        let anchor = panel.frame
        for bubble in [bubble, reminderBubble].compactMap({ $0 }) {
            var rect = bubble.frame
            rect.origin.x = anchor.midX - rect.width / 2
            rect.origin.y = anchor.maxY + rect.height < visible.maxY ? anchor.maxY : anchor.minY - rect.height
            bubble.setFrameOrigin(CompanionDisplay.fit(rect, in: visible).origin)
        }
    }

    // MARK: Reminders (wave 3)

    /// A reminder rang: he hops into view with a speech bubble (Snooze 5 / Snooze 10 / Done). Hidden or
    /// switched off, a notification instead. Unanswered for 3 minutes, it leaves a notification behind.
    func showReminder(_ due: ReminderDue) {
        guard panel != nil else { ReminderNotifier.post(due); return }
        slot.show(nil) // the reminder wins over an ambient suggestion
        closeReminder()
        let content = ReminderBubbleView(due: due) { [weak self] choice in
            guard let self else { return }
            self.closeReminder()
            if choice != .dismiss, let client = self.client { Task { await client.reminderChoice(due, choice) } }
            if choice == .done { self.celebrate() }
        }
        let host = NSHostingView(rootView: content)
        let window = CompanionPanel(frame: CGRect(origin: .zero, size: host.fittingSize))
        window.contentView = host
        window.ignoresMouseEvents = false
        reminderBubble = window
        model.pose = due.missed ? .tired : .normal // no celebrating prop: the bubble carries the bell
        placeBubble()
        present(window)
        reminderExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            self?.closeReminder()
            ReminderNotifier.post(due)
        }
    }

    private func closeReminder() {
        reminderExpiry?.cancel()
        reminderExpiry = nil
        reminderBubble?.orderOut(nil)
        reminderBubble = nil
        if model.pose == .tired || model.pose == .success { model.pose = .normal }
    }
}
#endif
