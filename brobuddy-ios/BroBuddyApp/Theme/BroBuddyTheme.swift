import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Semantic graphite surfaces with a restrained, accessible cyan accent.
public enum BroBuddyTheme {
    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255)
        }
        let l = components(light), d = components(dark)
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        return Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? d : l
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }

    public static let backgroundDeep = adaptive(light: 0xF3F5F7, dark: 0x111519)
    public static let backgroundPanel = adaptive(light: 0xFFFFFF, dark: 0x1A2026)
    public static let backgroundElevated = adaptive(light: 0xE8EDF0, dark: 0x252D35)
    public static let border = adaptive(light: 0xCDD5DC, dark: 0x3C4853)
    public static var cyanPrimary: Color {
        UserCustomizationStore.shared.themeAccent.primaryColor
    }
    public static var cyanSoft: Color {
        cyanPrimary
    }
    public static let electricBlue = adaptive(light: 0x275CA3, dark: 0x98BEFF)
    public static let arcCoreWhite = Color.primary
    public static let amberWarning = adaptive(light: 0x825400, dark: 0xEAC17A)
    public static let crimsonAlert = adaptive(light: 0xAD233C, dark: 0xFF9AA8)
    public static let emeraldReady = adaptive(light: 0x176844, dark: 0x88D7AD)
    public static let textPrimary = Color.primary
    public static let textSecondary = adaptive(light: 0x4C5965, dark: 0xB6C2CD)
    public static let textMuted = textSecondary
    public static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x111519)

    public static func colorForExecutionState(_ state: BroBuddyExecutionState) -> Color {
        switch state {
        case .disconnected: return textSecondary
        case .idle, .speaking: return cyanPrimary
        case .listening: return emeraldReady
        case .thinking, .executingTool: return amberWarning
        case .awaitingApproval: return crimsonAlert
        }
    }

    public static func colorForSeverity(_ severity: SecuritySeverityLevel) -> Color {
        switch severity {
        case .critical, .high: return crimsonAlert
        case .medium: return amberWarning
        case .low: return cyanPrimary
        }
    }
}

public struct HUDCardModifier: ViewModifier {
    public var borderColor: Color
    public var cornerRadius: CGFloat
    public init(borderColor: Color = BroBuddyTheme.border, cornerRadius: CGFloat = 16) {
        self.borderColor = borderColor
        self.cornerRadius = cornerRadius
    }
    public func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(BroBuddyTheme.backgroundPanel))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(borderColor, lineWidth: 1))
    }
}

public extension View {
    func brobuddyHUDCard(borderColor: Color = BroBuddyTheme.border, cornerRadius: CGFloat = 16) -> some View {
        modifier(HUDCardModifier(borderColor: borderColor, cornerRadius: cornerRadius))
    }
}

struct BroBuddyNotice: View {
    let message: String
    var symbol: String = "info.circle"
    var isError: Bool = false
    var body: some View {
        Label(message, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(isError ? BroBuddyTheme.crimsonAlert : BroBuddyTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BroBuddyTheme.backgroundElevated, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
    }
}
