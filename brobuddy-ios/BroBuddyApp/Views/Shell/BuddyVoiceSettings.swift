#if os(macOS)
import SwiftUI

/// Voice: talk to BroBuddy hands-on (hold to talk) or hands-free.
struct BuddyVoiceView: View {
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    @ObservedObject var language: LanguageManager
    @Binding var settings: ServerConnectionSettings

    @State private var pttDownAt: Date?
    private var vi: Bool { language.isVietnamese }

    private var mood: BuddyMood {
        BuddyMood.resolve(connected: agentClient.isConnected, recording: speechRecognizer.isRecording,
                          playing: audioPlayer.isPlaying, state: agentClient.executionState,
                          approvalPending: agentClient.activeApprovalModal != nil, celebrating: false,
                          lastTurnFailed: false, hour: 12)
    }

    private var lastHeard: String {
        SpeechMarkup.strip(agentClient.feedItems.last(where: { $0.kind == .userCommand })?.detail ?? "")
    }

    private var lastSaid: String {
        if !audioPlayer.currentSpokenText.isEmpty { return SpeechMarkup.strip(audioPlayer.currentSpokenText) }
        return SpeechMarkup.strip(agentClient.feedItems.last(where: { $0.kind == .brobuddyVoice })?.detail ?? "")
    }

    var body: some View {
        BuddyPage(title: vi ? "Giọng nói" : "Voice",
                  subtitle: vi ? "Giữ nút micro để nói, hoặc bật rảnh tay. BroBuddy nói được tiếng Việt và tiếng Anh."
                               : "Hold the mic to talk, or go hands-free. BroBuddy speaks English and Vietnamese.",
                  pose: nil) {
            VStack(spacing: 18) {
                Spacer(minLength: 0)
                if !lastSaid.isEmpty || !lastHeard.isEmpty {
                    BuddySpeechBubble(tail: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            if !lastHeard.isEmpty {
                                Text((vi ? "Bạn: " : "You: ") + lastHeard).font(Buddy.text(13, .medium)).foregroundStyle(Buddy.inkSoft).lineLimit(2)
                            }
                            if !lastSaid.isEmpty {
                                Text(lastSaid).font(Buddy.text(16, .semibold)).foregroundStyle(Buddy.ink).lineLimit(4)
                            }
                        }
                        .frame(maxWidth: 460, alignment: .leading)
                    }
                } else {
                    BuddySpeechBubble(tail: .bottom) {
                        Text(mood.caption(vi: vi)).font(Buddy.text(16, .semibold)).foregroundStyle(Buddy.ink)
                    }
                }
                ZStack {
                    LevelRings(meter: speechRecognizer.isRecording ? speechRecognizer.levelMeter : audioPlayer.levelMeter)
                        .frame(width: 360, height: 360)
                    BuddyLevelMascot(speech: speechRecognizer.levelMeter, voice: audioPlayer.levelMeter,
                                     pose: mood.pose, size: 260, listening: mood == .listening, followsCursor: true)
                }
                .frame(height: 300)
                HStack(spacing: 22) {
                    pill(on: speechRecognizer.isHandsFreeMode || settings.handsFreeVoiceEnabled,
                         icon: "ear.fill", title: vi ? "Rảnh tay" : "Hands-free", tint: Buddy.mint) {
                        settings.handsFreeVoiceEnabled.toggle()
                        speechRecognizer.setHandsFree(settings.handsFreeVoiceEnabled)
                        KeychainHelper.saveConnectionSettings(settings)
                    }
                    micButton
                    pill(on: settings.autoPlayTTS, icon: "speaker.wave.2.fill", title: vi ? "Đọc trả lời" : "Speak replies", tint: Buddy.accentStrong) {
                        settings.autoPlayTTS.toggle()
                        KeychainHelper.saveConnectionSettings(settings)
                    }
                }
                Text(speechRecognizer.errorMessage ?? (speechRecognizer.isRecording ? (vi ? "Thả ra để gửi" : "Release to send") : (vi ? "Giữ để nói" : "Hold to talk")))
                    .font(Buddy.text(13, .medium))
                    .foregroundStyle(speechRecognizer.errorMessage == nil ? Buddy.inkSoft : Buddy.coral)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if speechRecognizer.refreshPermissionStatus() && settings.handsFreeVoiceEnabled {
                speechRecognizer.setHandsFree(true)
            }
        }
    }

    private func pill(on: Bool, icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 13, weight: .bold))
                Text(title).font(Buddy.text(13, .semibold))
            }
            .foregroundStyle(on ? .white : Buddy.inkSoft)
            .frame(width: 156, height: 40)
            .background(Capsule().fill(on ? tint : Buddy.surface))
            .overlay(Capsule().strokeBorder(on ? .clear : Buddy.line, lineWidth: 1))
        }
        .buttonStyle(BuddyPressStyle())
        .accessibilityValue(on ? "On" : "Off")
    }

    private var micButton: some View {
        let recording = speechRecognizer.isRecording
        return Image(systemName: recording ? "mic.fill" : "mic")
            .font(.system(size: 30, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 88, height: 88)
            .background(Circle().fill(recording ? Buddy.coral : Buddy.accent)
                .shadow(color: (recording ? Buddy.coral : Buddy.accent).opacity(0.45), radius: 18, y: 6))
            .scaleEffect(pttDownAt == nil ? 1 : 0.92)
            .animation(.spring(response: 0.22, dampingFraction: 0.55), value: pttDownAt == nil)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if pttDownAt == nil {
                            pttDownAt = Date()
                            speechRecognizer.startPushToTalk()
                        }
                    }
                    .onEnded { _ in
                        pttDownAt = nil
                        Task {
                            if let cmd = await speechRecognizer.finishPushToTalk(),
                               !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                agentClient.appLanguage = language.appLanguage
                                agentClient.sendCommand(cmd)
                            }
                        }
                    }
            )
            .accessibilityLabel(vi ? "Giữ để nói" : "Hold to talk")
            .accessibilityAddTraits(.isButton)
    }
}

/// Soft rings that swell with the voice level.
private struct LevelRings: View {
    @ObservedObject var meter: LevelMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = reduceMotion ? 0 : meter.level
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Buddy.accent.opacity(0.07 - Double(i) * 0.015))
                    .scaleEffect(0.62 + CGFloat(i) * 0.17 + CGFloat(level) * 0.18)
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .allowsHitTesting(false)
    }
}

/// Settings wrapped in the new look, plus the old Telemetry page folded in as "System info".
struct BuddySettingsPage: View {
    @Binding var settings: ServerConnectionSettings
    let screenClient: ScreenWebSocketClient
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    @ObservedObject var language: LanguageManager
    var reconnect: () -> Void
    var onNavigate: (BuddyRoute) -> Void
    @State private var showSystem = false
    @ObservedObject private var custom = UserCustomizationStore.shared

    private var vi: Bool { language.isVietnamese }

    var body: some View {
        // The header wears the avatar picked under General > Avatar.
        BuddyPage(title: vi ? "Cài đặt" : "Settings",
                  subtitle: vi ? "Mô hình AI, giọng nói, giao diện và kết nối." : "AI model, voice, look and connections.",
                  pose: UserCustomizationStore.mascotPose(for: custom.avatarSymbol)) {
            SettingsView(
                settings: $settings,
                screenClient: screenClient,
                agentClient: agentClient,
                audioPlayer: audioPlayer,
                language: language,
                onSaveAndReconnect: reconnect,
                onClose: nil,
                onOpenMacScreen: { onNavigate(.screen) },
                onOpenComms: { onNavigate(.voice) },
                onOpenTelemetry: { showSystem = true },
                onOpenKnowledge: { onNavigate(.feature(.knowledge)) }
            )
            // Scroll to the window's bottom edge: the page's bottom padding left a flat band that cut cards off.
            .padding(.bottom, -22)
        }
        .sheet(isPresented: $showSystem) {
            VStack(spacing: 0) {
                BuddySystemInfo(screenClient: screenClient, agentClient: agentClient, audioPlayer: audioPlayer,
                                speechRecognizer: speechRecognizer, language: language, reconnect: reconnect)
                HStack { Spacer(); BuddyButton(title: vi ? "Xong" : "Done", style: .secondary) { showSystem = false } }
                    .padding([.horizontal, .bottom], 18)
            }
            .background(Buddy.surface)
        }
    }
}

/// What the old Telemetry tab showed, as a compact card.
struct BuddySystemInfo: View {
    let screenClient: ScreenWebSocketClient
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    @ObservedObject var language: LanguageManager
    var reconnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                BuddyMascot(pose: .working, size: 40, animated: false, portrait: true)
                Text(language.isVietnamese ? "Về máy Mac này" : "About this Mac").font(Buddy.display(16, .bold))
            }
            row("Agent uplink", agentClient.isConnected ? "Connected" : "Offline")
            ObserveScreen(client: screenClient) { screen in
                VStack(alignment: .leading, spacing: 10) {
                    row("Screen stream", screen.isConnected ? "Connected" : "Offline")
                    row("Frame rate", String(format: "%.1f fps", screen.measuredFPS))
                    row("Round-trip latency", "\(screen.latencyMs) ms")
                    row("Remote display", "\(Int(screen.remoteScreenSize.width)) × \(Int(screen.remoteScreenSize.height))")
                    if let error = screen.lastError {
                        Text(error).font(Buddy.mono(11)).foregroundStyle(Buddy.coral).textSelection(.enabled)
                    }
                }
            }
            row("Agent state", agentClient.executionState.rawValue.capitalized)
            row("Microphone", speechRecognizer.isRecording ? "Recording" : "Idle")
            row("Playback", audioPlayer.isPlaying ? "Speaking" : "Quiet")
            row("Recognition locale", language.appLanguage == "vi" ? "Vietnamese (vi-VN)" : "English (en-US)")
            if let error = agentClient.lastError {
                Text(error).font(Buddy.mono(11)).foregroundStyle(Buddy.coral).textSelection(.enabled)
            }
            BuddyButton(title: "Reconnect channels", icon: "arrow.clockwise", action: reconnect)
                .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 340)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft)
            Spacer()
            Text(value).font(Buddy.mono(12, .semibold)).foregroundStyle(Buddy.ink)
        }
    }
}
#endif
