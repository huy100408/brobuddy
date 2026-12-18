#if os(macOS)
import AppKit
import Foundation

/// Checks the existing release feed; never executes the release site's installer.
@MainActor
final class AppUpdateService: ObservableObject {
    nonisolated static let manifestURL = URL(string: "https://huy100408.github.io/jarvis-install/latest-mac.json")!
    static let downloadPageURL = URL(string: "https://huy100408.github.io/jarvis-install/")!
    nonisolated static let manifestLimit = 16_384
    static let installationBlocker = "Automatic installation is unavailable: current releases are ad-hoc signed, without a trusted publisher signature. Downloading an update does not install it. Your current app, keys and settings stay unchanged."

    struct Release: Decodable, Equatable {
        let version: String
        let dmgSHA256: String
        enum CodingKeys: String, CodingKey {
            case version
            case dmgSHA256 = "dmg_sha256"
        }

        static func parse(_ data: Data) throws -> Release {
            guard data.count <= AppUpdateService.manifestLimit else { throw CheckError.invalidManifest }
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard ReleaseVersion(release.version) != nil,
                  release.dmgSHA256.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil
            else { throw CheckError.invalidManifest }
            return release
        }
    }

    /// Release builds use YYYY.MM.DD.HHmm-<8-character git SHA>, not app version 1.0.0.
    struct ReleaseVersion: Comparable {
        let stamp: String
        let revision: String
        init?(_ value: String) {
            guard value.range(of: "^[0-9]{4}\\.[0-9]{2}\\.[0-9]{2}\\.[0-9]{4}-[a-fA-F0-9]{8}$", options: .regularExpression) != nil else { return nil }
            let parts = value.split(separator: "-")
            let stamp = String(parts[0])
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy.MM.dd.HHmm"
            formatter.isLenient = false
            guard let date = formatter.date(from: stamp), formatter.string(from: date) == stamp else { return nil }
            self.stamp = stamp
            revision = String(parts[1]).lowercased()
        }
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.stamp < rhs.stamp }
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.stamp == rhs.stamp }
    }

    enum State: Equatable {
        case idle, checking, current
        case available(Release)
        case unknownInstalledVersion
        case failed(String)
    }
    enum CheckError: Error { case invalidManifest, invalidResponse }

    @Published private(set) var state: State = .idle
    @Published private(set) var handoffMessage: String?
    private let installedVersion: () -> String?
    private let fetch: () async throws -> Data
    private let openDownloadPage: (URL) -> Bool

    init(
        installedVersion: @escaping () -> String? = AppUpdateService.readInstalledVersion,
        fetch: @escaping () async throws -> Data = AppUpdateService.fetchManifest,
        openDownloadPage: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.installedVersion = installedVersion
        self.fetch = fetch
        self.openDownloadPage = openDownloadPage
    }

    func checkForUpdates() async {
        guard state != .checking else { return }
        handoffMessage = nil
        state = .checking
        // Off the main thread: a re-signed build reading ~/Documents waits on the TCC prompt.
        let read = installedVersion
        guard let installed = await Task.detached(operation: { read() }).value,
              let local = ReleaseVersion(installed) else {
            state = .unknownInstalledVersion
            return
        }
        do {
            let release = try Release.parse(try await fetch())
            guard let remote = ReleaseVersion(release.version) else { throw CheckError.invalidManifest }
            // A different SHA at the same minute is a different build; SHAs have no
            // order, so it counts as available. An older stamp never does.
            let sameStamp = remote.stamp == local.stamp
            let isDifferent = remote > local || (sameStamp && remote.revision != local.revision)
            state = isDifferent ? .available(release) : .current
        } catch {
            if Task.isCancelled { state = .idle; return }
            state = .failed("Could not check for updates. Check your connection and try again.")
        }
    }

    /// Only a deliberate button action opens the official site; no launch-time installation.
    func openOfficialDownload() {
        guard case .available = state else { return }
        handoffMessage = openDownloadPage(Self.downloadPageURL)
            ? "Official download page opened. This app has not been updated."
            : "Could not open the official download page. Try again."
    }

    nonisolated static func readInstalledVersion() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        // Installs made before the rename live in ~/Documents/Jarvis.
        let candidates = ["Documents/BroBuddy", "Documents/Jarvis"].map { home.appendingPathComponent($0) }
        guard let root = candidates.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("VERSION").path) })
                ?? candidates.first(where: { fm.fileExists(atPath: $0.path) }) else { return nil }
        guard !fm.fileExists(atPath: root.appendingPathComponent(".brobuddy-dev").path),
              !fm.fileExists(atPath: root.appendingPathComponent(".jarvis-dev").path),
              let handle = try? FileHandle(forReadingFrom: root.appendingPathComponent("VERSION")) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 128), data.count < 128 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func fetchManifest() async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoUpdateRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: manifestURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url == manifestURL,
              response.expectedContentLength <= Int64(manifestLimit)
        else { throw CheckError.invalidResponse }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < manifestLimit else { throw CheckError.invalidManifest }
            data.append(byte)
        }
        return data
    }
}

private final class NoUpdateRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
#endif
