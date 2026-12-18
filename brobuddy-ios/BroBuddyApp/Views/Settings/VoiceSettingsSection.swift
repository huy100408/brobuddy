import SwiftUI

// MARK: - Voice & speech (card and its API actions)

extension SettingsView {
    var ttsVoiceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tx("Reply language", "Ngôn ngữ trả lời"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            AppleSegmentedControl(
                selection: language.binding,
                items: [
                    AppleSegmentedItem("en", title: "English"),
                    AppleSegmentedItem("vi", title: "Tiếng Việt")
                ],
                controlHeight: 30
            )
            Text(tx("BroBuddy answers and speaks in this language.", "BroBuddy trả lời và nói bằng ngôn ngữ này."))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Toggle(tx("Read replies out loud", "Tự đọc câu trả lời"), isOn: $settings.autoPlayVoiceResponses)

            if phoneOnlyVoice {
                // Kokoro runs on the Mac, so the phone alone offers Fish or the iPhone voice.
                AppleSegmentedControl(
                    selection: $phoneEngine,
                    items: [
                        AppleSegmentedItem("fish", title: "Fish Audio", icon: "cloud.fill"),
                        AppleSegmentedItem("iphone", title: tx("iPhone voice", "Giọng iPhone"), icon: "iphone")
                    ],
                    controlHeight: 32
                )
            } else {
                AppleSegmentedControl(
                    selection: $ttsEngine,
                    items: [
                        AppleSegmentedItem("kokoro", title: "Kokoro (Local)", icon: "cpu"),
                        AppleSegmentedItem("fish", title: "Fish Audio (Cloud)", icon: "cloud.fill")
                    ],
                    controlHeight: 32
                )
            }

            if phoneOnlyVoice && phoneEngine == "iphone" {
                Text(tx("Uses the built-in iPhone voice. No key needed.", "Dùng giọng có sẵn của iPhone. Không cần khóa."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if !phoneOnlyVoice && ttsEngine == "kokoro" {
                AppleSegmentedControl(
                    selection: $kokoroVoice,
                    items: [
                        AppleSegmentedItem("af_heart", title: "Heart (F)"),
                        AppleSegmentedItem("af_bella", title: "Bella (F)"),
                        AppleSegmentedItem("af_nicole", title: "Nicole (F)"),
                        AppleSegmentedItem("am_fenrir", title: "Fenrir (M)")
                    ],
                    controlHeight: 30
                )
                Text(tx("Runs on your Mac. No cloud key needed.", "Chạy trên máy Mac. Không cần khóa đám mây."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                if phoneOnlyVoice {
                    SecureField(phoneKeySaved ? tx("Fish key saved · type to replace", "Đã lưu khóa Fish · nhập để thay") : tx("Fish Audio API key", "Khóa API Fish Audio"), text: $fishApiKey)
                        .settingsField()
                    Text(tx("Saved in this phone's Keychain and, when you are signed in, encrypted in your BroBuddy account so your other devices get it.", "Lưu trong Keychain của iPhone và, khi bạn đăng nhập, được mã hóa trong tài khoản BroBuddy để các thiết bị khác cũng dùng được.")).font(.caption)
                } else {
                    Text(tx("Manage the Fish key on your Mac in Connection → Computer integrations.", "Quản lý khóa Fish trên Mac ở Kết nối → Tích hợp trên máy tính.")).font(.callout)
                }
                TextField(tx("Fish voice ID", "Mã giọng Fish"), text: $fishReferenceID)
                    .settingsField()
                AppleSegmentedControl(
                    selection: $fishModel,
                    items: [
                        AppleSegmentedItem("s2.1-pro-free", title: "s2.1-pro-free"),
                        AppleSegmentedItem("s2.1-pro", title: "s2.1-pro"),
                        AppleSegmentedItem("s2-pro", title: "s2-pro"),
                        AppleSegmentedItem("s1", title: "s1")
                    ],
                    controlHeight: 30
                )
            }

            if phoneOnlyVoice && phoneKeySaved {
                Button(tx("Remove Fish key", "Xóa khóa Fish"), role: .destructive) {
                    clearFishKey = true
                    fishApiKey = ""
                    saveVoiceSettings()
                }
                .disabled(isSavingSettings)
            }

            #if os(iOS)
            OnDeviceSpeechCard()
            #else
            SpeechModelSettings(vi: language.isVietnamese)
            #endif

            HStack(spacing: 12) {
                Button(tx("Save voice", "Lưu giọng nói")) {
                    saveVoiceSettings()
                }
                .settingsPrimaryButton()
                .disabled((!voiceSettingsLoaded && !phoneOnlyVoice) || isSavingSettings || isTestingVoice)

                Button {
                    testServerVoice()
                } label: {
                    if isTestingVoice {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(tx("Test voice", "Nghe thử"))
                    }
                }
                .settingsButton()
                .disabled((!voiceSettingsLoaded && !phoneOnlyVoice) || isSavingSettings || isTestingVoice)
            }

            if !voiceFeedback.isEmpty {
                Text(voiceFeedback)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .task { await loadPhoneVoiceState() }
    }

    /// Settings copy in the app language.
    func tx(_ en: String, _ vi: String) -> String { language.isVietnamese ? vi : en }

    /// True on the iPhone while no Mac is linked: voice then runs on the phone and the account.
    var phoneOnlyVoice: Bool {
        #if os(iOS)
        return !agentClient.macLinked
        #else
        return false
        #endif
    }

    func loadPhoneVoiceState() async {
        #if os(iOS)
        guard !agentClient.macLinked else { return }
        let modelBefore = fishModel, refBefore = fishReferenceID
        phoneKeySaved = PhoneVoiceService.hasKey
        phoneEngine = PhoneVoiceService.engine
        // Do not overwrite fields the user edited while the account was loading.
        if fishModel == modelBefore { fishModel = PhoneVoiceService.model }
        if fishReferenceID == refBefore { fishReferenceID = PhoneVoiceService.referenceID }
        voiceSettingsLoaded = true
        #endif
    }

    #if os(iOS)
    /// Phone alone: the key is saved in the local Keychain and synced to the signed-in account.
    func savePhoneVoiceSettings() {
        isSavingSettings = true
        voiceFeedback = ""
        let typed = fishApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let clear = clearFishKey
        PhoneVoiceService.engine = phoneEngine
        PhoneVoiceService.model = fishModel
        PhoneVoiceService.referenceID = fishReferenceID.trimmingCharacters(in: .whitespacesAndNewlines)
        var savedLocally = true
        if clear { PhoneVoiceService.clearKey() }
        else if !typed.isEmpty { savedLocally = PhoneVoiceService.saveKey(typed) }
        phoneKeySaved = PhoneVoiceService.hasKey
        fishApiKey = ""
        clearFishKey = false
        guard savedLocally else {
            isSavingSettings = false
            voiceFeedback = "Could not save the key in Keychain."
            return
        }
        guard clear || !typed.isEmpty else {
            isSavingSettings = false
            voiceFeedback = "Voice settings saved."
            return
        }
        let signedIn = CloudSession.shared.isSignedIn
        // Bind the action to this account now, not when a deferred Task happens to start.
        let sync = clear ? FishKeySync.beginRemoval() : FishKeySync.beginUpload(typed)
        Task {
            let synced = await sync.value
            isSavingSettings = false
            if !signedIn {
                voiceFeedback = clear ? "Key removed from this phone." : "Saved on this phone. Sign in to sync the key to your account."
            } else if synced {
                voiceFeedback = clear ? "Key removed from this phone and your account." : "Saved and synced to your account."
            } else {
                voiceFeedback = clear
                    ? "Removed from this phone. Account removal is pending; reopen the app or sign in again to retry."
                    : "Saved on this phone. Account sync is pending; reopen the app or sign in again to retry."
            }
        }
    }

    #endif

    /// Phone alone: synthesize through Fish directly, fall back to the iPhone voice.
    func testPhoneVoice() {
        let sample = language.appLanguage == "vi"
            ? "BroBuddy đã sẵn sàng, \(UserDefaults.standard.string(forKey: "jarvis.userName") ?? "")."
            : "Hi! This is BroBuddy. Ready when you are."
        if phoneEngine == "iphone" {
            audioPlayer.testVoice(text: sample)
            voiceFeedback = "Playing the iPhone voice."
            return
        }
        let typed = fishApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty || PhoneVoiceService.hasKey else {
            audioPlayer.testVoice(text: sample)
            voiceFeedback = "No Fish key yet. Enter one and tap Apply. Playing the iPhone voice."
            return
        }
        // Test with the typed key and fields before they are applied.
        isTestingVoice = true
        voiceFeedback = ""
        let lang = language.appLanguage
        let testModel = fishModel
        let testRef = fishReferenceID.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let audio = try await PhoneVoiceService.synthesize(sample, language: lang, key: typed.isEmpty ? nil : typed,
                                                                   model: testModel, referenceID: testRef)
                audioPlayer.stopPlayback()
                audioPlayer.enqueueAudioData(audio, text: sample)
                voiceFeedback = "Playing the Fish voice."
            } catch {
                audioPlayer.testVoice(text: sample)
                voiceFeedback = "\(error.localizedDescription) Playing the iPhone voice instead."
            }
            isTestingVoice = false
        }
    }

    func saveVoiceSettings() {
        #if os(iOS)
        if !agentClient.macLinked { savePhoneVoiceSettings(); return }
        #endif
        isSavingSettings = true
        voiceFeedback = ""
        Task {
            let fishKey: String? = clearFishKey || fishApiKey.isEmpty ? nil : fishApiKey
            let clearingFish = clearFishKey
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
                fishApiKey: fishKey,
                clearFishApiKey: clearFishKey ? true : nil
            )
            do {
                let updated = try await apiClient.updateProviderSettings(payload, using: settings)
                #if os(iOS)
                if clearingFish { _ = await FishKeySync.removeFromComputer(settings: settings) }
                #endif
                // A linked phone edits the computer, not its own key. The server schedules uploads.
                await MainActor.run {
                    self.providerSettings = updated
                    self.clearFishKey = false
                    self.fishApiKey = ""
                    self.isSavingSettings = false
                    self.voiceFeedback = "Voice settings applied."
                }

            } catch {
                await MainActor.run {
                    self.isSavingSettings = false
                    self.voiceFeedback = "Voice update failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func testServerVoice() {
        #if os(iOS)
        if !agentClient.macLinked { testPhoneVoice(); return }
        #endif
        isTestingVoice = true
        voiceFeedback = ""
        let sample = language.appLanguage == "vi"
            ? "Đây là giọng nói của BroBuddy."
            : "This is BroBuddy."
        Task {
            do {
                let audio = try await apiClient.synthesizeSpeech(
                    sample,
                    language: language.appLanguage,
                    using: settings
                )
                await MainActor.run {
                    self.isTestingVoice = false
                    if audio.isEmpty {
                        self.audioPlayer.testVoice(text: sample)
                        self.voiceFeedback = "Server returned no audio. Playing the Mac voice instead."
                    } else {
                        self.audioPlayer.enqueueAudioData(audio, text: sample)
                        self.voiceFeedback = "Playing the server voice."
                    }
                }
            } catch {
                await MainActor.run {
                    self.isTestingVoice = false
                    self.audioPlayer.testVoice(text: sample)
                    self.voiceFeedback = "Server voice unavailable. Playing the Mac voice instead."
                }
            }
        }
    }
}
