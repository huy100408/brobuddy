import SwiftUI

// MARK: - Settings / screen / voice / telemetry overlay, zoom overlay

extension HUDShellView {
    var settingsButton: some View {
        Button {
            sheet = .settings
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(BroBuddyHUD.cyan)
                .frame(width: 44, height: 44)
                .background(BroBuddyHUD.void.opacity(0.65))
                .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel("Settings")
    }

    @ViewBuilder
    var sheetOverlay: some View {
        if sheet != .none {
            ZStack {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture { sheet = .none }
                Group {
                    switch sheet {
                    case .settings:
                        SettingsView(
                            settings: $settings,
                            screenClient: screenClient,
                            agentClient: agentClient,
                            audioPlayer: audioPlayer,
                            language: language,
                            onSaveAndReconnect: {
                                onSaveAndReconnect()
                                sheet = .none
                            },
                            onClose: { sheet = .none },
                            onOpenMacScreen: { sheet = .screen },
                            onOpenComms: { sheet = .comms },
                            onOpenTelemetry: { sheet = .telemetry },
                            onOpenKnowledge: { sheet = .knowledge }
                        )
                    case .screen:
                        panelChrome("Mac Screen") {
                            LiveScreenView(
                                screenClient: screenClient,
                                agentClient: agentClient,
                                settings: settings
                            )
                        }
                    case .comms:
                        panelChrome("Voice") {
                            VStack(spacing: 24) {
                                Spacer()
                                FibonacciOrbView(
                                    state: orbState,
                                    levels: [audioPlayer.levelMeter, speechRecognizer.levelMeter],
                                    size: 280,
                                    voice: true
                                )
                                Spacer()
                                pttMic
                                    .padding(.bottom, 28)
                            }
                        }
                    case .telemetry:
                        panelChrome("Telemetry") { telemetryDeck }
                    case .knowledge:
                        panelChrome(language.isVietnamese ? "Tri thức" : "Knowledge") {
                            KnowledgeConstellationView(settings: settings, vi: language.isVietnamese)
                        }
                    case .none:
                        EmptyView()
                    }
                }
                .frame(maxWidth: 720, maxHeight: 720)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.25), radius: 20, y: 8)
                .padding(20)
            }
            .zIndex(80)
        }
    }

    func panelChrome<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                Spacer()
                Button {
                    sheet = .none
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            Divider()
            content()
        }
    }

    func zoomOverlay(_ z: (url: URL, title: String)) -> some View {
        ZStack {
            Color.black.opacity(0.88)
                .ignoresSafeArea()
                .onTapGesture { zoomedPic = nil }
            HUDZoomImage(url: z.url)
                .padding(48)
                .allowsHitTesting(false)
            VStack {
                HStack {
                    Text(z.title.uppercased())
                        .font(BroBuddyHUD.mono(11))
                        .tracking(2)
                        .foregroundColor(BroBuddyHUD.cyan)
                        .lineLimit(1)
                    Spacer()
                    Button("CLOSE") { zoomedPic = nil }
                        .font(BroBuddyHUD.mono(12))
                        .foregroundColor(BroBuddyHUD.void)
                        .frame(height: 44)
                        .padding(.horizontal, 16)
                        .background(BroBuddyHUD.cyan)
                        .buttonStyle(.plain)
                }
                .padding(20)
                Spacer()
            }
        }
        .zIndex(90)
    }

    var telemetryDeck: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("UPLINK  \(agentClient.isConnected ? "ACTIVE" : "DOWN")")
                .font(BroBuddyHUD.mono(12))
                .foregroundColor(BroBuddyHUD.text)
            ObserveScreen(client: screenClient) { screen in
                VStack(alignment: .leading, spacing: 14) {
                    Text("SCREEN  \(String(format: "%.1f", screen.measuredFPS)) FPS  ·  \(screen.latencyMs) MS")
                        .font(BroBuddyHUD.mono(12))
                        .foregroundColor(BroBuddyHUD.text)
                    Text("DISPLAY  \(Int(screen.remoteScreenSize.width))×\(Int(screen.remoteScreenSize.height))")
                        .font(BroBuddyHUD.mono(12))
                        .foregroundColor(BroBuddyHUD.text)
                }
            }
            Text("VOICE    \(audioPlayer.isPlaying ? "PLAYING" : "IDLE")")
                .font(BroBuddyHUD.mono(12))
                .foregroundColor(BroBuddyHUD.text)
            Text("STATE    \(agentClient.executionState.rawValue.uppercased())")
                .font(BroBuddyHUD.mono(12))
                .foregroundColor(BroBuddyHUD.text)
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var blinkOpacity: Double {
        let t = Date().timeIntervalSinceReferenceDate
        return 0.25 + 0.75 * abs(sin(t * .pi / 0.6))
    }
}
