import SwiftUI

/// Pop-up virtual Mac keyboard bar with modifier keys (`⌘`, `⌥`, `⌃`, `⇧`),
/// function/navigation keys (`Esc`, `Tab`, `⌫`, `⏎`, arrows), and direct text typing.
public struct VirtualKeyboardBar: View {
    public let onSendText: (String) -> Void
    public let onSendKey: (String, [String]) -> Void
    public let onSendHotkey: ([String]) -> Void
    public let onClose: () -> Void

    @State private var typedBuffer: String = ""
    @State private var commandActive: Bool = false
    @State private var optionActive: Bool = false
    @State private var controlActive: Bool = false
    @State private var shiftActive: Bool = false

    public init(
        onSendText: @escaping (String) -> Void,
        onSendKey: @escaping (String, [String]) -> Void,
        onSendHotkey: @escaping ([String]) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onSendText = onSendText
        self.onSendKey = onSendKey
        self.onSendHotkey = onSendHotkey
        self.onClose = onClose
    }

    private var activeModifiers: [String] {
        var mods: [String] = []
        if commandActive { mods.append("command") }
        if optionActive { mods.append("option") }
        if controlActive { mods.append("control") }
        if shiftActive { mods.append("shift") }
        return mods
    }

    public var body: some View {
        VStack(spacing: 10) {
            // Row 1: Modifier toggles + quick macOS shortcuts
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    modifierButton(label: "⌘ Cmd", isActive: $commandActive)
                    modifierButton(label: "⌥ Opt", isActive: $optionActive)
                    modifierButton(label: "⌃ Ctrl", isActive: $controlActive)
                    modifierButton(label: "⇧ Shift", isActive: $shiftActive)

                    Divider()
                        .frame(height: 22)
                        .background(BroBuddyTheme.cyanPrimary.opacity(0.3))

                    shortcutChip(title: "⌘Space") { onSendHotkey(["command", "space"]) }
                    shortcutChip(title: "⌘C") { onSendHotkey(["command", "c"]) }
                    shortcutChip(title: "⌘V") { onSendHotkey(["command", "v"]) }
                    shortcutChip(title: "⌘Z") { onSendHotkey(["command", "z"]) }
                    shortcutChip(title: "⌘W") { onSendHotkey(["command", "w"]) }
                    shortcutChip(title: "⌘Tab") { onSendHotkey(["command", "tab"]) }
                }
                .padding(.horizontal, 4)
            }

            // Row 2: Special navigation & system keys
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    specialKeyButton(label: "Esc", key: "escape")
                    specialKeyButton(label: "Tab ⇥", key: "tab")
                    specialKeyButton(label: "Space", key: "space")
                    specialKeyButton(label: "⌫ Back", key: "backspace")
                    specialKeyButton(label: "⏎ Return", key: "return")
                    specialKeyButton(label: "←", key: "left")
                    specialKeyButton(label: "↑", key: "up")
                    specialKeyButton(label: "↓", key: "down")
                    specialKeyButton(label: "→", key: "right")
                }
                .padding(.horizontal, 4)
            }

            // Row 3: Direct text input field + dispatch
            HStack(spacing: 8) {
                TextField("Type text to send to Mac...", text: $typedBuffer)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundColor(BroBuddyTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(BroBuddyTheme.backgroundDeep)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(BroBuddyTheme.cyanPrimary.opacity(0.4), lineWidth: 1)
                    )
                    .onSubmit {
                        submitTypedText()
                    }

                Button(action: submitTypedText) {
                    Text("SEND")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(BroBuddyTheme.backgroundDeep)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(BroBuddyTheme.cyanPrimary)
                        .cornerRadius(8)
                }

                Button(action: onClose) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(BroBuddyTheme.textSecondary)
                        .padding(9)
                        .background(BroBuddyTheme.backgroundElevated)
                        .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .brobuddyHUDCard(borderColor: BroBuddyTheme.cyanPrimary.opacity(0.55), cornerRadius: 16)
    }

    private func submitTypedText() {
        guard !typedBuffer.isEmpty else {
            onSendKey("return", activeModifiers)
            clearModifiers()
            return
        }
        if !activeModifiers.isEmpty && typedBuffer.count == 1 {
            onSendKey(typedBuffer.lowercased(), activeModifiers)
        } else {
            onSendText(typedBuffer)
        }
        typedBuffer = ""
        clearModifiers()
    }

    private func clearModifiers() {
        commandActive = false
        optionActive = false
        controlActive = false
        shiftActive = false
    }

    private func modifierButton(label: String, isActive: Binding<Bool>) -> some View {
        Button {
            isActive.wrappedValue.toggle()
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(isActive.wrappedValue ? BroBuddyTheme.backgroundDeep : BroBuddyTheme.cyanPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isActive.wrappedValue ? BroBuddyTheme.cyanPrimary : BroBuddyTheme.backgroundElevated)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(BroBuddyTheme.cyanPrimary.opacity(0.45), lineWidth: 1)
                )
        }
    }

    private func specialKeyButton(label: String, key: String) -> some View {
        Button {
            onSendKey(key, activeModifiers)
            clearModifiers()
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(BroBuddyTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(BroBuddyTheme.backgroundElevated)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(BroBuddyTheme.cyanSoft.opacity(0.35), lineWidth: 1)
                )
        }
    }

    private func shortcutChip(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(BroBuddyTheme.amberWarning)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(BroBuddyTheme.amberWarning.opacity(0.14))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(BroBuddyTheme.amberWarning.opacity(0.45), lineWidth: 1)
                )
        }
    }
}
