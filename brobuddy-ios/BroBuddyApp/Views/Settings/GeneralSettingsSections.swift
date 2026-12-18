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
        macBody
        #if os(iOS)
        .fileImporter(isPresented: $showPhotoPicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first, url.startAccessingSecurityScopedResource() {
                defer { url.stopAccessingSecurityScopedResource() }
                if let data = try? Data(contentsOf: url) { customStore.setCustomAvatar(from: data) }
            }
        }
        #endif
    }

    /// Pick a BroBuddy pose (or your own photo).
    private var macBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(PhoneLook.on && UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi"
                 ? "Chọn một gương mặt BroBuddy, hoặc dùng ảnh của bạn." : "Pick a BroBuddy face, or use your own photo.")
                .font(Buddy.text(PhoneLook.on ? 14 : 12.5)).foregroundStyle(Buddy.inkSoft)
            PhoneRow(spacing: 12) {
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
                    Button { pickCustomPhoto() } label: {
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
            }
        }
    }

    private func pickCustomPhoto() {
        #if os(iOS)
        showPhotoPicker = true
        #else
        pickCustomPhotoMac()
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
        // BroBuddy themes as swatch chips; every swatch has a ring so none vanishes on white.
        PhoneRow(spacing: 10) {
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
                    .padding(.horizontal, 12).frame(height: PhoneLook.on ? 44 : 34)
                    .background(Capsule().fill(on ? accent.primaryColor.opacity(0.14) : Buddy.surfaceSoft))
                    .overlay(Capsule().strokeBorder(on ? accent.primaryColor : Buddy.line, lineWidth: on ? 1.5 : 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(BuddyPressStyle())
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
    }
}

/// One fixed row on the Mac; on the iPhone the chips wrap onto new lines instead of being cut off.
struct PhoneRow<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content
    var body: some View {
        let layout = PhoneLook.on ? AnyLayout(PhoneFlowLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout { content() }
    }
}

/// Left-aligned wrapping row (iOS 16 Layout).
struct PhoneFlowLayout: Layout {
    var spacing: CGFloat

    init(spacing: CGFloat) { self.spacing = spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map { $0.height }.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if size.width == 0 && size.height == 0 { continue } // spacers
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if extra > width && !rows[rows.count - 1].items.isEmpty {
                rows.append(Row(items: [index], width: size.width, height: size.height))
            } else {
                rows[rows.count - 1].items.append(index)
                rows[rows.count - 1].width = extra
                rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            }
        }
        return rows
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
    static var appearanceItems: [AppleSegmentedItem<String>] { phoneAppearanceItems }
    #endif

    /// iPhone: porcelain-sky "Light" and the "Twilight" dark look, in the app language.
    static var phoneAppearanceItems: [AppleSegmentedItem<String>] {
        let vi = UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi"
        return [AppleSegmentedItem("light", title: vi ? "Sáng" : "Light", icon: "sun.max.fill"),
                AppleSegmentedItem("dark", title: vi ? "Tối" : "Dark", icon: "moon.fill")] // "Twilight" is a theme chip
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppleSegmentedControl(
                selection: $settings.appearance,
                items: PhoneLook.on ? Self.phoneAppearanceItems : Self.appearanceItems,
                controlHeight: PhoneLook.on ? 40 : 32,
                fullWidth: PhoneLook.on || Self.fullWidthAppearance
            )
            .onChange(of: settings.appearance) { _ in
                KeychainHelper.saveConnectionSettings(settings)
            }
            #if os(macOS)
            .fixedSize()
            #endif

            #if !os(macOS)
            Divider().overlay(Buddy.line)
            ChatBehaviourCard(settings: $settings, vi: UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi")
            #endif
        }
        .padding(.vertical, 4)
    }
}

/// The two chat-behaviour switches, in plain words (Mac card, iPhone Look and chat).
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
                    Label("Knowledge", systemImage: "point.3.connected.trianglepath.dotted")
                        .frame(maxWidth: .infinity)
                }
                .settingsButton()
            }
        }
        .padding(.vertical, 4)
    }
}
