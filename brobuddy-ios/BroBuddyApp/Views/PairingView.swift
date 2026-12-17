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
    @State private var deviceName: String = defaultPairingDeviceName()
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

    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if PairingStore.isPairedValid() || paired {
                        pairedCard
                    } else {
                        optionalNote
                        manualCard
                    }
                    if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.red)
                    }
                }
                .padding(16)
            }
            .background(Color(red: 0.03, green: 0.05, blue: 0.09).ignoresSafeArea())
            .navigationTitle("YOUR COMPUTER")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { onClose() }
                    }
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showScanner) {
                NavigationView {
                    QRScannerView(
                        onScanned: { parsed in
                            host = parsed.host
                            portText = String(parsed.port)
                            code = parsed.code
                            showScanner = false
                        },
                        onCancel: { showScanner = false }
                    )
                    .navigationTitle("SCAN MAC QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showScanner = false }
                        }
                    }
                }
            }
            #endif
        }
    }

    private var optionalNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("OPTIONAL")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.secondary)
            Text("BroBuddy already works on this phone. Connect your computer to let BroBuddy control it, see its screen and ask your approval for risky actions.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pairedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundColor(.green)
                Text("PAIRED")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(.green)
                Spacer()
            }
            Text("Your computer is connected. Key valid for \(PairingStore.daysRemaining()) day(s). After expiry, scan the QR again or enter a new code. Unpairing keeps BroBuddy working on this phone.")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
            Button {
                PairingStore.clear()
                var cleared = settings
                cleared.token = ""
                settings = cleared
                KeychainHelper.saveConnectionSettings(cleared)
                paired = false
                onUnpaired?()
            } label: {
                Text("UNPAIR THIS DEVICE")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.red.opacity(0.12))
                    .cornerRadius(8)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.05))
        .cornerRadius(12)
    }

    private var manualCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("CONNECT TO YOUR COMPUTER")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 0.2, green: 0.9, blue: 1.0))

            VStack(alignment: .leading, spacing: 4) {
                Text("MAC HOST").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.secondary)
                TextField("192.168.1.5 or macbook.tailnet.ts.net", text: $host)
                    .keyboardType(.URL)
                    .autocapitalization(.none)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(10)
                    .background(Color.black.opacity(0.4))
                    .cornerRadius(8)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PORT").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.secondary)
                    TextField("20129", text: $portText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(10)
                        .background(Color.black.opacity(0.4))
                        .cornerRadius(8)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("DEVICE NAME").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.secondary)
                    TextField("iPhone", text: $deviceName)
                        .font(.system(size: 13, design: .monospaced))
                        .padding(10)
                        .background(Color.black.opacity(0.4))
                        .cornerRadius(8)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("6-DIGIT PAIRING CODE").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.secondary)
                TextField("123456", text: $code)
                    .keyboardType(.numberPad)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(Color.black.opacity(0.4))
                    .cornerRadius(8)
                    .onChange(of: code) { newValue in
                        let digits = newValue.filter { $0.isNumber }
                        if digits.count > 6 { code = String(digits.prefix(6)) }
                        else if digits != newValue { code = digits }
                    }
            }

            #if os(iOS)
            Button {
                showScanner = true
            } label: {
                HStack {
                    Image(systemName: "qrcode.viewfinder")
                    Text("SCAN QR INSTEAD")
                }
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 0.2, green: 0.9, blue: 1.0))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color(red: 0.2, green: 0.9, blue: 1.0).opacity(0.12))
                .cornerRadius(8)
            }
            #endif

            Button {
                pair()
            } label: {
                HStack {
                    if isPairing { ProgressView().scaleEffect(0.8) }
                    else { Image(systemName: "link") }
                    Text(isPairing ? "CONNECTING..." : "CONNECT")
                }
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(red: 0.2, green: 0.9, blue: 1.0))
                .cornerRadius(10)
            }
            .disabled(isPairing || code.count != 6 || host.isEmpty)
        }
        .padding(14)
        .background(Color.white.opacity(0.05))
        .cornerRadius(12)
    }

    private func pair() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(portText), (1...65535).contains(port) else {
            errorMessage = "Invalid port."
            return
        }
        guard code.count == 6 else {
            errorMessage = "Enter the 6-digit code from your Mac."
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
                    errorMessage = "Pairing failed: \(error.localizedDescription)"
                }
            }
        }
    }
}
