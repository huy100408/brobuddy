#if os(macOS)
import AppKit

/// Where the speaking orb lives: bottom-right of the screen under the mouse.
/// The teaching cursor launches from `center(on:)`, so both stay in step.
enum OrbLayout {
    static let size: CGFloat = 72
    static let inset: CGFloat = 28

    /// Screen under the pointer, or the main screen.
    static var activeScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    }

    /// Orb frame in AppKit global coordinates (origin bottom-left), above the Dock.
    static func frame(on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        return NSRect(x: visible.maxX - inset - size, y: visible.minY + inset, width: size, height: size)
    }

    static func center(on screen: NSScreen) -> CGPoint {
        let f = frame(on: screen)
        return CGPoint(x: f.midX, y: f.midY)
    }
}
#endif
