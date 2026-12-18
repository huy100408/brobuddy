import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Platform device name for pairing (`UIDevice` on iOS, `Host` on macOS).
private func defaultPairingDeviceName() -> String {
    #if os(macOS)
    return Host.current().localizedName ?? "BroBuddy Mac"
    #else
    return UIDevice.current.name
    #endif
}

#if os(macOS)
public typealias PlatformImage = NSImage
#else
public typealias PlatformImage = UIImage
#endif

#if os(macOS)
// MARK: - macOS no-op shims for iOS-only SwiftUI modifiers (pairing form parity)
public enum PairingKeyboardType { case `default`, asciiCapable, numbersAndPunctuation, URL, numberPad, emailAddress }
public enum PairingAutocapitalization { case none, words, sentences, allCharacters }
public enum PairingNavBarDisplayMode { case automatic, inline, large }
public extension SwiftUI.View {
    func keyboardType(_ type: PairingKeyboardType) -> some SwiftUI.View { self }
    func autocapitalization(_ style: PairingAutocapitalization) -> some SwiftUI.View { self }
    func navigationBarTitleDisplayMode(_ mode: PairingNavBarDisplayMode) -> some SwiftUI.View { self }
}
#endif

/// Generates a QR code image from a string using CoreImage.
public enum QRCodeImage {
    public static func make(from string: String, scale: CGFloat = 10) -> PlatformImage? {
        guard let data = string.data(using: .utf8) else { return nil }
        var filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        #if os(macOS)
        return PlatformImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        #else
        return PlatformImage(cgImage: cg)
        #endif
    }

    /// SwiftUI wrapper for a QR code string.
    public struct View: SwiftUI.View {
        public let string: String
        public init(_ string: String) { self.string = string }
        public var body: some SwiftUI.View {
            if let img = QRCodeImage.make(from: string, scale: 8) {
                #if os(macOS)
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                #else
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                #endif
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 64))
                    .foregroundColor(.gray)
            }
        }
    }
}

/// Camera-based QR scanner that parses `jarvis://pair?...` URIs.
/// Requires NSCameraUsageDescription in Info.plist.
/// iOS only: macOS pairs by showing the QR + code, not by scanning.
#if os(iOS)
public struct QRScannerView: UIViewControllerRepresentable {
    public var onScanned: (PairingURI) -> Void
    public var onCancel: () -> Void

    public init(onScanned: @escaping (PairingURI) -> Void, onCancel: @escaping () -> Void) {
        self.onScanned = onScanned
        self.onCancel = onCancel
    }

    public func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onScanned = onScanned
        return controller
    }

    public func updateUIViewController(_ uiViewController: ScannerController, context: Context) {}

    public final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScanned: ((PairingURI) -> Void)?
        private var session: AVCaptureSession?
        private var didScan = false

        public override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            let session = AVCaptureSession()
            self.session = session
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            session.startRunning()
        }

        public override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            (view.layer.sublayers?.first as? AVCaptureVideoPreviewLayer)?.frame = view.bounds
        }

        public override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            session?.stopRunning()
        }

        public func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didScan,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let str = obj.stringValue,
                  let parsed = PairingURI.parse(str) else { return }
            didScan = true
            session?.stopRunning()
            onScanned?(parsed)
        }
    }
}
#endif

/// No-login pairing screen: manual 6-digit code entry or QR scan.
/// On success saves token (30 days) to PairingStore and updates bound settings.
public struct PairingView: View {
    @Binding public var settings: ServerConnectionSettings
    public var onPaired: (() -> Void)?
    /// Called after the user unpairs, so the app can drop the computer link.
    public var onUnpaired: (() -> Void)?
    /// Called by the Close button. Pairing is optional, so there is always a way out.
    public var onClose: (() -> Void)?

    @State private var host: String = ""
    @State private var portText: String = "20129"
    @State private var code: String = ""
    /// Empty by default: the field shows a placeholder, never a real device name; pairing falls back to it.
    @State private var deviceName: String = ""
    @State private var isPairing = false
    @State private var errorMessage = ""
    @State private var showScanner = false
    @State private var paired = false

    private let apiClient = BroBuddyAPIClient()

    public init(
        settings: Binding<ServerConnectionSettings>,
        onPaired: (() -> Void)? = nil,
        onUnpaired: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self._settings = settings
        self.onPaired = onPaired
        self.onUnpaired = onUnpaired
        self.onClose = onClose
        self._host = State(initialValue: settings.wrappedValue.host)
        self._portText = State(initialValue: String(settings.wrappedValue.port))
    }

    private var vi: Bool { UserDefaults.standard.string(forKey: "jarvis.appLanguage") == "vi" }

    public var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if PairingStore.isPairedValid() || paired {
                        pairedCard
                    } else {
                        intro
                        manualCard
                    }
                    if !errorMessage.isEmpty {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(Buddy.text(14, .semibold))
                            .foregroundStyle(Buddy.coral)
                    }
                }
                .padding(16)
            }
            .background(BuddySkyBackground())
            .navigationTitle(vi ? "Máy Mac của \(BuddyAddress.you())" : "Your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(vi ? "Đóng" : "Close") { onClose() }
                    }
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showScanner) {
                NavigationStack {
                    QRScannerView(
                        onScanned: { parsed in
                            host = parsed.host
                            portText = String(parsed.port)
                            code = parsed.code
                            showScanner = false
                        },
                        onCancel: { showScanner = false }
                    )
                    .navigationTitle(vi ? "Quét mã trên Mac" : "Scan the code on your Mac")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(vi ? "Đóng" : "Close") { showScanner = false }
                        }
                    }
                }
            }
            #endif
        }
        .tint(Buddy.accent)
        .fontDesign(.rounded)
    }

    private var intro: some View {
        VStack(spacing: 8) {
            BuddyMascot(pose: .typing, size: 170).buddyHeroInsets(170)
            Text(vi ? "Kết nối với BroBuddy trên máy Mac" : "Connect to BroBuddy on your Mac")
                .font(Buddy.display(24)).foregroundStyle(Buddy.ink).multilineTextAlignment(.center)
            Text(vi ? "Trên Mac: Cài đặt → Kết nối iPhone. Quét mã QR hoặc nhập 6 chữ số hiện trên đó. Bước này chỉ cần khi \(BuddyAddress.you()) muốn dùng cùng Mac. BroBuddy đã chạy được trên iPhone này rồi."
                    : "On your Mac: Settings → Pair your iPhone. Scan the QR code or type the 6 digits it shows. You only need this for your Mac; BroBuddy already works on this iPhone.")
                .font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var pairedCard: some View {
        VStack(spacing: 14) {
            BuddyMascot(pose: .success, size: 170).buddyHeroInsets(170)
            Text(vi ? "Đã nối với máy Mac" : "Connected to your Mac")
                .font(Buddy.display(24)).foregroundStyle(Buddy.ink)
            PhoneCard {
                Text(vi ? "Khóa kết nối còn \(PairingStore.daysRemaining()) ngày. Hết hạn thì quét mã lại hoặc nhập mã mới. Hủy ghép nối vẫn giữ BroBuddy chạy trên iPhone."
                        : "Your connection key is valid for \(PairingStore.daysRemaining()) more day(s). After that, scan the code again or type a new one. Unpairing keeps BroBuddy working on this iPhone.")
                    .font(Buddy.text(15)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                PhoneButton(title: vi ? "Hủy ghép nối iPhone này" : "Unpair this iPhone", icon: "link.badge.plus", style: .danger) {
                    PairingStore.clear()
                    var cleared = settings
                    cleared.token = ""
                    settings = cleared
                    KeychainHelper.saveConnectionSettings(cleared)
                    paired = false
                    onUnpaired?()
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(Buddy.text(13.5, .bold)).foregroundStyle(Buddy.inkSoft)
    }

    private var manualCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            PhoneButton(title: vi ? "Quét mã QR trên Mac" : "Scan the QR code on your Mac", icon: "qrcode.viewfinder") {
                showScanner = true
            }
            PhoneCard(title: vi ? "Hoặc nhập mã" : "Or type the code", icon: "number") {
                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel(vi ? "Mã ghép nối 6 chữ số" : "6-digit pairing code")
                    TextField("", text: $code, prompt: Text("123456").foregroundColor(Buddy.inkFaint))
                        .keyboardType(.numberPad)
                        .font(Buddy.mono(26, .bold))
                        .multilineTextAlignment(.center)
                        .tracking(6)
                        .phoneField(mono: true)
                        .onChange(of: code) { newValue in
                            let digits = newValue.filter { $0.isNumber }
                            if digits.count > 6 { code = String(digits.prefix(6)) }
                            else if digits != newValue { code = digits }
                        }
                }
                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel(vi ? "Địa chỉ IP của Mac" : "Mac's IP address")
                    TextField("192.168.1.5", text: $host)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .phoneField(mono: true)
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        fieldLabel(vi ? "Cổng" : "Port")
                        TextField("20129", text: $portText).keyboardType(.numberPad).phoneField(mono: true)
                    }
                    .frame(width: 110)
                    VStack(alignment: .leading, spacing: 6) {
                        fieldLabel(vi ? "Tên iPhone (tùy chọn)" : "iPhone name (optional)")
                        TextField(vi ? "iPhone của tôi" : "My iPhone", text: $deviceName).phoneField()
                    }
                }
            }
            PhoneButton(title: isPairing ? (vi ? "Đang kết nối…" : "Connecting…") : (vi ? "Kết nối" : "Connect"),
                        icon: "link", busy: isPairing) { pair() }
                .disabled(isPairing || code.count != 6 || host.isEmpty)
        }
    }

    private func pair() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(portText), (1...65535).contains(port) else {
            errorMessage = vi ? "Cổng không hợp lệ." : "Invalid port."
            return
        }
        guard code.count == 6 else {
            errorMessage = vi ? "Nhập mã 6 chữ số trên máy Mac." : "Enter the 6-digit code from your Mac."
            return
        }
        isPairing = true
        errorMessage = ""
        Task {
            do {
                let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? defaultPairingDeviceName() : deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                let result = try await apiClient.redeemPairing(
                    code: code, deviceName: name, host: trimmedHost, port: port,
                    useTLS: settings.useTLS
                )
                let expiresAt = result.expiresAt.map { Date(timeIntervalSince1970: $0) }
                await MainActor.run {
                    PairingStore.save(token: result.token, host: trimmedHost, port: port, expiresAt: expiresAt)
                    var updated = settings
                    updated.host = trimmedHost
                    updated.port = port
                    updated.token = result.token
                    settings = updated
                    KeychainHelper.saveConnectionSettings(updated)
                    isPairing = false
                    paired = true
                    onPaired?()
                }
            } catch {
                await MainActor.run {
                    isPairing = false
                    errorMessage = (vi ? "Chưa kết nối được: " : "Couldn't connect: ") + error.localizedDescription
                }
            }
        }
    }
}
