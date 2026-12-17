#if os(macOS)
import Foundation
import CryptoKit

struct MacroStudioState {
    private(set) var macros: [MacroInfo] = []
    private(set) var selected: MacroInfo?
    private(set) var status = MacroRecordingStatus()
    private(set) var started: Date?
    var canRun: Bool { selected != nil && !status.isRecording }

    mutating func select(_ name: String?) {
        selected = macros.first { $0.name == name } ?? macros.first
    }

    mutating func update(_ catalog: MacroCatalog, observedStart: Date? = nil) {
        macros = catalog.macros
        select(selected?.name)
        status = catalog.recording
        started = status.isRecording ? observedStart ?? started : nil
    }

    mutating func receive(_ event: CompanionEvent, now: Date = Date()) {
        guard case let .recording(state, steps) = event else { return }
        if state != .recording { started = nil }
        else if !status.isRecording && steps == 0 { started = now }
        status = MacroRecordingStatus(state: state.rawValue, steps: steps)
    }
}

struct PackSummary: Equatable {
    var description: String
    var macros: Int
    var prompts: Int
}

/// The catalog supplies counts, not step details or a delete endpoint. Only inspect
/// this Mac's files for a loopback catalog. Replay is always a server operation.
struct LocalMacroFiles {
    struct Preview: Equatable {
        let steps: [PackStep]
        let fingerprint: Data?
        var canDelete: Bool { fingerprint != nil }
    }

    var root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".brobuddy")

    private func read(_ path: URL) throws -> Data {
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, (1...1_000_000).contains(info.st_size),
              let data = try file.read(upToCount: 1_000_001), data.count == info.st_size
        else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private func localURL(_ name: String) throws -> URL {
        guard MacroNameRule.isValid(name) else { throw CocoaError(.fileReadInvalidFileName) }
        return root.appendingPathComponent("macros").appendingPathComponent(name + ".buddy")
    }

    /// An installed pack, only when its folder, pin and canonical bytes all agree.
    func verifiedPack(_ id: String) throws -> PackContent {
        guard id.range(of: #"\A[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil
        else { throw CocoaError(.fileReadInvalidFileName) }
        let folder = root.appendingPathComponent("packs").appendingPathComponent(id)
        let data = try read(folder.appendingPathComponent("pack.buddy"))
        let pack = try JSONDecoder().decode(PackContent.self, from: data)
        // packs.install writes canonical compact JSON. Remove just the pin,
        // retaining the exact number/Unicode serialization used by the server.
        let pin = try read(folder.appendingPathComponent("sha256"))
        let token = Data("\"sha256\":\"\(pack.sha256)\",".utf8)
        guard pack.id == id, pin == Data(pack.sha256.utf8), pin.count == 64,
              let range = data.range(of: token)
        else { throw CocoaError(.fileReadCorruptFile) }
        var unsigned = data
        unsigned.removeSubrange(range)
        guard SHA256.hash(data: unsigned).map({ String(format: "%02x", $0) }).joined() == pack.sha256
        else { throw CocoaError(.fileReadCorruptFile) }
        return pack
    }

    /// Description and counts for a pack card. Read-only; nil when the pack cannot be verified.
    func summary(packID: String) -> PackSummary? {
        guard let pack = try? verifiedPack(packID) else { return nil }
        return PackSummary(description: pack.description, macros: pack.macros.count, prompts: pack.prompts.count)
    }

    func preview(_ info: MacroInfo) throws -> Preview {
        let parts = info.name.components(separatedBy: ":")
        let macro: PackMacro
        let fingerprint: Data?
        if parts.count == 2 {
            guard MacroNameRule.isValid(parts[1]) else { throw CocoaError(.fileReadInvalidFileName) }
            let pack = try verifiedPack(parts[0])
            guard let match = pack.macros.first(where: { $0.name == parts[1] }) else { throw CocoaError(.fileReadCorruptFile) }
            macro = match
            fingerprint = nil
        } else {
            let data = try read(localURL(info.name))
            macro = try JSONDecoder().decode(PackMacro.self, from: data)
            fingerprint = Data(SHA256.hash(data: data))
        }
        guard macro.name == parts.last, macro.steps.count == info.steps,
              macro.parameters == info.parameters, macro.description == info.description
        else { throw CocoaError(.fileReadCorruptFile) }
        return Preview(steps: macro.steps, fingerprint: fingerprint)
    }

    func trash(_ info: MacroInfo, reviewed: Preview) throws {
        let url = try localURL(info.name)
        guard reviewed.canDelete, try preview(info) == reviewed else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

extension MacroInfo {
    var displayName: String { name.split(separator: ":", maxSplits: 1).last.map(String.init) ?? name }
    var packID: String? { name.firstIndex(of: ":").map { String(name[..<$0]) } }
    /// "studio-days" → "Studio days": a readable pack badge instead of the raw namespace.
    var packBadge: String? {
        guard let id = packID else { return nil }
        let words = id.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The parameter sheet is presentation only. Keep the original parameter keys
    /// and namespace-qualified identity for the actual replay request.
    func forDisplay(vi: Bool) -> MacroInfo {
        var copy = self
        copy.name = displayName
        copy.description = StudioText.clean(description, vi: vi)
        copy.parameters = parameters.map { MacroParameter(name: $0.name, prompt: StudioText.clean($0.prompt, vi: vi)) }
        return copy
    }
}

private enum StudioText {
    static func clean(_ value: String, vi: Bool) -> String {
        value.replacingOccurrences(of: #"\{\{secret:[^{}]+\}\}"#, with: vi ? "ô bảo mật" : "secure field", options: .regularExpression)
            .replacingOccurrences(of: #"\{\{([^{}]+)\}\}"#, with: "$1", options: .regularExpression)
    }

    static func app(_ id: String) -> String {
        let names = ["com.apple.iCal": "Calendar", "com.apple.mail": "Mail", "com.apple.finder": "Finder",
                     "com.apple.systempreferences": "System Settings", "com.google.Chrome": "Chrome"]
        return names[id] ?? id.split(separator: ".").last.map(String.init) ?? id
    }
}

extension PackStep {
    var studioIcon: String {
        switch action {
        case "activate": return "macwindow.on.rectangle"
        case "key_chord": return "keyboard"
        case "type", "set_value": return locator?.secure == true ? "lock.fill" : "text.cursor"
        case "press", "click": return "cursorarrow.click"
        case "menu_pick": return "menubar.rectangle"
        case "wait": return "hourglass"
        case "scroll": return "arrow.up.and.down"
        case "open_url": return "link"
        default: return "doc"
        }
    }

    func studioKind(vi: Bool) -> String {
        func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
        switch action {
        case "activate": return t("App switch", "Chuyển ứng dụng")
        case "key_chord": return t("Shortcut", "Phím tắt")
        case "type", "set_value": return locator?.secure == true ? t("Secure input", "Nhập bảo mật") : t("Typing", "Nhập liệu")
        case "press", "click": return t("Click", "Bấm")
        case "menu_pick": return t("Menu", "Menu")
        case "wait": return t("Wait", "Chờ")
        case "scroll": return t("Scroll", "Cuộn")
        case "open_url", "open_file": return t("Open", "Mở")
        default: return t("Step", "Bước")
        }
    }

    func studioLabel(vi: Bool) -> String {
        func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
        let app = locator?.bundleId.map(StudioText.app)
        let field = locator?.title ?? locator?.description ?? locator?.identifier
        var label: String
        switch action {
        case "activate": label = t("Switch to ", "Chuyển sang ") + StudioText.app(target ?? app ?? "")
        case "press", "click": label = t("Click ", "Bấm ") + (field ?? target ?? t("the control", "nút điều khiển"))
        case "menu_pick": label = t("Choose ", "Chọn ") + (field ?? target ?? t("a menu item", "mục trong menu"))
        case "scroll": label = t("Scroll", "Cuộn")
        case "wait": label = t("Wait", "Chờ")
        case "open_url": label = t("Open link ", "Mở liên kết ") + (target ?? "")
        case "open_file": label = t("Open file ", "Mở tệp ") + (target ?? "")
        case "set_value", "type":
            if locator?.secure == true || text?.hasPrefix("{{secret:") == true {
                label = t("Ask for secure input", "Yêu cầu nhập thông tin bảo mật")
            } else {
                let key = StudioText.clean(text ?? "text", vi: vi).replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "-", with: " ")
                let names = ["heading": t("a heading", "tiêu đề"), "name": t("a name", "tên"),
                             "email": t("an email address", "địa chỉ email"), "number": t("a number", "số"),
                             "text": t("text", "nội dung")]
                label = t("Type ", "Nhập ") + (names[key] ?? key)
            }
            if app == nil, let field { label += t(" in ", " vào ") + field }
        case "key_chord":
            let symbols = ["command": "⌘", "control": "⌃", "shift": "⇧", "option": "⌥"]
            let prefix = (modifiers ?? []).map { symbols[$0] ?? $0 }.joined()
            let key = key ?? "?"
            label = t("Press ", "Nhấn ") + prefix + (key.count == 1 ? key.uppercased() : key.capitalized)
        default: label = action.replacingOccurrences(of: "_", with: " ").capitalized
        }
        if let app, action != "activate" { label += t(" in ", " trong ") + app }
        return StudioText.clean(label, vi: vi)
    }
}
#endif
