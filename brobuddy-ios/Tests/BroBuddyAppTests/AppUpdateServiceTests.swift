#if os(macOS)
import XCTest
@testable import BroBuddyApp

final class AppUpdateServiceTests: XCTestCase {
    private let local = "2026.12.01.1200-1234abcd"
    private let newer = "2026.12.02.1200-8765abcd"

    private func manifest(_ version: String) -> Data {
        Data("{\"version\":\"\(version)\",\"dmg_sha256\":\"\(String(repeating: "a", count: 64))\"}".utf8)
    }

    @MainActor
    func testExistingReleaseFeedAndTimestampOrdering() throws {
        let release = try AppUpdateService.Release.parse(manifest(newer))
        XCTAssertEqual(release.version, newer)
        XCTAssertGreaterThan(AppUpdateService.ReleaseVersion(newer)!, AppUpdateService.ReleaseVersion(local)!)
        XCTAssertEqual(AppUpdateService.ReleaseVersion(local), AppUpdateService.ReleaseVersion("2026.12.01.1200-ffffffff"))
        XCTAssertNil(AppUpdateService.ReleaseVersion("1.0.0"))
        XCTAssertNil(AppUpdateService.ReleaseVersion("2026.13.01.1200-1234abcd"))
        XCTAssertNil(AppUpdateService.ReleaseVersion("2026.12.01.2500-1234abcd"))
    }

    @MainActor
    func testRejectsMalformedAndOversizedManifest() {
        XCTAssertThrowsError(try AppUpdateService.Release.parse(Data(repeating: 32, count: AppUpdateService.manifestLimit + 1)))
        XCTAssertThrowsError(try AppUpdateService.Release.parse(Data(#"{"version":"2026.12.02.1200-8765abcd","dmg_sha256":"bad"}"#.utf8)))
        XCTAssertThrowsError(try AppUpdateService.Release.parse(manifest("../../untrusted")))
    }

    @MainActor
    func testNewerReleaseRequiresExplicitConsentBeforeHandoff() async {
        let data = manifest(newer)
        var opened: [URL] = []
        let service = AppUpdateService(installedVersion: { self.local }, fetch: { data }, openDownloadPage: { opened.append($0); return true })
        await service.checkForUpdates()
        guard case .available(let release) = service.state else { return XCTFail("Expected available release") }
        XCTAssertEqual(release.version, newer)
        XCTAssertTrue(opened.isEmpty)
        service.openOfficialDownload()
        XCTAssertEqual(opened, [AppUpdateService.downloadPageURL])
        XCTAssertTrue(service.handoffMessage?.contains("has not been updated") == true)
    }

    @MainActor
    func testOlderAndSameReleasesNeverOfferDowngrade() async {
        for version in [local, "2026.11.30.1200-1234abcd", "2026.11.30.1200-ffffffff"] {
            let data = manifest(version)
            let service = AppUpdateService(installedVersion: { self.local }, fetch: { data }, openDownloadPage: { _ in XCTFail("Must not open"); return false })
            await service.checkForUpdates()
            XCTAssertEqual(service.state, .current)
            service.openOfficialDownload()
        }
    }

    @MainActor
    func testSameMinuteDifferentRevisionIsOfferedAsADifferentRelease() async {
        let rebuilt = "2026.12.01.1200-ffffffff"
        let service = AppUpdateService(installedVersion: { self.local }, fetch: { self.manifest(rebuilt) }, openDownloadPage: { _ in XCTFail("Must not open"); return false })
        await service.checkForUpdates()
        guard case .available(let release) = service.state else { return XCTFail("Expected available release") }
        XCTAssertEqual(release.version, rebuilt)
    }

    @MainActor
    func testUnknownInstallDoesNotInventAnAvailableVersion() async {
        let service = AppUpdateService(installedVersion: { "1.0.0" }, fetch: { XCTFail("Must not fetch"); return Data() })
        await service.checkForUpdates()
        XCTAssertEqual(service.state, .unknownInstalledVersion)
    }

    @MainActor
    func testFailuresDoNotExposeTransportDetailsAndCanRetry() async {
        var attempt = 0
        let data = manifest(newer)
        let service = AppUpdateService(installedVersion: { self.local }, fetch: {
            attempt += 1
            if attempt == 1 { throw NSError(domain: "private-error-details", code: 1) }
            return data
        }, openDownloadPage: { _ in false })
        await service.checkForUpdates()
        guard case .failed(let message) = service.state else { return XCTFail("Expected failure") }
        XCTAssertFalse(message.contains("private-error-details"))
        await service.checkForUpdates()
        guard case .available = service.state else { return XCTFail("Expected successful retry") }
        service.openOfficialDownload()
        XCTAssertEqual(service.handoffMessage, "Could not open the official download page. Try again.")
    }
}
#endif
