import SwiftUI

// MARK: - Mac server uplink

struct MacServerUplinkCard: View {
    @Binding var settings: ServerConnectionSettings
    @State private var portText: String

    init(settings: Binding<ServerConnectionSettings>) {
        self._settings = settings
        self._portText = State(initialValue: String(settings.wrappedValue.port))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Host Address")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("127.0.0.1 or tailscale host", text: $settings.host)
                    .settingsField()
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Port")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("20129", text: $portText)
                        .settingsField()
                        .onChange(of: portText) { newValue in
                            if let parsed = Int(newValue), (1...65535).contains(parsed) {
                                settings.port = parsed
                            }
                        }
                }

                Toggle("Use TLS", isOn: $settings.useTLS)
                    .padding(.top, 16)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Server Bearer Token")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SecureField("Token configured in Keychain", text: $settings.token)
                    .settingsField()
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Phone pairing (code + QR the Mac shows for phones)

struct PairingQRCard: View {
    let settings: ServerConnectionSettings
    @State private var pairingCode: String = ""
    @State private var pairingURI: String = ""
    @State private var pairingExpiry: String = ""
    @State private var isFetchingPairingCode: Bool = false
    @State private var pairingCodeError: String = ""
    private let apiClient = BroBuddyAPIClient()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scan from your iPhone to pair seamlessly without signing in.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    fetchPairingCode()
                } label: {
                    if isFetchingPairingCode {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.borderless)
            }

            if !pairingURI.isEmpty {
                QRCodeImage.View(pairingURI)
                    .frame(width: 180, height: 180)
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(Color.white)
                    .cornerRadius(12)
            }

            if !pairingCode.isEmpty {
                HStack {
                    Text(pairingCode)
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .tracking(4)
                    Spacer()
                    if !pairingExpiry.isEmpty {
                        Text("Expires: \(pairingExpiry)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if !pairingCodeError.isEmpty {
                Text(pairingCodeError)
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .task {
            if pairingCode.isEmpty { fetchPairingCode() }
        }
    }

    func fetchPairingCode() {
        isFetchingPairingCode = true
        pairingCodeError = ""
        Task {
            do {
                let result = try await apiClient.getPairingCode(using: settings)
                await MainActor.run {
                    self.pairingCode = result.code
                    self.pairingURI = result.pairingUri ?? ""
                    if let exp = result.expiresAt {
                        let date = Date(timeIntervalSince1970: exp)
                        let fmt = DateFormatter()
                        fmt.dateStyle = .medium
                        fmt.timeStyle = .short
                        self.pairingExpiry = fmt.string(from: date)
                    } else {
                        self.pairingExpiry = ""
                    }
                    self.isFetchingPairingCode = false
                }
            } catch {
                await MainActor.run {
                    self.pairingCodeError = "Could not load pairing code: \(error.localizedDescription)"
                    self.isFetchingPairingCode = false
                }
            }
        }
    }
}

// MARK: - Display stream parameters

struct DisplayStreamingCard: View {
    @Binding var settings: ServerConnectionSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Target Frame Rate") {
                Stepper("\(settings.targetFPS) fps", value: $settings.targetFPS, in: 1...30)
            }

            LabeledContent("JPEG Compression Quality") {
                Stepper("\(settings.jpegQuality)%", value: $settings.jpegQuality, in: 25...95, step: 5)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Save, probe and telemetry (share diagnostics state with SettingsView)

extension SettingsView {
    var saveAndProbeCard: some View {
        HStack(spacing: 12) {
            Button("Save & Reconnect") {
                KeychainHelper.saveConnectionSettings(settings)
                onSaveAndReconnect()
                diagnosticMessage = "Settings saved to Keychain. Reconnecting channels..."
            }
            .settingsPrimaryButton()

            Button {
                runDiagnostics()
            } label: {
                if isTestingConnection {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Probe Mac Status")
                }
            }
            .settingsButton()
            .disabled(isTestingConnection)
        }
        .padding(.vertical, 4)
    }

    var telemetryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !diagnosticMessage.isEmpty {
                Text(diagnosticMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let health = healthStatus {
                LabeledContent("Server Status", value: health.status.capitalized)
                LabeledContent("Version", value: health.version)
                LabeledContent("Uptime", value: String(format: "%.0f s", health.uptimeSeconds))
            }

            if let info = macSystemInfo {
                LabeledContent("Hostname", value: "\(info.hostname) (\(info.architecture))")
                LabeledContent("OS Version", value: "\(info.osName) \(info.osRelease)")
                LabeledContent("Active Display", value: "\(info.screenWidth) × \(info.screenHeight)")
                LabeledContent("CPUs", value: "\(info.cpuCount) cores")
            }
        }
        .padding(.vertical, 4)
    }

    func fetchHealthCheck() {
        Task {
            let health = try? await apiClient.fetchHealth(using: settings)
            await MainActor.run {
                self.healthStatus = health
            }
        }
    }

    func runDiagnostics() {
        isTestingConnection = true
        diagnosticMessage = "Probing Mac host..."
        Task {
            async let healthReq = try? await apiClient.fetchHealth(using: settings)
            async let systemReq = try? await apiClient.fetchSystemInfo(using: settings)

            let (health, system) = await (healthReq, systemReq)
            await MainActor.run {
                self.healthStatus = health
                self.macSystemInfo = system
                self.isTestingConnection = false
                if health?.status == "ok" {
                    self.diagnosticMessage = "Mac server reachable on \(settings.host):\(settings.port)."
                } else {
                    self.diagnosticMessage = "Could not reach server on \(settings.host):\(settings.port)."
                }
            }
        }
    }
}
