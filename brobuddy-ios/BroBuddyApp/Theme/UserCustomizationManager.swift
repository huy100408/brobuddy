import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Theme Accents

public enum BroBuddyThemeAccent: String, CaseIterable, Identifiable {
    case cyan = "cyan"
    case titanium = "titanium"
    case crimson = "crimson"
    case obsidian = "obsidian"
    case emerald = "emerald"

    public var id: String { rawValue }

    // BroBuddy theme names on the Mac and the iPhone: the stored raw values stay the same, so a saved choice
    // carries over (cyan → Porcelain Sky, titanium → Twilight, crimson → Peach,
    // obsidian → Lavender, emerald → Mint).
    public static var desktopOrder: [BroBuddyThemeAccent] { [.cyan, .titanium, .emerald, .crimson, .obsidian] }

    public var displayName: String {
        switch self {
        case .cyan: return "Porcelain Sky"
        case .titanium: return "Twilight"
        case .crimson: return "Peach"
        case .obsidian: return "Lavender"
        case .emerald: return "Mint"
        }
    }

    public var icon: String {
        switch self {
        case .cyan: return "cloud.sun.fill"
        case .titanium: return "moon.fill"
        case .crimson: return "sun.horizon.fill"
        case .obsidian: return "camera.macro"
        case .emerald: return "leaf.fill"
        }
    }

    /// Tint for icons, rings and highlights.
    public var primaryColor: Color {
        switch self {
        case .cyan: return Self.rgb(0x1F85FF)
        case .titanium: return Self.rgb(0x4C5FD5)
        case .crimson: return Self.rgb(0xF2784B)
        case .obsidian: return Self.rgb(0x8B6CF6)
        case .emerald: return Self.rgb(0x13A97B)
        }
    }

    /// Fill behind white text: the same hue, deep enough for WCAG AA (>= 4.5:1).
    public var secondaryColor: Color {
        switch self {
        case .cyan: return Self.rgb(0x1673E6)
        case .titanium: return Self.rgb(0x4C5FD5)
        case .crimson: return Self.rgb(0xBF4E1C)
        case .obsidian: return Self.rgb(0x7A55EE)
        case .emerald: return Self.rgb(0x0B7C59)
        }
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

// MARK: - User Customization Store

public final class UserCustomizationStore: ObservableObject {
    public static let shared = UserCustomizationStore()

    @Published public var themeAccent: BroBuddyThemeAccent {
        didSet {
            UserDefaults.standard.set(themeAccent.rawValue, forKey: "jarvis.theme.accent")
        }
    }

    @Published public var avatarSymbol: String {
        didSet {
            UserDefaults.standard.set(avatarSymbol, forKey: "jarvis.avatar.symbol")
        }
    }

    @Published public var customAvatarBase64: String? {
        didSet {
            UserDefaults.standard.set(customAvatarBase64, forKey: "jarvis.avatar.customBase64")
        }
    }

    public static let presetSymbols: [String] = [
        "person.crop.circle.fill",
        "brain.head.profile",
        "bolt.circle.fill",
        "atom",
        "star.circle.fill",
        "crown.fill",
        "shield.fill",
        "flame.fill",
        "globe.americas.fill"
    ]

    /// Avatar presets: BroBuddy poses, stored as "buddy.<pose>".
    /// The six most different faces: smile, laugh, glasses, asleep, scowl, tear. (Saved "buddy.coffee" etc. still map.)
    public static let mascotPresets = ["buddy.normal", "buddy.success", "buddy.working", "buddy.sleeping", "buddy.angry", "buddy.sad"]

    static func mascotPose(for symbol: String) -> BuddyPose {
        guard symbol.hasPrefix("buddy.") else { return .normal }
        return BuddyPose(rawValue: String(symbol.dropFirst(6))) ?? .normal
    }

    private init() {
        let savedAccent = UserDefaults.standard.string(forKey: "jarvis.theme.accent") ?? "cyan"
        self.themeAccent = BroBuddyThemeAccent(rawValue: savedAccent) ?? .cyan

        let savedSymbol = UserDefaults.standard.string(forKey: "jarvis.avatar.symbol") ?? "person.crop.circle.fill"
        self.avatarSymbol = savedSymbol

        self.customAvatarBase64 = UserDefaults.standard.string(forKey: "jarvis.avatar.customBase64")
    }

    public func setCustomAvatar(from data: Data) {
        let base64 = data.base64EncodedString()
        self.customAvatarBase64 = base64
    }

    public func removeCustomAvatar() {
        self.customAvatarBase64 = nil
    }
}

// MARK: - Universal User Avatar View

public struct BroBuddyUserAvatarView: View {
    @ObservedObject private var store = UserCustomizationStore.shared
    public var size: CGFloat

    public init(size: CGFloat = 34) {
        self.size = size
    }

    public var body: some View {
        Group {
            if let b64 = store.customAvatarBase64,
               let data = Data(base64Encoded: b64),
               let image = platformImage(from: data) {
                #if os(macOS)
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                #else
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                #endif
            } else {
                // BroBuddy pose avatars; an older SF Symbol choice shows the waving buddy.
                ZStack {
                    Circle().fill(Buddy.accentSoft)
                    BuddyMascot(pose: UserCustomizationStore.mascotPose(for: store.avatarSymbol), size: size * 0.96,
                                animated: false, portrait: true)
                }
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Buddy.line, lineWidth: 1))
            }
        }
        .frame(width: size, height: size)
    }

    #if os(macOS)
    private func platformImage(from data: Data) -> NSImage? {
        NSImage(data: data)
    }
    #else
    private func platformImage(from data: Data) -> UIImage? {
        UIImage(data: data)
    }
    #endif
}
