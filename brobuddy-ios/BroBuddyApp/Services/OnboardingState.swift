import Combine
import Foundation

/// Existing installs keep their choices; only a genuinely new profile enters setup.
enum OnboardingState {
    static func needsSetup(defaults: UserDefaults = .standard) -> Bool {
        if defaults.bool(forKey: "jarvis.onboardingCompleted") { return false }
        if defaults.bool(forKey: "jarvis.honorificOnboarded") {
            defaults.set(true, forKey: "jarvis.onboardingCompleted")
            return false
        }
        return true
    }

    static func validName(_ name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = name.unicodeScalars.first, CharacterSet.letters.contains(first), name.count <= 28,
              !["sir", "ma'am", "madam", "thưa ngài", "ngài"].contains(name.lowercased()) else { return false }
        return name.unicodeScalars.allSatisfy {
            CharacterSet.letters.union(.whitespaces).union(CharacterSet(charactersIn: "'-’.")).contains($0)
        }
    }
}

struct OnboardingIntegrationStatus: Decodable, Equatable {
    var configured: Bool
    var hint: String
}

struct OnboardingIntegrations: Decodable {
    var fish: OnboardingIntegrationStatus
    var composio: OnboardingIntegrationStatus
}

/// An API key may be sent only over TLS, or in plaintext to the loopback host that runs the
/// local server. A remote host over plaintext HTTP is always refused.
enum OnboardingKeyDestination {
    static func isAllowed(host: String?, useTLS: Bool) -> Bool {
        if useTLS { return true }
        let host = (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectiveHost = host.isEmpty ? "127.0.0.1" : host
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(effectiveHost)
    }
}

// These endpoints are canonical. A redirect must stay on the exact origin it started on:
// server tokens and key bodies must never follow a cross-origin redirect.
final class LocalServerRedirectBlocker: NSObject, URLSessionTaskDelegate {
    static let session = makeSession()
    static let client = BroBuddyAPIClient(session: session)

    static func makeSession(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        URLSession(configuration: configuration, delegate: LocalServerRedirectBlocker(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(LocalServerRedirectBlocker.isSameOrigin(task.originalRequest?.url, request.url) ? request : nil)
    }

    /// Same scheme, host and effective port. Anything else drops the redirect so no
    /// credential (Authorization / X-Jarvis-Token) is replayed to a different origin.
    static func isSameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        return origin(a) == origin(b)
    }

    private static func origin(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
}

/// Requests carry keys directly to the authenticated local host. Never persist drafts.
@MainActor
final class OnboardingIntegrationsModel: ObservableObject {
    @Published private(set) var statuses: OnboardingIntegrations?
    @Published private(set) var busy = false
    @Published private(set) var error = ""
    private let client: BroBuddyAPIClient

    init(client: BroBuddyAPIClient = LocalServerRedirectBlocker.client) { self.client = client }

    func status(for provider: String) -> OnboardingIntegrationStatus? {
        provider == "fish" ? statuses?.fish : statuses?.composio
    }

    func refresh(settings: ServerConnectionSettings) async {
        busy = true
        defer { busy = false }
        do {
            let data = try await client.performRequest(path: "/api/integrations", method: "GET", settings: settings)
            statuses = try JSONDecoder().decode(OnboardingIntegrations.self, from: data)
            error = ""
        } catch {
            self.error = "Cannot read local integrations. Check the computer connection and retry."
        }
    }

    /// On iPhone, skipping optional setup is never a remote disable/delete operation.
    /// A stale pairing or unavailable computer must not block Google sign-in.
    @discardableResult
    func skipSetup(_ provider: String, settings: ServerConnectionSettings, onPhone: Bool) async -> Bool {
        guard ["fish", "composio"].contains(provider) else { return false }
        if onPhone {
            error = ""
            return true
        }
        return await change(provider, settings: settings)
    }

    @discardableResult
    func change(_ provider: String, key: String? = nil, settings: ServerConnectionSettings) async -> Bool {
        guard ["fish", "composio"].contains(provider), !busy else { return false }
        if key != nil {
            guard OnboardingKeyDestination.isAllowed(host: settings.host, useTLS: settings.useTLS) else {
                error = "Use HTTPS or add the key directly on your computer. Keys cannot be sent over an unencrypted connection."
                return false
            }
        }
        busy = true
        defer { busy = false }
        do {
            let body = try key.map { try JSONEncoder().encode(["api_key": $0]) }
            let data = try await client.performRequest(path: "/api/integrations/\(provider)", method: key == nil ? "DELETE" : "PUT", body: body, settings: settings)
            statuses = try JSONDecoder().decode(OnboardingIntegrations.self, from: data)
            error = ""
            // This card edits the computer's Keychain. Its server schedules account sync;
            // never copy a computer key into the phone's separate Keychain here.
            return true
        } catch {
            // Do not surface backend/SDK errors, which can contain credentials.
            self.error = key == nil ? "Could not disable this integration. Retry before continuing." : "Could not validate or save the key. Check it and retry."
            return false
        }
    }
}
