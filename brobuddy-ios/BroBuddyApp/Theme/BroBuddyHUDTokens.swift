import SwiftUI

/// Pixel tokens from the BroBuddy HUD spec (BroBuddy.dc.html).
enum BroBuddyHUD {
    static let void = Color(red: 2 / 255, green: 5 / 255, blue: 10 / 255)
    static let cyan = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
    static let ice = Color(red: 186 / 255, green: 230 / 255, blue: 253 / 255)
    static let frost = Color(red: 224 / 255, green: 242 / 255, blue: 254 / 255)
    static let label = Color(red: 156 / 255, green: 199 / 255, blue: 255 / 255)
    static let muted = Color(red: 127 / 255, green: 178 / 255, blue: 245 / 255)
    static let electric = Color(red: 30 / 255, green: 107 / 255, blue: 255 / 255)
    static let blue = Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255)
    static let road = Color(red: 29 / 255, green: 78 / 255, blue: 216 / 255)
    static let shield = Color(red: 11 / 255, green: 42 / 255, blue: 107 / 255)
    static let land = Color(red: 5 / 255, green: 19 / 255, blue: 36 / 255)
    static let landStroke = Color(red: 13 / 255, green: 49 / 255, blue: 88 / 255)
    static let core = Color(red: 3 / 255, green: 9 / 255, blue: 20 / 255)
    static let poi = Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255)
    static let text = Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255)
    static let white = Color.white
    static let grid = Color(red: 29 / 255, green: 120 / 255, blue: 255 / 255).opacity(0.05)
    static let reticle = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.55)

    static let canvasW: CGFloat = 1280
    static let canvasH: CGFloat = 800
    static let orbSize: CGFloat = 480
    static let gridStep: CGFloat = 48

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func mark(_ size: CGFloat) -> Font {
        .system(size: size, weight: .medium, design: .default)
    }
}

enum OrbVoiceState: String {
    case idle
    case listening
    case thinking
    case speaking
    case offline
}

enum HUDTab: Int, CaseIterable, Hashable {
    case tactical = 0
    case telemetry
    case macControl
    case comms

    var code: String {
        switch self {
        case .tactical: return "[01]"
        case .telemetry: return "[02]"
        case .macControl: return "[03]"
        case .comms: return "[04]"
        }
    }

    var title: String {
        switch self {
        case .tactical: return "TACTICAL"
        case .telemetry: return "TELEMETRY"
        case .macControl: return "MAC CONTROL"
        case .comms: return "COMMS & LINK"
        }
    }
}
