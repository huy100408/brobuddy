import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct TypingDotsAnimation: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    let offset = sin(t * 5.0 - Double(i) * 0.8)
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5, height: 5)
                        .opacity(0.35 + 0.65 * max(0, offset))
                        .offset(y: -3.0 * max(0, offset))
                }
            }
        }
    }
}

struct CommandBarTypewriterPrompt: View {
    /// Suggestions for a computer that BroBuddy can control.
    private static let computerPrompts = [
        "Ask BroBuddy anything…",
        "What is currently on my screen?",
        "Search the web for latest AI news…",
        "Play Back in Black on Spotify…",
        "Check system telemetry & battery…",
        "Create an automation script…"
    ]
    /// A phone with no computer cannot see a screen or run tools, so it only suggests what it really does (App Store 2.3).
    private static let phonePrompts = [
        "Ask BroBuddy anything…",
        "Search the web for the latest news…",
        "What's the weather in Hanoi today?",
        "Explain something to me simply…",
        "Help me write a short message…"
    ]

    /// Filled on appear (the pairing check reads the Keychain, so it is not repeated on every redraw).
    @State private var prompts = ["Ask BroBuddy anything…"]

    @State private var phraseIndex = 0
    @State private var charCount = 0
    @State private var cursorVisible = true
    @State private var task: Task<Void, Never>?
    @ObservedObject private var visibility = AppVisibility.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The typewriter wakes the main actor every 25-55 ms; stop it when nobody can see it.
    private var animating: Bool { visibility.isLive && !reduceMotion }

    var body: some View {
        HStack(spacing: 2) {
            Text(currentSubstring)
                .font(.system(size: 15))
                .foregroundColor(.secondary.opacity(0.85))
            Rectangle()
                .fill(Color.accentColor.opacity(cursorVisible ? 0.75 : 0))
                .frame(width: 1.5, height: 16)
        }
        .allowsHitTesting(false)
        .onAppear {
            #if os(iOS)
            prompts = PairingStore.isPairedValid() ? Self.computerPrompts : Self.phonePrompts
            #else
            prompts = Self.computerPrompts
            #endif
            syncAnimation()
        }
        .onChange(of: animating) { _ in syncAnimation() }
        .onDisappear {
            task?.cancel()
        }
    }

    private func syncAnimation() {
        if animating {
            startAnimation()
        } else {
            task?.cancel()
            // Static, complete prompt instead of a frozen half-typed one.
            charCount = prompts[phraseIndex % prompts.count].count
            cursorVisible = false
        }
    }

    private var currentSubstring: String {
        let full = prompts[phraseIndex % prompts.count]
        let length = min(charCount, full.count)
        let endIdx = full.index(full.startIndex, offsetBy: length)
        return String(full[..<endIdx])
    }

    /// Types a phrase in once, then holds it still. Phrases rotate slowly. The old loop typed,
    /// blinked and deleted forever, waking the main actor 20-40 times a second for decoration.
    private func startAnimation() {
        task?.cancel()
        task = Task {
            while !Task.isCancelled {
                let full = prompts[phraseIndex % prompts.count]
                for i in 1...full.count {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        charCount = i
                        cursorVisible = true
                    }
                    try? await Task.sleep(nanoseconds: 55_000_000)
                }
                // Hold the finished phrase (static cursor), then move to the next one.
                try? await Task.sleep(nanoseconds: 9_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    charCount = 0
                    phraseIndex = (phraseIndex + 1) % prompts.count
                }
            }
        }
    }
}

struct HUDCommandBar: View {
    @Binding var text: String
    @Binding var attachments: [FileAttachment]
    var placeholder: String = "Ask BroBuddy anything…"
    var onSubmit: () -> Void
    @FocusState private var isFocused: Bool
    @State private var showFilePicker: Bool = false

    public init(
        text: Binding<String>,
        attachments: Binding<[FileAttachment]> = .constant([]),
        placeholder: String = "Ask BroBuddy anything…",
        onSubmit: @escaping () -> Void
    ) {
        self._text = text
        self._attachments = attachments
        self.placeholder = placeholder
        self.onSubmit = onSubmit
    }

    private var hasContent: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty || !attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Attached Files Pill Tray
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { file in
                            HStack(spacing: 6) {
                                Image(systemName: file.iconName)
                                    .font(.system(size: 11))
                                    .foregroundColor(BroBuddyTheme.cyanPrimary)
                                Text(file.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Text(file.formattedSize)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                Button {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                        attachments.removeAll { $0.id == file.id }
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Command Capsule Bar
            HStack(spacing: 10) {
                // File Attachment Paperclip Button
                Button {
                    pickFile()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(!attachments.isEmpty ? BroBuddyTheme.cyanPrimary : (isFocused ? .accentColor : .secondary))
                        .scaleEffect(!attachments.isEmpty ? 1.1 : 1.0)
                        .padding(6)
                        .background(
                            Circle()
                                .fill(!attachments.isEmpty ? BroBuddyTheme.cyanPrimary.opacity(0.15) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("Attach file (documents, code, images, data)")

                ZStack(alignment: .leading) {
                    if text.isEmpty && attachments.isEmpty {
                        CommandBarTypewriterPrompt()
                    }

                    TextField("", text: $text)
                        .font(.system(size: 15))
                        .foregroundColor(.primary)
                        #if os(iOS)
                        .textInputAutocapitalization(.sentences)
                        #endif
                        .disableAutocorrection(false)
                        .focused($isFocused)
                        .onSubmit(onSubmit)
                        .textFieldStyle(.plain)
                }

                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onSubmit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundColor(hasContent ? .accentColor : Color.secondary.opacity(0.35))
                        .scaleEffect(hasContent ? 1.05 : 1.0)
                }
                .buttonStyle(.plain)
                .disabled(!hasContent)
                .animation(.easeInOut(duration: 0.15), value: hasContent)
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(isFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 12, y: 4)
        }
        #if os(iOS)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.item, .content, .data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    if url.startAccessingSecurityScopedResource() {
                        defer { url.stopAccessingSecurityScopedResource() }
                        if let att = FileAttachment.from(url: url) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                                attachments.append(att)
                            }
                        }
                    }
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let att = FileAttachment.from(url: url) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                        attachments.append(att)
                    }
                }
            }
        }
    }
    #else
    private func pickFile() {
        showFilePicker = true
    }
    #endif
}

extension View {
    /// Frosted panel shared by every HUD info card.
    func hudGlass() -> some View {
        self
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 14, y: 5)
    }
}

/// Top-right status. Apple Widget style glass panel.
struct HUDCornerPanel: View {
    let linked: Bool
    let fps: Double
    let voice: String
    let state: String
    let music: MusicPayload?
    /// Phone layout: one-row pill that expands to the full card on tap.
    var compact: Bool = false
    /// True while the screen stream is delivering frames (pill shows fps only then).
    var streaming: Bool = false
    @State private var expanded = false

    var body: some View {
        if compact && !expanded {
            pill
        } else {
            fullCard
                .onTapGesture { if compact { withAnimation(.easeInOut(duration: 0.2)) { expanded = false } } }
                .accessibilityAddTraits(compact ? .isButton : [])
                .accessibilityHint(compact ? "Collapse status" : "")
        }
    }

    private var playing: Bool { (music?.track.isEmpty == false) }
    private var micOn: Bool { voice == "Speaking" }

    private var summary: String {
        var parts = [linked ? "Online" : "Offline", state, micOn ? "Speaking" : "Quiet"]
        if streaming { parts.append(String(format: "%.0f frames per second", fps)) }
        if let m = music, !m.track.isEmpty { parts.append("Playing " + m.track) }
        return parts.joined(separator: ", ")
    }

    private var pill: some View {
        HStack(spacing: 6) {
            Circle().fill(linked ? Color.green : Color.red).frame(width: 7, height: 7)
            Text(linked ? "Online" : "Offline")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Image(systemName: micOn ? "waveform" : "mic.slash")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            if streaming {
                Text(String(format: "%.0f fps", fps))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            if let m = music, !m.track.isEmpty {
                Text(m.track)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .contentShape(Capsule())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { expanded = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Expand status")
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(linked ? Color.green : Color.red)
                    .frame(width: 8, height: 8)
                Text(linked ? "Online" : "Offline")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
                Spacer(minLength: 8)
                Text(state)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 14) {
                label("waveform", voice)
                label("display", String(format: "%.0f fps", fps))
            }
            Divider().opacity(0.4)
            if let music, !music.track.isEmpty {
                Text(music.track)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                Text(music.app + (music.artist.isEmpty ? "" : " · " + music.artist))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            } else {
                Text("Nothing playing")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
        .hudGlass()
    }

    private func label(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.primary)
        }
    }
}

/// Cards arrive from below, each a beat after the last, then settle.
struct HUDCardEntrance: ViewModifier {
    let index: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 18)
            .onAppear {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.82).delay(Double(index) * 0.06)) {
                    shown = true
                }
            }
    }
}

struct HUDStatusBars: View {
    let state: OrbVoiceState
    @ObservedObject private var visibility = AppVisibility.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Bars only need to move while the agent is doing something visible; asleep/idle they
    /// hold still, as do hidden, inactive and Reduce Motion states.
    private var animating: Bool {
        visibility.isLive && !reduceMotion && state != .idle && state != .offline
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !animating)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let duration: Double = {
                switch state {
                case .idle: return 3.0
                case .listening: return 1.3
                case .thinking: return 2.0
                case .speaking: return 0.45
                case .offline: return 3.0
                }
            }()
            let opacity: Double = {
                switch state {
                case .idle: return 0.3
                case .listening: return 0.7
                case .thinking: return 0.5
                case .speaking: return 1.0
                case .offline: return 0.25
                }
            }()
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<12, id: \.self) { i in
                    let phase = (t / duration + Double(i) * 0.08).truncatingRemainder(dividingBy: 1.0)
                    let wave = 0.25 + 0.75 * abs(sin(phase * .pi))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(
                            LinearGradient(colors: [BroBuddyHUD.ice, BroBuddyHUD.electric], startPoint: .top, endPoint: .bottom)
                        )
                        .frame(width: 3, height: 24 * wave)
                        .opacity(opacity)
                }
            }
        }
    }
}
