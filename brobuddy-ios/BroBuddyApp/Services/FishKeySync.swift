import Foundation
import CryptoKit

struct FishSyncRemote: Decodable {
    var user: String
    var key: String?
    var removed: Bool
    var removedDigest: String?

    enum CodingKeys: String, CodingKey {
        case user, key, removed
        case removedDigest = "removed_digest"
    }
}

/// Shared strict schema for reconciliation and credential consumers.
struct FishSyncLocalState: Codable {
    var owner: String?
    var agreed: String?
    var pending: String?
    var needsClear: Bool?
}

/// Account-scoped, serialized reconciliation. Only digests/intents go in preferences;
/// credentials remain in Keychain and travel to the signed-in user's encrypted account row.
/// Dependencies are injected so race tests never touch a real account or Keychain.
@MainActor
final class FishSyncCoordinator {
    private typealias State = FishSyncLocalState
    private let defaults: UserDefaults
    private let stateKey = "jarvis.fishKeySync.state.v2"
    private let currentUser: () -> String?
    private let load: () -> String
    private let save: (String) -> Bool
    private let clear: () -> Bool
    private let read: () async throws -> FishSyncRemote
    private let write: (String) async throws -> Void
    private let delete: () async throws -> Void
    private let restored: (Bool) -> Void
    private var state: State
    private var epoch = 0
    private var revision = 0
    private var tail: Task<Bool, Never>?

    init(defaults: UserDefaults, currentUser: @escaping () -> String?,
         load: @escaping () -> String, save: @escaping (String) -> Bool, clear: @escaping () -> Bool,
         read: @escaping () async throws -> FishSyncRemote,
         write: @escaping (String) async throws -> Void, delete: @escaping () async throws -> Void,
         restored: @escaping (Bool) -> Void = { _ in }) {
        self.defaults = defaults; self.currentUser = currentUser
        self.load = load; self.save = save; self.clear = clear
        self.read = read; self.write = write; self.delete = delete; self.restored = restored
        if let data = defaults.data(forKey: stateKey) {
            if let decoded = try? JSONDecoder().decode(State.self, from: data) {
                state = decoded
            } else {
                state = State(needsClear: true)
                // Persist quarantine immediately, even if clearing cannot run yet.
                defaults.set(try? JSONEncoder().encode(state), forKey: stateKey)
            }
        } else {
            state = State()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: stateKey) }
    }

    private let removalOwnersKey = "jarvis.fishKeySync.removalOwners.v1"

    private func rememberRemoval() {
        guard state.pending == "removing", let owner = state.owner else { return }
        var owners = Set(defaults.stringArray(forKey: removalOwnersKey) ?? [])
        owners.insert(owner)
        defaults.set(Array(owners), forKey: removalOwnersKey)
    }

    private func forgetRemoval(_ owner: String) {
        var owners = Set(defaults.stringArray(forKey: removalOwnersKey) ?? [])
        owners.remove(owner)
        defaults.set(Array(owners), forKey: removalOwnersKey)
    }

    func accountChanged() {
        epoch += 1; revision += 1
        rememberRemoval()
        // A failed Keychain delete must not turn the old credential into an unowned key.
        state = State(needsClear: !clear())
        persist()
    }

    private func bind() -> Bool {
        if state.needsClear == true {
            guard clear() else { return false }
            state.needsClear = false
            persist()
        }
        let user = currentUser()
        if user != state.owner {
            epoch += 1; revision += 1
            if state.owner != nil {
                rememberRemoval()
                guard clear() else {
                    state.needsClear = true; persist()
                    return false
                }
                state = State(owner: user)
            } else {
                // A key deliberately entered before the first sign-in belongs to that first account.
                state.owner = user
            }
        }
        if let user, (defaults.stringArray(forKey: removalOwnersKey) ?? []).contains(user) {
            state.pending = "removing"
        }
        persist()
        return true
    }

    /// Register explicit intent synchronously with the UI action, before any Task can be deferred.
    func beginUpload(_ key: String) -> Task<Bool, Never> {
        guard bind() else { return Task { false } }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, save(key) else { return Task { false } }
        revision += 1
        if let user = currentUser() { forgetRemoval(user) }
        state.pending = "save" // Explicit save wins even when re-adding a previously removed key.
        persist()
        return enqueue()
    }

    @discardableResult
    func upload(_ key: String) async -> Bool { await beginUpload(key).value }

    func beginRemoval() -> Task<Bool, Never> {
        guard bind() else { return Task { false } }
        revision += 1
        state.pending = currentUser() == nil ? nil : "removing"
        state.agreed = nil
        rememberRemoval()
        state.needsClear = !clear()
        persist()
        guard state.needsClear != true else { return Task { false } }
        return enqueue()
    }

    @discardableResult
    func remove() async -> Bool { await beginRemoval().value }

    @discardableResult
    func restore() async -> Bool {
        guard bind() else { return false }
        return await enqueue().value
    }

    private func enqueue() -> Task<Bool, Never> {
        guard let user = currentUser() else { return Task { false } }
        let gen = epoch
        let previous = tail
        let task = Task { @MainActor in
            _ = await previous?.value
            guard gen == self.epoch, user == self.currentUser(), user == self.state.owner else { return false }
            return await self.reconcile(user: user, gen: gen)
        }
        tail = task
        return task
    }

    private func valid(_ user: String, _ gen: Int, _ rev: Int) -> Bool {
        gen == epoch && rev == revision && currentUser() == user && state.owner == user
    }

    private func reconcile(user: String, gen: Int) async -> Bool {
        let rev = revision
        do {
            let remote = try await read()
            guard valid(user, gen, rev), remote.user == user else { return false }
            if state.pending == "removing" {
                // shortcut: an offline explicit removal may delete a newer remote key on replay.
                if !remote.removed || remote.key != nil { try await delete() }
                guard valid(user, gen, rev) else { return false }
                forgetRemoval(user)
                state.pending = nil; state.agreed = "disabled"; persist()
                return true
            }
            let local = load().trimmingCharacters(in: .whitespacesAndNewlines)
            let changedHere = !local.isEmpty && FishKeySync.digest(local) != state.agreed
                && FishKeySync.digest(local) != remote.removedDigest
            if state.pending == "save" || changedHere {
                guard !local.isEmpty else { return false }
                try await write(local)
                guard valid(user, gen, rev) else { return false }
                state.pending = nil; state.agreed = FishKeySync.digest(local); persist()
                return true
            }
            if remote.removed {
                if !local.isEmpty && !clear() {
                    state.needsClear = true; persist()
                    return false
                }
                if state.agreed != nil { state.agreed = "disabled" }
                persist()
                return true
            }
            let key = remote.key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if key.isEmpty { return true }
            if local == key {
                state.agreed = FishKeySync.digest(key); persist()
                return true
            }
            if local.isEmpty && state.agreed != nil { return true } // disabled on this device
            let firstRestore = local.isEmpty && state.agreed == nil
            guard save(key) else { return false }
            state.agreed = FishKeySync.digest(key); persist()
            restored(firstRestore)
            return true
        } catch {
            // Preserve the intent for launch, foreground or a subsequent sign-in retry.
            return false
        }
    }
}

@MainActor
enum FishKeySync {
    private static var lastSettings: ServerConnectionSettings?
    private static var accountToken = ""
    #if os(iOS)
    private static let phone = FishSyncCoordinator(
        defaults: .standard, currentUser: { CloudSession.shared.accountID },
        load: { PhoneVoiceService.loadKeyForSync() ?? "" }, save: { PhoneVoiceService.saveKey($0) },
        clear: { PhoneVoiceService.clearKey() },
        read: {
            let data = try await CloudSession.shared.rpcData("get_my_provider_secret", body: ["provider": "fish"])
            return try JSONDecoder().decode(FishSyncRemote.self, from: data)
        }, write: { key in
            let data = try await CloudSession.shared.rpcData("set_my_provider_secret", body: ["provider": "fish", "secret": key])
            guard (try? JSONDecoder().decode(Bool.self, from: data)) == true else { throw URLError(.badServerResponse) }
        }, delete: {
            let data = try await CloudSession.shared.rpcData("delete_my_provider_secret", body: ["provider": "fish"])
            guard (try? JSONDecoder().decode(Bool.self, from: data)) == true else { throw URLError(.badServerResponse) }
        }, restored: { if $0 { PhoneVoiceService.engine = "fish" } })
    #endif

    static func accountChanged() {
        #if os(iOS)
        phone.accountChanged()
        #endif
        accountToken = ""
    }

    static func setAccountToken(_ token: String) { accountToken = token }

    static func beginUpload(_ key: String) -> Task<Bool, Never> {
        #if os(iOS)
        return phone.beginUpload(key)
        #else
        return Task { false } // The server alone uploads computer keys after saving them.
        #endif
    }

    static func beginRemoval() -> Task<Bool, Never> {
        #if os(iOS)
        return phone.beginRemoval()
        #else
        return beginComputerRemoval(settings: lastSettings ?? KeychainHelper.loadConnectionSettings())
        #endif
    }

    @discardableResult
    static func remove() async -> Bool { await beginRemoval().value }

    /// The integration card explicitly controls the computer, not the phone-only key.
    static func beginComputerRemoval(settings: ServerConnectionSettings) -> Task<Bool, Never> {
        let token = accountToken
        return Task { await computer("delete", settings: settings, expectedToken: token) }
    }

    static func removeFromComputer(settings: ServerConnectionSettings) async -> Bool {
        await beginComputerRemoval(settings: settings).value
    }

    static func restore(settings: ServerConnectionSettings) async {
        lastSettings = settings
        #if os(iOS)
        _ = await phone.restore()
        #else
        _ = await computer("sync")
        #endif
    }

    nonisolated static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func computer(_ action: String, settings override: ServerConnectionSettings? = nil,
                                 expectedToken: String? = nil) async -> Bool {
        guard !accountToken.isEmpty, expectedToken == nil || expectedToken == accountToken else { return false }
        let token = accountToken
        let settings = override ?? lastSettings ?? KeychainHelper.loadConnectionSettings()
        #if os(macOS)
        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["", "127.0.0.1", "localhost", "::1", "[::1]"].contains(host) else { return false }
        #else
        guard action == "delete", PairingStore.isPairedValid() else { return false }
        #endif
        guard let data = try? await LocalServerRedirectBlocker.client.performRequest(
            path: "/api/integrations/fish/account/\(action)", method: "POST",
            userToken: token, settings: settings), token == accountToken,
            let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let action = result["action"] as? String else { return false }
        return ["pushed", "installed", "removed", "cleared", "none"].contains(action)
    }
}
