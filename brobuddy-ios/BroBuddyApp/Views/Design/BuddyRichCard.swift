import SwiftUI

/// The existing HUD result cards, in porcelain frames.
enum BuddyRichCard {
    @MainActor
    static func card(for item: HUDFeedItem, screenClient: ScreenWebSocketClient, agentClient: AgentWebSocketClient,
                     settings: ServerConnectionSettings, onZoom: @escaping (URL, String) -> Void) -> AnyView? {
        guard let hud = item.hudPayload, !hud.isEmpty else { return nil }
        if let weather = WeatherPayload.decode(hud) {
            return framed(VStack(alignment: .leading, spacing: 10) {
                HUDWeatherCard(payload: weather)
                if let lat = weather.lat, let lon = weather.lon {
                    HUDMapCard(latitude: lat, longitude: lon, title: weather.city)
                }
            })
        }
        if let pics = PicturePayload.decode(hud) { return framed(HUDPictureStrip(payload: pics, onZoom: onZoom)) }
        if let video = YouTubePayload.decode(hud) { return framed(HUDYouTubeCard(payload: video)) }
        if let chart = ChartPayload.decode(hud) { return framed(HUDChartCard(payload: chart)) }
        if let site = WebsitePayload.decode(hud) { return framed(HUDWebsiteCard(payload: site)) }
        if let files = FilesPayload.decode(hud) { return framed(HUDFilesCard(payload: files)) }
        if let earth = EarthPayload.decode(hud) {
            let light = settings.isLightAppearance
            return framed(ZStack(alignment: .topTrailing) {
                HUDCesiumGlobe(payload: earth, light: light)
                    .id(HUDCesiumGlobe.routeId(payload: earth, light: light))
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HUDEarthCard(payload: earth).frame(maxWidth: 260).padding(10).allowsHitTesting(false)
            })
        }
        if let music = MusicPayload.decode(hud) { return framed(HUDMusicCard(payload: music)) }
        if hud.contains("\"type\":\"camera\"") {
            return framed(HUDCameraCard(screenClient: screenClient, agentClient: agentClient, settings: settings))
        }
        return nil
    }

    private static func framed<V: View>(_ view: V) -> AnyView {
        AnyView(view.padding(8).frame(maxWidth: 560, alignment: .leading).buddySurface(radius: 20))
    }
}
