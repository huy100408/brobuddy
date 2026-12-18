import SwiftUI

// MARK: - AI provider + autonomy (cards and their API actions)

extension SettingsView {
    var aiProviderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Key Status") {
                if providerSettings.apiKeyConfigured {
                    Label("Configured in Keychain", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("No key (local loopback)")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("API Base URL")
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
                    Text("API Key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if providerSettings.apiKeyConfigured && !clearApiKeyOnSave {
                        Button("Clear Saved Key") {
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
                        : "Enter API key or leave blank",
                    text: $providerApiKey
                )
                .settingsField()

                if clearApiKeyOnSave {
                    Text("Key will be cleared on save.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Model Identifier")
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
                            Text("Discover")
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
                        Text("Apply AI Config")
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
                        Text("Test Connection")
                    }
                }
                .settingsButton()
                .disabled(isTestingAI)
            }

            if let result = aiTestResult {
                HStack(spacing: 8) {
                    Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(result.success ? .green : .red)
                    Text(result.response ?? result.error ?? (result.success ? "Connection verified" : "Test failed"))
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
                    Text("Safe Mode")
                        .font(.body.weight(.medium))
                    Text(safeMode
                         ? "On: BroBuddy only answers, searches the web, and runs simple commands (weather, time, routes, charts, music, open apps, volume). No terminal, files, screen, typing or personal data."
                         : "Off: BroBuddy can use every tool you allow below.")
                        .font(.subheadline)
                        .foregroundStyle(safeMode ? Color.green : Color.secondary)
                }
            }
            .onChange(of: safeMode) { _ in saveProviderSettings() }

            Divider()

            Toggle(isOn: $computerUseEnabled) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Computer Use (Screen & Input Automation)")
                        .font(.body.weight(.medium))
                    Text(computerUseEnabled ? "Active: Screenshots and system automation permitted." : "Disabled: Screen capture skipped; pure conversation mode.")
                        .font(.subheadline)
                        .foregroundStyle(computerUseEnabled ? Color.green : Color.secondary)
                }
            }
            .onChange(of: computerUseEnabled) { _ in saveProviderSettings() }

            if computerUseEnabled {
                Label("Direct accessibility automation (AppleScript System Events, keyboard shortcuts, commands) is prioritized over blind coordinate clicking.", systemImage: "bolt.shield.fill")
                    .font(.footnote)
                    .foregroundStyle(.blue)
            }

            #if os(iOS)
            Divider()

            Toggle(isOn: $autoApprove) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Autonomous Auto-Approve (Bypass Approvals)")
                            .font(.body.weight(.medium))
                        if autoApprove {
                            Text("ACTIVE")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.2))
                                .foregroundStyle(.green)
                                .clipShape(Capsule())
                        }
                    }
                    Text(autoApprove ? "Autonomous mode enabled: approval dialogs are skipped so BroBuddy executes actions seamlessly. Full audit logging remains active." : "Standard mode: sensitive system actions pause for interactive human approval.")
                        .font(.subheadline)
                        .foregroundStyle(autoApprove ? Color.green : Color.secondary)
                }
            }
            .onChange(of: autoApprove) { _ in saveProviderSettings() }

            Divider()

            Toggle(isOn: $turboMode) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Safe Turbo Mode (Streamlined Confirmations)")
                        .font(.body.weight(.medium))
                    Text(turboMode ? "Safe and reversible actions auto-run. Destructive actions still pause." : "Off: Every sensitive action pauses for explicit Approve / Deny.")
                        .font(.subheadline)
                        .foregroundStyle(turboMode ? Color.orange : Color.secondary)
                }
            }
            .onChange(of: turboMode) { _ in saveProviderSettings() }
            #endif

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
