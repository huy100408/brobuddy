import Foundation

/// Finds global-hotkey combinations that macOS or a well-known app already uses.
///
/// Pure and testable: `check` takes plain bindings and plain "taken" lists. The macOS-only readers at the
/// bottom (`SystemShortcuts.current()`, `AppShortcuts.installed()`) fill the defaults. Contract:
/// SETTINGS_CONTRACT.md "Shortcut clash check".
enum ShortcutClash {
    /// Carbon modifier flags (cmdKey, shiftKey, optionKey, controlKey), same values as `KeyCombo.modifiers`.
    static let command: UInt32 = 256, shift: UInt32 = 512, option: UInt32 = 2048, control: UInt32 = 4096

    struct Binding: Equatable, Hashable {
        let id: String
        let keyCode: UInt32
        let modifiers: UInt32
    }

    enum Kind: String, Equatable { case system, app }

    /// A combination somebody else already holds.
    struct Taken: Equatable {
        let keyCode: UInt32
        let modifiers: UInt32
        let owner: String
        let kind: Kind
    }

    struct Clash: Equatable, Identifiable {
        var id: String { bindingID }
        let bindingID: String
        /// "Spotlight", "Raycast", "Screenshot"...
        let owner: String
        let kind: Kind
        /// A free combination to use instead (never clashes with anything known or with the other bindings).
        let suggestion: Binding?
    }

    /// Every binding that collides with a system or installed-app shortcut. One clash per binding (the first owner found).
    static func check(_ bindings: [Binding],
                      system: [Taken] = SystemShortcuts.current(),
                      apps: [Taken] = AppShortcuts.installed()) -> [Clash] {
        let taken = system + apps
        return bindings.compactMap { b in
            guard let hit = taken.first(where: { $0.keyCode == b.keyCode && $0.modifiers == b.modifiers }) else { return nil }
            let others = bindings.filter { $0 != b }.map { ($0.keyCode, $0.modifiers) }
            return Clash(bindingID: b.id, owner: hit.owner, kind: hit.kind,
                         suggestion: suggest(avoiding: taken, others: others, id: b.id))
        }
    }

    /// Label of a suggested key, for the keycap.
    static let letters: [UInt32: String] = [38: "J", 40: "K", 32: "U", 34: "I", 31: "O", 35: "P", 16: "Y", 37: "L"]

    /// ctrl-opt plus a letter that no known shortcut uses: rarely taken, easy to reach.
    static func suggest(avoiding taken: [Taken], others: [(UInt32, UInt32)], id: String) -> Binding? {
        let mods = control | option
        for code in [38, 40, 32, 34, 31, 35, 16, 37] as [UInt32] where !taken.contains(where: { $0.keyCode == code && $0.modifiers == mods })
            && !others.contains(where: { $0.0 == code && $0.1 == mods }) {
            return Binding(id: id, keyCode: code, modifiers: mods)
        }
        return nil
    }
}

// MARK: - macOS system shortcuts (com.apple.symbolichotkeys)

enum SystemShortcuts {
    /// Factory shortcuts by symbolic-hotkey ID: (name, key code, Carbon modifiers). The plist only overrides these.
    static let defaults: [Int: (name: String, key: UInt32, mods: UInt32)] = {
        let c = ShortcutClash.command, s = ShortcutClash.shift, o = ShortcutClash.option, k = ShortcutClash.control
        return [
            64: ("Spotlight", 49, c), 65: ("Finder search", 49, c | o),
            60: ("Input source switch", 49, k), 61: ("Input source switch", 49, k | o),
            28: ("Screenshot", 20, c | s), 29: ("Screenshot", 20, k | c | s),
            30: ("Screenshot", 21, c | s), 31: ("Screenshot", 21, k | c | s), 184: ("Screenshot options", 23, c | s),
            32: ("Mission Control", 126, k), 33: ("App windows", 125, k),
            79: ("Spaces", 123, k), 81: ("Spaces", 124, k),
            52: ("Dock hide", 2, c | o), 36: ("Show desktop", 103, 0),
        ]
    }()

    /// NSEvent/CGEvent modifier bits (what the plist stores) to Carbon flags.
    static func carbon(fromEventFlags f: Int) -> UInt32 {
        var m: UInt32 = 0
        if f & 0x20000 != 0 { m |= ShortcutClash.shift }
        if f & 0x40000 != 0 { m |= ShortcutClash.control }
        if f & 0x80000 != 0 { m |= ShortcutClash.option }
        if f & 0x100000 != 0 { m |= ShortcutClash.command }
        return m
    }

    /// Parses `defaults export com.apple.symbolichotkeys -` output. An empty or broken plist keeps the factory
    /// shortcuts; an entry with enabled=false turns one off; a changed entry replaces it.
    static func parse(_ data: Data?) -> [ShortcutClash.Taken] {
        var table: [Int: ShortcutClash.Taken] = [:]
        for (id, d) in defaults { table[id] = .init(keyCode: d.key, modifiers: d.mods, owner: d.name, kind: .system) }
        guard let data,
              let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let entries = root["AppleSymbolicHotKeys"] as? [String: Any] else { return Array(table.values) }
        for (key, raw) in entries {
            guard let id = Int(key), let entry = raw as? [String: Any] else { continue }
            let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? NSNumber)?.boolValue ?? false)
            guard enabled else { table[id] = nil; continue }
            guard let value = entry["value"] as? [String: Any], let p = value["parameters"] as? [Any], p.count >= 3,
                  let code = (p[1] as? NSNumber)?.intValue, let flags = (p[2] as? NSNumber)?.intValue,
                  code >= 0, code < 65535 else { continue }
            let name = defaults[id]?.name ?? "a macOS shortcut"
            table[id] = .init(keyCode: UInt32(code), modifiers: carbon(fromEventFlags: flags), owner: name, kind: .system)
        }
        return Array(table.values)
    }

    static func current() -> [ShortcutClash.Taken] {
        #if os(macOS)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["export", "com.apple.symbolichotkeys", "-"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return parse(nil) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parse(p.terminationStatus == 0 ? data : nil)
        #else
        return parse(nil)
        #endif
    }
}

// MARK: - Popular apps' default global shortcuts, only when the app is installed

enum AppShortcuts {
    struct Known {
        let name: String
        /// Bundle paths, relative to /Applications or ~/Applications.
        let apps: [String]
        let key: UInt32, mods: UInt32
    }

    static let known: [Known] = {
        let c = ShortcutClash.command, s = ShortcutClash.shift, o = ShortcutClash.option, k = ShortcutClash.control
        let arrows: [UInt32] = [123, 124, 125, 126]
        return [
            Known(name: "Raycast", apps: ["Raycast.app"], key: 49, mods: o),
            Known(name: "Alfred", apps: ["Alfred 5.app", "Alfred 4.app", "Alfred.app"], key: 49, mods: o),
            Known(name: "ChatGPT", apps: ["ChatGPT.app"], key: 49, mods: o),
            Known(name: "1Password", apps: ["1Password.app"], key: 49, mods: c | s),
            Known(name: "Maccy", apps: ["Maccy.app"], key: 8, mods: c | s),
            Known(name: "Rectangle", apps: ["Rectangle.app"], key: 36, mods: k | o),
            Known(name: "Magnet", apps: ["Magnet.app"], key: 36, mods: k | o),
        ] + arrows.flatMap { code in [
            Known(name: "Rectangle", apps: ["Rectangle.app"], key: code, mods: k | o),
            Known(name: "Magnet", apps: ["Magnet.app"], key: code, mods: k | o),
        ] }
    }()

    static func installed(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                          home: String = NSHomeDirectory()) -> [ShortcutClash.Taken] {
        known.filter { k in
            k.apps.contains { exists("/Applications/\($0)") || exists("\(home)/Applications/\($0)") }
        }.map { .init(keyCode: $0.key, modifiers: $0.mods, owner: $0.name, kind: .app) }
    }
}
