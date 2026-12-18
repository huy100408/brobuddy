#if os(macOS)
import SwiftUI
import AppKit

/// Where the BroBuddy window is pointing.
enum BuddyRoute: Hashable {
    case home, screen, voice, feature(FeatureDestination), settings
}

/// macOS app shell: cute sidebar + destination. Replaces the JARVIS HUD workspace on the Mac
/// (the iPhone keeps `WorkspaceView`). Every action is wired to the same services as before.
/// Fully local: no account, sign-in, plan or admin destinations.
struct BuddyShellView: View {
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    /// Plain reference: stats are read via `ObserveScreen`, so frame ticks never re-run this view.
    let screenClient: ScreenWebSocketClient
    @ObservedObject var language: LanguageManager
    @Binding var settings: ServerConnectionSettings
    var reconnect: () -> Void
    /// Snapshot rendering only (`--render-snapshots`).
    var previewItems: [HUDFeedItem]? = nil
    var previewMood: BuddyMood? = nil

    @State var route: BuddyRoute = Self.startRoute
    @State private var hoveredThread: String?
    /// The theme accent is read through `Buddy.accent`; re-keying the content repaints it everywhere.
    @ObservedObject private var customization = UserCustomizationStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var startRoute: BuddyRoute { .home }

    private var vi: Bool { language.isVietnamese }

    var body: some View {
        HStack(spacing: 0) {
            BuddySidebar(shell: self, hoveredThread: $hoveredThread)
                .frame(width: 252)
            ZStack {
                destination
                    .id(route)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.99)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .id(customization.themeAccent)
        .tint(Buddy.accent)
        .background(BuddySkyBackground())
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: route)
        .background {
            // ⌘N works from every destination.
            Button("New chat") { newChat() }.keyboardShortcut("n", modifiers: .command).hidden()
        }
        .onAppear {
            agentClient.loadChatThreads()
            syncLanguage()
        }
        .onReceive(DesktopSessionServices.shared.companion.$settingsRequested) { requested in
            guard requested else { return }
            navigate(.settings)
            DispatchQueue.main.async { DesktopSessionServices.shared.companion.settingsRequested = false }
        }
        .onChange(of: language.appLanguage) { _ in syncLanguage() }
    }

    // MARK: Destinations

    @ViewBuilder private var destination: some View {
        switch route {
        case .home:
            BuddyHomeView(agentClient: agentClient, audioPlayer: audioPlayer, speechRecognizer: speechRecognizer,
                          language: language, settings: $settings, screenClient: screenClient,
                          onNavigate: navigate, onNewChat: newChat, previewItems: previewItems, previewMood: previewMood)
        case .screen:
            BuddyPage(title: vi ? "Màn hình" : "Screen",
                      subtitle: vi ? "Xem và điều khiển màn hình Mac của bạn. Mọi thao tác nhạy cảm vẫn cần bạn đồng ý."
                                   : "Watch and steer your Mac's screen. Anything sensitive still waits for your OK.",
                      pose: .working) {
                LiveScreenView(screenClient: screenClient, agentClient: agentClient, settings: settings)
                    .clipShape(RoundedRectangle(cornerRadius: Buddy.radiusLarge, style: .continuous))
                    .buddySurface(radius: Buddy.radiusLarge)
            }
        case .voice:
            BuddyVoiceView(agentClient: agentClient, audioPlayer: audioPlayer, speechRecognizer: speechRecognizer,
                           language: language, settings: $settings)
        case .feature(let feature):
            feature.view(session: DesktopSessionServices.shared)
        case .settings:
            BuddySettingsPage(settings: $settings, screenClient: screenClient, agentClient: agentClient,
                              audioPlayer: audioPlayer, speechRecognizer: speechRecognizer, language: language,
                              reconnect: reconnect, onNavigate: navigate)
        }
    }

    // MARK: Actions (same wiring as WorkspaceView)

    func navigate(_ to: BuddyRoute) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88)) { route = to }
    }

    var taskActive: Bool {
        ![BroBuddyExecutionState.idle, .disconnected, .listening].contains(agentClient.executionState)
    }

    func newChat() {
        guard !taskActive else { return }
        audioPlayer.stopPlayback()
        agentClient.startNewChat()
        navigate(.home)
    }

    func openThread(_ id: String) {
        guard !taskActive else { return }
        agentClient.switchToThread(id)
        navigate(.home)
    }

    func deleteThread(_ id: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { agentClient.deleteThread(id) }
    }

    func syncLanguage() {
        let lang = language.appLanguage
        speechRecognizer.appLanguage = lang
        audioPlayer.appLanguage = lang
        agentClient.appLanguage = lang
    }
}

/// Standard page frame: header + content on the sky canvas.
struct BuddyPage<Content: View, Trailing: View>: View {
    var title: String
    var subtitle: String?
    var pose: BuddyPose?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            BuddyPageHeader(title: title, subtitle: subtitle, pose: pose, trailing: trailing)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 22)
    }
}

extension BuddyPage where Trailing == EmptyView {
    init(title: String, subtitle: String?, pose: BuddyPose?, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, pose: pose, trailing: { EmptyView() }, content: content)
    }
}

extension View {
    /// Lets a grouped `Form` sit on the sky canvas inside a porcelain card.
    func buddyFormStyle() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Buddy.surfaceSoft.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: Buddy.radiusLarge, style: .continuous))
            .buddySurface(radius: Buddy.radiusLarge, fill: Buddy.surfaceSoft.opacity(0.6))
            .tint(Buddy.accent)
    }
}

// MARK: - Sidebar

struct BuddySidebar: View {
    let shell: BuddyShellView
    @Binding var hoveredThread: String?

    private var vi: Bool { shell.language.isVietnamese }
    private var agent: AgentWebSocketClient { shell.agentClient }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Button(action: shell.newChat) {
                HStack(spacing: 8) {
                    Image(systemName: "plus.bubble.fill").font(.system(size: 14, weight: .bold))
                    Text(vi ? "Trò chuyện mới" : "New chat").font(Buddy.text(14, .bold))
                    Spacer(minLength: 0)
                    Text("⌘N").font(Buddy.mono(10.5, .bold))
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(Capsule().fill(Color.white.opacity(0.22)))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(Capsule().fill(Buddy.accentStrong).shadow(color: Buddy.accent.opacity(0.3), radius: 10, y: 4))
                .contentShape(Capsule())
            }
            .buttonStyle(BuddyPressStyle())
            .disabled(shell.taskActive)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .accessibilityLabel(vi ? "Trò chuyện mới" : "New chat")

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    BuddyEyebrow(text: vi ? "Bạn đồng hành" : "Buddy").padding(.leading, 10).padding(.top, 6).padding(.bottom, 4)
                    row(.home, vi ? "Trò chuyện" : "Home", "bubble.left.and.bubble.right.fill", Buddy.accent)
                    row(.screen, vi ? "Màn hình" : "Screen", "macwindow", Buddy.accent)
                    row(.voice, vi ? "Giọng nói" : "Voice", "waveform", Buddy.accent)

                    BuddyEyebrow(text: vi ? "Siêu năng lực" : "Superpowers").padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)
                    ForEach(FeatureDestination.allCases) { f in
                        row(.feature(f), vi ? f.titleVI : f.title, f.icon, f.tint)
                    }

                    if !agent.chatThreads.isEmpty {
                        BuddyEyebrow(text: vi ? "Cuộc trò chuyện" : "Recent chats").padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)
                        ForEach(agent.chatThreads.prefix(30)) { thread in threadRow(thread) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }

            VStack(spacing: 4) {
                row(.settings, vi ? "Cài đặt" : "Settings", "gearshape.fill", Buddy.accent)
            }
            .padding(10)
        }
        .background(Buddy.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Buddy.line).frame(width: 1) }
    }

    private var brand: some View {
        HStack(spacing: 9) {
            BuddyLogo(size: 34)
            Text("BroBuddy").font(Buddy.display(19)).foregroundStyle(Buddy.ink)
                .lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            languageToggle
        }
    }

    /// EN / VI pill, like the website header.
    private var languageToggle: some View {
        HStack(spacing: 0) {
            ForEach(["en", "vi"], id: \.self) { code in
                let on = shell.language.appLanguage == code
                Button { shell.language.setLanguage(code) } label: {
                    Text(code.uppercased())
                        .font(Buddy.mono(10, .bold))
                        .foregroundStyle(on ? Color.white : Buddy.inkSoft)
                        .frame(width: 26, height: 20)
                        .background(Capsule().fill(on ? Buddy.accentStrong : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(code == "en" ? "English" : "Tiếng Việt")
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Buddy.surface))
        .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
    }

    private func row(_ route: BuddyRoute, _ title: String, _ icon: String, _ tint: Color) -> some View {
        BuddyNavRow(title: title, icon: icon, tint: tint, selected: shell.route == route) { shell.navigate(route) }
    }

    private func threadRow(_ thread: AgentWebSocketClient.ChatThread) -> some View {
        let current = shell.route == .home && agent.activeThreadId == thread.id
        let hovered = hoveredThread == thread.id
        return HStack(spacing: 8) {
            Button { shell.openThread(thread.id) } label: {
                HStack(spacing: 10) {
                    // Labels line up with the nav rows above; the dot (not a fill) marks the open chat,
                    // so the sidebar only ever has one highlighted row.
                    Circle().fill(current ? Buddy.accent : Buddy.inkFaint.opacity(0.45)).frame(width: 6, height: 6)
                        .frame(width: 28)
                    let title = ChatAttachmentText.title(thread.messages.first { $0.role == "user" }?.text ?? thread.title)
                    Text(verbatim: title.isEmpty ? (vi ? "Cuộc trò chuyện mới" : "New conversation") : title)
                        .font(Buddy.text(12.5, current ? .semibold : .regular))
                        .foregroundStyle(current ? Buddy.ink : Buddy.inkSoft)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(shell.taskActive)
            if hovered {
                Button { shell.deleteThread(thread.id) } label: {
                    Image(systemName: "trash").font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hovered ? Buddy.coral : Buddy.inkFaint)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(vi ? "Xóa cuộc trò chuyện" : "Delete conversation")
                .accessibilityLabel(vi ? "Xóa cuộc trò chuyện" : "Delete conversation")
            }
        }
        .padding(.leading, 6).padding(.trailing, 8)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(hovered ? Buddy.surface.opacity(0.7) : .clear))
        .onHover { hoveredThread = $0 ? thread.id : (hoveredThread == thread.id ? nil : hoveredThread) }
        .contextMenu {
            Button(role: .destructive) { shell.deleteThread(thread.id) } label: {
                Label(vi ? "Xóa cuộc trò chuyện" : "Delete chat", systemImage: "trash")
            }
        }
    }
}

/// Sidebar destination row: tinted icon badge, bold title, porcelain highlight when selected.
struct BuddyNavRow: View {
    var title: String
    var icon: String
    var tint: Color
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                BuddyIconBadge(icon: icon, tint: selected ? Buddy.accent : tint, size: 28, filled: selected)
                Text(title)
                    .font(Buddy.text(13.5, selected ? .bold : .medium))
                    .foregroundStyle(selected ? Buddy.ink : Buddy.inkSoft)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? Buddy.surface : (hovering ? Buddy.surface.opacity(0.6) : .clear))
                    .shadow(color: selected ? Buddy.shadow : .clear, radius: 8, y: 3)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(BuddyPressStyle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
#endif
