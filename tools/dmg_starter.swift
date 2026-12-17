// BroBuddy.dmg starter: the BroBuddy.app inside the disk image.
// Opened from /Applications it installs BroBuddy from the package it carries
// (Contents/Resources/payload.tar.gz via setup.sh) in a small progress window,
// then hands over to the real app, which replaces this one.
// Built by tools/build_dmg.py with swiftc; no Xcode project.
import AppKit

let appPath = Bundle.main.bundlePath
let resources = Bundle.main.resourcePath ?? appPath + "/Contents/Resources"
let home = FileManager.default.homeDirectoryForCurrentUser.path
let logPath = home + "/Library/Logs/BroBuddy-setup.log"

func alert(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> NSApplication.ModalResponse {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    a.icon = NSImage(contentsOfFile: resources + "/BroBuddy.icns")
    buttons.forEach { a.addButton(withTitle: $0) }
    NSApp.activate(ignoringOtherApps: true)
    return a.runModal()
}

final class Setup: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 190),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let status = NSTextField(labelWithString: "Getting ready...")
    let detail = NSTextField(labelWithString: "This takes about 2 minutes. Keep this window open.")
    let spinner = NSProgressIndicator()
    let button = NSButton(title: "Cancel", target: nil, action: nil)
    var process: Process?
    var log: FileHandle?
    var finished = false

    func applicationDidFinishLaunching(_ note: Notification) {
        if appPath.hasPrefix("/Volumes/") {
            _ = alert("Drag BroBuddy into Applications first",
                      "In the BroBuddy window, drag the BroBuddy icon onto the Applications folder. Then open BroBuddy from Applications.")
            NSApp.terminate(nil); return
        }
        if appPath != "/Applications/BroBuddy.app" {
            _ = alert("Move BroBuddy into Applications",
                      "BroBuddy has to be in the Applications folder to set itself up. Move it there, then open it again.")
            NSApp.terminate(nil); return
        }
        buildWindow()
        run()
    }

    func buildWindow() {
        window.title = "BroBuddy Setup"
        let icon = NSImageView(image: NSImage(contentsOfFile: resources + "/BroBuddy.icns") ?? NSImage())
        icon.frame = NSRect(x: 24, y: 86, width: 80, height: 80)
        status.font = .systemFont(ofSize: 15, weight: .semibold)
        status.frame = NSRect(x: 120, y: 132, width: 316, height: 22)
        status.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.frame = NSRect(x: 120, y: 92, width: 316, height: 36)
        detail.maximumNumberOfLines = 2
        detail.cell?.wraps = true
        spinner.style = .bar
        spinner.isIndeterminate = true
        spinner.frame = NSRect(x: 120, y: 66, width: 316, height: 16)
        spinner.startAnimation(nil)
        button.frame = NSRect(x: 340, y: 14, width: 100, height: 32)
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(buttonPressed)
        [icon, status, detail, spinner, button].forEach { window.contentView?.addSubview($0) }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func run() {
        FileManager.default.createFile(atPath: logPath, contents: nil)
        log = FileHandle(forWritingAtPath: logPath)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [resources + "/setup.sh"]
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        var pending = ""
        var lastError = ""
        var needsBrew: String?
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            self?.log?.write(data)
            pending += String(decoding: data, as: UTF8.self)
            while let nl = pending.firstIndex(of: "\n") {
                let line = String(pending[..<nl]).trimmingCharacters(in: .whitespaces)
                pending = String(pending[pending.index(after: nl)...])
                if line.isEmpty { continue }
                if line.hasPrefix("NEEDS_HOMEBREW") { needsBrew = String(line.dropFirst(15)); continue }
                if line.hasPrefix("ERROR ") { lastError = String(line.dropFirst(6)); continue }
                lastError = line
                var shown: String?
                if line.hasPrefix("STEP ") { shown = String(line.dropFirst(5)) }
                else if line.hasSuffix("...") { shown = line }
                if let s = shown { DispatchQueue.main.async { self?.status.stringValue = s } }
            }
        }
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                self?.done(code: proc.terminationStatus, reason: proc.terminationReason,
                           needsBrew: needsBrew, lastError: lastError)
            }
        }
        do { try p.run(); process = p } catch {
            done(code: 1, reason: .exit, needsBrew: nil, lastError: error.localizedDescription)
        }
    }

    func done(code: Int32, reason: Process.TerminationReason, needsBrew: String?, lastError: String) {
        finished = true
        spinner.stopAnimation(nil)
        try? log?.close()
        if code == 0 && reason == .exit {
            status.stringValue = "BroBuddy is ready"
            detail.stringValue = "Opening BroBuddy..."
            // The real app has replaced this one and shares its bundle id, so it can
            // only open once this starter has quit.
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath: "/bin/bash")
            launch.arguments = ["-c", "sleep 2; \"$HOME/.local/bin/brobuddy\" launch >/tmp/brobuddy_launch.log 2>&1"]
            try? launch.run()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
            return
        }
        spinner.isHidden = true
        button.title = "Close"
        if let tools = needsBrew {
            let names = tools.replacingOccurrences(of: "python@3.12", with: "Python 3.12")
            status.stringValue = "Homebrew is needed"
            detail.stringValue = "BroBuddy needs \(names.split(separator: " ").joined(separator: " and ")). Install Homebrew, then open BroBuddy again."
            if alert("Install Homebrew first",
                     "BroBuddy needs \(names.split(separator: " ").joined(separator: " and ")), which it installs with Homebrew. Install Homebrew from brew.sh (follow the steps on that page), then open BroBuddy again.",
                     buttons: ["Open brew.sh", "Close"]) == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string: "https://brew.sh")!)
            }
            return
        }
        status.stringValue = reason == .uncaughtSignal ? "Setup was stopped" : "Setup did not finish"
        detail.stringValue = (lastError.isEmpty ? "Check your internet connection" : lastError)
            + ". Open BroBuddy to try again. Log: ~/Library/Logs/BroBuddy-setup.log"
    }

    @objc func buttonPressed() {
        if !finished, let p = process, p.isRunning {
            if alert("Stop setting up BroBuddy?", "You can open BroBuddy again later to finish.",
                     buttons: ["Stop", "Keep going"]) != .alertFirstButtonReturn { return }
            p.terminate()
            return
        }
        NSApp.terminate(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) {
        if let p = process, p.isRunning { p.terminate() }
    }
}

let app = NSApplication.shared
let delegate = Setup()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
