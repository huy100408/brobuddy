import SwiftUI

// MARK: - Result cards (weather, picture, chart, website, files, camera…) in the HUD feed

extension HUDShellView {
    @ViewBuilder
    func resultCards(compact: Bool) -> some View {
        if !settings.showTerminalInHUD { EmptyView() } else {
        let source: ArraySlice<HUDFeedItem> = {
            if settings.hideChatOnNewCommand,
               let idx = agentClient.feedItems.lastIndex(where: { $0.kind == .userCommand }) {
                return agentClient.feedItems[idx...]
            }
            return agentClient.feedItems.suffix(6)
        }()
        let cards = source.filter {
            $0.kind == .toolCall || $0.kind == .toolResult
                || $0.kind == .terminalOutput || $0.kind == .agentThought
        }
        ForEach(Array(cards.enumerated()), id: \.element.id) { index, item in
            cardBody(item, compact: compact)
                .modifier(HUDCardEntrance(index: index))
        }
        }
    }

    @ViewBuilder
    func cardBody(_ item: HUDFeedItem, compact: Bool) -> some View {
            if let hud = item.hudPayload, !hud.isEmpty,
               let weather = WeatherPayload.decode(hud) {
                VStack(alignment: .leading, spacing: 10) {
                    HUDWeatherCard(payload: weather)
                    if let lat = weather.lat, let lon = weather.lon {
                        HUDMapCard(latitude: lat, longitude: lon, title: weather.city)
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let hud = item.hudPayload, !hud.isEmpty,
                      let pics = PicturePayload.decode(hud) {
                HUDPictureStrip(payload: pics) { url, title in
                    zoomedPic = (url, title)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let hud = item.hudPayload, !hud.isEmpty,
                      let yt = YouTubePayload.decode(hud) {
                HUDYouTubeCard(payload: yt)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let hud = item.hudPayload, !hud.isEmpty,
                      let chart = ChartPayload.decode(hud) {
                HUDChartCard(payload: chart)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let hud = item.hudPayload, !hud.isEmpty,
                      let site = WebsitePayload.decode(hud) {
                HUDWebsiteCard(payload: site)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let hud = item.hudPayload, !hud.isEmpty,
                      let files = FilesPayload.decode(hud) {
                HUDFilesCard(payload: files)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let hud = item.hudPayload, !hud.isEmpty,
                      EarthPayload.decode(hud) != nil {
                EmptyView()
            } else if let hud = item.hudPayload, hud.contains("\"type\":\"camera\"") {
                HUDCameraCard(
                    screenClient: screenClient,
                    agentClient: agentClient,
                    settings: settings
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if item.kind == .terminalOutput || item.kind == .agentThought,
                      item.hudPayload == nil, item.detail.count > 400 {
                Text(item.detail)
                    .font(.system(size: compact ? 11 : 12, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(6)
                    .padding(14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 8, y: 2)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text(item.detail)
                        .font(.system(size: compact ? 11 : 12, design: .default))
                        .foregroundColor(.primary)
                        .lineLimit(6)
                        .lineSpacing(4)
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.10), radius: 8, y: 2)
            }
    }
}
