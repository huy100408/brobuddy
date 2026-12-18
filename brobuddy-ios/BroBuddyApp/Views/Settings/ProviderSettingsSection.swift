import SwiftUI

// MARK: - AI provider + autonomy (cards and their API actions)

extension SettingsView {
    var aiProviderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent(tx("Key", "Khóa")) {
                if providerSettings.apiKeyConfigured {
                    Label("Configured in Keychain", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                } else {
                    Text(tx("No key (on this computer)", "Không cần khóa (trên máy này)"))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(tx("AI address (base URL)", "Địa chỉ AI (base URL)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("http://127.0.0.1:20128/v1", text: $providerBaseURL)
                    .settingsField()
            }

            AppleSegmentedControl(
                selection: $providerProtocol,
                items: ProviderProtocol.allCases.map { proto in
                    AppleSegmentedItem(proto, title: proto.displayName)
                },
                controlHeight: 32
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tx("API key", "Khóa API"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if providerSettings.apiKeyConfigured && !clearApiKeyOnSave {
                        Button(tx("Clear saved key", "Xóa khóa đã lưu")) {
                            clearApiKeyOnSave = true
                            providerApiKey = ""
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                    }
                }

                SecureField(
                    providerSettings.apiKeyConfigured && !clearApiKeyOnSave
                        ? "•••••••••••••••• (Saved in Keychain)"
                        : tx("Enter API key or leave blank", "Nhập khóa API hoặc để trống"),
                    text: $providerApiKey
                )
                .settingsField()

                if clearApiKeyOnSave {
                    Text(tx("The key is cleared when you save.", "Khóa sẽ bị xóa khi bạn lưu."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tx("Model", "Mô hình"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        discoverModels()
                    } label: {
                        HStack(spacing: 4) {
                            if isDiscoveringModels {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(tx("Find models", "Tìm mô hình"))
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .disabled(isDiscoveringModels)
                }

                TextField("gemini-3.8-flash-high, gpt-4o, claude-opus-5-5", text: $providerModel)
                    .settingsField()

                if !discoveredModels.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(discoveredModels) { model in
                                Button(model.id) {
                                    providerModel = model.id
                                }
                                .settingsButton()
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    saveProviderSettings()
                } label: {
                    if isSavingSettings {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(tx("Save AI", "Lưu AI"))
                    }
                }
                .settingsPrimaryButton()
                .disabled(isSavingSettings)

                Button {
                    testAIConnection()
                } label: {
                    if isTestingAI {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(tx("Test", "Kiểm tra"))
                    }
                }
                .settingsButton()
                .disabled(isTestingAI)
            }

            if let result = aiTestResult {
                HStack(spacing: 8) {
                    Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(result.success ? .green : .red)
                    Text(result.response ?? result.error ?? (result.success ? tx("It works!", "Hoạt động tốt!") : tx("Test failed", "Kiểm tra thất bại")))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    var autonomousModulesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $safeMode) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tx("Safe mode", "Chế độ an toàn"))
                        .font(.body.weight(.medium))
                    Text(safeMode
                         ? tx("On: BroBuddy only answers, searches the web, and runs simple commands (weather, time, routes, charts, music, open apps, volume). No terminal, files, screen, typing or personal data.",
                              "Bật: BroBuddy chỉ trả lời, tìm trên web và chạy lệnh đơn giản (thời tiết, giờ, đường đi, biểu đồ, nhạc, mở ứng dụng, âm lượng). Không terminal, tệp, màn hình, gõ phím hay dữ liệu cá nhân.")
                         : tx("Off: BroBuddy can use every tool you allow below.", "Tắt: BroBuddy được dùng mọi công cụ bạn cho phép bên dưới."))
                        .font(.subheadline)
                        .foregroundStyle(safeMode ? Color.green : Color.secondary)
                }
            }
            .onChange(of: safeMode) { _ in saveProviderSettings() }

            Divider()

            Toggle(isOn: $computerUseEnabled) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tx("Use the Mac (screen and typing)", "Dùng máy Mac (màn hình và gõ phím)"))
                        .font(.body.weight(.medium))
                    Text(computerUseEnabled ? tx("On: BroBuddy may look at the screen and type for you.", "Bật: BroBuddy được xem màn hình và gõ giúp bạn.") : tx("Off: chat only, no screen.", "Tắt: chỉ trò chuyện, không xem màn hình."))
                        .font(.subheadline)
                        .foregroundStyle(computerUseEnabled ? Color.green : Color.secondary)
                }
            }
            .onChange(of: computerUseEnabled) { _ in saveProviderSettings() }

            if computerUseEnabled {
                Label(tx("BroBuddy prefers shortcuts and app commands over clicking on screen spots.", "BroBuddy ưu tiên phím tắt và lệnh của ứng dụng thay vì bấm vào vị trí trên màn hình."), systemImage: "checkmark.shield.fill")
                    .font(.footnote)
                    .foregroundStyle(.blue)
            }


            #if os(macOS)
            // Retired auto-approve/turbo toggles are gone (server ignores them). The sudo password is
            // desktop-only: a paired phone on plain HTTP is refused (403), so the iPhone never shows it.
            Divider()

            // Mac Administrator Password (for automated sudo execution)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mac Administrator Password")
                            .font(.body.weight(.medium))
                        Text("Used exclusively for commands requiring sudo. Securely stored in macOS Keychain.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if providerSettings.macAdminPasswordConfigured {
                        Label("Saved", systemImage: "lock.shield.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                }

                HStack(spacing: 8) {
                    SecureField(
                        providerSettings.macAdminPasswordConfigured
                            ? "•••••••••••••••• (Stored in Keychain)"
                            : "Enter Mac admin password",
                        text: $macAdminPassword
                    )
                    .settingsField()

                    if !macAdminPassword.isEmpty {
                        Button("Save") {
                            pendingAdminPasswordToSave = macAdminPassword
                            showAdminConsentAlert = true
                        }
                        .settingsPrimaryButton()
                        .controlSize(.small)
                    } else if providerSettings.macAdminPasswordConfigured {
                        Button("Remove") {
                            clearAdminPassword()
                        }
                        .settingsButton()
                        .controlSize(.small)
                        .foregroundStyle(.red)
                    }
                }

                if providerSettings.macAdminPasswordConfigured {
                    Text("BroBuddy will automatically pipe this password to sudo commands so they execute without interactive prompts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .padding(.vertical, 4)
    }

    // MARK: API actions

    func fetchProviderSettings() {
        Task {
            do {
                let current = try await apiClient.getProviderSettings(using: settings)
                await MainActor.run {
                    self.providerSettings = current
                    self.providerBaseURL = current.baseURL
                    self.providerProtocol = current.protocol
                    self.providerModel = current.model
                    self.computerUseEnabled = current.computerUseEnabled
                    self.turboMode = current.turboMode
                    self.autoApprove = current.autoApprove
                    self.safeMode = current.safeMode
                    self.kokoroVoice = current.kokoroVoice
                    self.ttsEngine = current.ttsEngine
                    self.honorific = ["Sir", "Ma'am"].contains(current.honorific) ? current.honorific : "Custom"
                    if self.honorific == "Custom" { self.customHonorific = current.honorific }
                    self.fishModel = current.fishModel
                    self.fishReferenceID = current.fishReferenceID
                    self.voiceSettingsLoaded = true
                }
            } catch {
                await MainActor.run {
                    self.voiceSettingsLoaded = true
                }
            }
        }
    }

    func saveProviderSettings() {
        isSavingSettings = true
        aiSettingsFeedback = ""
        Task {
            let keyToSave: String? = clearApiKeyOnSave ? "" : (providerApiKey.isEmpty ? nil : providerApiKey)
            let payload = ProviderUpdatePayload(
                baseURL: providerBaseURL,
                protocolType: providerProtocol,
                model: providerModel,
                computerUseEnabled: computerUseEnabled,
                turboMode: turboMode,
                autoApprove: autoApprove,
                safeMode: safeMode,
                ttsEngine: ttsEngine,
                kokoroVoice: kokoroVoice,
                fishModel: fishModel,
                fishReferenceID: fishReferenceID,
                honorific: honorific == "Custom" ? customHonorific : honorific,
                apiKey: keyToSave
            )
            do {
                let updated = try await apiClient.updateProviderSettings(payload, using: settings)
                await MainActor.run {
                    self.providerSettings = updated
                    self.providerApiKey = ""
                    self.clearApiKeyOnSave = false
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "AI configuration saved successfully."
                }
            } catch {
                await MainActor.run {
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "Failed to save AI config: \(error.localizedDescription)"
                }
            }
        }
    }

    func confirmAndSaveAdminPassword() {
        guard !pendingAdminPasswordToSave.isEmpty else { return }
        isSavingSettings = true
        aiSettingsFeedback = ""
        let passwordToSave = pendingAdminPasswordToSave
        pendingAdminPasswordToSave = ""
        Task {
            let payload = ProviderUpdatePayload(
                baseURL: providerBaseURL,
                protocolType: providerProtocol,
                model: providerModel,
                computerUseEnabled: computerUseEnabled,
                turboMode: turboMode,
                autoApprove: autoApprove,
                safeMode: safeMode,
                ttsEngine: ttsEngine,
                kokoroVoice: kokoroVoice,
                fishModel: fishModel,
                fishReferenceID: fishReferenceID,
                honorific: honorific == "Custom" ? customHonorific : honorific,
                macAdminPassword: passwordToSave,
                adminConsentAccepted: true
            )
            do {
                let updated = try await apiClient.updateProviderSettings(payload, using: settings)
                await MainActor.run {
                    self.providerSettings = updated
                    self.macAdminPassword = ""
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "Mac administrator password saved securely in Keychain."
                }
            } catch {
                await MainActor.run {
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "Failed to save Mac admin password: \(error.localizedDescription)"
                }
            }
        }
    }

    func clearAdminPassword() {
        isSavingSettings = true
        aiSettingsFeedback = ""
        Task {
            let payload = ProviderUpdatePayload(
                baseURL: providerBaseURL,
                protocolType: providerProtocol,
                model: providerModel,
                computerUseEnabled: computerUseEnabled,
                turboMode: turboMode,
                autoApprove: autoApprove,
                safeMode: safeMode,
                ttsEngine: ttsEngine,
                kokoroVoice: kokoroVoice,
                fishModel: fishModel,
                fishReferenceID: fishReferenceID,
                honorific: honorific == "Custom" ? customHonorific : honorific,
                clearMacAdminPassword: true
            )
            do {
                let updated = try await apiClient.updateProviderSettings(payload, using: settings)
                await MainActor.run {
                    self.providerSettings = updated
                    self.macAdminPassword = ""
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "Mac administrator password removed from Keychain."
                }
            } catch {
                await MainActor.run {
                    self.isSavingSettings = false
                    self.aiSettingsFeedback = "Failed to remove Mac admin password: \(error.localizedDescription)"
                }
            }
        }
    }

    func testAIConnection() {
        isTestingAI = true
        aiTestResult = nil
        Task {
            do {
                let result = try await apiClient.testProvider(using: settings)
                await MainActor.run {
                    self.aiTestResult = result
                    self.isTestingAI = false
                }
            } catch {
                await MainActor.run {
                    self.aiTestResult = ProviderTestResponse(success: false, error: "Connection error: \(error.localizedDescription)")
                    self.isTestingAI = false
                }
            }
        }
    }

    func discoverModels() {
        isDiscoveringModels = true
        Task {
            do {
                let models = try await apiClient.discoverProviderModels(using: settings)
                await MainActor.run {
                    self.discoveredModels = models
                    self.isDiscoveringModels = false
                }
            } catch {
                await MainActor.run {
                    self.isDiscoveringModels = false
                }
            }
        }
    }
}
