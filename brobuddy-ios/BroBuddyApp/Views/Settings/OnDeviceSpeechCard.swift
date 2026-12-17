#if os(iOS)
import SwiftUI

/// Opt-in download of the on-device speech model. App Store 4.2.3: say how big the download is and
/// ask before fetching it. Until it is installed, push-to-talk uses Apple's speech recognition.
@MainActor
final class OnDeviceSpeechModel: ObservableObject {
    enum State: Equatable { case notInstalled, downloading, ready, failed }

    @Published private(set) var state: State

    init() { state = WhisperEngine.isInstalled ? .ready : .notInstalled }

    func download() async {
        guard state != .downloading else { return }
        state = .downloading
        state = await WhisperEngine.shared.prepare() ? .ready : .failed
    }
}

struct OnDeviceSpeechCard: View {
    @StateObject private var model = OnDeviceSpeechModel()
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On-device speech recognition")
                .font(.subheadline.weight(.semibold))
            Text("Optional. Speech-to-text for push-to-talk that runs on this phone, in English and Vietnamese, so your voice is not sent to a speech service. It is a one-time \(WhisperEngine.modelSizeDescription) download over Wi-Fi from the model's host (blob.handy.computer). Until you install it, BroBuddy uses Apple's speech recognition.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            switch model.state {
            case .notInstalled, .failed:
                if model.state == .failed {
                    Text("The download did not finish. Check your Wi-Fi connection and try again.")
                        .font(.footnote)
                        .foregroundStyle(BroBuddyTheme.amberWarning)
                }
                Button("Download model (\(WhisperEngine.modelSizeDescription))") { confirming = true }
                    .settingsButton()
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("downloadSpeechModel")
            case .downloading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Downloading \(WhisperEngine.modelSizeDescription). Keep BroBuddy open on Wi-Fi.")
                        .font(.footnote)
                }
            case .ready:
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(BroBuddyTheme.emeraldReady)
            }
        }
        .confirmationDialog("Download \(WhisperEngine.modelSizeDescription)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Download over Wi-Fi") { Task { await model.download() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The speech model is \(WhisperEngine.modelSizeDescription). It downloads only on Wi-Fi and stays on this phone.")
        }
    }
}
#endif
