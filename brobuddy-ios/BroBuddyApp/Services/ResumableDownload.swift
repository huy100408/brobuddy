import CryptoKit
import Foundation

/// Big-file download that picks up where it stopped. Bytes land in `<file>.part`; a retry asks for
/// `Range: bytes=<part size>-` and appends on 206, starts over on 200. The finished file must match
/// its SHA-256 before it replaces the destination; a mismatch deletes the part so the next try is clean.
final class ResumableDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error, Equatable { case http(Int), hashMismatch, io, network }

    let url: URL
    let destination: URL
    let sha256: String
    private let configuration: URLSessionConfiguration
    private var progress: (Int64, Int64?) -> Void = { _, _ in }
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var expected: Int64?
    private var failure: Failure?
    private var continuation: CheckedContinuation<Void, Error>?

    var partFile: URL { destination.appendingPathExtension("part") }

    init(url: URL, destination: URL, sha256: String, configuration: URLSessionConfiguration = .default) {
        self.url = url
        self.destination = destination
        self.sha256 = sha256.lowercased()
        self.configuration = configuration
    }

    /// Bytes already on disk from an earlier, interrupted try.
    var resumableBytes: Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: partFile.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    func run(progress: @escaping (_ done: Int64, _ total: Int64?) -> Void = { _, _ in }) async throws {
        self.progress = progress
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: partFile.path) { fm.createFile(atPath: partFile.path, contents: nil) }
        } catch { throw Failure.io }
        written = resumableBytes
        var request = URLRequest(url: url)
        if written > 0 { request.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                continuation = c
                session.dataTask(with: request).resume()
            }
        } onCancel: { session.invalidateAndCancel() }
        try finish()
    }

    private func finish() throws {
        guard (try? Self.sha256(of: partFile)) == sha256 else {
            try? FileManager.default.removeItem(at: partFile)
            throw Failure.hashMismatch
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: partFile, to: destination)
        } catch { throw Failure.io }
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            switch status {
            case 206 where Self.rangeStart(response) == written:
                handle = try FileHandle(forWritingTo: partFile)
                try handle?.seekToEnd()
                expected = response.expectedContentLength > 0 ? written + response.expectedContentLength : nil
            case 200, 206: // full body (server ignored Range, or the range does not line up): start over
                written = 0
                handle = try FileHandle(forWritingTo: partFile)
                try handle?.truncate(atOffset: 0)
                expected = response.expectedContentLength > 0 ? response.expectedContentLength : nil
            case 416: // asked past the end: the part is already complete; let the hash decide
                completionHandler(.cancel); finishTask(nil); return
            default:
                failure = .http(status); completionHandler(.cancel); finishTask(nil); return
            }
        } catch {
            failure = .io; completionHandler(.cancel); finishTask(nil); return
        }
        progress(written, expected)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try handle?.write(contentsOf: data) } catch { failure = .io; dataTask.cancel(); return }
        written += Int64(data.count)
        progress(written, expected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finishTask(error)
    }

    private func finishTask(_ error: Error?) {
        try? handle?.close()
        handle = nil
        guard let c = continuation else { return }
        continuation = nil
        if let failure { c.resume(throwing: failure) }
        else if error != nil { c.resume(throwing: Failure.network) } // includes cancel: the part stays for next time
        else { c.resume() }
    }

    /// "bytes 100-499/500" -> 100.
    static func rangeStart(_ response: URLResponse) -> Int64? {
        guard let value = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
              let range = value.split(separator: " ").last?.split(separator: "-").first else { return nil }
        return Int64(range)
    }
}
