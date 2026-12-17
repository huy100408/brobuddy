import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import BroBuddyApp

final class BroBuddyAppTests: XCTestCase {

    func testFishSettingsDecodeAndWriteOnlyPayload() throws {
        let data = Data(#"{"tts_engine":"fish","kokoro_voice":"am_fenrir","fish_model":"s2.1-pro-free","fish_reference_id":"5d54f31470f743a796e3ee669941d449","fish_api_key_configured":true,"auto_approve":true,"mac_admin_password_configured":true}"#.utf8)
        let settings = try JSONDecoder().decode(ProviderSettings.self, from: data)
        XCTAssertEqual(settings.ttsEngine, "fish")
        XCTAssertTrue(settings.fishApiKeyConfigured)
        XCTAssertEqual(settings.kokoroVoice, "am_fenrir")
        XCTAssertTrue(settings.autoApprove)
        XCTAssertTrue(settings.macAdminPasswordConfigured)

        let payload = ProviderUpdatePayload(
            baseURL: settings.baseURL,
            protocolType: settings.protocol,
            model: settings.model,
            computerUseEnabled: false,
            autoApprove: true,
            ttsEngine: "fish",
            fishApiKey: "test-key",
            macAdminPassword: "mypassword",
            adminConsentAccepted: true
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual(json["tts_engine"] as? String, "fish")
        XCTAssertEqual(json["fish_api_key"] as? String, "test-key")
        XCTAssertEqual(json["auto_approve"] as? Bool, true)
        XCTAssertEqual(json["mac_admin_password"] as? String, "mypassword")
        XCTAssertEqual(json["admin_consent_accepted"] as? Bool, true)
        XCTAssertNil(json["api_key"])
        XCTAssertEqual(try JSONDecoder().decode(ProviderSettings.self, from: Data("{}".utf8)).fishModel, "s2.1-pro-free")
    }

    @MainActor
    func testSpeechChunksQueueWithoutInterruptingAcknowledgement() {
        let audio = AudioPlayerService()
        audio.enqueueSpeech("Checking the time now, Sir.")
        audio.playBase64Audio("", text: "The time is 12:30, Sir.")
        audio.enqueueSpeech("Another sentence.")
        XCTAssertTrue(audio.isPlaying)
        XCTAssertEqual(audio.currentSpokenText, "Checking the time now, Sir.")
        XCTAssertEqual(audio.queuedChunkCount, 2)
        audio.stopPlayback()
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(audio.queuedChunkCount, 0)
        XCTAssertEqual(audio.currentSpokenText, "")
    }

    @MainActor
    func testMutedSpeechDoesNotQueue() {
        let audio = AudioPlayerService()
        audio.isMuted = true
        audio.enqueueSpeech("Should not play")
        audio.playBase64Audio("", text: "Should not play either")
        XCTAssertEqual(audio.queuedChunkCount, 0)
        XCTAssertFalse(audio.isPlaying)
    }


    func testServerConnectionSettingsURLGeneration() throws {
        let settings = ServerConnectionSettings(
            host: "100.64.12.34",
            port: 20129,
            useTLS: false,
            token: "secret-token-123",
            autoReconnect: true,
            handsFreeVoiceEnabled: false,
            autoPlayTTS: true
        )

        let screenURL = settings.screenWebSocketURL
        XCTAssertNotNil(screenURL)
        XCTAssertEqual(screenURL?.scheme, "ws")
        XCTAssertEqual(screenURL?.host, "100.64.12.34")
        XCTAssertEqual(screenURL?.port, 20129)
        XCTAssertEqual(screenURL?.path, "/ws/screen")
        XCTAssertNil(screenURL?.query, "tokens never go in URLs")

        let agentURL = settings.agentWebSocketURL
        XCTAssertNotNil(agentURL)
        XCTAssertEqual(agentURL?.path, "/ws/agent")
        XCTAssertNil(agentURL?.query, "tokens never go in URLs")

        let baseURL = settings.baseHTTPURL
        XCTAssertEqual(baseURL?.absoluteString, "http://100.64.12.34:20129")
        XCTAssertEqual(settings.appearance, "dark")
        XCTAssertFalse(settings.isLightAppearance)
        let light = try JSONDecoder().decode(ServerConnectionSettings.self, from: Data(#"{"appearance":"light"}"#.utf8))
        XCTAssertTrue(light.isLightAppearance)
        let fallback = try JSONDecoder().decode(ServerConnectionSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(fallback.appearance, "dark")
    }

    func testCesiumGlobeUsesNaturalEarthNotOpenZenith() {
        let html = HUDCesiumGlobe.html(payload: nil, light: false)
        XCTAssertTrue(html.contains("NaturalEarthII"))
        XCTAssertTrue(html.contains("World_Imagery"))
        XCTAssertTrue(html.contains("16000000"))
        XCTAssertFalse(html.contains("openzenith"))
        XCTAssertFalse(html.contains("cartocdn"))
        XCTAssertFalse(html.contains("THINKING"))
        XCTAssertFalse(html.contains("flyTo"))
        let json = #"{"type":"earth","origin":{"name":"HCMC","lat":10.8,"lon":106.7},"dest":{"name":"NYC","lat":40.7,"lon":-74.0},"distance_km":14100,"distance_mi":8760}"#
        let earth = EarthPayload.decode(json)
        XCTAssertEqual(earth?.origin.name, "HCMC")
        let routed = HUDCesiumGlobe.html(payload: earth, light: true)
        XCTAssertTrue(routed.contains("GEODESIC"))
        XCTAssertTrue(routed.contains("#dce8f5"))
        XCTAssertTrue(routed.contains("__spinPaused"))
    }

    func testMusicPayloadDecode() {
        let json = #"{"type":"music","app":"Spotify","artist":"Daft Punk","track":"One More Time","state":"playing"}"#
        let music = MusicPayload.decode(json)
        XCTAssertEqual(music?.app, "Spotify")
        XCTAssertEqual(music?.artist, "Daft Punk")
        XCTAssertEqual(music?.track, "One More Time")
        XCTAssertNil(MusicPayload.decode(#"{"type":"earth"}"#))
    }

    func testViewportCoordinateMapperLetterboxAndConversion() {
        let containerSize = CGSize(width: 400, height: 800)
        let imageSize = CGSize(width: 1600, height: 1000)
        let imageRect = ViewportCoordinateMapper.fittedRect(
            imageSize: imageSize,
            in: containerSize
        )

        // 400 width / 1.6 aspect = 250 height centered vertically at y = (800 - 250)/2 = 275
        XCTAssertEqual(imageRect.width, 400, accuracy: 0.01)
        XCTAssertEqual(imageRect.height, 250, accuracy: 0.01)
        XCTAssertEqual(imageRect.origin.x, 0, accuracy: 0.01)
        XCTAssertEqual(imageRect.origin.y, 275, accuracy: 0.01)

        // Tap exactly at the center of the displayed image
        let centerTap = CGPoint(x: 200, y: 400)
        let normalized = ViewportCoordinateMapper.normalizedPoint(
            localPoint: centerTap,
            containerSize: containerSize,
            imageSize: imageSize
        )
        XCTAssertNotNil(normalized)
        XCTAssertEqual(normalized?.x ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(normalized?.y ?? -1, 0.5, accuracy: 0.001)

        // Tap far outside the letterboxed image (in top black bar) returns nil
        let outsideTap = CGPoint(x: 200, y: 100)
        XCTAssertNil(
            ViewportCoordinateMapper.normalizedPoint(
                localPoint: outsideTap,
                containerSize: containerSize,
                imageSize: imageSize
            )
        )
    }

    func testRemoteInputPayloadFactories() throws {
        let tapPayload = RemoteInputPayload.tap(
            normalizedX: 0.25,
            normalizedY: 0.75,
            button: .right,
            doubleClick: true
        )
        let encoded = try JSONEncoder().encode(tapPayload)
        let jsonObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]

        XCTAssertEqual(jsonObject?["type"] as? String, "tap")
        XCTAssertEqual(jsonObject?["x"] as? Double, 0.25)
        XCTAssertEqual(jsonObject?["y"] as? Double, 0.75)
        XCTAssertEqual(jsonObject?["normalized"] as? Bool, true)
        XCTAssertEqual(jsonObject?["button"] as? String, "right")
        XCTAssertEqual(jsonObject?["double"] as? Bool, true)

        let hotkeyPayload = RemoteInputPayload.hotkey(["command", "shift", "4"])
        XCTAssertEqual(hotkeyPayload.type, "hotkey")
        XCTAssertEqual(hotkeyPayload.keys, ["command", "shift", "4"])
    }

    func testOutboundAgentPacketSerialization() throws {
        let securePacket = OutboundAgentPacket.approvalResponse(
            requestId: "req-999",
            decision: .secureInput,
            secretValue: "Hunter2!Secret",
            userNote: "Injected from iPhone SecureField"
        )

        let data = try JSONEncoder().encode(securePacket)
        let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertEqual(dict?["type"] as? String, "approval_response")
        XCTAssertEqual(dict?["request_id"] as? String, "req-999")
        XCTAssertEqual(dict?["decision"] as? String, "SECURE_INPUT")
        XCTAssertEqual(dict?["secret_value"] as? String, "Hunter2!Secret")
        XCTAssertEqual(dict?["user_note"] as? String, "Injected from iPhone SecureField")
    }

    func testForgetConversationCarriesAccountToken() throws {
        let packet = OutboundAgentPacket.forgetConversation("thread-123", userToken: "jarvis-u-test")
        let data = try JSONEncoder().encode(packet)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "forget_conversation")
        XCTAssertEqual(json["conversation_id"] as? String, "thread-123")
        XCTAssertEqual(json["user_token"] as? String, "jarvis-u-test")
    }

    func testInboundApprovalRequestParsing() throws {
        let sampleJSON = """
        {
          "type": "approval_required",
          "request_id": "hitl-42",
          "tool_name": "run_shell",
          "tool_args": {
            "command": "sudo rm -rf /tmp/build_cache"
          },
          "matched_rule": "destructive_shell",
          "reason": "Intercepted privileged recursive deletion command.",
          "severity": "CRITICAL",
          "highlight_box": {
            "x": 120,
            "y": 240,
            "width": 400,
            "height": 180
          },
          "created_at": 1730000000.5
        }
        """.data(using: .utf8)!

        let event = InboundAgentEvent.parse(jsonData: sampleJSON)
        XCTAssertNotNil(event)
        guard case let .approvalRequired(req) = event else {
            XCTFail("Expected .approvalRequired event")
            return
        }
        XCTAssertEqual(req.requestId, "hitl-42")
        XCTAssertEqual(req.toolName, "run_shell")
        XCTAssertEqual(req.severity, .critical)
        let argsData = Data(req.toolArgsSummary.utf8)
        let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: String]
        XCTAssertEqual(args?["command"], "sudo rm -rf /tmp/build_cache")
        XCTAssertEqual(req.highlightBox?.width, 400)
    }

    func testScreenFrameDecoderDecodesValidPNGAndBase64() async throws {
        let width = 16
        let height = 16
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let sourceImage = context.makeImage() else {
            XCTFail("Failed to create test CGImage")
            return
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            XCTFail("Failed to create CGImageDestination")
            return
        }
        CGImageDestinationAddImage(destination, sourceImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let pngData = mutableData as Data
        let decoder = ScreenFrameDecoder()
        let decoded = await decoder.decodeFrame(pngData)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.pixelWidth, 16)
        XCTAssertEqual(decoded?.pixelHeight, 16)

        let b64String = "data:image/png;base64," + pngData.base64EncodedString()
        let decodedFromB64 = ScreenFrameDecoder.decodeBase64Image(b64String)
        XCTAssertNotNil(decodedFromB64)
        XCTAssertEqual(decodedFromB64?.width, 16)
    }

    func testServerProcessManagerHealthCheck() async throws {
        // Integration test: needs the BroBuddy server installed on this Mac. CI runners have none.
        try XCTSkipIf(ProcessInfo.processInfo.environment["CI"] != nil, "needs a local BroBuddy server")
        let manager = await ServerProcessManager()
        let settings = ServerConnectionSettings(host: "127.0.0.1", port: 20129)
        let isOnline = await manager.ensureServerRunning(settings: settings)
        XCTAssertTrue(isOnline, "BroBuddy server should be automatically started and verified on port 20129")
        let pingVerified = await manager.pingServer(settings: settings)
        XCTAssertTrue(pingVerified, "Ping should confirm server is online")
    }

    func testUserCustomizationStoreAndAccents() {
        let store = UserCustomizationStore.shared
        let originalAccent = store.themeAccent
        let originalSymbol = store.avatarSymbol

        store.themeAccent = .emerald
        XCTAssertEqual(store.themeAccent, .emerald)
        #if os(macOS)
        // Desktop shows BroBuddy theme names; the stored raw value is unchanged, so old choices migrate.
        XCTAssertEqual(store.themeAccent.displayName, "Mint")
        XCTAssertEqual(store.themeAccent.rawValue, "emerald")
        XCTAssertEqual(BroBuddyThemeAccent(rawValue: "cyan")?.displayName, "Porcelain Sky")
        #else
        XCTAssertEqual(store.themeAccent.displayName, "Matrix Emerald")
        #endif

        store.avatarSymbol = "brain.head.profile"
        XCTAssertEqual(store.avatarSymbol, "brain.head.profile")

        let sampleData = "SampleAvatar".data(using: .utf8)!
        store.setCustomAvatar(from: sampleData)
        XCTAssertNotNil(store.customAvatarBase64)
        store.removeCustomAvatar()
        XCTAssertNil(store.customAvatarBase64)

        store.themeAccent = originalAccent
        store.avatarSymbol = originalSymbol
    }

    func testFileAttachmentSerializationAndIconResolution() throws {
        let attachment = FileAttachment(
            name: "test_script.py",
            sizeBytes: 2048,
            mimeType: "text/x-python",
            contentText: "print('Hello BroBuddy')",
            base64Data: nil
        )
        XCTAssertEqual(attachment.iconName, "chevron.left.forwardslash.chevron.right")
        XCTAssertEqual(attachment.formattedSize, "2.0 KB")

        let packet = OutboundAgentPacket.command(
            "Execute this test",
            language: "en",
            userToken: "jarvis-u-test",
            attachments: [attachment]
        )
        let data = try JSONEncoder().encode(packet)
        let decoded = try JSONDecoder().decode(OutboundAgentPacket.self, from: data)
        XCTAssertEqual(decoded.type, "command")
        XCTAssertEqual(decoded.text, "Execute this test")
        XCTAssertEqual(decoded.attachments?.count, 1)
        XCTAssertEqual(decoded.attachments?.first?.name, "test_script.py")
        XCTAssertEqual(decoded.attachments?.first?.contentText, "print('Hello BroBuddy')")
    }

    @MainActor
    func testLanguageManagerNormalizesAndPersists() {
        let suite = "jarvis.test.lang"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        let m = LanguageManager(defaults: d)
        XCTAssertEqual(m.appLanguage, "en")
        m.setLanguage(" VI-vn ")
        XCTAssertEqual(m.appLanguage, "vi")
        XCTAssertEqual(d.string(forKey: "jarvis.appLanguage"), "vi")
        XCTAssertEqual(LanguageManager(defaults: d).appLanguage, "vi")
        m.toggle()
        XCTAssertEqual(d.string(forKey: "jarvis.appLanguage"), "en")
        d.removePersistentDomain(forName: suite)
    }

    #if os(macOS)
    func testLauncherPrefersBroBuddyCLIAndKeepsJarvisAlias() {
        let list = ServerProcessManager.launcherCandidates(home: "/nonexistent-home")
        let firstOld = list.firstIndex { $0.hasSuffix("/jarvis") }
        let lastNew = list.lastIndex { $0.hasSuffix("/brobuddy") }
        XCTAssertNotNil(firstOld)
        XCTAssertNotNil(lastNew)
        XCTAssertLessThan(lastNew!, firstOld!, "brobuddy launchers come before the jarvis alias")
        XCTAssertEqual(ServerProcessManager.installRoot(home: "/nonexistent-home"), "/nonexistent-home/Documents/BroBuddy")
    }
    #endif
}