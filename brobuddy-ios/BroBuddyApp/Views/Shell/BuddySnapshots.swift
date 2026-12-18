#if os(macOS) && DEBUG
import SwiftUI
import AppKit

/// `BroBuddyApp --render-snapshots <dir> [name-prefix]` renders the redesigned screens to PNG and exits.
/// Debug builds only; never connects, never opens a visible window.
enum BuddySnapshots {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-snapshots"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let prefix = i + 2 < args.count && !args[i + 2].hasPrefix("-") ? args[i + 2] : ""
        MainActor.assumeIsolatedCompat {
            for (name, dark, size, view) in BuddySnapshotScenes.all() where name.hasPrefix(prefix) {
                render(view, size: size, dark: dark, to: dir.appendingPathComponent("\(name).png"))
            }
            // Out-of-window surfaces read the shared bridge, so each poses it right before rendering.
            for (name, dark, size, pose, view) in BuddySnapshotScenes.surfaces() + GuideSnapshotScenes.all() + SetupSnapshotScenes.all() + Wave3SnapshotScenes.all() + ReadmeSnapshotScenes.all() + Wave5SnapshotScenes.all() + UsageSnapshotScenes.all() + FastActingSnapshotScenes.all() + PhoneSnapshotScenes.all() where name.hasPrefix(prefix) {
                pose()
                render(view, size: size, dark: dark, to: dir.appendingPathComponent("\(name).png"))
            }
        }
        exit(0)
    }

    @MainActor
    static func render(_ view: AnyView, size: CGSize, dark: Bool, to url: URL) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = appearance
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        window.orderFrontRegardless()
        let until = Date().addingTimeInterval(1.6)
        while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
        print("snapshot \(url.path)")
    }
}

private extension MainActor {
    static func assumeIsolatedCompat(_ body: @MainActor () -> Void) {
        if #available(macOS 14.0, *) { MainActor.assumeIsolated(body) } else {
            withoutActuallyEscaping(body) { b in unsafeBitCast(b, to: (() -> Void).self)() }
        }
    }
}
#endif
