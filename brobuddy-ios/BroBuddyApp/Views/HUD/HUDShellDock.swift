import SwiftUI

// MARK: - Command dock: status bars, hear-me, push-to-talk, text command bar

extension HUDShellView {
    @ViewBuilder
    func commandDock(compact: Bool) -> some View {
        if voiceOnly {
            VStack(spacing: 14) {
                Text("Hold to talk")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                pttMic
                    .scaleEffect(1.35)
            }
            .padding(.bottom, compact ? 28 : 40)
        } else {
            HStack(spacing: 8) {
                if !compact {
                    HUDStatusBars(state: orbState)
                        .scaleEffect(speechRecognizer.isRecording ? 1.12 : 1)
                        .animation(.spring(response: 0.28, dampingFraction: 0.65), value: speechRecognizer.isRecording)
                }
                hearMeButton
                pttMic
                HUDCommandBar(text: $commandInput, attachments: $attachedFiles, onSubmit: submit)
            }
            .padding(.horizontal, compact ? 12 : 32)
            .padding(.bottom, compact ? 16 : 28)
            .frame(maxWidth: compact ? .infinity : 760)
        }
    }

    var hearMeButton: some View {
        let on = speechRecognizer.isHandsFreeMode || settings.handsFreeVoiceEnabled
        return Button {
            settings.handsFreeVoiceEnabled.toggle()
            speechRecognizer.setHandsFree(settings.handsFreeVoiceEnabled)
            KeychainHelper.saveConnectionSettings(settings)
        } label: {
            Image(systemName: on ? "ear.fill" : "ear")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(on ? .white : .secondary)
                .frame(width: 44, height: 44)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.12), in: Circle())
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Hear Me")
        .accessibilityValue(on ? "On" : "Off")
    }

    var pttMic: some View {
        Image(systemName: speechRecognizer.isRecording ? "mic.fill" : "mic")
            .font(.system(size: 16, weight: .medium))
            .foregroundColor(speechRecognizer.isRecording ? .white : .secondary)
            .frame(width: 44, height: 44)
            .background(
                speechRecognizer.isRecording ? Color.red : Color.secondary.opacity(0.12),
                in: Circle()
            )
            .scaleEffect(pttDownAt == nil ? 1 : 0.88)
            .animation(.spring(response: 0.22, dampingFraction: 0.55), value: pttDownAt == nil)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if pttDownAt == nil {
                            pttDownAt = Date()
                            speechRecognizer.startPushToTalk()
                        }
                    }
                    .onEnded { _ in
                        pttDownAt = nil
                        Task {
                            if let cmd = await speechRecognizer.finishPushToTalk(),
                               !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                send(cmd)
                            }
                        }
                    }
            )
            .accessibilityLabel("Hold to talk")
            .help(speechRecognizer.errorMessage ?? "Hold to talk")
            .overlay(alignment: .bottom) {
                if let problem = speechRecognizer.errorMessage {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(8)
                        .frame(width: 260)
                        .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                        .offset(y: -56)
                        .fixedSize(horizontal: false, vertical: true)
                        .allowsHitTesting(false)
                }
            }
    }

    func submit() {
        let trimmed = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachedFiles.isEmpty else { return }
        let toSend = trimmed
        let files = attachedFiles
        commandInput = ""
        attachedFiles.removeAll()
        send(toSend, attachments: files)
    }

    func syncLanguage() {
        let lang = language.appLanguage
        speechRecognizer.appLanguage = lang
        audioPlayer.appLanguage = lang
        agentClient.appLanguage = lang
    }

    func send(_ text: String, attachments: [FileAttachment] = []) {
        syncLanguage()
        agentClient.sendCommand(text, attachments: attachments)
    }

    func typeIn(_ target: inout String, _ full: String) {
        target = SpeechMarkup.strip(full)
    }

    func scheduleChatHide() {
        hideChatTask?.cancel()
        hideChatTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4 * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            guard orbState == .idle, !audioPlayer.isPlaying else { return }
            chatHidden = true
            typedUser = ""
            typedResp = ""
        }
    }
}

struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.55), value: configuration.isPressed)
    }
}
