import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// iPhone building blocks in the BroBuddy desktop look (porcelain sky by day, twilight at night).
// Platform-neutral on purpose: the Mac snapshot harness renders the iPhone screens offscreen.

/// Whether shared screens (terms, setup, startup, settings) draw their iPhone layout.
enum PhoneLook {
    #if os(iOS)
    static let on = true
    #else
    /// The Mac keeps its own layouts; DEBUG snapshots flip this to draw the iPhone ones.
    static var on = false
    #endif
}

/// Where the phone's messages go, as the status pill says it.
enum PhoneLinkStatus: Equatable {
    case phone, computerOffline, connected

    func label(vi: Bool) -> String {
        switch self {
        case .phone: return vi ? "Trên iPhone này" : "On this iPhone"
        case .computerOffline: return vi ? "Mac đang tắt" : "Mac offline"
        case .connected: return vi ? "Đã nối với Mac" : "Mac connected"
        }
    }

    /// Subtitle of the Mac tab.
    func macLabel(vi: Bool) -> String {
        switch self {
        case .phone: return vi ? "Chưa kết nối" : "Not connected yet"
        case .computerOffline: return vi ? "Đang tắt hoặc ở mạng khác" : "Offline or on another network"
        case .connected: return vi ? "Đã kết nối" : "Connected"
        }
    }

    /// Fits the Home top bar next to the wordmark.
    func shortLabel(vi: Bool) -> String {
        switch self {
        case .phone: return vi ? "Trên iPhone" : "On iPhone"
        case .computerOffline: return vi ? "Mac đang tắt" : "Mac offline"
        case .connected: return vi ? "Đã nối Mac" : "Mac linked"
        }
    }

    var tint: Color {
        switch self {
        case .phone: return Buddy.accent
        case .computerOffline: return Buddy.sun
        case .connected: return Buddy.mint
        }
    }
}

/// Full-width pill button with a 52 pt touch target.
struct PhoneButton: View {
    var title: String
    var icon: String? = nil
    var style: BuddyButton.Style = .primary
    var busy = false
    var action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().controlSize(.small).tint(style == .primary ? .white : Buddy.accent)
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 16, weight: .bold))
                }
                Text(title).font(Buddy.text(17, .bold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 16)
            .background(Capsule().fill(background)
                .shadow(color: style == .primary && isEnabled ? Buddy.accent.opacity(0.3) : .clear, radius: 12, y: 5))
            .overlay(Capsule().strokeBorder(style == .secondary ? Buddy.line : .clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(BuddyPressStyle())
    }

    private var foreground: Color {
        // Disabled still reads as a button: dark label on a 40% accent fill (> 3:1 in both looks).
        if !isEnabled { return Buddy.ink.opacity(0.8) }
        switch style {
        case .primary: return .white
        case .secondary: return Buddy.ink
        case .ghost: return Buddy.accentInk
        case .danger: return Buddy.coral
        }
    }

    private var background: Color {
        if !isEnabled { return style == .primary ? Buddy.accent.opacity(0.4) : Buddy.surfaceSoft }
        switch style {
        case .primary: return Buddy.accentStrong
        case .secondary: return Buddy.surface
        case .ghost: return .clear
        case .danger: return Buddy.coral.opacity(0.12)
        }
    }
}

/// Porcelain card with an optional accent badge + title, like the desktop Settings cards.
struct PhoneCard<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 14) {
                if let title {
                    HStack(spacing: 10) {
                        if let icon { BuddyIconBadge(icon: icon, tint: Buddy.accent, size: 30) }
                        Text(title).font(Buddy.display(17, .bold)).foregroundStyle(Buddy.ink)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .buddySurface(radius: 22)
            if let footer {
                Text(footer).font(Buddy.text(13)).foregroundStyle(Buddy.inkFaint)
                    .padding(.horizontal, 8).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Rounded input field on the soft surface.
struct PhoneFieldStyle: ViewModifier {
    var mono = false
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(mono ? Buddy.mono(16) : Buddy.text(16))
            .foregroundStyle(Buddy.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Buddy.surfaceSoft))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }
}

extension View {
    func phoneField(mono: Bool = false) -> some View { modifier(PhoneFieldStyle(mono: mono)) }

    /// Soft fade where a scrolling tab meets the floating tab bar, so cut-off content reads as "more below".
    func phoneScrollFade() -> some View {
        mask(VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 22)
        })
    }

    /// Native switches in the brand accent.
    func phoneToggle() -> some View { toggleStyle(.switch).tint(Buddy.accent) }
}

/// Title row with the mascot's face, used at the top of every iPhone tab.
struct PhoneTitle: View {
    var title: String
    var subtitle: String? = nil
    var pose: BuddyPose = .normal

    var body: some View {
        HStack(spacing: 12) {
            BuddyMascot(pose: pose, size: 48, animated: false, portrait: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Buddy.display(28)).foregroundStyle(Buddy.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(Buddy.text(14)).foregroundStyle(Buddy.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Numbered step line (pairing instructions), the same steps the Mac's pairing card shows.
struct PhoneStep: View {
    var number: Int
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(Buddy.text(14, .heavy)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(Circle().fill(Buddy.accentStrong))
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 8 }
            Text(text).font(Buddy.text(16, .medium)).foregroundStyle(Buddy.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The four iPhone tabs.
enum PhoneTab: String, CaseIterable, Identifiable {
    case chat, computer, settings, account
    var id: String { rawValue }

    func title(vi: Bool) -> String {
        switch self {
        case .chat: return vi ? "Trò chuyện" : "Chat"
        case .computer: return vi ? "Máy Mac" : "Mac"
        case .settings: return vi ? "Cài đặt" : "Settings"
        case .account: return vi ? "Tài khoản" : "Account"
        }
    }

    func icon(selected: Bool) -> String {
        switch self {
        case .chat: return selected ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right"
        case .computer: return "laptopcomputer"
        case .settings: return selected ? "gearshape.fill" : "gearshape"
        case .account: return selected ? "person.crop.circle.fill" : "person.crop.circle"
        }
    }
}

/// Porcelain tab bar: soft floating card, selected tab in an accent pill, labels always shown.
struct PhoneTabBar: View {
    @Binding var selection: PhoneTab
    var vi: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PhoneTab.allCases) { tab in
                let on = selection == tab
                Button { selection = tab } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon(selected: on)).font(.system(size: 18, weight: .semibold))
                            .frame(height: 22)
                        Text(tab.title(vi: vi)).font(Buddy.text(11.5, on ? .bold : .semibold)).lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(on ? Buddy.accentInk : Buddy.inkSoft)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? Buddy.accentSoft : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityLabel(tab.title(vi: vi))
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Buddy.surface)
            .shadow(color: Buddy.shadow, radius: 16, y: 6))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        // Content scrolling behind the floating bar fades into the sky instead of peeking around it.
        .background(alignment: .bottom) {
            LinearGradient(colors: [Buddy.canvasBottom.opacity(0), Buddy.canvasBottom, Buddy.canvasBottom],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -20)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
    }
}

/// Copies text on either platform (chat context menus).
enum PhonePasteboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
