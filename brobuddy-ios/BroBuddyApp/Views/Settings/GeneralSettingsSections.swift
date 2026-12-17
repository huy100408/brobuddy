import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: - Personalization (shares provider state with SettingsView)

extension SettingsView {
    var howShouldICallYouCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("BroBuddy greets and addresses you with this honorific.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            AppleSegmentedControl(
                selection: $honorific,
                items: [
                    AppleSegmentedItem("Sir", title: "Sir"),
                    AppleSegmentedItem("Ma'am", title: "Ma'am"),
                    AppleSegmentedItem("Custom", title: "Custom…")
                ],
                controlHeight: 32
            )

            if honorific == "Custom" {
                TextField("Enter title or name", text: $customHonorific)
                    .settingsField()
            }

            HStack {
                Spacer()
                Button {
                    saveHonorific()
                } label: {
                    if isSavingSettings {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Save Title")
                    }
                }
                .settingsPrimaryButton()
                .disabled(isSavingSettings || (honorific == "Custom" && customHonorific.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(.vertical, 4)
    }

    func saveHonorific() {
        let final = honorific == "Custom"
            ? customHonorific.trimmingCharacters(in: .whitespacesAndNewlines)
            : honorific
        guard !final.isEmpty else { return }
        isSavingSettings = true
        Task {
            let saved = providerSettings
            let payload = ProviderUpdatePayload(
                baseURL: saved.baseURL, protocolType: saved.protocol, model: saved.model,
                computerUseEnabled: saved.computerUseEnabled, turboMode: saved.turboMode,
                autoApprove: saved.autoApprove, safeMode: saved.safeMode,
                ttsEngine: saved.ttsEngine, kokoroVoice: saved.kokoroVoice,
                fishModel: saved.fishModel, fishReferenceID: saved.fishReferenceID,
                honorific: final
            )
            do {
                let updated = try await apiClient.updateProviderSettings(payload, using: settings)
                await MainActor.run {
                    self.providerSettings = updated
                    // Keep the local greeting/standalone prompt in step with the saved English address.
                    UserDefaults.standard.set(updated.honorific, forKey: ProfilePreferences.honorificKey)
                    self.honorific = ["Sir", "Ma'am"].contains(updated.honorific) ? updated.honorific : "Custom"
                    if self.honorific == "Custom" { self.customHonorific = updated.honorific }
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "BroBuddy will now address you as \(updated.honorific)."
                }
            } catch {
                await MainActor.run {
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "Title save failed: \(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - Self-contained cards (own state, no SettingsView plumbing)

struct ProfileAvatarCard: View {
    @ObservedObject private var customStore = UserCustomizationStore.shared
    @State private var showPhotoPicker: Bool = false

    var body: some View {
        #if os(macOS)
        macBody
        #else
        sharedBody
        #endif
    }

    #if os(macOS)
    /// Desktop: pick a BroBuddy pose (or your own photo).
    private var macBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick a BroBuddy face, or use your own photo.").font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft)
            HStack(spacing: 12) {
                    ForEach(UserCustomizationStore.mascotPresets, id: \.self) { preset in
                        let on = customStore.customAvatarBase64 == nil
                            && UserCustomizationStore.mascotPose(for: customStore.avatarSymbol) == UserCustomizationStore.mascotPose(for: preset)
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                customStore.removeCustomAvatar()
                                customStore.avatarSymbol = preset
                            }
                        } label: {
                            BuddyMascot(pose: UserCustomizationStore.mascotPose(for: preset), size: 56, animated: false, portrait: true)
                                .overlay(Circle().strokeBorder(on ? Buddy.accent : Buddy.line, lineWidth: on ? 2.5 : 1))
                                .padding(2)
                        }
                        .buttonStyle(BuddyPressStyle())
                        .accessibilityLabel(String(preset.dropFirst(6)))
                        .accessibilityAddTraits(on ? [.isSelected] : [])
                    }
                    // Your own photo, as the seventh tile.
                    Button { pickCustomPhotoMac() } label: {
                        Group {
                            if customStore.customAvatarBase64 != nil {
                                BroBuddyUserAvatarView(size: 56)
                            } else {
                                Image(systemName: "photo.badge.plus").font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Buddy.accent)
                                    .frame(width: 56, height: 56)
                                    .background(Circle().fill(Buddy.surfaceSoft))
                            }
                        }
                        .overlay(Circle().strokeBorder(customStore.customAvatarBase64 != nil ? Buddy.accent : Buddy.line,
                                                       style: StrokeStyle(lineWidth: customStore.customAvatarBase64 != nil ? 2.5 : 1, dash: customStore.customAvatarBase64 != nil ? [] : [3, 3])))
                        .padding(2)
                    }
                    .buttonStyle(BuddyPressStyle())
                    .help("Use a photo…")
                    .accessibilityLabel("Use a photo")
                    if customStore.customAvatarBase64 != nil {
                        Button { withAnimation { customStore.removeCustomAvatar() } } label: { Label("Remove photo", systemImage: "trash") }
                            .settingsButton()
                    }
                    Spacer(minLength: 0)
            }
        }
    }
    #endif

    private var sharedBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                BroBuddyUserAvatarView(size: 56)
                    .shadow(color: BroBuddyTheme.cyanPrimary.opacity(0.3), radius: 8)

                VStack(alignment: .leading, spacing: 4) {
                    Text(customStore.customAvatarBase64 != nil ? "Custom Photo" : "SF Symbol Preset")
                        .font(.headline)
                    Text("Select a symbol preset below or upload a custom image.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                #if os(macOS)
                Button {
                    pickCustomPhotoMac()
                } label: {
                    Label("Choose Photo…", systemImage: "photo")
                }
                .settingsButton()
                #else
                Button {
                    showPhotoPicker = true
                } label: {
                    Label("Choose Photo…", systemImage: "photo")
                }
                .settingsButton()
                #endif

                if customStore.customAvatarBase64 != nil {
                    Button(role: .destructive) {
                        withAnimation {
                            customStore.removeCustomAvatar()
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .settingsButton()
                    .help("Reset to Symbol")
                }
            }

            Divider()

            Text("PRESET SYMBOLS")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(UserCustomizationStore.presetSymbols, id: \.self) { sym in
                        let isSelected = customStore.avatarSymbol == sym && customStore.customAvatarBase64 == nil
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                customStore.removeCustomAvatar()
                                customStore.avatarSymbol = sym
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(isSelected ? BroBuddyTheme.cyanPrimary.opacity(0.2) : Color.primary.opacity(0.04))
                                    .frame(width: 44, height: 44)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(isSelected ? BroBuddyTheme.cyanPrimary : Color.clear, lineWidth: 2)
                                    )

                                Image(systemName: sym)
                                    .font(.system(size: 20))
                                    .foregroundColor(isSelected ? BroBuddyTheme.cyanPrimary : .secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.vertical, 4)
        #if os(iOS)
        .fileImporter(
            isPresented: $showPhotoPicker,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                if url.startAccessingSecurityScopedResource() {
                    defer { url.stopAccessingSecurityScopedResource() }
                    if let data = try? Data(contentsOf: url) {
                        customStore.setCustomAvatar(from: data)
                    }
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private func pickCustomPhotoMac() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image, .png, .jpeg]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            customStore.setCustomAvatar(from: data)
        }
    }
    #endif
}

struct ThemeAccentCard: View {
    @ObservedObject private var customStore = UserCustomizationStore.shared

    var body: some View {
        #if os(macOS)
        // Desktop: BroBuddy themes as swatch chips; every swatch has a ring so none vanishes on white.
        HStack(spacing: 10) {
            ForEach(BroBuddyThemeAccent.desktopOrder) { accent in
                let on = customStore.themeAccent == accent
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { customStore.themeAccent = accent }
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(accent.primaryColor).frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.14), lineWidth: 1))
                        Text(accent.displayName).font(Buddy.text(13, on ? .bold : .medium))
                            .foregroundStyle(on ? Buddy.ink : Buddy.inkSoft)
                        if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(accent.secondaryColor) }
                    }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Capsule().fill(on ? accent.primaryColor.opacity(0.14) : Buddy.surfaceSoft))
                    .overlay(Capsule().strokeBorder(on ? accent.primaryColor : Buddy.line, lineWidth: on ? 1.5 : 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        #else
        sharedBody
        #endif
    }

    private var sharedBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Select an interface accent palette.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(BroBuddyThemeAccent.allCases) { accent in
                        let isSelected = customStore.themeAccent == accent
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                customStore.themeAccent = accent
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(accent.primaryColor)
                                    .frame(width: 14, height: 14)
                                    .shadow(color: accent.primaryColor.opacity(0.4), radius: 4)

                                Text(accent.displayName)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                    .foregroundColor(isSelected ? .primary : .secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSelected ? accent.primaryColor.opacity(0.18) : Color.primary.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isSelected ? accent.primaryColor : Color.primary.opacity(0.08), lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.vertical, 4)
    }
}

struct PresentationCard: View {
    @Binding var settings: ServerConnectionSettings

    #if os(macOS)
    static let fullWidthAppearance = false
    static let appearanceItems = [
        AppleSegmentedItem("light", title: "Light", icon: "sun.max.fill"),
        AppleSegmentedItem("dark", title: "Dark", icon: "moon.fill")
    ]
    #else
    static let fullWidthAppearance = true
    static let appearanceItems = [
        AppleSegmentedItem("dark", title: "Dark", icon: "moon.fill"),
        AppleSegmentedItem("light", title: "Light", icon: "sun.max.fill")
    ]
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppleSegmentedControl(
                selection: $settings.appearance,
                items: Self.appearanceItems,
                controlHeight: 32,
                fullWidth: Self.fullWidthAppearance
            )
            .onChange(of: settings.appearance) { _ in
                KeychainHelper.saveConnectionSettings(settings)
            }
            #if os(macOS)
            .fixedSize()
            #endif

            #if !os(macOS)
            Divider()

            Toggle(isOn: $settings.hideChatOnNewCommand) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hide previous chat on new command")
                    Text("Replace the last conversation and spoken line when sending a new prompt.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: settings.hideChatOnNewCommand) { _ in
                KeychainHelper.saveConnectionSettings(settings)
            }

            Divider()

            Toggle(isOn: $settings.showTerminalInHUD) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Show terminal & tool outputs")
                    Text("Display agent thought cards, terminal runs, and tool results in the HUD feed.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .padding(.vertical, 4)
    }
}

#if os(macOS)
/// Desktop: the two chat-behaviour switches get their own card, in plain words.
struct ChatBehaviourCard: View {
    @Binding var settings: ServerConnectionSettings
    var vi: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $settings.hideChatOnNewCommand) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(vi ? "Bắt đầu gọn gàng cho mỗi câu hỏi" : "Start fresh for each question")
                    Text(vi ? "Ẩn cuộc trò chuyện trước khi bạn hỏi điều mới." : "Tuck the previous reply away when you ask something new.")
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                }
            }
            .onChange(of: settings.hideChatOnNewCommand) { _ in KeychainHelper.saveConnectionSettings(settings) }
            Divider().overlay(Buddy.line)
            Toggle(isOn: $settings.showTerminalInHUD) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(vi ? "Cho xem BroBuddy đang làm gì" : "Show what BroBuddy is doing")
                    Text(vi ? "Hiện từng bước nhỏ (ví dụ \"Đang xem màn hình\") trong cuộc trò chuyện." : "Show the small steps (like \"Looking at your screen\") in the chat.")
                        .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft)
                }
            }
            .onChange(of: settings.showTerminalInHUD) { _ in KeychainHelper.saveConnectionSettings(settings) }
        }
    }
}

#endif

struct HUDShortcutsCard: View {
    var onOpenMacScreen: (() -> Void)?
    var onOpenComms: (() -> Void)?
    var onOpenTelemetry: (() -> Void)?
    var onOpenKnowledge: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Button { onOpenMacScreen?() } label: {
                Label("Mac Screen", systemImage: "display")
                    .frame(maxWidth: .infinity)
            }
            .settingsButton()

            Button { onOpenComms?() } label: {
                Label("Voice", systemImage: "waveform")
                    .frame(maxWidth: .infinity)
            }
            .settingsButton()

            Button { onOpenTelemetry?() } label: {
                Label("Telemetry", systemImage: "waveform.path.ecg")
                    .frame(maxWidth: .infinity)
            }
            .settingsButton()

            if onOpenKnowledge != nil {
                Button { onOpenKnowledge?() } label: {
                    Label("Knowledge", systemImage: {
                        #if os(macOS)
                        return "point.3.connected.trianglepath.dotted" // the Mac's Knowledge glyph; no AI sparkles
                        #else
                        return "sparkles"
                        #endif
                    }())
                        .frame(maxWidth: .infinity)
                }
                .settingsButton()
            }
        }
        .padding(.vertical, 4)
    }
}
