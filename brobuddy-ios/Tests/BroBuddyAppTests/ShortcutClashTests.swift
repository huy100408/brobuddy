import XCTest
@testable import BroBuddyApp

final class ShortcutClashTests: XCTestCase {
    private let c = ShortcutClash.command, s = ShortcutClash.shift, o = ShortcutClash.option, k = ShortcutClash.control

    /// What `defaults export com.apple.symbolichotkeys -` prints: Spotlight remapped to ctrl-opt-K (code 40),
    /// input-source switch (60) off, a custom ID 200 on cmd-opt-J (code 38), a "none" entry (65535).
    private let fixture = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>AppleSymbolicHotKeys</key><dict>
      <key>64</key><dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key>
        <array><integer>107</integer><integer>40</integer><integer>786432</integer></array><key>type</key><string>standard</string></dict></dict>
      <key>60</key><dict><key>enabled</key><false/><key>value</key><dict><key>parameters</key>
        <array><integer>32</integer><integer>49</integer><integer>262144</integer></array><key>type</key><string>standard</string></dict></dict>
      <key>200</key><dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key>
        <array><integer>106</integer><integer>38</integer><integer>1572864</integer></array><key>type</key><string>standard</string></dict></dict>
      <key>201</key><dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key>
        <array><integer>65535</integer><integer>65535</integer><integer>0</integer></array><key>type</key><string>standard</string></dict></dict>
    </dict></dict></plist>
    """.data(using: .utf8)!

    func testFixtureOverridesDefaults() {
        let taken = SystemShortcuts.parse(fixture)
        // Spotlight moved off cmd-space to ctrl-opt-K; input source ctrl-space switched off.
        XCTAssertFalse(taken.contains { $0.keyCode == 49 && $0.modifiers == c })
        XCTAssertTrue(taken.contains { $0.keyCode == 40 && $0.modifiers == (k | o) && $0.owner == "Spotlight" })
        XCTAssertFalse(taken.contains { $0.keyCode == 49 && $0.modifiers == k })
        XCTAssertTrue(taken.contains { $0.keyCode == 49 && $0.modifiers == (k | o) && $0.owner == "Input source switch" })
        XCTAssertTrue(taken.contains { $0.keyCode == 38 && $0.modifiers == (c | o) && $0.owner == "a macOS shortcut" })
        XCTAssertFalse(taken.contains { $0.keyCode == 65535 })
    }

    func testEmptyOrBrokenPlistKeepsFactoryShortcuts() {
        for data in [nil, Data(), Data("not a plist".utf8)] as [Data?] {
            let taken = SystemShortcuts.parse(data)
            XCTAssertTrue(taken.contains { $0.keyCode == 49 && $0.modifiers == c && $0.owner == "Spotlight" })
            XCTAssertTrue(taken.contains { $0.keyCode == 20 && $0.modifiers == (c | s) && $0.owner == "Screenshot" })
        }
    }

    func testModifierConversion() {
        XCTAssertEqual(SystemShortcuts.carbon(fromEventFlags: 0x100000), c)
        XCTAssertEqual(SystemShortcuts.carbon(fromEventFlags: 0x80000 | 0x40000), o | k)
        XCTAssertEqual(SystemShortcuts.carbon(fromEventFlags: 0x20000), s)
    }

    func testCheckFindsSystemAndAppClashesWithSuggestion() {
        let system = SystemShortcuts.parse(nil)
        let apps = AppShortcuts.installed(exists: { $0 == "/Applications/Raycast.app" }, home: "/Users/x")
        let ptt = ShortcutClash.Binding(id: "pushToTalk", keyCode: 49, modifiers: o)
        let spot = ShortcutClash.Binding(id: "askAboutThis", keyCode: 49, modifiers: c)
        let free = ShortcutClash.Binding(id: "stopAll", keyCode: 53, modifiers: k | o)
        let clashes = ShortcutClash.check([ptt, spot, free], system: system, apps: apps)
        XCTAssertEqual(clashes.map(\.bindingID), ["pushToTalk", "askAboutThis"])
        XCTAssertEqual(clashes[0].owner, "Raycast"); XCTAssertEqual(clashes[0].kind, .app)
        XCTAssertEqual(clashes[1].owner, "Spotlight"); XCTAssertEqual(clashes[1].kind, .system)
        for clash in clashes {
            let s = try! XCTUnwrap(clash.suggestion)
            XCTAssertEqual(s.modifiers, k | o)
            XCTAssertNil((system + apps).first { $0.keyCode == s.keyCode && $0.modifiers == s.modifiers })
        }
        XCTAssertNotEqual(clashes[0].suggestion?.keyCode, free.keyCode)
    }

    func testAppsOnlyWhenInstalled() {
        XCTAssertTrue(AppShortcuts.installed(exists: { _ in false }).isEmpty)
        let names = Set(AppShortcuts.installed(exists: { $0 == "/Users/x/Applications/Rectangle.app" || $0 == "/Applications/ChatGPT.app" },
                                               home: "/Users/x").map(\.owner))
        XCTAssertEqual(names, ["Rectangle", "ChatGPT"])
    }

    func testSuggestionSkipsTakenAndOtherBindings() {
        let taken = [ShortcutClash.Taken(keyCode: 38, modifiers: k | o, owner: "X", kind: .app)]
        let sug = ShortcutClash.suggest(avoiding: taken, others: [(40, k | o)], id: "a")
        XCTAssertEqual(sug?.keyCode, 32)
    }

    func testDefaultsNeverClashWithoutApps() {
        // Out of the box, with nothing installed, BroBuddy's own defaults are free of system shortcuts.
        let b = [(ShortcutAction.pushToTalk, KeyCombo.option, UInt32(49)), (.stopAll, KeyCombo.control | KeyCombo.option, 53),
                 (.toggleCompanion, KeyCombo.control | KeyCombo.option, 11), (.askAboutThis, KeyCombo.control | KeyCombo.option, 0)]
            .map { ShortcutClash.Binding(id: $0.0.rawValue, keyCode: $0.2, modifiers: $0.1) }
        XCTAssertTrue(ShortcutClash.check(b, system: SystemShortcuts.parse(nil), apps: []).isEmpty)
    }

    func testRealSystemReadDoesNotCrash() {
        XCTAssertFalse(SystemShortcuts.current().isEmpty)
    }

    @MainActor func testDesktopShortcutsPublishesClashesAndPicksSuggestion() async {
        let defaults = UserDefaults(suiteName: "test.clash.\(UUID().uuidString)")!
        let sc = DesktopShortcuts(defaults: defaults, register: { _, _ in true }, unregister: { _ in })
        sc.clashCheck = { bindings in
            bindings.filter { $0.id == "pushToTalk" }.map {
                ShortcutClash.Clash(bindingID: $0.id, owner: "Raycast", kind: .app,
                                    suggestion: .init(id: $0.id, keyCode: 38, modifiers: ShortcutClash.control | ShortcutClash.option)) }
        }
        await sc.refreshClashes()
        XCTAssertEqual(sc.clashes[.pushToTalk]?.owner, "Raycast")
        XCTAssertNil(sc.clashes[.stopAll])
        XCTAssertTrue(sc.useSuggestion(for: .pushToTalk))
        XCTAssertEqual(sc.binding(.pushToTalk).keyCode, 38)
        XCTAssertEqual(sc.binding(.pushToTalk).key, "J")
    }

    func testChipCopyIsBilingualAndHasNoMinh() {
        let clash = ShortcutClash.Clash(bindingID: "pushToTalk", owner: "Raycast", kind: .app, suggestion: nil)
        XCTAssertEqual(ShortcutClashChip.message(clash, vi: false), "Raycast also uses this.")
        XCTAssertFalse(ShortcutClashChip.message(clash, vi: true).lowercased().contains("mình"))
    }
}
