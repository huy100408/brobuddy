import SwiftUI

// iPhone only: the Mac uses BuddyShellView.
#if os(iOS)

struct WorkspaceView: View {
    @ObservedObject var account: AccountSession
    @ObservedObject var agentClient: AgentWebSocketClient
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var speechRecognizer: SpeechRecognizerService
    /// Plain reference: stats are read via `ObserveScreen`, so frame ticks never re-run this view.
    let screenClient: ScreenWebSocketClient
    @ObservedObject var language: LanguageManager
    @Binding var settings: ServerConnectionSettings
    var reconnect: () -> Void

    @State private var destination = Self.startDestination

    private static var startDestination: String {
        #if DEBUG
        // Screenshot demo 4 opens the Account screen (App Review walkthrough: sign-out and Delete Account).
        if ScreenshotDemo.scene == 4 { return "account" }
        #endif
        return "assistant"
    }
    @State private var sidebarVisible = Self.sidebarStartsOpen

    private static var sidebarStartsOpen: Bool {
        #if DEBUG
        return ScreenshotDemo.scene == nil
        #else
        return true
        #endif
    }
    @State private var hoveredItem: String?
    @State private var hoveredThreadId: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 700
            HStack(spacing: 0) {
                if sidebarVisible && !compact {
                    sidebar
                        .frame(width: 250)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Divider()
                }

                VStack(spacing: 0) {
                    toolbar(compact: compact)
                    Divider()

                    // Main Content with Fluid Spring Transition
                    ZStack {
                        content
                            .id(destination)
                            .transition(
                                reduceMotion
                                    ? .identity
                                    : .asymmetric(
                                        insertion: .opacity.combined(with: .scale(scale: 0.985)),
                                        removal: .opacity
                                    )
                            )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
            }
            .overlay(alignment: .leading) {
                if compact && sidebarVisible {
                    ZStack(alignment: .leading) {
                        Color.black.opacity(0.4)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                    sidebarVisible = false
                                }
                            }
                        sidebar
                            .frame(width: min(280, geometry.size.width - 44))
                            .background(.ultraThinMaterial)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.86), value: destination)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.85), value: sidebarVisible)
        .onAppear {
            agentClient.loadChatThreads()
            syncLanguage()
        }
        .onChange(of: language.appLanguage) { _ in
            syncLanguage()
        }
    }

    // MARK: - Toolbar

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85)) {
                    sidebarVisible.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Toggle sidebar")

            if compact {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Menu {
                    Button("Assistant") { navigate(to: "assistant") }
                    Button("Mac Screen") { navigate(to: "screen") }
                    Button("Voice") { navigate(to: "voice") }
                    Button("Telemetry") { navigate(to: "telemetry") }
                    Button("Account") { navigate(to: "account") }
                    Button("Settings") { navigate(to: "settings") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Navigate workspace")
            } else {
                Spacer()

                // Apple-style Centered Navigation Bar
                AppleSegmentedControl(
                    selection: $destination,
                    items: [
                        AppleSegmentedItem("assistant", title: "Assistant", icon: "sparkles"),
                        AppleSegmentedItem("screen", title: "Screen", icon: "display"),
                        AppleSegmentedItem("voice", title: "Voice", icon: "waveform"),
                        AppleSegmentedItem("telemetry", title: "Telemetry", icon: "waveform.path.ecg"),
                        AppleSegmentedItem("settings", title: "Settings", icon: "gearshape")
                    ],
                    controlHeight: 28,
                    horizontalPadding: 10,
                    fullWidth: false
                )

                Spacer()
            }

            if destination != "voice" {
                Button {
                    newChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New chat")
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(.ultraThinMaterial)
    }

    private var title: String {
        switch destination {
        case "assistant": return "BroBuddy Assistant"
        case "screen": return "Mac Screen"
        case "voice": return "Voice & Audio"
        case "telemetry": return "System Telemetry"
        case "settings": return "Settings"
        case "account": return "Account"
        default: return "BroBuddy"
        }
    }

    private func navigate(to dest: String) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.86)) {
            destination = dest
        }
    }

    // MARK: - Sidebar

    private var sidebarLogoImage: Image? {
        if let p = Bundle.main.path(forResource: "brobuddy_logo", ofType: "png"), let img = UIImage(contentsOfFile: p) {
            return Image(uiImage: img)
        }
        if let img = UIImage(named: "brobuddy_logo") {
            return Image(uiImage: img)
        }
        return nil
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    // Brand mark
                    HStack(spacing: 8) {
                        if let logo = sidebarLogoImage {
                            logo
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        Text("BroBuddy")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(.primary)
                            .tracking(1.2)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                    // Main Navigation
                    sectionHeader("MAIN")
                    sidebarRow(label: "Assistant", icon: "sparkles", id: "assistant")
                    sidebarRow(label: "Mac Screen", icon: "display", id: "screen")
                    sidebarRow(label: "Voice", icon: "waveform", id: "voice")
                    sidebarRow(label: "Telemetry", icon: "waveform.path.ecg", id: "telemetry")

                    if destination != "voice" {
                        sectionHeader("CHATS")
                            .padding(.top, 14)

                        newChatRow

                        ForEach(agentClient.chatThreads) { thread in
                            chatThreadRow(thread)
                        }
                    }

                    // Preferences & Admin Section
                    sectionHeader("SYSTEM")
                        .padding(.top, 14)
                    sidebarRow(label: "Settings", icon: "gearshape", id: "settings")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }

            Divider()

            // User Profile Card (Apple ID style)
            profileCard
        }
        .background(.ultraThinMaterial)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .default))
            .foregroundStyle(.tertiary)
            .tracking(0.8)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    private func sidebarRow(label: String, icon: String, id: String) -> some View {
        let isSelected = destination == id
        let isHovered = hoveredItem == id

        return Button {
            navigate(to: id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20, alignment: .center)
                    .foregroundColor(isSelected ? .white : (isHovered ? .primary : .secondary))

                Text(label)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .primary)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.06) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredItem = hovering ? id : nil
        }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var newChatRow: some View {
        let isHovered = hoveredItem == "new_chat"

        return Button {
            newChat()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 20, alignment: .center)
                    .foregroundColor(isHovered ? .accentColor : .secondary)

                Text("New Chat")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(.primary)

                Spacer(minLength: 0)

                Text("⌘N")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(taskActive)
        .onHover { hovering in
            hoveredItem = hovering ? "new_chat" : nil
        }
    }

    private func chatThreadRow(_ thread: AgentWebSocketClient.ChatThread) -> some View {
        let isCurrent = destination == "assistant" && agentClient.activeThreadId == thread.id
        let isHovered = hoveredThreadId == thread.id

        return HStack(spacing: 6) {
            Button {
                guard !taskActive else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    agentClient.switchToThread(thread.id)
                    navigate(to: "assistant")
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "message")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 16)
                        .foregroundColor(isCurrent ? BroBuddyTheme.cyanPrimary : .secondary)

                    Text(thread.title.isEmpty ? "New Conversation" : thread.title)
                        .font(.system(size: 12.5, weight: isCurrent ? .medium : .regular))
                        .foregroundColor(isCurrent ? .primary : .secondary)
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(taskActive)

            // Independent, non-nested Delete Button
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                    agentClient.deleteThread(thread.id)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundColor(Color.secondary.opacity(0.7))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isCurrent ? BroBuddyTheme.cyanPrimary.opacity(0.12) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .contextMenu {
            Button(role: .destructive) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                    agentClient.deleteThread(thread.id)
                }
            } label: {
                Label("Delete Chat", systemImage: "trash")
            }
        }
        .onHover { hovering in
            hoveredThreadId = hovering ? thread.id : nil
        }
    }

    // MARK: - Profile Card

    private var profileCard: some View {
        let isSelected = destination == "account"
        let isHovered = hoveredItem == "profile"

        return Button {
            navigate(to: "account")
        } label: {
            HStack(spacing: 12) {
                // Apple ID style Person Avatar
                BroBuddyUserAvatarView(size: 34)

                VStack(alignment: .leading, spacing: 3) {
                    Text(account.user?.name ?? localHostName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Text(profileBadge)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(profileBadgeIsPro ? Color.orange : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (profileBadgeIsPro ? Color.orange.opacity(0.15) : Color.primary.opacity(0.06)),
                                in: Capsule()
                            )

                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
            )
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredItem = hovering ? "profile" : nil
        }
    }

    /// App Store 3.1.1: the iPhone never labels an account with a plan tier or counts down a plan quota.
    private var profileBadge: String {
        return account.user == nil ? localHostBadge : "SIGNED IN"
    }

    private var profileBadgeIsPro: Bool {
        return false
    }

    private var localHostName: String {
        return "This phone"
    }

    private var localHostBadge: String {
        return "THIS PHONE"
    }

    private var taskActive: Bool {
        ![BroBuddyExecutionState.idle, .disconnected, .listening].contains(agentClient.executionState)
    }

    private func newChat() {
        guard !taskActive else { return }
        audioPlayer.stopPlayback()
        agentClient.startNewChat()
        navigate(to: "assistant")
    }

    // MARK: - Main Destination Content

    @ViewBuilder private var content: some View {
        switch destination {
        case "assistant":
            orb(voiceOnly: false)
        case "screen":
            if agentClient.macLinked {
                LiveScreenView(screenClient: screenClient, agentClient: agentClient, settings: settings)
            } else {
                computerScreenPlaceholder
            }
        case "voice":
            orb(voiceOnly: true)
        case "telemetry":
            telemetryView
        case "settings":
            SettingsView(
                settings: $settings,
                screenClient: screenClient,
                agentClient: agentClient,
                audioPlayer: audioPlayer,
                language: language,
                onSaveAndReconnect: reconnect,
                onClose: nil,
                onOpenMacScreen: { navigate(to: "screen") },
                onOpenComms: { navigate(to: "voice") },
                onOpenTelemetry: { navigate(to: "telemetry") }
            )
            .withAccount(account)
        case "account":
            // App Store 2.5.19: the iPhone has no plan, payment or admin destinations.
            AccountProfileView(account: account, language: language, settings: settings)
        default:
            orb(voiceOnly: false)
        }
    }

    private var computerScreenPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "display")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("Your computer isn't connected")
                .font(.headline)
            Text("The live screen needs a connected computer. BroBuddy still works on this phone without one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Connect to your computer") { navigate(to: "settings") }
                .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func orb(voiceOnly: Bool) -> some View {
        HUDShellView(
            agentClient: agentClient,
            audioPlayer: audioPlayer,
            speechRecognizer: speechRecognizer,
            language: language,
            settings: $settings,
            screenClient: screenClient,
            onSaveAndReconnect: reconnect,
            voiceOnly: voiceOnly
        )
    }

    private func syncLanguage() {
        let lang = language.appLanguage
        speechRecognizer.appLanguage = lang
        audioPlayer.appLanguage = lang
        agentClient.appLanguage = lang
    }

    private var telemetryView: some View {
        Form {
            Section("Connection") {
                LabeledContent("Agent Uplink", value: agentClient.isConnected ? "Connected" : "Offline")
                ObserveScreen(client: screenClient) { screen in
                    LabeledContent("Screen Stream", value: screen.isConnected ? "Connected" : "Offline")
                    LabeledContent("Frame Rate", value: String(format: "%.1f fps", screen.measuredFPS))
                    LabeledContent("Round-trip Latency", value: "\(screen.latencyMs) ms")
                    LabeledContent("Remote Display", value: "\(Int(screen.remoteScreenSize.width)) × \(Int(screen.remoteScreenSize.height))")
                }
                Button("Reconnect Channels", action: reconnect)
            }
            Section("Voice & Autonomous Execution") {
                LabeledContent("Agent State", value: agentClient.executionState.rawValue.capitalized)
                LabeledContent("Microphone Input", value: speechRecognizer.isRecording ? "Recording" : "Idle")
                LabeledContent("Audio Playback", value: audioPlayer.isPlaying ? "Speaking" : "Quiet")
                LabeledContent("Recognition Locale", value: language.appLanguage == "vi" ? "Vietnamese (vi-VN)" : "English (en-US)")
            }
            ObserveScreen(client: screenClient) { screen in
                if let error = screen.lastError {
                    Section("Screen Diagnostics") {
                        Text(error).textSelection(.enabled).foregroundStyle(.red)
                    }
                }
            }
            if let error = agentClient.lastError {
                Section("Agent Diagnostics") {
                    Text(error).textSelection(.enabled).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }
}
#endif // os(iOS)
