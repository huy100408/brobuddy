import Foundation

/// Server answer for GET/PUT `/api/settings/remote-access`.
/// off = only this Mac can connect; on = paired phones on the LAN / Tailscale can connect.
struct RemoteAccessState: Equatable, Sendable {
    var enabled: Bool
    /// The server rebinds its listener only on restart, so a change may not be live yet.
    var requiresRestart: Bool
    /// Where paired phones can reach this Mac when enabled (e.g. "192.168.1.5:20129").
    var addresses: [String]

    static func parse(_ data: Data) throws -> RemoteAccessState {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let enabled = object["enabled"] as? Bool else { throw URLError(.cannotParseResponse) }
        return RemoteAccessState(
            enabled: enabled,
            requiresRestart: object["requires_restart"] as? Bool ?? false,
            addresses: (object["addresses"] as? [Any])?.compactMap { $0 as? String } ?? []
        )
    }
}

/// One phone that redeemed a pairing code. Fields are read tolerantly because the list
/// endpoint may name them differently across server versions.
struct PairedDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let pairedAt: Date?
    let lastSeen: Date?

    /// Accepts `[...]` or `{"devices": [...]}`. Entries without an id are dropped
    /// (they could not be revoked).
    static func parseList(_ data: Data) throws -> [PairedDevice] {
        let root = try JSONSerialization.jsonObject(with: data)
        let rows: [[String: Any]]
        if let array = root as? [[String: Any]] {
            rows = array
        } else if let object = root as? [String: Any], let array = object["devices"] as? [[String: Any]] {
            rows = array
        } else {
            throw URLError(.cannotParseResponse)
        }
        return rows.compactMap { row in
            let rawID = row["id"] ?? row["device_id"]
            let id: String
            if let s = rawID as? String, !s.isEmpty { id = s }
            else if let n = rawID as? NSNumber { id = n.stringValue }
            else { return nil }
            let name = (row["name"] ?? row["device_name"] ?? row["label"]) as? String
            return PairedDevice(
                id: id,
                name: (name?.isEmpty == false ? name! : "Unnamed phone"),
                pairedAt: date(row["created_at"] ?? row["paired_at"]),
                lastSeen: date(row["last_seen"] ?? row["last_seen_at"])
            )
        }
    }

    private static func date(_ value: Any?) -> Date? {
        if let n = value as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue) }
        if let s = value as? String { return ISO8601DateFormatter().date(from: s) }
        return nil
    }
}

extension BroBuddyAPIClient {
    func getRemoteAccess(using settings: ServerConnectionSettings) async throws -> RemoteAccessState {
        try RemoteAccessState.parse(await performRequest(path: "/api/settings/remote-access", method: "GET", settings: settings))
    }

    func setRemoteAccess(_ enabled: Bool, using settings: ServerConnectionSettings) async throws -> RemoteAccessState {
        let body = try JSONSerialization.data(withJSONObject: ["enabled": enabled])
        return try RemoteAccessState.parse(
            await performRequest(path: "/api/settings/remote-access", method: "PUT", body: body, settings: settings))
    }

    func listPairedDevices(using settings: ServerConnectionSettings) async throws -> [PairedDevice] {
        try PairedDevice.parseList(await performRequest(path: "/api/pairing/devices", method: "GET", settings: settings))
    }

    func revokePairedDevice(id: String, using settings: ServerConnectionSettings) async throws {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw URLError(.badURL)
        }
        _ = try await performRequest(path: "/api/pairing/devices/\(encoded)", method: "DELETE", settings: settings)
    }
}
