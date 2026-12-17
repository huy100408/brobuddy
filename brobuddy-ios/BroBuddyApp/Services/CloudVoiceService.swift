import Foundation

/// Vietnamese replies in the Hải Đăng voice when no Mac is reachable.
///
/// The voice runs on BroBuddy's cloud voice server (VieNeu-TTS, `voice-server/`). Its
/// address comes from the release site's `voice.json`, so a new server never needs a new
/// app build. The request carries the user's Supabase access token, so the address must
/// be HTTPS on the BroBuddy voice host; anything else is ignored.
enum CloudVoiceService {
    enum Route: Equatable { case cloud, fish, system }

    static let configURL = URL(string: "https://huy100408.github.io/jarvis-install/voice.json")!
    static let endpointKey = "jarvis.cloudVoice.viEndpoint"
    /// Short pieces: the first one is ready in a couple of seconds.
    static let pieceLimit = 220
    /// BroBuddy voice hosts: a cloud VM (`*.sslip.io`) or the voice laptop on Brian's
    /// tailnet through Tailscale Funnel.
    private static let allowedHostSuffixes = [".sslip.io", ".tail164ae8.ts.net"]

    /// Voices to try, in order, for one reply.
    static func routes(language: String, engine: String, hasCloud: Bool, fishActive: Bool) -> [Route] {
        if engine == "iphone" { return [.system] }  // the user chose the iPhone voice
        var out: [Route] = []
        if language == "vi" && hasCloud { out.append(.cloud) }
        if fishActive { out.append(.fish) }
        out.append(.system)
        return out
    }

    static func endpoint(from data: Data) -> URL? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["vi_tts_url"] as? String,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHostSuffixes.contains(where: { host.hasSuffix($0) && host.count > $0.count }),
              url.path == "/v1/tts" else { return nil }
        return url
    }

    static var endpoint: URL? {
        UserDefaults.standard.string(forKey: endpointKey).flatMap(URL.init(string:))
    }

    /// Fetch the current voice server address; keeps the last good one on failure.
    static func refreshEndpoint() async {
        var request = URLRequest(url: configURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        if let url = endpoint(from: data) {
            UserDefaults.standard.set(url.absoluteString, forKey: endpointKey)
        } else {
            UserDefaults.standard.removeObject(forKey: endpointKey)  // server retired or invalid
        }
    }

    static func chunks(_ text: String) -> [String] {
        PhoneVoiceService.chunks(text, limit: pieceLimit, maxChunks: 40)
    }

    static func isWAV(_ data: Data) -> Bool {
        data.count > 44 && data.prefix(4) == Data("RIFF".utf8) && data.subdata(in: 8..<12) == Data("WAVE".utf8)
    }

    struct VoiceError: Error {}

    /// One piece of Vietnamese text as Hải Đăng WAV audio.
    @MainActor
    static func synthesize(_ text: String) async throws -> Data {
        guard let url = endpoint else { throw VoiceError() }
        let token = try await CloudSession.shared.accessToken()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": VietnameseSpeechText.forSpeech(text, language: "vi")
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, isWAV(data) else { throw VoiceError() }
        return data
    }
}
