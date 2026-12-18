import SwiftUI

struct OnboardingView: View {
    var settings: ServerConnectionSettings
    @ObservedObject var language: LanguageManager
    var onComplete: () -> Void
    @State private var step = 0
    @State private var name = UserDefaults.standard.string(forKey: "jarvis.userName") ?? ""
    @State private var address = UserDefaults.standard.string(forKey: "jarvis.addressChoice") ?? "Name only"
    // Stored pronouns are validated sets only; empty means "Prefer not to say" in the picker.
    @State private var pronouns = ProfilePreferences.pickerPronounLabel(
        UserDefaults.standard.string(forKey: ProfilePreferences.pronounsKey))
    @StateObject private var permissions = OnboardingPermissionService()
    @StateObject private var integrations = OnboardingIntegrationsModel()
    @State private var saving = false
    @State private var profileError = ""
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.35, dampingFraction: 0.85) }
    private var subtitles: [String] {
        language.isVietnamese
            ? ["Chọn cách BroBuddy gọi bạn.", "Quyết định BroBuddy được truy cập gì.", "Tùy chỉnh giọng nói của trợ lý.", "Kết nối các công cụ vào BroBuddy."]
            : ["Choose how BroBuddy speaks to you.", "Decide what BroBuddy can access.", "Personalize the voice of your assistant.", "Bring your connected tools to BroBuddy."]
    }
    private var titles: [String] {
        language.isVietnamese
            ? ["Làm quen với BroBuddy", "Chọn quyền truy cập", "Fish Audio", "Composio"]
            : ["Make BroBuddy yours", "Choose your permissions", "Fish Audio", "Composio"]
    }
    private var stepLabel: String {
        language.isVietnamese ? "THIẾT LẬP · \(step + 1)/4" : "SETUP · \(step + 1) OF 4"
    }
    private var computerAvailable: Bool {
        #if os(iOS)
        return PairingStore.isPairedValid()
        #else
        return true
        #endif
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 10) {
                        BuddyMascot(pose: [BuddyPose.normal, .working, .coffee, .success][min(step, 3)], size: 52,
                                    animated: false, portrait: true).accessibilityHidden(true)
                        Text("BroBuddy").font(Buddy.display(20)).foregroundStyle(Buddy.ink)
                        Spacer()
                        Text(stepLabel).font(Buddy.text(13, .bold).monospacedDigit()).foregroundStyle(Buddy.accentInk)
                    }
                    .id("setup-header")
                    BuddyProgressBar(fraction: Double(step + 1) / 4).frame(height: 8)
                        .accessibilityElement().accessibilityLabel(stepLabel)
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(titles[step]).font(Buddy.display(30)).foregroundStyle(Buddy.ink).accessibilityAddTraits(.isHeader)
                            Text(subtitles[step]).font(Buddy.text(16)).foregroundStyle(Buddy.inkSoft)
                        }
                        Group {
                            if step == 0 { profile }
                            else if step == 1 { permissionRows }
                            else if computerAvailable {
                                OnboardingIntegrationCard(provider: step == 2 ? "fish" : "composio", settings: settings, model: integrations, onContinue: advance)
                                    .setupPanel()
                            } else {
                                VStack(alignment: .leading, spacing: 16) {
                                    Text(language.isVietnamese ? "Các tích hợp này chạy trên máy tính của bạn. Kết nối máy tính trong Cài đặt để thêm khóa. iPhone này không hỏi hay đổi khóa nào." : "These integrations run on your computer. Connect your computer in Settings to add local keys. No key is requested or changed on this phone.")
                                    Button { advance() } label: {
                                        Text(language.isVietnamese ? "Tiếp tục không cần máy tính" : "Continue without computer integration").setupPrimaryLabel()
                                    }.setupPrimaryAction(enabled: true)
                                }.setupPanel()
                            }
                        }.modifier(SetupEntrance(delay: 0.04))
                        VStack(spacing: 4) {
                            if step < 2 {
                                Button {
                                    if step == 0 { Task { await saveProfile() } }
                                    else { advance() }
                                } label: {
                                    Text(step == 1 ? (language.isVietnamese ? "Tiếp tục với quyền hiện tại" : "Continue with current permissions") : (language.isVietnamese ? "Tiếp tục" : "Continue")).setupPrimaryLabel()
                                }.setupPrimaryAction(enabled: !saving && (step != 0 || OnboardingState.validName(name)))
                            }
                            if step > 0 {
                                Button { withAnimation(motion) { step -= 1 } } label: {
                                    Text(language.isVietnamese ? "Quay lại" : "Back").font(Buddy.text(16, .bold)).foregroundStyle(Buddy.accentInk)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }.buttonStyle(.plain).disabled(step >= 2 && integrations.busy)
                            }
                        }.modifier(SetupEntrance(delay: 0.08))
                    }
                    .id(step)
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                }
                .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            #if os(iOS)
            .setupKeyboardDismissal()
            #else
            .frame(minHeight: 480)
            #endif
            .onChange(of: step) { _ in scroll.scrollTo("setup-header", anchor: .top) }
        }
        .background(BuddySkyBackground())
        .foregroundStyle(Buddy.ink)
        .tint(Buddy.accent)
        .fontDesign(.rounded)
        .interactiveDismissDisabled()
        .task {
            if ["Sir", "Ma'am"].contains(address) { address = "Name only" } // legacy titles are not offered any more
            await permissions.refresh(settings: settings)
            if computerAvailable { await integrations.refresh(settings: settings) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await permissions.refresh(settings: settings) } }
        }
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 16) {
            LabeledContent(language.isVietnamese ? "Ngôn ngữ" : "Language") {
                Picker(language.isVietnamese ? "Ngôn ngữ" : "Language", selection: language.binding) {
                    Text("English").tag("en")
                    Text("Tiếng Việt").tag("vi")
                }
                .labelsHidden()
            }.frame(minHeight: 44)
            Divider()
            Text(language.isVietnamese ? "Tên của bạn" : "Preferred name").font(.headline)
            TextField("", text: $name, prompt: Text(language.isVietnamese ? "Tên của bạn" : "Preferred name")
                .foregroundColor(Buddy.inkFaint))
                .accessibilityLabel(language.isVietnamese ? "Tên của bạn" : "Preferred name")
                .phoneField()
                #if os(iOS)
                .setupInput()
                #endif
            Text(language.isVietnamese ? "Dùng chữ cái, khoảng trắng, dấu nháy hoặc gạch nối (tối đa 28 ký tự)." : "Use letters, spaces, apostrophes or hyphens (up to 28 characters).")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            LabeledContent(language.isVietnamese ? "Cách xưng hô" : "Form of address") {
                Picker(language.isVietnamese ? "Cách xưng hô" : "Form of address", selection: $address) {
                    Text(language.isVietnamese ? "Gọi tên tôi" : "Use my name").tag("Name only")
                    if language.isVietnamese {
                        Text("Anh + tên").tag("Anh")
                        Text("Chị + tên").tag("Chị")
                        Text("Bạn + tên").tag("Bạn")
                    }
                }
                .labelsHidden()
            }.frame(minHeight: 44)
            LabeledContent(language.isVietnamese ? "Đại từ (không bắt buộc)" : "Pronouns (optional)") {
                Picker(language.isVietnamese ? "Đại từ (không bắt buộc)" : "Pronouns (optional)", selection: $pronouns) {
                    ForEach(["Prefer not to say", "they/them", "she/her", "he/him"], id: \.self) {
                        Text(language.isVietnamese && $0 == "Prefer not to say" ? "Không muốn nói" : $0)
                    }
                }
                .labelsHidden()
            }.frame(minHeight: 44)
            if !profileError.isEmpty { Text(profileError).foregroundStyle(Buddy.coral) }
        }
        .pickerStyle(.menu)
        .controlSize(.large)
        .setupPanel()
        .onChange(of: language.appLanguage) { _ in address = "Name only" }
    }

    private var permissionRows: some View {
        VStack(alignment: .leading, spacing: 16) {
            #if os(iOS)
            Text(language.isVietnamese ? "Mỗi quyền đều không bắt buộc. Chỉ cấp những gì bạn muốn dùng: micro và nhận dạng giọng nói để nói chuyện với BroBuddy, thông báo để nhận lời nhắc cần đồng ý. Bạn có thể đổi sau trong Cài đặt iOS." : "Each permission is optional. Grant only what you want to use: the microphone and speech recognition for talking to BroBuddy, and notifications for approval alerts. You can change them later in iOS Settings.")
                .font(.callout).foregroundStyle(.secondary)
            #else
            Text("Each permission is optional. Grant only what you want to use. Calendar and Reminders here apply to this app; computer tools may also request access for the server process.")
                .font(.callout).foregroundStyle(.secondary)
            #endif
            ForEach(OnboardingPermissionService.permissions, id: \.id) { item in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        Text(item.reason).font(.callout).foregroundStyle(.secondary)
                        Text(permissions.statuses[item.id] ?? "Checking…").font(.caption)
                    }
                    Spacer()
                    #if os(iOS)
                    if item.id != "accessibility" && item.id != "screen" {
                        Button("Grant") { Task { await permissions.grant(item.id, settings: settings) } }
                            .buttonStyle(.bordered).controlSize(.large)
                            .accessibilityLabel("Grant \(item.title) access")
                    }
                    #else
                    Button("Grant") { Task { await permissions.grant(item.id, settings: settings) } }
                        .controlSize(.large)
                    #endif
                }
                .setupPanel()
            }
            #if os(macOS)
            if let path = permissions.server.status?.grantPath {
                Text("For Accessibility and Screen Recording, add the server process: \(path)").font(.caption)
                Button("Show server in Finder") { permissions.server.revealProcess() }
                if permissions.server.canRestartServer {
                    Button("Restart server after granting") { permissions.server.restartServer() }
                }
            }
            #endif
            Button { Task { await permissions.refresh(settings: settings) } } label: {
                Label(language.isVietnamese ? "Kiểm tra lại quyền" : "Refresh permission status", systemImage: "arrow.clockwise").frame(minHeight: 44)
            }
        }
    }

    private func saveProfile() async {
        guard OnboardingState.validName(name) else { return }
        saving = true
        defer { saving = false }
        let defaults = UserDefaults.standard
        let draft = ProfilePreferences.draft(
            name: name,
            isVietnamese: language.isVietnamese,
            addressChoice: address,
            pronouns: pronouns,
            existingHonorific: defaults.string(forKey: ProfilePreferences.honorificKey),
            existingViPrefix: defaults.string(forKey: ProfilePreferences.viAddressPrefixKey)
        )
        // Save on this device first; an unreachable computer must not block setup.
        ProfilePreferences.store(draft, addressChoice: address, defaults: defaults)
        defaults.set(computerAvailable, forKey: ProfilePreferences.pendingSyncKey)
        defaults.set(language.isVietnamese, forKey: ProfilePreferences.pendingSyncVietnameseKey)
        if computerAvailable {
            await ProfilePreferences.syncPendingIfNeeded(settings: settings, defaults: defaults)
        }
        profileError = ""
        withAnimation(motion) { step = 1 }
    }

    private func advance() {
        if step < 3 { withAnimation(motion) { step += 1 } }
        else {
            UserDefaults.standard.set(true, forKey: "jarvis.honorificOnboarded")
            UserDefaults.standard.set(true, forKey: "jarvis.onboardingCompleted")
            onComplete()
        }
    }
}

struct OnboardingIntegrationCard: View {
    let provider: String
    let settings: ServerConnectionSettings
    @ObservedObject var model: OnboardingIntegrationsModel
    var onContinue: (() -> Void)? = nil
    @State private var key = ""
    @State private var confirmDisable = false

    private var title: String { provider == "fish" ? "Fish Audio" : "Composio" }
    private var vi: Bool { UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" }
    private func tx(_ en: String, _ vn: String) -> String { vi ? vn : en }
    private var isPhoneSetup: Bool {
        #if os(iOS)
        return onContinue != nil
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(provider == "fish" ? tx("Use your saved Fish voice for greetings and replies.", "Dùng giọng Fish đã lưu để chào và trả lời.")
                                    : tx("Connect tools from your accounts through Composio.", "Kết nối công cụ từ các tài khoản của bạn qua Composio."))
            if isPhoneSetup {
                Text(provider == "fish"
                     ? tx("You can finish setup without a key. Fish Audio can restore from your account after Google sign-in. This optional card manages the paired computer, not this phone.",
                          "Bạn có thể xong thiết lập mà không cần khóa. Fish Audio có thể khôi phục từ tài khoản sau khi đăng nhập Google. Thẻ này quản lý máy tính đã ghép, không phải iPhone.")
                     : tx("Computer integrations are optional. You can add them later in Settings.", "Tích hợp máy tính không bắt buộc. Bạn có thể thêm sau trong Cài đặt."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                #if os(macOS)
                Text("Keys stay in this Mac's Keychain. Validation sends this key only to \(provider == "fish" ? "Fish Audio" : "Composio").")
                    .font(.callout).foregroundStyle(.secondary)
                #else
                Text(tx("Keys are saved in your computer's local Keychain. When you are signed in, the Fish Audio key is also stored encrypted in your BroBuddy account so your other devices get it; Composio keys stay on this computer. Validation sends this key only to \(title).",
                        "Khóa được lưu trong Keychain của máy tính. Khi bạn đăng nhập, khóa Fish Audio cũng được mã hóa trong tài khoản BroBuddy để các thiết bị khác dùng; khóa Composio ở lại trên máy tính. Khi kiểm tra, khóa chỉ được gửi tới \(title)."))
                    .font(.callout).foregroundStyle(.secondary)
                #endif
            }
            if let status = model.status(for: provider) {
                Text(status.configured ? tx("Set up · \(status.hint)", "Đã thiết lập · \(status.hint)") : tx("Not set up yet", "Chưa thiết lập"))
                    .font(.callout.bold())
            } else { Text(tx("Status unavailable", "Chưa xem được trạng thái")).foregroundStyle(.secondary) }
            Text(tx("\(title) API key", "Khóa API \(title)")).font(.headline)
            SecureField(tx("Paste API key", "Dán khóa API"), text: $key)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: 44)
                #if os(iOS)
                .setupInput()
                #endif
                .autocorrectionDisabled()
            if !model.error.isEmpty { Text(model.error).foregroundStyle(Buddy.coral) }
            if model.busy { ProgressView(tx("Checking…", "Đang kiểm tra…")) }
            VStack(spacing: 8) {
                Button {
                    Task {
                        let draft = key
                        key = ""
                        if await model.change(provider, key: draft, settings: settings) { onContinue?() }
                    }
                } label: { Text(tx("Check and save", "Kiểm tra và lưu")).setupPrimaryLabel() }
                .setupPrimaryAction(enabled: !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.busy)
                if onContinue != nil {
                    if model.status(for: provider)?.configured == true {
                        Button(tx("Keep saved key", "Giữ khóa đã lưu")) { key = ""; onContinue?() }.disabled(model.busy)
                    }
                    #if os(iOS)
                    Button(tx("Skip for now", "Để sau")) {
                        key = ""
                        Task {
                            if await model.skipSetup(provider, settings: settings, onPhone: true) { onContinue?() }
                        }
                    }
                    // Deliberately remains available while an unreachable computer's status loads.
                    #else
                    Button("Skip — disable") { confirmDisable = true }.disabled(model.busy)
                    #endif
                } else {
                    Button(tx("Clear and turn off", "Xóa và tắt"), role: .destructive) { confirmDisable = true }
                        .disabled(model.busy || model.status(for: provider)?.configured != true)
                }
            }.buttonStyle(.bordered).controlSize(.large)
            Button { Task { await model.refresh(settings: settings) } } label: {
                Label(tx("Refresh status", "Làm mới trạng thái"), systemImage: "arrow.clockwise").frame(minHeight: 44)
            }.disabled(model.busy)
        }
        .confirmationDialog("Disable \(title)?", isPresented: $confirmDisable, titleVisibility: .visible) {
            Button("Disable \(title)", role: .destructive) {
                #if os(iOS)
                let removal = onContinue == nil && provider == "fish"
                    ? FishKeySync.beginComputerRemoval(settings: settings) : nil
                #endif
                Task {
                    key = ""
                    // Setup's skip stays on this device; Settings' Clear also removes the account copy.
                    if onContinue == nil && provider == "fish" {
                        #if os(macOS)
                        // The Mac has no account: clear this Mac's key only.
                        _ = await model.change(provider, settings: settings)
                        #else
                        if await removal?.value == true {
                            await model.refresh(settings: settings)
                        }
                        #endif
                        return
                    }
                    if await model.change(provider, settings: settings) { onContinue?() }
                }
            }
        } message: {
            #if os(macOS)
            Text("This removes its saved key from this Mac. You can add it again in Settings.")
            #else
            Text(onContinue == nil && provider == "fish"
                 ? "This removes the key from this computer and from your BroBuddy account, so your other devices stop using it."
                 : "This removes its saved local key. You can add it again in Settings.")
            #endif
        }
        .onDisappear { key = "" }
    }
}

extension View {
    func setupPanel() -> some View {
        padding(PhoneLook.on ? 16 : 18).frame(maxWidth: .infinity, alignment: .leading).buddySurface(radius: PhoneLook.on ? 22 : Buddy.radius)
    }

    func setupPrimaryLabel() -> some View {
        font(Buddy.text(17, .bold)).frame(maxWidth: .infinity, minHeight: 50)
    }

    /// Primary action of a setup step. Unlike `.borderedProminent`, the label keeps a
    /// readable contrast when the button is disabled.
    func setupPrimaryAction(enabled: Bool) -> some View {
        buttonStyle(SetupPrimaryButtonStyle(enabled: enabled)).disabled(!enabled)
    }
}

struct SetupPrimaryButtonStyle: ButtonStyle {
    let enabled: Bool
    func makeBody(configuration: Configuration) -> some View {
        // Disabled keeps a readable label (the soft fill, not a dimmed label, shows the state).
        configuration.label
            .font(Buddy.text(PhoneLook.on ? 17 : 15, .bold))
            .foregroundStyle(enabled ? Color.white : Buddy.ink.opacity(PhoneLook.on ? 0.8 : 0.9))
            .frame(maxWidth: .infinity, minHeight: PhoneLook.on ? 50 : 44)
            .background(Capsule().fill(enabled ? Buddy.accentStrong.opacity(configuration.isPressed ? 0.85 : 1)
                                               : (PhoneLook.on ? Buddy.accent.opacity(0.4) : Buddy.surfaceSoft))
                .shadow(color: enabled ? Buddy.accent.opacity(0.3) : .clear, radius: 10, y: 4))
    }
}

struct SetupEntrance: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0).offset(y: visible || reduceMotion ? 0 : 8)
            .onAppear {
                withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.26).delay(reduceMotion ? 0 : delay)) { visible = true }
            }
    }
}

#if os(iOS)
private enum SetupKeyboardSpace { static let name = "setup-keyboard" }
private struct SetupInputFrames: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

private struct SetupKeyboardDismissal: ViewModifier {
    @State private var inputs: [CGRect] = []
    func body(content: Content) -> some View {
        content.scrollDismissesKeyboard(.interactively)
            .contentShape(Rectangle())
            .onPreferenceChange(SetupInputFrames.self) { inputs = $0 }
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(SetupKeyboardSpace.name)).onEnded { tap in
                // Let the field place its caret; never intercept a picker or button tap.
                if !inputs.contains(where: { $0.contains(tap.location) }) {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            })
            .coordinateSpace(name: SetupKeyboardSpace.name)
    }
}

extension View {
    func setupInput() -> some View {
        self.submitLabel(.done).background(GeometryReader { geometry in
            Color.clear.preference(key: SetupInputFrames.self, value: [geometry.frame(in: .named(SetupKeyboardSpace.name))])
        })
    }
    func setupKeyboardDismissal() -> some View { modifier(SetupKeyboardDismissal()) }
}
#endif

