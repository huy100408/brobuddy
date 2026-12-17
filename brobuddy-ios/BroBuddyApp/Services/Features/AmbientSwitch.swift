#if os(macOS)
enum AmbientSwitch: CaseIterable {
    case enabled, screenshot, downloads, terminal

    func value(in settings: AmbientSettings) -> Bool {
        switch self {
        case .enabled: return settings.enabled
        case .screenshot: return settings.screenshot
        case .downloads: return settings.downloads
        case .terminal: return settings.terminal
        }
    }

    func update(_ enabled: Bool) -> AmbientUpdate {
        switch self {
        case .enabled: return AmbientUpdate(enabled: enabled)
        case .screenshot: return AmbientUpdate(screenshot: enabled)
        case .downloads: return AmbientUpdate(downloads: enabled)
        case .terminal: return AmbientUpdate(terminal: enabled)
        }
    }
}
#endif
