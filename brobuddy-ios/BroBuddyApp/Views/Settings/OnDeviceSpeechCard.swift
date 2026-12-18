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
    private var vi: Bool { UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" }
    private func tx(_ en: String, _ vn: String) -> String { vi ? vn : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tx("On-device speech recognition", "Nhận dạng giọng nói trên máy"))
                .font(.subheadline.weight(.semibold))
            Text(tx("Optional. Speech-to-text for push-to-talk that runs on this phone, in English and Vietnamese, so your voice is not sent to a speech service. It is a one-time \(WhisperEngine.modelSizeDescription) download over Wi-Fi from the model's host (blob.handy.computer). Until you install it, BroBuddy uses Apple's speech recognition.",
                    "Không bắt buộc. Chuyển giọng nói thành chữ ngay trên iPhone, bằng tiếng Việt và tiếng Anh, nên giọng bạn không gửi tới dịch vụ nhận dạng nào. Tải một lần \(WhisperEngine.modelSizeDescription) qua Wi-Fi từ máy chủ của mô hình (blob.handy.computer). Trước khi cài, BroBuddy dùng nhận dạng giọng nói của Apple."))
                .font(.footnote)
                .foregroundStyle(.secondary)
            switch model.state {
            case .notInstalled, .failed:
                if model.state == .failed {
                    Text(tx("The download did not finish. Check your Wi-Fi connection and try again.", "Tải chưa xong. Kiểm tra Wi-Fi rồi thử lại."))
                        .font(.footnote)
                        .foregroundStyle(BroBuddyTheme.amberWarning)
                }
                Button(tx("Download model (\(WhisperEngine.modelSizeDescription))", "Tải mô hình (\(WhisperEngine.modelSizeDescription))")) { confirming = true }
                    .settingsButton()
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("downloadSpeechModel")
            case .downloading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(tx("Downloading \(WhisperEngine.modelSizeDescription). Keep BroBuddy open on Wi-Fi.", "Đang tải \(WhisperEngine.modelSizeDescription). Hãy để BroBuddy mở và dùng Wi-Fi."))
                        .font(.footnote)
                }
            case .ready:
                Label(tx("Installed", "Đã cài"), systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(BroBuddyTheme.emeraldReady)
            }
        }
        .confirmationDialog(tx("Download \(WhisperEngine.modelSizeDescription)?", "Tải \(WhisperEngine.modelSizeDescription)?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(tx("Download over Wi-Fi", "Tải qua Wi-Fi")) { Task { await model.download() } }
            Button(tx("Cancel", "Hủy"), role: .cancel) {}
        } message: {
            Text(tx("The speech model is \(WhisperEngine.modelSizeDescription). It downloads only on Wi-Fi and stays on this phone.", "Mô hình giọng nói nặng \(WhisperEngine.modelSizeDescription). Chỉ tải qua Wi-Fi và nằm trên iPhone này."))
        }
    }
}
#endif
