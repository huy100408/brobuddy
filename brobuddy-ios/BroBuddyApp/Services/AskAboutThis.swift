#if os(macOS)
import AppKit
import ApplicationServices
import ScreenCaptureKit

/// What "Ask about this" knows about the thing under the pointer. Never its value.
struct PointedElement: Equatable {
    var role = "", subrole = "", title = "", description = "", help = "", identifier = "", placeholder = ""
    var roleDescription = ""
    var valuePresent = false
    var app = ""
    var pid: pid_t = 0
    /// Quartz points.
    var frame: CGRect = .null

    var isSensitive: Bool {
        SensitiveFields.isSensitiveElement(role: role, subrole: subrole, title: title, description: description, help: help,
                                           identifier: identifier, valuePresent: valuePresent, placeholder: placeholder,
                                           roleDescription: roleDescription)
    }

    /// Short human name: "“Export” button".
    var name: String {
        let label = [title, description, placeholder, help].first { !$0.isEmpty } ?? ""
        let kind = roleDescription.isEmpty ? role.replacingOccurrences(of: "AX", with: "").lowercased() : roleDescription
        return label.isEmpty ? kind : "“\(label.prefix(60))” \(kind)"
    }

    /// Element facts for the server, as plain text after the question.
    var summary: String {
        var parts = ["role: \(role)"]
        if !roleDescription.isEmpty { parts.append("kind: \(roleDescription)") }
        for (k, v) in [("title", title), ("description", description), ("help", help), ("placeholder", placeholder)] where !v.isEmpty {
            parts.append("\(k): \(v.prefix(120))")
        }
        if !app.isEmpty { parts.append("app: \(app)") }
        if !frame.isNull { parts.append("frame: \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))") }
        return parts.joined(separator: "; ")
    }

    /// The crop: the element plus a margin, at most 640x420 pt, centred on the pointer for huge elements.
    static func cropRect(element: CGRect, pointer: CGPoint, margin: CGFloat = 48,
                         maxSize: CGSize = CGSize(width: 640, height: 420)) -> CGRect {
        let base = element.isNull || element.isEmpty ? CGRect(origin: pointer, size: .zero) : element
        var r = base.insetBy(dx: -margin, dy: -margin)
        if r.width > maxSize.width { r = CGRect(x: pointer.x - maxSize.width / 2, y: r.minY, width: maxSize.width, height: r.height) }
        if r.height > maxSize.height { r = CGRect(x: r.minX, y: pointer.y - maxSize.height / 2, width: r.width, height: maxSize.height) }
        return r.integral
    }
}

enum AskRefusal: Equatable {
    case sensitive, secureInput, noAccessibility, nothingThere

    func message(vi: Bool) -> String {
        switch self {
        case .sensitive, .secureInput:
            return vi ? "Ô này trông như chỗ để mật khẩu hay mã bí mật, nên BroBuddy không nhìn đâu."
                      : "That looks like a password or secret-code spot, so I won't look at it."
        case .noAccessibility:
            return vi ? "BroBuddy cần quyền Trợ năng để biết bạn đang chỉ vào gì."
                      : "I need Accessibility permission to see what you're pointing at."
        case .nothingThere:
            return vi ? "Không thấy gì dưới con trỏ. Thử chỉ vào một nút hay chữ nhé."
                      : "I can't find anything under your pointer. Try pointing at a button or some text."
        }
    }
}

enum AskAboutThis {
    /// Pure decision, so the refusal rules are unit-tested without AX.
    static func check(_ element: PointedElement?, trusted: Bool, secureInput: Bool) -> AskRefusal? {
        guard trusted else { return .noAccessibility }
        if secureInput { return .secureInput }
        guard let element else { return .nothingThere }
        return element.isSensitive ? .sensitive : nil
    }

    static var trusted: Bool { AXIsProcessTrusted() }
    static let accessibilityPane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// The AX element at a Quartz point, or nil.
    static func element(at p: CGPoint) -> PointedElement? {
        var ref: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &ref) == .success,
              let el = ref else { return nil }
        func s(_ attr: String) -> String {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return "" }
            return (v as? String) ?? ""
        }
        var out = PointedElement()
        out.role = s(kAXRoleAttribute); out.subrole = s(kAXSubroleAttribute); out.title = s(kAXTitleAttribute)
        out.description = s(kAXDescriptionAttribute); out.help = s(kAXHelpAttribute); out.identifier = s("AXIdentifier")
        out.placeholder = s("AXPlaceholderValue"); out.roleDescription = s(kAXRoleDescriptionAttribute)
        var value: CFTypeRef?
        out.valuePresent = AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &value) == .success
            && !(((value as? String) ?? "x").isEmpty) // only presence; the value itself is dropped here
        var pid: pid_t = 0
        if AXUIElementGetPid(el, &pid) == .success {
            out.app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
            out.pid = pid
        }
        var pos: CFTypeRef?, size: CFTypeRef?
        var origin = CGPoint.zero, extent = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos) == .success,
           AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
           let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
           AXValueGetValue(pos as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) {
            out.frame = CGRect(origin: origin, size: extent)
        }
        return out
    }

    /// Wave 3: the saved document shown in that app's front window (`AXDocument`), for
    /// "Summarize this document". nil for BroBuddy itself, unsaved windows and non-file URLs.
    static func frontDocument(pid: pid_t) -> URL? {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, trusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var window: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, attribute as CFString, &window) == .success, let window,
                  CFGetTypeID(window) == AXUIElementGetTypeID() else { continue }
            var doc: CFTypeRef?
            if AXUIElementCopyAttributeValue(window as! AXUIElement, "AXDocument" as CFString, &doc) == .success,
               let text = doc as? String, let url = URL(string: text), url.isFileURL {
                return url
            }
        }
        return nil
    }

    /// Small controls beside a target (Quartz), found by AX hit tests where the companion could
    /// stand. Containers (toolbars, windows, big text areas) are skipped. Empty without Accessibility.
    static func neighbours(of target: CGRect, reach: CGFloat = 120) -> [CGRect] {
        guard trusted, !target.isNull else { return [] }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05) // a hung app must not stall the walkthrough
        var found: [CGRect] = []
        for dx in stride(from: CGFloat(14), through: reach, by: 30) {
            for x in [target.minX - dx, target.maxX + dx] {
                for y in [target.midY - 28, target.midY, target.midY + 28] {
                    guard !found.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) else { continue }
                    var ref: AXUIElement?
                    guard AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &ref) == .success, let el = ref,
                          let frame = frame(of: el), frame.width < 320, frame.height < 120,
                          !frame.intersects(target.insetBy(dx: 2, dy: 2)) else { continue }
                    found.append(frame)
                }
            }
        }
        return found
    }

    private static func frame(of el: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// PNG of a Quartz rect; nil without Screen Recording or before macOS 14.
    static func capture(_ rect: CGRect) async -> Data? {
        // ponytail: macOS 13 sends element facts without the picture; add an SCStream grab if 13 users need it.
        guard #available(macOS 14.0, *) else { return nil }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard let display = content.displays.first(where: { $0.frame.contains(center) }) else { return nil }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let local = rect.intersection(display.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        guard !local.isNull, local.width >= 4, local.height >= 4 else { return nil }
        config.sourceRect = local
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(local.width * scale); config.height = Int(local.height * scale)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// The command text: the question, then the facts. Only the crop rides along as a file.
    static func command(question: String, element: PointedElement, vi: Bool) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let ask = q.isEmpty ? (vi ? "Cái này là gì, dùng để làm gì?" : "What is this and what does it do?") : q
        return "\(ask)\n\n[Ask about this: the user is pointing at \(element.name). \(element.summary). The attached picture is a crop around it.]"
    }
}
#endif
