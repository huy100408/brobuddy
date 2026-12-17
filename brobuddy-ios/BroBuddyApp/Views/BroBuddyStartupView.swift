import SwiftUI

/// Result of the startup reachability check. A phone with no computer paired, or a
/// computer that never answered, must never be presented as "core online".
enum StartupCoreStatus: Equatable {
    case verified
    case serverUnreachable
    case standalone

    static func resolve(reachable: Bool, hasComputer: Bool) -> StartupCoreStatus {
        if reachable { return .verified }
        return hasComputer ? .serverUnreachable : .standalone
    }

    var message: String {
        switch self {
        case .verified: return "Local configuration checked"
        case .serverUnreachable: return "Computer unreachable — using this phone"
        case .standalone: return "Standalone phone mode"
        }
    }
}

/// The startup greeting is best-effort: once the screen is dismissed, a greeting whose
/// task was cancelled is dropped instead of speaking after the app has moved on.
enum StartupGreeting {
    static func shouldDeliver(isCancelled: Bool) -> Bool { !isCancelled }
}

public struct BroBuddyStartupView: View {
    @ObservedObject var audioPlayer: AudioPlayerService
    @ObservedObject var serverManager: ServerProcessManager
    var settings: ServerConnectionSettings
    var honorific: String
    var onComplete: () -> Void

    @State private var phase: StartupPhase = .loading
    @State private var checkpoint = 0
    @State private var checkpointMessage = "Starting the local server…"
    @State private var checkpointError = false
    @State private var coreStatus: StartupCoreStatus = .verified
    @State private var greetingTask: Task<Void, Never>?
    @State private var titleScale: CGFloat = 0.94
    @State private var titleBlur: CGFloat = 16.0
    @State private var titleOpacity: Double = 0.0
    @State private var subtitleOpacity: Double = 0.0
    @State private var authorOpacity: Double = 0.0
    @State private var shimmerOffset: CGFloat = -240
    @State private var timerTask: Task<Void, Never>?
    @State private var isLoaderRotating: Bool = false
    @State private var isLoaderPulsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let letters = ["B", "r", "o", "B", "u", "d", "d", "y"]
    @State private var letterOffsets: [CGFloat] = [45, 45, 45, 45, 45, 45, 45, 45]
    @State private var letterScales: [CGFloat] = [0.15, 0.15, 0.15, 0.15, 0.15, 0.15, 0.15, 0.15]
    @State private var letterRotations: [Double] = [-35, -35, -35, -35, -35, -35, -35, -35]
    @State private var letterOpacities: [Double] = [0, 0, 0, 0, 0, 0, 0, 0]
    @State private var letterGlows: [Double] = [0, 0, 0, 0, 0, 0, 0, 0]
    @State private var shockwaveScale: CGFloat = 0.2
    @State private var shockwaveOpacity: Double = 0.0

    private enum StartupPhase {
        case loading       // Screen loading animation while server is launching & being verified
        case verified      // Visual confirmation flash when core is verified online
        case brobuddyPop     // BroBuddy title pop
        case authorReveal  // GitHub username and creator reveal
        case complete
    }

    public init(
        audioPlayer: AudioPlayerService,
        serverManager: ServerProcessManager,
        settings: ServerConnectionSettings = ServerConnectionSettings(),
        honorific: String,
        onComplete: @escaping () -> Void
    ) {
        self.audioPlayer = audioPlayer
        self.serverManager = serverManager
        self.settings = settings
        self.honorific = honorific.isEmpty ? "Sir" : honorific
        self.onComplete = onComplete
    }

    public var body: some View {
        ZStack {
            #if os(macOS)
            buddyStage
            #else
            // Apple-style deep backdrop with subtle ambient light
            Color.black
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    Color(red: 0.06, green: 0.16, blue: 0.28).opacity(0.35),
                    Color.black.opacity(0.85),
                    Color.black
                ],
                center: .center,
                startRadius: 40,
                endRadius: 520
            )
            .ignoresSafeArea()

            VStack(spacing: 32) {
                Spacer()

                // Phase 1: staged startup with real progress
                if phase == .loading {
                    loadingContent
                        .transition(.opacity)
                }

                // Phase 2: Verified Online Visual Confirmation
                if phase == .verified {
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Color.green)
                            .shadow(color: Color.green.opacity(0.55), radius: 14)

                        VStack(spacing: 6) {
                            Text("BROBUDDY CORE ONLINE")
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .tracking(3.2)
                                .foregroundStyle(Color.white)

                            Text("Local configuration checked")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.72))
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }

                // Phase 2: Apple Motion Graphics "BroBuddy" Wordmark Pop
                if phase == .brobuddyPop || phase == .authorReveal {
                    VStack(spacing: 18) {
                        ZStack {
                            // Expanding circular wavefront shockwave when letters lock in
                            Circle()
                                .stroke(
                                    BroBuddyTheme.cyanPrimary.opacity(0.85),
                                    lineWidth: 2
                                )
                                .frame(width: 140, height: 140)
                                .scaleEffect(shockwaveScale)
                                .opacity(shockwaveOpacity)

                            // Delicate ambient halo behind entire wordmark
                            HStack(spacing: 2) {
                                ForEach(0..<letters.count, id: \.self) { i in
                                    Text(letters[i])
                                        .font(.system(size: 50, weight: .bold, design: .default))
                                        .foregroundColor(BroBuddyTheme.cyanPrimary.opacity(letterGlows[i] * 0.45))
                                        .blur(radius: 22)
                                        .scaleEffect(letterScales[i] * 1.1)
                                }
                            }

                            // High-fidelity Apple Titanium Typography with Kinetic Pop
                            HStack(spacing: 2) {
                                ForEach(0..<letters.count, id: \.self) { i in
                                    ZStack {
                                        Text(letters[i])
                                            .font(.system(size: 50, weight: .bold, design: .default))
                                            .foregroundStyle(
                                                LinearGradient(
                                                    colors: [
                                                        Color.white,
                                                        Color(white: 0.96),
                                                        Color(white: 0.80)
                                                    ],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                )
                                            )
                                            .overlay(
                                                LinearGradient(
                                                    colors: [.clear, Color.white.opacity(0.85), .clear],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                                .frame(width: 80)
                                                .offset(x: shimmerOffset - CGFloat(i * 18))
                                                .mask(
                                                    Text(letters[i])
                                                        .font(.system(size: 50, weight: .bold, design: .default))
                                                )
                                            )
                                            .shadow(color: Color.black.opacity(0.55), radius: 12, y: 5)
                                    }
                                    .scaleEffect(letterScales[i])
                                    .offset(y: letterOffsets[i])
                                    .rotation3DEffect(.degrees(letterRotations[i]), axis: (x: 1, y: 0, z: 0))
                                    .opacity(letterOpacities[i])
                                }
                            }
                        }
                        .scaleEffect(titleScale)
                        .opacity(titleOpacity)

                        Text("AUTONOMOUS CONTROL SYSTEM")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .tracking(4.2)
                            .foregroundStyle(Color.white.opacity(0.65))
                            .opacity(subtitleOpacity)

                        if coreStatus != .verified {
                            Text(coreStatus.message)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .opacity(subtitleOpacity)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                // Phase 3: Apple HIG Frosted Pill (GitHub mark & Author)
                if phase == .authorReveal {
                    VStack(spacing: 10) {
                        HStack(spacing: 9) {
                            GitHubMarkView()
                                .frame(width: 16, height: 16)
                                .foregroundColor(.white)

                            Text("huy100408")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        )

                        Text("Built by Brian Nguyen")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    .opacity(authorOpacity)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                Spacer()

                // Skip Hint
                #if os(iOS)
                Text("Tap anywhere to continue")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 24)
                    .opacity(phase == .authorReveal ? 0.6 : 0.0)
                #else
                Text("Click anywhere to continue")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 24)
                    .opacity(phase == .authorReveal ? 0.6 : 0.0)
                #endif
            }
            #endif
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if phase == .brobuddyPop || phase == .authorReveal || serverManager.hasStartupError {
                fadeOutAndDismiss()
            }
        }
        #if os(macOS)
        .onExitCommand {
            if phase == .brobuddyPop || phase == .authorReveal || serverManager.hasStartupError {
                fadeOutAndDismiss()
            }
        }
        #endif
        .onAppear {
            startSequence()
        }
        .onDisappear {
            timerTask?.cancel()
            greetingTask?.cancel()
        }
    }

    // MARK: Loading phase

    private var loadingContent: some View {
        let failed = serverManager.hasStartupError || checkpointError
        return VStack(spacing: 26) {
            loaderOrb(failed: failed)

            VStack(spacing: 6) {
                Text(failed ? "Startup needs attention" : checkpoint == 0 ? serverManager.stage.title : checkpointMessage)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundStyle(Color.white)
                Text(checkpoint == 0 ? serverManager.statusMessage : checkpointMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.66))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: serverManager.statusMessage)

            if failed {
                errorCard
            } else {
                VStack(spacing: 14) {
                    progressBar
                    stageSteps
                }
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func loaderOrb(failed: Bool) -> some View {
        let tint = failed ? BroBuddyTheme.amberWarning : BroBuddyTheme.cyanPrimary
        return ZStack {
            Circle()
                .fill(tint.opacity(0.12))
                .frame(width: 96, height: 96)
                .blur(radius: 20)

            Circle()
                .trim(from: 0.15, to: failed ? 0.15 : 0.85)
                .stroke(
                    AngularGradient(
                        colors: [tint.opacity(0.1), tint, tint.opacity(0.2)],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
                .frame(width: 68, height: 68)
                .rotationEffect(.degrees(isLoaderRotating && !reduceMotion && !failed ? 360 : 0))
                .animation(
                    reduceMotion || failed ? nil : .linear(duration: 1.8).repeatForever(autoreverses: false),
                    value: isLoaderRotating
                )

            if failed {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(tint)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 14, height: 14)
                    .shadow(color: tint.opacity(0.85), radius: 8)
                    .scaleEffect(isLoaderPulsing && !reduceMotion ? 1.18 : 0.95)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                        value: isLoaderPulsing
                    )
            }
        }
        .onAppear {
            isLoaderRotating = true
            isLoaderPulsing = true
        }
    }

    private var progressBar: some View {
        let value = Double(checkpoint) / 4
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(LinearGradient(
                        colors: [BroBuddyTheme.cyanPrimary.opacity(0.7), BroBuddyTheme.cyanPrimary],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, geo.size.width * value))
                    .shadow(color: BroBuddyTheme.cyanPrimary.opacity(0.5), radius: 5)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: value)
            }
        }
        .frame(width: 240, height: 4)
        .accessibilityElement()
        .accessibilityLabel("Startup progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }

    private var stageSteps: some View {
        let steps = ["Server", "AI config", "Voice", "Permissions"]
        return HStack(spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, name in
                Label(name, systemImage: index < checkpoint ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .foregroundStyle(index < checkpoint ? BroBuddyTheme.cyanPrimary : Color.white.opacity(0.6))
            }
        }
    }

    private var errorCard: some View {
        VStack(spacing: 12) {
            if !serverManager.errorDetails.isEmpty {
                Text(serverManager.errorDetails)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            HStack(spacing: 12) {
                Button {
                    retryServerLaunch()
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(BroBuddyTheme.cyanPrimary)
                .controlSize(.regular)

                Button {
                    fadeOutAndDismiss()
                } label: {
                    Text("Continue anyway").font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }

    private func startSequence() {
        timerTask?.cancel()
        timerTask = Task {
            var reachable = false

            // 1. In background, launch the server by itself and wait until it answers.
            #if os(macOS)
            reachable = await serverManager.ensureServerRunning(settings: settings)
            guard !Task.isCancelled else { return }
            if !reachable {
                // Server launch timed out or had an error; stay on loading screen to allow retry
                return
            }
            guard await checkServices() else { return }
            #else
            // A paired computer answers /api/health; a standalone phone has no local server.
            reachable = await serverManager.ensureServerRunning(settings: settings)
            guard !Task.isCancelled else { return }
            if reachable {
                guard await checkServices() else { return }
            }
            #endif

            // 2. Only announce "core online" when the server actually answered. An unreachable
            //    computer, or an unpaired standalone phone, must never look like a success.
            let status = StartupCoreStatus.resolve(reachable: reachable, hasComputer: hasConfiguredComputer)
            await MainActor.run { coreStatus = status }

            if status == .verified {
                await MainActor.run {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
                        phase = .verified
                    }
                }
            }

            // Greeting is independent of the loading sequence; a slow voice never holds it up.
            greetingTask?.cancel()
            greetingTask = Task { await speakStartupGreeting() }

            if status == .verified {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
            }

            // 5. Phase: Kinetic Apple Motion Graphics "BroBuddy" wordmark pops letter-by-letter
            await MainActor.run {
                withAnimation(.spring(response: 0.65, dampingFraction: 0.85)) {
                    phase = .brobuddyPop
                    titleScale = 1.0
                    titleBlur = 0.0
                    titleOpacity = 1.0
                }

                // Staggered spring trajectory per letter glyph
                for i in 0..<letters.count {
                    let delay = Double(i) * 0.075
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.65).delay(delay)) {
                        letterOffsets[i] = 0
                        letterScales[i] = 1.0
                        letterRotations[i] = 0
                        letterOpacities[i] = 1.0
                        letterGlows[i] = 1.0
                    }
                    withAnimation(.easeOut(duration: 0.6).delay(delay + 0.35)) {
                        letterGlows[i] = 0.25
                    }
                }

                // Expanding orbital shockwave right as the last letter locks in
                let lockInDelay = Double(letters.count - 1) * 0.075 + 0.1
                withAnimation(.easeOut(duration: 0.85).delay(lockInDelay)) {
                    shockwaveScale = 2.4
                    shockwaveOpacity = 0.0
                }

                withAnimation(.easeOut(duration: 0.6).delay(lockInDelay + 0.15)) {
                    subtitleOpacity = 1.0
                }
                withAnimation(.easeInOut(duration: 1.4).delay(lockInDelay + 0.05)) {
                    shimmerOffset = 260
                }
            }

            // 6. Phase: Author reveal (at t = 3.2s, letting the wordmark shine for 2.1s)
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) {
                    phase = .authorReveal
                    authorOpacity = 1.0
                }
            }

            // Total duration before fadeout: ~5.6 seconds of music!
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                fadeOutAndDismiss()
            }
        }
    }

    private func retryServerLaunch() {
        phase = .loading
        checkpoint = 0
        checkpointError = false
        startSequence()
    }

    /// Standalone phones have no computer to verify against, which is not a success state.
    private var hasConfiguredComputer: Bool {
        #if os(iOS)
        return PairingStore.isPairedValid()
        #else
        return true
        #endif
    }

    private func greetingText() -> String {
        let defaults = UserDefaults.standard
        let vi = defaults.string(forKey: "jarvis.appLanguage") == "vi"
        let name = defaults.string(forKey: ProfilePreferences.userNameKey) ?? ""
        if vi {
            // Honour the saved Anh/Chị/Bạn prefix; fall back to the raw name only if it is unvalidatable.
            let address = ProfilePreferences.vietnameseAddress(
                name: name,
                prefix: defaults.string(forKey: ProfilePreferences.viAddressPrefixKey)
            ) ?? name
            return "Xin chào\(address.isEmpty ? "" : ", \(address)"). BroBuddy đã sẵn sàng."
        }
        #if os(macOS)
        // Same friendly name as Home and Settings → You; never "Sir".
        let who = BuddyGreeting.englishName(defaults: defaults)
        return "Hello\(who.isEmpty ? "" : ", \(who)"). BroBuddy is ready."
        #else
        return "Hello\(honorific.isEmpty ? "" : ", \(honorific)"). BroBuddy is ready."
        #endif
    }

    private func checkServices() async -> Bool {
        checkpointError = false
        checkpoint = 1
        checkpointMessage = "Checking AI configuration (connection is verified on first request)…"
        do {
            _ = try await BroBuddyAPIClient().getProviderSettings(using: settings)
            checkpoint = 2
            checkpointMessage = "Checking saved voice configuration…"
            _ = try await BroBuddyAPIClient().performRequest(path: "/api/integrations", method: "GET", settings: settings)
            checkpoint = 3
            checkpointMessage = "Checking server permissions…"
            _ = try await BroBuddyAPIClient().performRequest(path: "/api/permissions", method: "GET", settings: settings)
            checkpoint = 4
            checkpointMessage = "Configuration checked. Missing permissions can be granted in Settings."
            return true
        } catch {
            checkpointError = true
            return false
        }
    }

    private func speakStartupGreeting() async {
        let text = greetingText()
        let lang = UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" ? "vi" : "en"
        audioPlayer.appLanguage = lang
        do {
            let body = try JSONEncoder().encode(["language": lang])
            let data = try await BroBuddyAPIClient().performRequest(path: "/api/voice/startup", method: "POST", body: body, settings: settings)
            guard StartupGreeting.shouldDeliver(isCancelled: Task.isCancelled) else { return }
            if !data.isEmpty { audioPlayer.enqueueAudioData(data, text: text); return }
        } catch { }
        guard StartupGreeting.shouldDeliver(isCancelled: Task.isCancelled) else { return }
        audioPlayer.speakWithLocalFallback(text: text)
    }

    private func fadeOutAndDismiss() {
        timerTask?.cancel()
        greetingTask?.cancel()
        withAnimation(.easeInOut(duration: 0.5)) { onComplete() }
    }

}

#if os(macOS)
// MARK: - BroBuddy desktop look (same phases, same checks, porcelain-sky stage)

extension BroBuddyStartupView {
    private var failedStartup: Bool { serverManager.hasStartupError || checkpointError }

    private var stagePose: BuddyPose {
        if phase == .loading { return failedStartup ? .tired : .coffee }
        if phase == .verified { return .success }
        return .normal
    }

    private var vi: Bool { UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" }

    @ViewBuilder
    var buddyStage: some View {
        BuddySkyBackground()
        VStack(spacing: 20) {
            Spacer()
            BuddyMascot(pose: stagePose, size: BuddyMascot.heroSize)
                .buddyHeroInsets()

            switch phase {
            case .loading:
                buddyLoading.transition(.opacity)
            case .verified:
                Label(vi ? "Mọi thứ đã sẵn sàng!" : "All systems go!", systemImage: "checkmark.circle.fill")
                    .font(Buddy.display(17, .bold))
                    .foregroundStyle(Buddy.mint)
                    .padding(.horizontal, 18).frame(height: 40)
                    .background(Capsule().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 10, y: 4))
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            case .brobuddyPop, .authorReveal, .complete:
                VStack(spacing: 12) {
                    buddyWordmark
                    Text(vi ? "Bạn đồng hành AI dễ thương trên máy Mac" : "Your cute AI buddy for the Mac")
                        .font(Buddy.text(15, .medium)).foregroundStyle(Buddy.inkSoft)
                        .opacity(subtitleOpacity)
                    if coreStatus != .verified {
                        Text(coreStatus.message).font(Buddy.mono(11)).foregroundStyle(Buddy.inkFaint).opacity(subtitleOpacity)
                    }
                    if phase == .authorReveal {
                        HStack(spacing: 8) {
                            GitHubMarkView().frame(width: 14, height: 14).foregroundColor(Buddy.ink)
                            Text("huy100408").font(Buddy.mono(12, .semibold)).foregroundStyle(Buddy.ink)
                            Text("·").foregroundStyle(Buddy.inkFaint)
                            Text("Brian Nguyen").font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                        }
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(Capsule().fill(Buddy.surface).shadow(color: Buddy.shadow, radius: 8, y: 3))
                        .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
                        .opacity(authorOpacity)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            promises
                .padding(.top, 26)
            Spacer()
            Text(vi ? "Bấm vào đâu cũng được để tiếp tục" : "Click anywhere to continue")
                .font(Buddy.text(11.5))
                .foregroundStyle(Buddy.inkFaint)
                .padding(.bottom, 20)
                .opacity(phase == .authorReveal ? 1 : 0)
        }
    }

    /// The three promises from the website, so the wait is not an empty screen.
    /// Copy is kept to one title line + one body line so the three cards wrap identically.
    private var promises: some View {
        HStack(spacing: 12) {
            promise("hand.raised.fill", vi ? "Hỏi trước khi làm" : "Asks before it acts",
                    vi ? "Việc nhạy cảm chờ bạn." : "Risky steps wait for you.")
            promise("character.bubble.fill", vi ? "Song ngữ" : "Bilingual",
                    vi ? "Tiếng Việt và tiếng Anh." : "English and Tiếng Việt.")
            promise("lock.fill", vi ? "Ở trên máy bạn" : "Stays on your Mac",
                    vi ? "Tệp không rời máy." : "Your files stay local.")
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 720)
    }

    private func promise(_ icon: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            BuddyIconBadge(icon: icon, tint: Buddy.accent, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Buddy.text(13, .bold)).foregroundStyle(Buddy.ink)
                Text(body).font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft)
            }
            .lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .buddySurface(radius: 16)
    }

    /// Website-style wordmark: white letters with a sky-blue extrusion, popping in one by one.
    private var buddyWordmark: some View {
        HStack(spacing: 1) {
            ForEach(0..<letters.count, id: \.self) { i in
                ZStack {
                    Text(letters[i]).font(Buddy.display(64, .black)).foregroundStyle(Color(red: 0.55, green: 0.72, blue: 0.95)).offset(y: 5)
                    Text(letters[i]).font(Buddy.display(64, .black)).foregroundStyle(Color.white)
                }
                .shadow(color: Buddy.shadow, radius: 12, y: 8)
                .scaleEffect(letterScales[i])
                .offset(y: letterOffsets[i])
                .rotationEffect(.degrees(letterRotations[i] * 0.3))
                .opacity(letterOpacities[i])
            }
        }
        .scaleEffect(titleScale)
        .opacity(titleOpacity)
        .accessibilityElement()
        .accessibilityLabel("BroBuddy")
    }

    private var buddyLoading: some View {
        VStack(spacing: 14) {
            Text(failedStartup ? (vi ? "Khởi động cần bạn xem qua" : "Startup needs a hand")
                 : checkpoint == 0 ? serverManager.stage.title : checkpointMessage)
                .font(Buddy.display(20, .bold)).foregroundStyle(Buddy.ink)
                .multilineTextAlignment(.center)
            Text(checkpoint == 0 ? serverManager.statusMessage : checkpointMessage)
                .font(Buddy.text(13)).foregroundStyle(Buddy.inkSoft)
                .multilineTextAlignment(.center).frame(maxWidth: 460)
            if failedStartup {
                if !serverManager.errorDetails.isEmpty {
                    Text(serverManager.errorDetails).font(Buddy.mono(11)).foregroundStyle(Buddy.inkFaint)
                        .multilineTextAlignment(.center).frame(maxWidth: 520).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    BuddyButton(title: vi ? "Thử lại" : "Retry", icon: "arrow.clockwise") { retryServerLaunch() }
                    BuddyButton(title: vi ? "Vẫn tiếp tục" : "Continue anyway", style: .secondary) { fadeOutAndDismiss() }
                }
            } else {
                VStack(spacing: 12) {
                    BuddyProgressBar(fraction: Double(checkpoint) / 4, indeterminate: checkpoint == 0)
                        .frame(height: 8)
                        .accessibilityElement()
                        .accessibilityLabel("Startup progress")
                        .accessibilityValue(checkpoint == 0 ? "Starting" : "\(checkpoint * 25) percent")
                    HStack(spacing: 8) {
                        ForEach(Array(["Server", "AI config", "Voice", "Permissions"].enumerated()), id: \.offset) { index, name in
                            let done = index < checkpoint, active = index == checkpoint
                            HStack(spacing: 5) {
                                Image(systemName: done ? "checkmark.circle.fill" : active ? "circle.dotted" : "circle")
                                    .font(.system(size: 11, weight: .bold))
                                Text(name).font(Buddy.text(12, .semibold)).lineLimit(1)
                            }
                            .foregroundStyle(done ? Color.white : active ? Buddy.accentStrong : Buddy.ink.opacity(0.75))
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(Capsule().fill(done ? Buddy.accentStrong : active ? Buddy.accentSoft : Buddy.surface)
                                .shadow(color: Buddy.shadow, radius: 4, y: 2))
                            .overlay(Capsule().strokeBorder(done ? .clear : (active ? Buddy.accent : Buddy.inkFaint.opacity(0.45)), lineWidth: active ? 1.5 : 1))
                        }
                    }
                }
                .frame(width: 480)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
#endif

/// Vector GitHub Invertocat logo
private struct GitHubMarkView: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let scaleX = w / 24.0
            let scaleY = h / 24.0

            Path { p in
                p.move(to: CGPoint(x: 12 * scaleX, y: 0))
                p.addCurve(
                    to: CGPoint(x: 0, y: 12 * scaleY),
                    control1: CGPoint(x: 5.37 * scaleX, y: 0),
                    control2: CGPoint(x: 0, y: 5.37 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 8.2 * scaleX, y: 23.38 * scaleY),
                    control1: CGPoint(x: 0, y: 17.31 * scaleY),
                    control2: CGPoint(x: 3.43 * scaleX, y: 21.79 * scaleY)
                )
                p.addLine(to: CGPoint(x: 9.02 * scaleX, y: 22.81 * scaleY))
                p.addLine(to: CGPoint(x: 9.0 * scaleX, y: 20.58 * scaleY))
                p.addCurve(
                    to: CGPoint(x: 5.0 * scaleX, y: 19.17 * scaleY),
                    control1: CGPoint(x: 6.0 * scaleX, y: 21.13 * scaleY),
                    control2: CGPoint(x: 5.2 * scaleX, y: 19.85 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 3.77 * scaleX, y: 17.47 * scaleY),
                    control1: CGPoint(x: 4.86 * scaleX, y: 18.82 * scaleY),
                    control2: CGPoint(x: 4.28 * scaleX, y: 17.76 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 4.75 * scaleX, y: 16.68 * scaleY),
                    control1: CGPoint(x: 3.35 * scaleX, y: 17.25 * scaleY),
                    control2: CGPoint(x: 3.95 * scaleX, y: 16.69 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 6.6 * scaleX, y: 17.91 * scaleY),
                    control1: CGPoint(x: 5.7 * scaleX, y: 16.67 * scaleY),
                    control2: CGPoint(x: 6.37 * scaleX, y: 17.55 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 10.1 * scaleX, y: 18.9 * scaleY),
                    control1: CGPoint(x: 7.68 * scaleX, y: 19.72 * scaleY),
                    control2: CGPoint(x: 9.4 * scaleX, y: 19.21 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 10.86 * scaleX, y: 17.3 * scaleY),
                    control1: CGPoint(x: 10.2 * scaleX, y: 18.12 * scaleY),
                    control2: CGPoint(x: 10.52 * scaleX, y: 17.6 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 5.4 * scaleX, y: 11.37 * scaleY),
                    control1: CGPoint(x: 8.19 * scaleX, y: 17.0 * scaleY),
                    control2: CGPoint(x: 5.4 * scaleX, y: 15.97 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 6.63 * scaleX, y: 8.15 * scaleY),
                    control1: CGPoint(x: 5.4 * scaleX, y: 10.07 * scaleY),
                    control2: CGPoint(x: 5.86 * scaleX, y: 8.98 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 6.75 * scaleX, y: 4.97 * scaleY),
                    control1: CGPoint(x: 6.51 * scaleX, y: 7.85 * scaleY),
                    control2: CGPoint(x: 6.09 * scaleX, y: 6.62 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 10.05 * scaleX, y: 6.2 * scaleY),
                    control1: CGPoint(x: 7.75 * scaleX, y: 4.65 * scaleY),
                    control2: CGPoint(x: 9.75 * scaleX, y: 6.1 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 13.95 * scaleX, y: 6.2 * scaleY),
                    control1: CGPoint(x: 11.01 * scaleX, y: 5.93 * scaleY),
                    control2: CGPoint(x: 12.99 * scaleX, y: 5.93 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 17.25 * scaleX, y: 4.97 * scaleY),
                    control1: CGPoint(x: 14.25 * scaleX, y: 6.1 * scaleY),
                    control2: CGPoint(x: 16.25 * scaleX, y: 4.65 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 17.37 * scaleX, y: 8.15 * scaleY),
                    control1: CGPoint(x: 17.91 * scaleX, y: 6.62 * scaleY),
                    control2: CGPoint(x: 17.49 * scaleX, y: 7.85 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 18.6 * scaleX, y: 11.37 * scaleY),
                    control1: CGPoint(x: 18.14 * scaleX, y: 8.98 * scaleY),
                    control2: CGPoint(x: 18.6 * scaleX, y: 10.07 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 13.14 * scaleX, y: 17.3 * scaleY),
                    control1: CGPoint(x: 18.6 * scaleX, y: 15.97 * scaleY),
                    control2: CGPoint(x: 15.81 * scaleX, y: 17.0 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 13.95 * scaleX, y: 19.52 * scaleY),
                    control1: CGPoint(x: 13.57 * scaleX, y: 17.67 * scaleY),
                    control2: CGPoint(x: 13.95 * scaleX, y: 18.39 * scaleY)
                )
                p.addLine(to: CGPoint(x: 13.95 * scaleX, y: 22.82 * scaleY))
                p.addLine(to: CGPoint(x: 14.77 * scaleX, y: 23.39 * scaleY))
                p.addCurve(
                    to: CGPoint(x: 24 * scaleX, y: 12 * scaleY),
                    control1: CGPoint(x: 20.04 * scaleX, y: 21.8 * scaleY),
                    control2: CGPoint(x: 24 * scaleX, y: 17.31 * scaleY)
                )
                p.addCurve(
                    to: CGPoint(x: 12 * scaleX, y: 0),
                    control1: CGPoint(x: 24 * scaleX, y: 5.37 * scaleY),
                    control2: CGPoint(x: 18.63 * scaleX, y: 0)
                )
                p.closeSubpath()
            }
            .fill(Color.white)
        }
    }
}
