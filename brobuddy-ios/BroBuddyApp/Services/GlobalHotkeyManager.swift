#if os(macOS)
import Carbon.HIToolbox
import Foundation

/// System-wide hotkeys (push-to-talk, stop everything, show/hide companion).
/// Carbon RegisterEventHotKey needs no Accessibility permission and fires even when
/// another app is frontmost, without activating BroBuddy.
@MainActor
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    /// (hotkey id, pressed). Auto-repeat presses are dropped; every press gets one release.
    var onEvent: ((UInt32, Bool) -> Void)?
    /// Ids handled here instead of `onEvent` (the walkthrough/preview card's plain Esc).
    var onPress: [UInt32: () -> Void] = [:]

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var down: Set<UInt32> = []
    private var handlerRef: EventHandlerRef?

    private static let signature: OSType = 0x4A525653 // 'JRVS'

    func isRegistered(_ id: UInt32) -> Bool { refs[id] != nil }

    /// Replaces any binding under `id`. Returns the Carbon status: eventHotKeyExistsErr when
    /// another app (or the system) already owns the combination.
    @discardableResult
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> OSStatus {
        unregister(id)
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return status == noErr ? OSStatus(eventInternalErr) : status }
        refs[id] = ref
        return noErr
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        // A key held while it is unbound still owes its release (push-to-talk must stop).
        if down.remove(id) != nil { onEvent?(id, false) }
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard hk.signature == GlobalHotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let id = hk.id
            // Carbon delivers hotkey events on the main thread.
            MainActor.assumeIsolated { manager.handle(id: id, pressed: pressed) }
            return noErr
        }, specs.count, &specs, context, &handlerRef)
    }

    private func handle(id: UInt32, pressed: Bool) {
        if pressed {
            guard refs[id] != nil, down.insert(id).inserted else { return }
        } else {
            guard down.remove(id) != nil else { return }
        }
        if let h = onPress[id] { if pressed { h() }; return }
        onEvent?(id, pressed)
    }
}
#endif
