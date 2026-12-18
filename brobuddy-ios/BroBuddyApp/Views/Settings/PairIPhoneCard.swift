#if os(macOS)
import SwiftUI

/// "Pair your iPhone": QR + 6-digit code from the local pairing API. No account involved:
/// the phone redeems the code directly with this Mac.
struct PairIPhoneCard: View {
    let settings: ServerConnectionSettings
    let vi: Bool
    /// Snapshot rendering only: show this instead of asking the server.
    static var preview: BroBuddyAPIClient.PairingCodeResponse?

    @State private var pairing: BroBuddyAPIClient.PairingCodeResponse?
    @State private var loading = false
    @State private var error = ""
    private let api = BroBuddyAPIClient()

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            qr
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    BuddyMascot(pose: .typing, size: 40, animated: false, portrait: true)
                    Text(t("Take BroBuddy with you", "Mang BroBuddy theo bên người"))
                        .font(Buddy.display(17, .bold)).foregroundStyle(Buddy.ink)
                }
                step(1, t("Open BroBuddy on your iPhone.", "Mở BroBuddy trên iPhone."))
                step(2, t("Tap “Connect to your computer”.", "Chạm “Kết nối với máy tính”."))
                step(3, t("Scan this code, or type the 6 digits.", "Quét mã này, hoặc nhập 6 chữ số."))
                if let code = pairing?.code {
                    // Display only (the phone types it), grouped 3 + 3 so it reads aloud easily.
                    Text(code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code)
                        .font(Buddy.mono(30, .bold)).tracking(3).foregroundStyle(Buddy.ink)
                        .padding(.horizontal, 16).frame(height: 50)
                        .background(Capsule().fill(Buddy.accentSoft))
                        .textSelection(.enabled)
                        .accessibilityLabel(t("Pairing code \(code.map(String.init).joined(separator: " "))",
                                              "Mã ghép \(code.map(String.init).joined(separator: " "))"))
                }
                HStack(spacing: 10) {
                    if let expiry = pairing?.expiresAt {
                        Label(expiryText(expiry), systemImage: "timer").font(Buddy.text(12)).foregroundStyle(Buddy.inkFaint)
                    }
                    Button {
                        Task { await fetch(rotate: true) }
                    } label: {
                        if loading { ProgressView().controlSize(.small) } else { Label(t("New code", "Mã mới"), systemImage: "arrow.clockwise") }
                    }
                    .buttonStyle(BuddySoftButtonStyle())
                    .disabled(loading)
                }
                Text(t("Your phone and this Mac talk directly. No account, nothing in the cloud.",
                       "Điện thoại và máy Mac nói chuyện trực tiếp. Không cần tài khoản, không qua đám mây."))
                    .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                if !error.isEmpty { Text(error).font(Buddy.text(12)).foregroundStyle(Buddy.coral) }
            }
            Spacer(minLength: 0)
        }
        .task {
            if let preview = Self.preview { pairing = preview; return }
            if pairing == nil { await fetch(rotate: false) }
        }
    }

    private var qr: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white)
                .shadow(color: Buddy.shadow, radius: 12, y: 5)
            if let uri = pairing?.pairingUri, !uri.isEmpty {
                QRCodeImage.View(uri).padding(14)
            } else {
                Image(systemName: "qrcode").font(.system(size: 54, weight: .light)).foregroundStyle(Buddy.line)
            }
            // A little Buddy in the middle of the code (the QR uses error correction level M).
            if pairing?.pairingUri != nil {
                BuddyLogo(size: 28).padding(5).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
            }
        }
        .frame(width: 176, height: 176)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Buddy.accent.opacity(0.35), lineWidth: 2))
        .accessibilityLabel(t("QR code for pairing your iPhone", "Mã QR để ghép iPhone"))
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(spacing: 9) {
            Text("\(n)").font(Buddy.text(11.5, .heavy)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Circle().fill(Buddy.accentStrong))
            Text(text).font(Buddy.text(13)).foregroundStyle(Buddy.ink)
        }
    }

    private func expiryText(_ expiry: Double) -> String {
        let minutes = max(0, Int((expiry - Date().timeIntervalSince1970) / 60))
        return minutes >= 60 ? t("Works for \(minutes / 60) h", "Dùng được \(minutes / 60) giờ")
                             : t("Works for \(max(1, minutes)) min", "Dùng được \(max(1, minutes)) phút")
    }

    private func fetch(rotate: Bool) async {
        guard Self.preview == nil else { return }
        loading = true; defer { loading = false }
        do {
            if rotate {
                let data = try await api.performRequest(path: "/api/pairing/rotate", method: "POST", settings: settings)
                pairing = try JSONDecoder().decode(BroBuddyAPIClient.PairingCodeResponse.self, from: data)
            } else {
                pairing = try await api.getPairingCode(using: settings)
            }
            error = ""
        } catch {
            self.error = Phase4.message(error, vi: vi)
        }
    }
}
#endif
