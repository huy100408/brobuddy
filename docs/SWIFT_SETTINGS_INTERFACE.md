# Swift Settings integration interface

Service-owned interface for UI implementation (all types public).

```swift
enum ProviderProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case openai, anthropic
    var id: String { get }
}
struct ProviderSettings: Codable, Equatable, Sendable {
    var baseURL: String
    var protocolType: ProviderProtocol
    var model: String
    var apiKeyConfigured: Bool
    var computerUseEnabled: Bool
    var revision: Int
    init(baseURL: String = "http://127.0.0.1:20128/v1", protocolType: ProviderProtocol = .openai, model: String = "", apiKeyConfigured: Bool = false, computerUseEnabled: Bool = false, revision: Int = 0)
}
struct ProviderModel: Codable, Equatable, Identifiable, Sendable { let id: String; let name: String }
struct ProviderModelsResponse: Codable, Sendable { let models: [ProviderModel]; let verified: Bool; let message: String }
struct ProviderTestResponse: Codable, Sendable { let ok: Bool; let message: String }
// BroBuddyAPIClient methods:
func getProviderSettings(using settings: ServerConnectionSettings) async throws -> ProviderSettings
func saveProviderSettings(_ provider: ProviderSettings, apiKey: String? = nil, clearAPIKey: Bool = false, using settings: ServerConnectionSettings) async throws -> ProviderSettings
func discoverProviderModels(using settings: ServerConnectionSettings) async throws -> ProviderModelsResponse
func testProvider(using settings: ServerConnectionSettings) async throws -> ProviderTestResponse

@MainActor final class ProviderSettingsStore: ObservableObject {
    @Published var settings: ProviderSettings
    @Published private(set) var models: [ProviderModel]
    @Published private(set) var isBusy: Bool
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var testSucceeded: Bool
    init(client: BroBuddyAPIClient = BroBuddyAPIClient())
    func load(using connection: ServerConnectionSettings) async
    func save(using connection: ServerConnectionSettings, apiKey: String? = nil, clearAPIKey: Bool = false) async
    func discover(using connection: ServerConnectionSettings) async
    func test(using connection: ServerConnectionSettings) async
}
```

Store keeps NO API key property and persists nothing. UI owns transient SecureField, explicit credential confirmation, and clears it after submission. Discover/Test operate on saved server configuration; UI must explain this and not imply discovery proves usability.

AudioPlayerService remains MainActor ObservableObject. Existing playBase64Audio(_:text:), enqueueAudioData(_:text:), stopPlayback() remain. New `@Published var autoPlayEnabled: Bool`, `@Published var voiceIdentifier: String`, `@Published var speechRate: Float`, `@Published private(set) var errorMessage: String?`, `var availableVoices: [AVSpeechSynthesisVoice] { get }`, `func testVoice()`, `func stop()`. Existing `isMuted` stops both audio and speech. Test Voice is explicit playback (ignores autoplay, honors mute), independent of network/auth. Missing/bad audio falls back to text.

SpeechRecognizerService: new `func requestPermissionsAndWait() async -> Bool`, `func startPushToTalkAwaitingPermissions() async`, existing sync wrappers retained. `stopPushToTalkAndCommit() -> String?` RETURNS text only, does NOT invoke callback; caller sends returned text once. Hands-free uses onCommandRecognized callback. UI should await permission-aware start.

KeychainHelper adds throwing `saveConnectionSettingsSecurely(_:) throws` and `loadConnectionSettingsSecurely() throws -> ServerConnectionSettings`. UI must catch/display errors. Compatibility wrappers remain and expose `@MainActor static var lastError: String?` via a separate notification-free value; prefer throwing APIs. No fallback token in UserDefaults; no default development token. Connection settings gain `voiceIdentifier: String` and `speechRate: Float` with backwards-compatible decoding. Token is never encoded in preferences.
