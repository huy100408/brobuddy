#if os(macOS)
import SwiftUI

/// Mac settings: who may connect to this Mac's BroBuddy server.
/// Plain words: off = only this Mac; on = phones you have paired, on your Wi-Fi or Tailscale.
struct RemoteAccessSection: View {
    let settings: ServerConnectionSettings
    var apiClient = BroBuddyAPIClient()

    @State private var state: RemoteAccessState?
    @State private var busy = false
    @State private var error = ""
    @State private var confirmEnable = false

    private var enabled: Bool { state?.enabled ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { enabled },
                set: { wantsOn in
                    if wantsOn { confirmEnable = true } else { Task { await apply(false) } }
                }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Let paired phones connect")
                        .font(.body.weight(.medium))
                    Text(enabled
                         ? "On: phones you have paired can connect to this Mac over your Wi-Fi or Tailscale."
                         : "Off: only this Mac can connect. Phones cannot reach BroBuddy.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(busy || state == nil)
            .accessibilityIdentifier("remoteAccessToggle")

            if let state, state.requiresRestart {
                Label("Quit and reopen BroBuddy to finish applying this change.", systemImage: "arrow.clockwise.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if let state, state.enabled, !state.addresses.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phones connect to")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(state.addresses, id: \.self) { address in
                        Text(address)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }

            if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .task { await load() }
        .confirmationDialog("Let paired phones connect?", isPresented: $confirmEnable) {
            Button("Turn on") { Task { await apply(true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Phones on your Wi-Fi or Tailscale will be able to reach BroBuddy on this Mac. A phone still needs a pairing code from this Mac, and you can revoke any phone below.")
        }
    }

    private func load() async {
        do {
            state = try await apiClient.getRemoteAccess(using: settings)
            error = ""
        } catch {
            self.error = "Could not read remote access: \(error.localizedDescription)"
        }
    }

    private func apply(_ enabled: Bool) async {
        busy = true
        defer { busy = false }
        do {
            state = try await apiClient.setRemoteAccess(enabled, using: settings)
            error = ""
        } catch {
            self.error = "Could not change remote access: \(error.localizedDescription)"
        }
    }
}

/// Phones that paired with this Mac, each with a Revoke button.
struct PairedDevicesSection: View {
    let settings: ServerConnectionSettings
    var apiClient = BroBuddyAPIClient()

    @State private var devices: [PairedDevice] = []
    @State private var loaded = false
    @State private var busyID: String?
    @State private var error = ""
    @State private var revoking: PairedDevice?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Phones that can connect when remote access is on.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh paired phones")
            }

            if loaded && devices.isEmpty && error.isEmpty {
                Text("No phones paired yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(devices) { device in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).font(.body.weight(.medium))
                        if let seen = device.lastSeen {
                            Text("Last seen \(seen.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if let paired = device.pairedAt {
                            Text("Paired \(paired.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Revoke", role: .destructive) { revoking = device }
                        .settingsButton()
                        .disabled(busyID != nil)
                        .accessibilityIdentifier("revokeDevice-\(device.id)")
                }
            }

            if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .task { await load() }
        .confirmationDialog(
            "Revoke \(revoking?.name ?? "this phone")?",
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })
        ) {
            Button("Revoke", role: .destructive) {
                guard let device = revoking else { return }
                revoking = nil
                Task { await revoke(device) }
            }
            Button("Cancel", role: .cancel) { revoking = nil }
        } message: {
            Text("That phone loses access immediately. It must pair again with a new code to reconnect.")
        }
    }

    private func load() async {
        do {
            devices = try await apiClient.listPairedDevices(using: settings)
            error = ""
        } catch {
            self.error = "Could not load paired phones: \(error.localizedDescription)"
        }
        loaded = true
    }

    private func revoke(_ device: PairedDevice) async {
        busyID = device.id
        defer { busyID = nil }
        do {
            try await apiClient.revokePairedDevice(id: device.id, using: settings)
            devices.removeAll { $0.id == device.id }
            error = ""
        } catch {
            self.error = "Could not revoke \(device.name): \(error.localizedDescription)"
        }
    }
}
#endif
