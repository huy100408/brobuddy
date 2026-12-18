#if os(macOS)
import AppKit
import CoreGraphics

/// Listen-only CGEventTap, armed only while a task, walkthrough or preview needs it.
/// It never blocks, changes or stores an event: it only reports "the user's own hands moved"
/// (no key codes leave this file except Esc), and Esc. Walkthrough clicks are polled elsewhere (no permission).
@MainActor
final class UserInputWatcher {
    enum Signal { case activity(PauseKind), escape }
    static let shared = UserInputWatcher()

    var onSignal: ((Signal) -> Void)?
    /// Combos BroBuddy itself owns (push-to-talk, stop): pressing them is not "using the keyboard".
    var ownKeys: () -> Set<KeyCombo> = { [] }
    /// The server's last "I just posted input" time (systemUptime), for the timing filter.
    var lastSyntheticAt: TimeInterval?
    private(set) var running = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    /// Mouse events can be tapped without a prompt; keys need Input Monitoring.
    static var keyboardAllowed: Bool { forceKeyboard ?? CGPreflightListenEventAccess() }
    /// Snapshot harness only.
    static var forceKeyboard: Bool?
    static func requestKeyboard() { _ = CGRequestListenEventAccess() }
    static let inputMonitoringPane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!

    func setRunning(_ on: Bool) {
        guard on != running else { return }
        on ? start() : stop()
    }

    private func start() {
        var mask: CGEventMask = 0
        for t: CGEventType in [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel] {
            mask |= 1 << CGEventMask(t.rawValue)
        }
        if Self.keyboardAllowed { mask |= 1 << CGEventMask(CGEventType.keyDown.rawValue) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let watcher = Unmanaged<UserInputWatcher>.fromOpaque(info).takeUnretainedValue()
            // Read everything now: the event is only valid during the callback.
            let raw = UserInputWatcher.Raw(type: type, location: event.location,
                                           pid: event.getIntegerValueField(.eventSourceUnixProcessID),
                                           userData: event.getIntegerValueField(.eventSourceUserData),
                                           state: event.getIntegerValueField(.eventSourceStateID),
                                           keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                           flags: event.flags, uptime: ProcessInfo.processInfo.systemUptime)
            MainActor.assumeIsolated { watcher.handle(raw) } // session taps run on the main run loop
            return Unmanaged.passUnretained(event)
        }, userInfo: context) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        // Without Input Monitoring macOS creates the tap but keeps it off: count that as not running,
        // so the next arm retries (e.g. once permission is granted).
        guard CGEvent.tapIsEnabled(tap: tap) else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(tap)
            return
        }
        self.tap = tap
        self.source = source
        running = true
        gate.reset()
    }

    private func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil; running = false
    }

    struct Raw {
        let type: CGEventType
        let location: CGPoint
        let pid, userData, state, keyCode: Int64
        let flags: CGEventFlags
        let uptime: TimeInterval
    }

    private var gate = ActivityGate()

    private func handle(_ e: Raw) {
        if e.type == .tapDisabledByTimeout || e.type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard InputOrigin.isUser(sourcePID: e.pid, userData: e.userData, stateID: e.state, at: e.uptime,
                                 lastSyntheticAt: lastSyntheticAt) else { return }
        switch e.type {
        case .keyDown:
            if e.keyCode == 53 && e.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty {
                onSignal?(.escape); return
            }
            if ownKeys().contains(where: { $0.keyCode == UInt32(e.keyCode) && Self.carbon(e.flags) == $0.modifiers }) { return }
            if gate.shouldSend(at: e.uptime) { onSignal?(.activity(.keyboard)) }
        case .leftMouseDown, .rightMouseDown:
            if gate.shouldSend(at: e.uptime) { onSignal?(.activity(.mouse)) }
        default:
            if gate.move(to: e.location), gate.shouldSend(at: e.uptime) { onSignal?(.activity(.mouse)) }
        }
    }

    nonisolated static func carbon(_ f: CGEventFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.maskControl) { m |= KeyCombo.control }
        if f.contains(.maskAlternate) { m |= KeyCombo.option }
        if f.contains(.maskShift) { m |= KeyCombo.shift }
        if f.contains(.maskCommand) { m |= KeyCombo.command }
        return m
    }
}
#endif
