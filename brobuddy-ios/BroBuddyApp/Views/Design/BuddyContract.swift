import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Shared contract for the BroBuddy desktop redesign.
// Owner of visuals: the shell/design agent may restyle everything inside these types,
// but must keep the type names and initialisers so feature screens keep compiling.
// Feature screens (Views/Features/*) are registered in FeatureCatalog below.

/// Brand palette, taken from the website (huy100408.github.io/jarvis-install).
/// The first block is fixed brand colour; the second block is semantic and follows
/// light ("sunlit porcelain sky") / dark ("twilight") appearance.
enum Buddy {
    static let sky = Color(red: 0xCB / 255, green: 0xE4 / 255, blue: 0xFF / 255)       // #CBE4FF
    static let mist = Color(red: 0xF4 / 255, green: 0xF9 / 255, blue: 0xFF / 255)      // #F4F9FF
    /// Brand primary (#1F85FF, Porcelain Sky); follows the theme the user picks in Settings.
    static var accent: Color { UserCustomizationStore.shared.themeAccent.primaryColor }
    /// The one fill colour behind white text (buttons, user bubbles, Approve): same hue, AA contrast.
    static var accentStrong: Color { UserCustomizationStore.shared.themeAccent.secondaryColor }
    static let beige = Color(red: 0xF1 / 255, green: 0xE2 / 255, blue: 0xC8 / 255)     // mascot beige
    static let porcelain = Color(red: 0xFA / 255, green: 0xFB / 255, blue: 0xFD / 255) // #FAFBFD
    static let navy = Color(red: 0x1B / 255, green: 0x2A / 255, blue: 0x4A / 255)      // headphones
    static let night = Color(red: 0x0B / 255, green: 0x12 / 255, blue: 0x21 / 255)     // #0B1221
    static let blush = Color(red: 0xF6 / 255, green: 0xA5 / 255, blue: 0xB0 / 255)
    static let radius: CGFloat = 18

    // MARK: Semantic (adaptive) tokens
    static let canvasTop = adaptive(0xDCEBFE, 0x18223D)
    static let canvasBottom = adaptive(0xF7FAFF, 0x0E1528)
    static let surface = adaptive(0xFFFFFF, 0x2A3760)
    static let surfaceSoft = adaptive(0xF1F6FE, 0x33416D)
    static let sidebar = adaptive(0xF8FBFF, 0x121A31, alpha: 0.9)
    static let ink = adaptive(0x0B1221, 0xF1F5FF)
    static let inkSoft = adaptive(0x47536C, 0xB9C5E0)
    /// Section labels and meta text: >= 4.5:1 on the canvas in both themes.
    static let inkFaint = adaptive(0x535F7B, 0xB4C0DC)
    /// Hints and helper lines on floating cards (blur over any wallpaper): a step stronger than inkFaint.
    static let inkHint = adaptive(0x47536C, 0xC8D4EA)
    static let line = adaptive(0xD6E2F4, 0x4A5C8C)
    static var accentSoft: Color { accent.opacity(0.14) }
    /// Accent-coloured small text: the AA shade by day; at twilight the deep shade is unreadable on navy,
    /// so it lifts toward white instead (tags like `bash`, eyebrows, counters).
    static var accentInk: Color {
        #if os(macOS)
        let day = NSColor(accentStrong), night = NSColor(accent).blended(withFraction: 0.5, of: .white) ?? NSColor(accent)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day })
        #else
        let day = UIColor(accentStrong), base = UIColor(accent)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        let night = UIColor(red: (r + 1) / 2, green: (g + 1) / 2, blue: (b + 1) / 2, alpha: a)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? night : day })
        #endif
    }
    static let mint = adaptive(0x1FA971, 0x5EDCA4)
    static let sun = adaptive(0xF59E0B, 0xFFC857)
    static let coral = adaptive(0xE5484D, 0xFF8A8F)
    static let lilac = adaptive(0x8B5CF6, 0xB79CFF)
    static let shadow = adaptive(0x1F4E9A, 0x000000, alpha: 0.13)
    /// Dim layer behind modals: a soft navy wash by day, deeper at twilight.
    static let scrim = adaptive(0x0F1F42, 0x02050C, alpha: 0.26, darkAlpha: 0.58)
    static let radiusLarge: CGFloat = 26

    // MARK: Type: rounded display + mono meta, like the website (Bricolage + JetBrains Mono)
    static func display(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func adaptive(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1, darkAlpha: CGFloat? = nil) -> Color {
        func rgb(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255)
        }
        let l = rgb(light), d = rgb(dark)
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? d : l
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: isDark ? (darkAlpha ?? alpha) : alpha)
        })
        #else
        return Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let c = isDark ? d : l
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: isDark ? (darkAlpha ?? alpha) : alpha)
        })
        #endif
    }
}

/// Rounded card used by every screen.
struct BuddyCard<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                HStack(spacing: 10) {
                    BuddyIconBadge(icon: icon ?? "circle.grid.2x2.fill", tint: Buddy.accent, size: 28)
                    Text(title)
                        .font(Buddy.display(16, .bold))
                        .foregroundStyle(Buddy.ink)
                }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .buddySurface()
    }
}

/// Mascot pose shown on a screen (maps onto the brand pose PNGs in Resources/Companion).
enum BuddyPose: String, CaseIterable {
    case normal, typing, working, success, sleeping, coffee, tired, sad, angry

    #if os(macOS)
    /// The matching desktop-companion pose (same names; the companion window keeps its PNG art).
    var companionPose: CompanionPose { CompanionPose(rawValue: rawValue) ?? .normal }
    #endif
}

extension Image {
    /// `Image(nsImage:)` on the Mac, `Image(uiImage:)` on the iPhone.
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// Stills of the owner's 3D BroBuddy (BroBuddy.glb), rendered offline by
/// scripts/generate_brobuddy_icons.py into Resources/Buddy3D: 256 px head-and-shoulders avatars,
/// 640 px full-body heroes, the app-icon tile and the menu-bar template glyph.
enum BuddyArt {
    private static var cache: [String: PlatformImage] = [:]

    static func image(_ name: String) -> PlatformImage? {
        if let hit = cache[name] { return hit }
        // Shipped app: Contents/Resources/Buddy3D. SwiftPM builds and tests: the resource bundle (flattened).
        // The iPhone app (xcodegen) has the stills flat in its bundle and no Bundle.module.
        var found = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Buddy3D")
            ?? Bundle.main.url(forResource: name, withExtension: "png")
        #if SWIFT_PACKAGE
        found = found ?? Bundle.module.url(forResource: name, withExtension: "png")
        #endif
        guard let url = found, let image = PlatformImage(contentsOfFile: url.path) else { return nil }
        cache[name] = image
        return image
    }

    #if os(macOS)
    /// 18 pt template glyph (head + headphones), @1x and @2x.
    static var menuBarGlyph: NSImage? {
        guard let one = image("menubar-glyph"), let two = image("menubar-glyph@2x") else { return nil }
        let glyph = NSImage(size: NSSize(width: 18, height: 18))
        (one.representations + two.representations).forEach { rep in
            rep.size = glyph.size
            glyph.addRepresentation(rep)
        }
        glyph.isTemplate = true
        return glyph
    }
    #endif
}

extension View {
    /// Trims the hero stills' transparent headroom (kept for the lightbulb) and floor below the shadow,
    /// so layouts space the character, not the canvas.
    func buddyHeroInsets(_ size: CGFloat = BuddyMascot.heroSize) -> some View {
        padding(.top, -size * 0.14).padding(.bottom, -size * 0.08)
    }
}

/// The app icon tile (sidebar brand, sign-in, About).
struct BuddyLogo: View {
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let image = BuddyArt.image("buddy-logo") {
                Image(platformImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).fill(Buddy.accent)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: Buddy.shadow, radius: size * 0.08, y: size * 0.04)
        .accessibilityLabel("BroBuddy")
    }
}

/// The BroBuddy mascot: pre-rendered stills of the real 3D character. Heroes (>= 96 pt) show the
/// full body with the pose's props and breathe gently; smaller sizes and `portrait` show a
/// head-and-shoulders avatar clipped to a circle. Reduce Motion keeps it still.
struct BuddyMascot: View {
    /// One hero size for Home, the chat rail and startup, so he is the same character everywhere.
    static let heroSize: CGFloat = 330

    var pose: BuddyPose = .normal
    var size: CGFloat = 96
    /// 0…1 voice level; gives the breathing a little extra bounce while talking.
    var level: Double = 0
    /// Listening: the head-tilt listening still.
    var listening: Bool = false
    var followsCursor: Bool = false
    /// nil = animate heroes.
    var animated: Bool? = nil
    /// Head-and-shoulders avatar (logo, chat avatars, profile pictures).
    var portrait: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var visibility = AppVisibility.shared
    @State private var squash: CGFloat = 1

    private var hero: Bool { !portrait && size >= 96 }
    private var moving: Bool { (animated ?? hero) && hero && !reduceMotion }
    private var art: String {
        let still = listening && pose == .normal ? "listening" : pose.rawValue
        return "buddy-\(still)" + (hero ? "-hero" : "")
    }

    var body: some View {
        ZStack {
            // A faint sky halo behind heroes: keeps his white half off the porcelain canvas by day and
            // lifts the navy headphones off the twilight canvas at night.
            if hero {
                let glow = scheme == .dark ? Buddy.sky.opacity(0.22) : Buddy.accent.opacity(0.13)
                RadialGradient(colors: [glow, glow.opacity(0)], center: UnitPoint(x: 0.5, y: 0.5),
                               startRadius: 0, endRadius: size * 0.4)
            }
            still.id(art).transition(.opacity)
        }
        .scaleEffect(x: 2 - squash, y: squash, anchor: UnitPoint(x: 0.5, y: hero ? 0.87 : 1))
        .animation(moving ? .easeInOut(duration: 0.25) : nil, value: art)
        .onChange(of: pose) { _ in
            guard moving else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { squash = 0.92 }
            DispatchQueue.main.async { withAnimation(.spring(response: 0.42, dampingFraction: 0.5)) { squash = 1 } }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("BroBuddy")
        .accessibilityValue(pose.rawValue)
    }

    @ViewBuilder private var still: some View {
        let image = BuddyArt.image(art).map { Image(platformImage: $0).resizable().interpolation(.high) }
        if !hero {
            // Own tile so avatars sit right in both themes (a bare head read as a bright disc at twilight).
            let dark = scheme == .dark
            (image ?? Image(systemName: "face.smiling"))
                .aspectRatio(contentMode: .fit)
                .background(LinearGradient(colors: dark ? [Color(red: 0.19, green: 0.26, blue: 0.45), Color(red: 0.12, green: 0.17, blue: 0.32)]
                                                         : [Color(red: 0.91, green: 0.95, blue: 1.0), Buddy.sky],
                                           startPoint: .top, endPoint: .bottom))
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(dark ? Color.white.opacity(0.14) : Color.white.opacity(0.85), lineWidth: max(1, size * 0.025)))
        } else if moving {
            // Breathing around the feet (87% down every hero still); no bob, the ground shadow stays put.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !visibility.isLive)) { timeline in
                let breath = sin(timeline.date.timeIntervalSinceReferenceDate * 2 * .pi / 3.6)
                image?
                    .aspectRatio(contentMode: .fit)
                    .scaleEffect(x: 1 - 0.006 * breath, y: 1 + 0.012 * breath + 0.025 * min(1, level),
                                 anchor: UnitPoint(x: 0.5, y: 0.87))
            }
        } else {
            image?.aspectRatio(contentMode: .fit)
        }
    }
}

#if os(macOS)
/// Destinations the sidebar shows besides Home/chat. The features agent fills in `view`.
enum FeatureDestination: String, CaseIterable, Identifiable {
    case findIt, macros, packs, knowledge, shield, today

    var id: String { rawValue }

    var title: String {
        switch self {
        case .findIt: return "Find it"
        case .macros: return "Macros"
        case .packs: return "Packs"
        case .knowledge: return "Knowledge"
        case .shield: return "Shield"
        case .today: return "Today"
        }
    }

    var titleVI: String {
        switch self {
        case .findIt: return "Tìm giúp"
        case .macros: return "Macro"
        case .packs: return "Gói .buddy"
        case .knowledge: return "Kiến thức"
        case .shield: return "Lá chắn"
        case .today: return "Hôm nay"
        }
    }

    var icon: String {
        switch self {
        case .findIt: return "scope"
        case .macros: return "record.circle"
        case .packs: return "shippingbox"
        case .knowledge: return "point.3.connected.trianglepath.dotted"
        case .shield: return "checkmark.shield"
        case .today: return "sun.max"
        }
    }

    /// Sidebar badge tint: the brand accent, so the list stays calm instead of rainbow.
    var tint: Color { Buddy.accent }

    @MainActor @ViewBuilder
    func view(session: DesktopSessionServices) -> some View {
        FeatureScreens.view(for: self, session: session)
    }
}
#endif
