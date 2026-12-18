#if os(macOS)
import AppKit
import WebKit

/// The owner's rigged BroBuddy.glb, rendered by a tiny offline three.js page in a transparent
/// WKWebView. Every byte comes from Resources/Companion3D through the brobuddy3d:// handler;
/// no network, no file:// access, nothing persisted.
@MainActor
final class Companion3DView: NSView, WKNavigationDelegate {
    static let scheme = "brobuddy3d"
    private(set) var webView: WKWebView?
    private(set) var ready = false
    private(set) var mask = CompanionHitMask.standing
    private(set) var anchors = CompanionDisplay.fallbackAnchors
    var onError: ((String) -> Void)?
    // Desired page state, replayed once the page reports ready.
    private var clip = "01_idle_normal", paused = false, reduced = false, fps = 24, moving = false, side = 0
    private var aim = CGVector.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(Companion3DFiles(), forURLScheme: Self.scheme)
        config.userContentController.add(WeakMessages(self), name: "buddy")
        config.suppressesIncrementalRendering = true
        let web = WKWebView(frame: bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground") // transparent: only the character is drawn
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        web.setAccessibilityElement(false)
        addSubview(web)
        webView = web
        web.load(URLRequest(url: URL(string: "\(Self.scheme)://companion/index.html")!))
    }

    required init?(coder: NSCoder) { nil }

    func play(_ name: String) { guard clip != name else { return }; clip = name; call("play('\(name)')") }
    func setPaused(_ value: Bool) { guard paused != value else { return }; paused = value; call("setPaused(\(value))") }
    func setFPS(_ value: Int) { guard fps != value else { return }; fps = value; call("setFPS(\(value))") }
    func setReduced(_ value: Bool) { guard reduced != value else { return }; reduced = value; call("setReduced(\(value))") }
    func setMoving(_ value: Bool) { guard moving != value else { return }; moving = value; call("setMoving(\(value))") }
    /// Point the arm on side -1 (left) or +1 (right) along `aim`, the screen direction (y down) from
    /// his shoulder to the target (`CompanionDisplay.aim`; zero = straight out). 0 lowers it.
    func point(_ value: Int, aim direction: CGVector = .zero) {
        let direction = direction.dx.isFinite && direction.dy.isFinite ? direction : .zero
        guard side != value || aim != direction else { return }
        side = value
        aim = direction
        call(pointCall)
    }
    private var pointCall: String { "point(\(side), \(Double(aim.dx)), \(Double(aim.dy)))" }

    /// Free the GL context and the web process now instead of whenever ARC gets to it.
    func tearDown() {
        guard let web = webView else { return }
        ready = false
        webView = nil
        web.evaluateJavaScript("window.BroBuddy && BroBuddy.dispose()") { _, _ in
            web.configuration.userContentController.removeAllScriptMessageHandlers()
            web.removeFromSuperview()
        }
    }

    private func call(_ js: String) {
        guard ready else { return }
        webView?.evaluateJavaScript("BroBuddy.\(js)", completionHandler: nil)
    }

    fileprivate func receive(_ body: Any) {
        guard let m = body as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            if let a = m["anchors"] as? [String: [Double]], let l = a["left"], let r = a["right"], l.count == 2, r.count == 2,
               (l + r).allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
                anchors = [-1: CGPoint(x: l[0], y: l[1]), 1: CGPoint(x: r[0], y: r[1])]
            }
            call("setReduced(\(reduced))"); call("setFPS(\(fps))"); call("play('\(clip)')")
            call("setMoving(\(moving))"); call(pointCall); call("setPaused(\(paused))")
        case "mask":
            if let n = m["n"] as? Int, let grid = m["grid"] as? String, let parsed = CompanionHitMask(n: n, grid: grid) { mask = parsed }
        case "error":
            onError?(String(describing: m["message"] ?? "").prefix(200).description)
        default: break
        }
    }

    // Only our own page; any other navigation (links, redirects) is refused.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.scheme == Self.scheme ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        webView.reload() // GPU reset or jetsam: come back instead of leaving an empty window
    }
}

/// WKUserContentController retains its handlers; this breaks the view <-> controller cycle.
private final class WeakMessages: NSObject, WKScriptMessageHandler {
    weak var view: Companion3DView?
    init(_ view: Companion3DView) { self.view = view }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { view?.receive(message.body) }
    }
}

/// Serves an allowlist of files from Resources/Companion3D (installed app) or the SwiftPM
/// resource bundle (debug builds flatten processed resources into the bundle root).
final class Companion3DFiles: NSObject, WKURLSchemeHandler {
    static let files = ["index.html": "text/html", "companion3d.js": "text/javascript",
                        "draco_wasm_wrapper.js": "text/javascript", "draco_decoder.wasm": "application/wasm",
                        "BroBuddy.glb": "model/gltf-binary"]

    static let directory: URL? = {
        let index = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Companion3D")
            ?? Bundle.module.url(forResource: "index", withExtension: "html")
        return index?.deletingLastPathComponent()
    }()

    /// Pure lookup, also used by the tests: nil for anything outside the allowlist.
    static func file(for url: URL?, in directory: URL?) -> (url: URL, mime: String)? {
        guard let url, url.scheme == Companion3DView.scheme, url.host == "companion", let directory else { return nil }
        let name = String(url.path.dropFirst())
        guard let mime = files[name] else { return nil }
        return (directory.appendingPathComponent(name), mime)
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let (file, mime) = Self.file(for: task.request.url, in: Self.directory),
              let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": mime, "Content-Length": String(data.count)])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
#endif
