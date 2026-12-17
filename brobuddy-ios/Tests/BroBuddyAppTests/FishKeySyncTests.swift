import XCTest
@testable import BroBuddyApp

@MainActor
final class FishKeySyncTests: XCTestCase {
    @MainActor
    private final class Fixture {
        var user: String? = "account-a"
        var local = ""
        var remote = FishSyncRemote(user: "account-a", key: "synthetic-key", removed: false, removedDigest: nil)
        var fail = false
        var failClear = false
        var writes: [String] = []
        var deletes = 0
        var beforeRead: (() async -> Void)?
        var beforeWrite: (() async -> Void)?
        var enabled = false
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        lazy var sync = FishSyncCoordinator(
            defaults: defaults, currentUser: { self.user },
            load: { self.local }, save: { self.local = $0; return true }, clear: { if self.failClear { return false }; self.local = ""; return true },
            read: {
                let result = self.remote
                await self.beforeRead?()
                if self.fail { throw URLError(.notConnectedToInternet) }
                return result
            }, write: { key in
                await self.beforeWrite?()
                if self.fail { throw URLError(.notConnectedToInternet) }
                self.writes.append(key)
                self.remote.key = key; self.remote.removed = false
            }, delete: {
                if self.fail { throw URLError(.notConnectedToInternet) }
                self.deletes += 1
                self.remote.removedDigest = self.remote.key.map(FishKeySync.digest)
                self.remote.key = nil; self.remote.removed = true
            }, restored: { if $0 { self.enabled = true } })
    }

    func testSkippedSetupRestoresKeyAndEnablesFish() async {
        let f = Fixture()
        let ok = await f.sync.restore()
        XCTAssertTrue(ok)
        XCTAssertEqual(f.local, "synthetic-key")
        XCTAssertTrue(f.enabled)
    }

    func testExplicitlySavingRemovedKeyRestoresAccountCopy() async {
        let f = Fixture()
        f.remote.key = nil; f.remote.removed = true
        f.remote.removedDigest = FishKeySync.digest("synthetic-key")
        let ok = await f.sync.upload("synthetic-key")
        XCTAssertTrue(ok)
        XCTAssertEqual(f.writes, ["synthetic-key"])
    }

    func testRemovalDeletesNewerRemoteKeyNotJustLocalDigest() async {
        let f = Fixture()
        f.local = "older-local-key"
        let ok = await f.sync.remove()
        XCTAssertTrue(ok)
        XCTAssertNil(f.remote.key)
        XCTAssertEqual(f.deletes, 1)
    }

    func testSignedOutRemovalNeverCallsComputerOrCloud() async {
        let f = Fixture()
        f.user = nil; f.local = "local-key"
        let ok = await f.sync.remove()
        XCTAssertFalse(ok)
        XCTAssertEqual(f.local, "")
        XCTAssertEqual(f.deletes, 0)
    }

    func testOfflineRemovalRetriesAndDoesNotResurrect() async {
        let f = Fixture()
        f.fail = true
        let removed = await f.sync.remove()
        XCTAssertFalse(removed)
        f.fail = false
        let restored = await f.sync.restore()
        XCTAssertTrue(restored)
        XCTAssertEqual(f.local, "")
        XCTAssertEqual(f.deletes, 1)
    }

    func testQueuedOperationDoesNotCrossAccountSwitch() async {
        let f = Fixture()
        f.beforeRead = {
            f.user = "account-b"
            f.sync.accountChanged()
        }
        let ok = await f.sync.upload("account-a-only-key")
        XCTAssertFalse(ok)
        XCTAssertTrue(f.writes.isEmpty)
        XCTAssertEqual(f.local, "")
    }

    func testStaleReadCannotOverwriteNewSave() async {
        let f = Fixture()
        var save: Task<Bool, Never>?
        f.beforeRead = {
            f.beforeRead = nil
            save = Task { await f.sync.upload("new-explicit-key") }
            await Task.yield()
        }
        _ = await f.sync.restore()
        _ = await save?.value
        XCTAssertEqual(f.local, "new-explicit-key")
        XCTAssertEqual(f.remote.key, "new-explicit-key")
    }

    func testDeleteQueuedDuringUploadRunsAfterUpload() async {
        let f = Fixture()
        var deletion: Task<Bool, Never>?
        f.beforeWrite = {
            f.beforeWrite = nil
            deletion = Task { await f.sync.remove() }
            await Task.yield()
        }
        _ = await f.sync.upload("new-explicit-key")
        _ = await deletion?.value
        XCTAssertEqual(f.local, "")
        XCTAssertNil(f.remote.key)
    }

    func testFailedSaveStaysPendingWithoutLeakingToNextAccount() async {
        let f = Fixture()
        f.fail = true
        _ = await f.sync.upload("account-a-only-key")
        f.user = "account-b"
        f.remote = FishSyncRemote(user: "account-b", key: nil, removed: false, removedDigest: nil)
        f.fail = false
        _ = await f.sync.restore()
        XCTAssertTrue(f.writes.isEmpty)
        XCTAssertEqual(f.local, "")
    }

    func testDeferredSaveIsBoundToAccountAtButtonClick() async {
        let f = Fixture()
        let operation = f.sync.beginUpload("account-a-only-key")
        f.user = "account-b"
        f.sync.accountChanged()
        f.remote = FishSyncRemote(user: "account-b", key: "account-b-key", removed: false, removedDigest: nil)
        let result = await operation.value
        XCTAssertFalse(result)
        XCTAssertTrue(f.writes.isEmpty)
        XCTAssertEqual(f.remote.key, "account-b-key")
    }

    func testDeferredRemovalCannotDeleteNextAccountsKey() async {
        let f = Fixture()
        let operation = f.sync.beginRemoval()
        f.user = "account-b"
        f.sync.accountChanged()
        f.remote = FishSyncRemote(user: "account-b", key: "account-b-key", removed: false, removedDigest: nil)
        let result = await operation.value
        XCTAssertFalse(result)
        _ = await f.sync.restore()
        XCTAssertEqual(f.deletes, 0)
        XCTAssertEqual(f.remote.key, "account-b-key")
    }

    func testFailedKeychainClearMustNotUploadPreviousAccountsKey() async {
        let f = Fixture()
        _ = await f.sync.restore()
        f.failClear = true
        f.user = "account-b"
        f.remote = FishSyncRemote(user: "account-b", key: nil, removed: false, removedDigest: nil)
        f.sync.accountChanged()
        _ = await f.sync.restore()
        XCTAssertTrue(f.writes.isEmpty, "a failed clear must quarantine the previous account's key")
    }

    func testPendingRemovalSurvivesSessionExpirationForSameAccount() async {
        let f = Fixture()
        _ = await f.sync.restore()
        f.fail = true
        _ = await f.sync.remove()
        f.sync.accountChanged()
        f.fail = false
        _ = await f.sync.restore()
        XCTAssertNil(f.remote.key)
        XCTAssertEqual(f.local, "")
    }

    func testQuarantinedKeyIsNotAvailableForVoiceConsumption() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(Data(#"{"owner":"account-a","needsClear":true}"#.utf8), forKey: "jarvis.fishKeySync.state.v2")
        defaults.set("account-b", forKey: "jarvis.cloud.activeAccountID")
        XCTAssertFalse(FishVoiceCredentialPolicy.canUseKey(defaults: defaults))
    }

    func testVoiceKeyOwnerMustMatchCurrentAccount() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(Data(#"{"owner":"account-a"}"#.utf8), forKey: "jarvis.fishKeySync.state.v2")
        defaults.set("account-b", forKey: "jarvis.cloud.activeAccountID")
        XCTAssertFalse(FishVoiceCredentialPolicy.canUseKey(defaults: defaults))
        defaults.set("account-a", forKey: "jarvis.cloud.activeAccountID")
        XCTAssertTrue(FishVoiceCredentialPolicy.canUseKey(defaults: defaults))
    }

    func testSchemaInvalidSyncMetadataCannotExposeVoiceKey() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(Data(#"{"owner":123,"needsClear":false}"#.utf8), forKey: "jarvis.fishKeySync.state.v2")
        defaults.set("account-b", forKey: "jarvis.cloud.activeAccountID")
        XCTAssertFalse(FishVoiceCredentialPolicy.canUseKey(defaults: defaults))
    }

    func testDigestIsStableAndDistinct() {
        XCTAssertEqual(FishKeySync.digest("abc"), FishKeySync.digest("abc"))
        XCTAssertNotEqual(FishKeySync.digest("abc"), FishKeySync.digest("abd"))
    }
}
