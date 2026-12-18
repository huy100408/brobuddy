#if os(macOS)
import XCTest
import AppKit
@testable import BroBuddyApp

/// Attended, on-screen measurement (BROBUDDY_LIVE_PROBE=1 only): draws the real overlays over a
/// known target on the main display, reads the pixels back with screencapture and reports error.
@MainActor
final class CompanionLiveProbe: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var out: URL { URL(fileURLWithPath: env["BROBUDDY_PROBE_OUT"] ?? NSTemporaryDirectory()) }
    private var backdrop: NSWindow?
    private var extra: [NSWindow] = []

    override func setUp() async throws {
        guard env["BROBUDDY_LIVE_PROBE"] == "1" else { throw XCTSkip("live probe is opt-in") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
    }
    override func tearDown() async throws {
        backdrop?.orderOut(nil); backdrop = nil
        extra.forEach { $0.orderOut(nil) }; extra = []
    }

    private var primary: NSScreen { NSScreen.screens[0] }
    /// Spin the main run loop (SwiftUI timelines and WebKit callbacks need it; Task.sleep does not).
    private func spin(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    /// Solid backdrop under the overlays, in Quartz (top-left) points.
    private func showBackdrop(_ quartz: CGRect, _ color: NSColor) {
        let appKit = CGRect(x: quartz.minX, y: primary.frame.maxY - quartz.maxY, width: quartz.width, height: quartz.height)
        let w = NSWindow(contentRect: appKit, styleMask: .borderless, backing: .buffered, defer: false)
        w.backgroundColor = color
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()
        backdrop = w
    }

    private func capture(_ quartz: CGRect, _ name: String) throws -> (bytes: [UInt8], w: Int, h: Int, scale: CGFloat) {
        let url = out.appendingPathComponent(name + ".png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R\(Int(quartz.minX)),\(Int(quartz.minY)),\(Int(quartz.width)),\(Int(quartz.height))", url.path]
        try p.run(); p.waitUntilExit()
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: url)))
        let w = rep.pixelsWide, h = rep.pixelsHigh
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(try XCTUnwrap(rep.cgImage), in: CGRect(x: 0, y: 0, width: w, height: h))
        return (bytes, w, h, CGFloat(w) / quartz.width)
    }

    private func pixels(_ img: (bytes: [UInt8], w: Int, h: Int, scale: CGFloat), _ match: (Int, Int, Int) -> Bool) -> [(Int, Int)] {
        var hits: [(Int, Int)] = []
        for y in 0..<img.h { for x in 0..<img.w {
            let i = (y * img.w + x) * 4
            if match(Int(img.bytes[i]), Int(img.bytes[i + 1]), Int(img.bytes[i + 2])) { hits.append((x, y)) }
        } }
        return hits
    }

    private func report(_ name: String, _ value: [String: Double]) throws {
        let url = out.appendingPathComponent("probe-results.jsonl")
        let line = try JSONSerialization.data(withJSONObject: ["probe": name, "values": value]) + Data("\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); h.closeFile() }
        else { try line.write(to: url) }
        print("PROBE", name, value)
    }

    /// Cursor tip vs target for the screenshot-pixel pointer path (1280-wide downscaled capture).
    func testPointerTipLandsOnTarget() throws {
        let frame = primary.frame
        let target = CGPoint(x: (frame.width * 0.47).rounded() + 0.3, y: (frame.height * 0.43).rounded() + 0.6) // Quartz pt
        let region = CGRect(x: target.x - 40, y: target.y - 40, width: 80, height: 80).integral
        showBackdrop(region.insetBy(dx: -60, dy: -60), .black)
        let iw = 1280.0, ih = (1280 * frame.height / frame.width).rounded()
        let display = (primary.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        PointerOverlayController.shared.show(payload: [
            "display_id": display, "x": Double(target.x) / frame.width * iw, "y": Double(target.y) / frame.height * ih,
            "image_width": iw, "image_height": ih, "duration": 3.0, "label": "", "click": false])
        spin(1.6)
        let img = try capture(region, "pointer-probe")
        // White outline of the arrow: its top-most row starts at the tip.
        let white = pixels(img) { $0 > 225 && $1 > 225 && $2 > 225 }
        let top = try XCTUnwrap(white.map(\.1).min())
        let left = try XCTUnwrap(white.filter { $0.1 == top }.map(\.0).min())
        let tip = CGPoint(x: region.minX + (CGFloat(left) + 0.5) / img.scale, y: region.minY + (CGFloat(top) + 0.5) / img.scale)
        try report("pointer_tip", ["dx": Double(tip.x - target.x), "dy": Double(tip.y - target.y),
                                   "error_pt": Double(hypot(tip.x - target.x, tip.y - target.y))])
    }

    /// Guide ring centre and size vs the target rect.
    func testGuideRingHugsTarget() throws {
        let frame = primary.frame
        let rect = CGRect(x: (frame.width * 0.4).rounded(), y: (frame.height * 0.5).rounded(), width: 96, height: 28)
        let region = rect.insetBy(dx: -50, dy: -50).integral
        showBackdrop(region.insetBy(dx: -20, dy: -20), .black)
        let json = #"{"type":"draw_strokes","id":"probe","strokes":[{"type":"circle","rect":{"x":\#(rect.minX),"y":\#(rect.minY),"width":\#(rect.width),"height":\#(rect.height)}}],"auto_fade_seconds":4,"mode":"coach"}"#
        guard case let .draw(d) = CompanionEvent.decode(Data(json.utf8)) else { return XCTFail() }
        let overlay = GuideOverlay()
        overlay.show(d, displays: [CompanionDisplay(frame: frame, primaryTop: frame.maxY)], reduceMotion: true)
        spin(0.8)
        let img = try capture(region, "ring-probe")
        overlay.clear("")
        let blue = pixels(img) { r, g, b in b > 200 && r < 90 && g > 90 && g < 175 }
        let xs = blue.map(\.0), ys = blue.map(\.1)
        let box = CGRect(x: region.minX + CGFloat(try XCTUnwrap(xs.min())) / img.scale,
                         y: region.minY + CGFloat(try XCTUnwrap(ys.min())) / img.scale,
                         width: CGFloat(xs.max()! - xs.min()! + 1) / img.scale, height: CGFloat(ys.max()! - ys.min()! + 1) / img.scale)
        try report("guide_ring", ["center_dx": Double(box.midX - rect.midX), "center_dy": Double(box.midY - rect.midY),
                                  "pad_x": Double((box.width - rect.width) / 2), "pad_y": Double((box.height - rect.height) / 2),
                                  "ring_w": Double(box.width), "ring_h": Double(box.height)])
    }
    private func quartz(_ appKit: CGRect) -> CGRect {
        CGRect(x: appKit.minX, y: primary.frame.maxY - appKit.maxY, width: appKit.width, height: appKit.height)
    }

    private var client: AgentWebSocketClient?
    private func companion() throws -> (DesktopCompanion, Companion3DView) {
        let suite = "probe-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let client = AgentWebSocketClient(audioPlayer: AudioPlayerService())
        self.client = client
        let c = DesktopCompanion(client: client, defaults: defaults)
        c.start()
        let host = try XCTUnwrap(c.panel?.contentView as? CompanionHost)
        let end = Date().addingTimeInterval(45) // shader compile is slow on a loaded machine
        while !host.render.ready && Date() < end { spin(0.1) }
        XCTAssertTrue(host.render.ready, "page never reported ready")
        spin(1.5)
        return (c, host.render)
    }

    /// Point at a red "button" from the 3D hand; measure the visible hand tip against the plan.
    func testCompanionHandTipPointsAtTarget() throws {
        let (c, render) = try companion()
        defer { c.setEnabled(false) }
        let panel = try XCTUnwrap(c.panel)
        let visible = primary.visibleFrame
        let button = CGRect(x: visible.midX + 40, y: visible.midY - 60, width: 96, height: 28) // AppKit
        let quartzButton = quartz(button)
        let ring = GuideInk.ring(around: button)
        let landing = CompanionDisplay.pointing(at: ring, anchors: render.anchors, in: visible)
        let area = landing.frame.union(ring).insetBy(dx: -24, dy: -24)
        showBackdrop(quartz(area).insetBy(dx: -40, dy: -40), NSColor(calibratedWhite: 0.08, alpha: 1)) // covers .integral rounding and the demo crop
        let red = NSWindow(contentRect: button, styleMask: .borderless, backing: .buffered, defer: false)
        red.backgroundColor = .systemRed; red.level = .floating; red.isReleasedWhenClosed = false
        red.orderFrontRegardless(); extra.append(red)
        panel.orderFrontRegardless()
        panel.setFrameOrigin(landing.frame.origin)
        render.point(landing.side, aim: CompanionDisplay.aim(frame: landing.frame, side: landing.side,
                                                             anchor: render.anchors[landing.side]!, at: ring))
        spin(1.2)
        let region = quartz(area).integral
        let img = try capture(region, "point-tip-probe")
        // Character pixels: light, unsaturated (vinyl) — not the dark backdrop, not the red button.
        let body = pixels(img) { r, g, b in r > 120 && g > 110 && b > 90 && abs(r - g) < 60 }
        let expected = CGPoint(x: landing.tip.x, y: primary.frame.maxY - landing.tip.y) // Quartz
        let toward = landing.side
        let ext = toward == 1 ? body.map(\.0).max()! : body.map(\.0).min()!
        let rows = body.filter { abs($0.0 - ext) <= 1 }.map(\.1).sorted()
        let tip = CGPoint(x: region.minX + (CGFloat(ext) + 0.5) / img.scale,
                          y: region.minY + (CGFloat(rows[rows.count / 2]) + 0.5) / img.scale)
        try report("hand_tip", ["dx": Double(tip.x - expected.x), "dy": Double(tip.y - expected.y),
                                "error_pt": Double(hypot(tip.x - expected.x, tip.y - expected.y)),
                                "gap_to_button_pt": Double(toward == 1 ? quartzButton.minX - tip.x : tip.x - quartzButton.maxX),
                                "side": Double(toward),
                                "anchor_left_x": render.anchors[-1]!.x, "anchor_left_y": render.anchors[-1]!.y,
                                "anchor_right_x": render.anchors[1]!.x, "anchor_right_y": render.anchors[1]!.y])
        // Full flow for the eye: a real draw_strokes frame, flight, pointing arm and ink.
        let json = #"{"type":"draw_strokes","id":"demo","strokes":[{"type":"circle","label":"Export","rect":{"x":\#(quartzButton.minX),"y":\#(quartzButton.minY),"width":96,"height":28}}],"auto_fade_seconds":6,"mode":"coach"}"#
        panel.setFrameOrigin(CGPoint(x: visible.maxX - 160, y: visible.minY + 96))
        spin(0.5)
        client?.processInboundJSONData(Data(json.utf8))
        spin(0.35)
        _ = try capture(region.insetBy(dx: -30, dy: -30), "point-demo-midflight")
        spin(1.4)
        _ = try capture(region.insetBy(dx: -30, dy: -30), "point-demo")
    }

    /// Every frame of every clip in the real WebGL render: pixels from anything but the character.
    func testRenderAuditHasNoStrayProps() throws {
        let (c, render) = try companion()
        defer { c.setEnabled(false) }
        var result: String?
        render.webView?.evaluateJavaScript("BroBuddy.audit()") { value, error in result = (value as? String) ?? "error: \(String(describing: error))" }
        let end = Date().addingTimeInterval(60)
        while result == nil && Date() < end { spin(0.1) }
        let json = try XCTUnwrap(result)
        print("PROBE audit", json)
        try Data(json.utf8).write(to: out.appendingPathComponent("audit.json"))
        let audit = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual((audit["idle"] as? [String: Any])?["worst"] as? Int, 0)
        XCTAssertEqual(audit["crossfade08to01"] as? Int, 0)
        // Magenta proof frames across the idle loop (5 s).
        let panel = try XCTUnwrap(c.panel)
        let q = quartz(panel.frame).insetBy(dx: -16, dy: -16).integral
        showBackdrop(q.insetBy(dx: -40, dy: -40), NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
        panel.orderFrontRegardless()
        var stray = 0
        for i in 0..<10 {
            spin(0.5)
            let img = try capture(q, "audit-magenta-\(i)")
            // Non-magenta pixels outside the character's own outline column are suspicious; report the
            // bounding box of everything drawn so a human can compare frames.
            let drawn = pixels(img) { r, g, b in !(r > 200 && g < 60 && b > 200) }
            stray = max(stray, drawn.count)
        }
        try report("magenta_frames", ["max_drawn_px": Double(stray)])
    }

    /// Idle on light/dark backdrops and the real desktop, then CPU of this process + new WebKit processes.
    func testCompanionIdleFramesAndCPU() throws {
        let before = Set(webkitPIDs())
        let (c, _) = try companion()
        defer { c.setEnabled(false) }
        let panel = try XCTUnwrap(c.panel)
        let q = quartz(panel.frame).insetBy(dx: -16, dy: -16).integral
        for i in 0..<4 { _ = try capture(q, "idle-desktop-\(i)"); spin(0.4) }
        for (name, color) in [("light", NSColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 1)),
                              ("white", NSColor.white),
                              ("dark", NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1)),
                              ("magenta", NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))] {
            showBackdrop(q.insetBy(dx: -40, dy: -40), color)
            panel.orderFrontRegardless()
            for i in 0..<3 { spin(0.5); _ = try capture(q, "idle-\(name)-\(i)") }
            backdrop?.orderOut(nil)
        }
        guard env["BROBUDDY_PROBE_NOCPU"] != "1" else { return }
        let ours = webkitPIDs().filter { !before.contains($0) } + [ProcessInfo.processInfo.processIdentifier]
        let render = try XCTUnwrap((panel.contentView as? CompanionHost)?.render)
        let plan: [(Int, Bool)] = env["BROBUDDY_PROBE_AB"] == "1" ? [(24, true), (20, true), (12, true), (24, true), (20, true), (12, true)]
            : [(0, true), (24, true), (20, true), (12, true)]
        for (fps, outline) in plan {
            render.webView?.evaluateJavaScript("BroBuddy.setOutline(\(outline))")
            if fps == 0 { render.setPaused(true) } else { render.setPaused(false); render.setFPS(fps) }
            RunLoop.main.run(until: Date().addingTimeInterval(2))
            let t0 = ours.map { cpuSeconds([$0]) }, w0 = Date()
            RunLoop.main.run(until: Date().addingTimeInterval(20)) // sleep the probe itself; no polling
            let wall = Date().timeIntervalSince(w0)
            var values: [String: Double] = ["fps": Double(fps), "outline": outline ? 1 : 0]
            for (i, pid) in ours.enumerated() {
                let name = pid == ProcessInfo.processInfo.processIdentifier ? "app" : shell("/bin/ps", ["-o", "comm=", "-p", String(pid)])
                    .split(separator: ".").last.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                values[name] = (cpuSeconds([pid]) - t0[i]) / wall * 100
            }
            values["total"] = values.filter { $0.key != "fps" }.values.reduce(0, +)
            try report("idle_cpu", values)
        }
    }

    private func webkitPIDs() -> [Int32] {
        shell("/bin/ps", ["-axo", "pid=,comm="]).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[1].contains("com.apple.WebKit") else { return nil }
            return Int32(parts[0])
        }
    }

    private func cpuSeconds(_ pids: [Int32]) -> Double {
        shell("/bin/ps", ["-o", "time=", "-p", pids.map(String.init).joined(separator: ",")]).split(separator: "\n").reduce(0) { total, t in
            let parts = t.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
            return total + parts.reduce(0) { $0 * 60 + $1 }
        }
    }

    private func shell(_ path: String, _ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardOutput = pipe
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile() // drain first: ps output exceeds the pipe buffer
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
