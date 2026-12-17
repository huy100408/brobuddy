# BroBuddy iOS Companion App (`brobuddy-ios`)

Native SwiftUI iOS companion app (`BroBuddyApp`) and unsigned `.ipa` builder (`build/BroBuddy.ipa`) for controlling your macOS **BroBuddy** system remotely over LAN or Tailscale.

---

## Features

1. **Live macOS Screen Viewport (`/ws/screen`)**
   - Decodes binary JPEG frames off the main thread via the `ScreenFrameDecoder` Swift actor (`ImageIO` + `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceShouldCacheImmediately`).
   - Supports **Single-Tap Left Click**, **Double-Tap Double Click**, **Long-Press Right Click**, **Drag / Mouse Move / Scroll**, **Pinch-to-Zoom (1.0x–4.0x)**, and a **Virtual Mac Shortcut & Text Injection Bar** (`Esc`, `Tab`, `⌘Space`, `⌘C`, `⌘V`, `⌘W`, `⌘Q`, `⏎`, arrow keys, and direct text typing).
   - Displays a translucent cyan target reticle (`lastTapNormalized`) and real-time FPS / latency HUD badges.

2. **Voice & Command HUD (`/ws/agent`)**
   - Animated particle-orb visualizer that reacts to agent state (`idle`, `running`, `waiting_approval`, `completed`, `error`) and audio playback/recording levels.
   - Hold-to-Talk native `SFSpeechRecognizer` + `AVAudioEngine` microphone dictation and text command bar.
   - Automatic playback of BroBuddy spoken responses synthesized with free Google Translate TTS (`gTTS` MP3 bytes over `/ws/agent`).
   - Live streaming feed of ReAct thoughts, tool invocations, tool results, and execution status.

3. **Mandatory Human-in-the-Loop (HITL) Security Approval Modal**
   - Automatically intercepts `approval_required` events triggered by the `brobuddy-core` Security Gatekeeper (passwords, API keys, `.env` edits, SSH keys, Keychain access, payment flows, or `sudo` / `rm -rf` commands).
   - Displays a live countdown timer, severity badge (`HIGH` / `CRITICAL`), risk explanation, full tool arguments, and the captured macOS screen context snapshot with a red bounding-box highlight.
   - Provides three explicit actions:
     - **APPROVE (`APPROVE`)**: Resumes the paused macOS task.
     - **DENY (`DENY`)**: Immediately aborts the sensitive action.
     - **SECURE INPUT (`SECURE_INPUT`)**: Injects a sensitive password, 2FA code, or API key from an iOS `SecureField` directly into the macOS execution context **without ever exposing the secret to the LLM prompt or transcript logs**.

4. **Server & Security Settings**
   - Stores your `BROBUDDY_AUTH_TOKEN` in the iOS **Keychain** (`KeychainHelper`).
   - Configurable Mac host/IP (LAN or Tailscale `100.x.y.z`), port (`20129`), target FPS (`5–30`), JPEG quality (`30–95`), and one-tap `/api/health` diagnostics.

---

## Project Structure

```text
brobuddy-ios/
├── BroBuddyApp/
│   ├── BroBuddyApp.swift                 # @main SwiftUI entry point
│   ├── Info.plist                        # Bundle metadata, Mic/Speech/LAN permissions
│   ├── BroBuddyApp.entitlements          # Sign in with Apple entitlement
│   ├── Models/
│   │   ├── ServerConfigModel.swift       # Host, port, Keychain token, WS/REST URL builder
│   │   ├── ScreenModels.swift            # ViewportCoordinateMapper & RemoteInputPayload
│   │   └── AgentModels.swift             # InboundAgentEvent, PendingApprovalModel, OutboundAgentPacket
│   ├── Services/
│   │   ├── KeychainHelper.swift          # Native Security.framework Keychain wrapper
│   │   ├── ScreenFrameDecoder.swift      # Background actor decoding JPEG Data -> CGImage
│   │   ├── ScreenWebSocketClient.swift   # /ws/screen binary stream & touch/key dispatcher
│   │   ├── AgentWebSocketClient.swift    # /ws/agent JSON stream, commands & HITL responses
│   │   ├── AudioPlayerService.swift      # AVAudioPlayer base64 MP3 voice playback + metering
│   │   ├── SpeechRecognizerService.swift # SFSpeechRecognizer + AVAudioEngine push-to-talk
│   │   └── BroBuddyAPIClient.swift       # REST fallback (/api/health, /api/agent/*, /api/screen/*)
│   ├── Theme/
│   │   └── BroBuddyTheme.swift           # HUD cyan/amber/crimson palette & glassmorphism modifiers
│   └── Views/
│       ├── MainTabView.swift             # Root HUD bar + Screen / Voice / Settings tabs + HITL sheet
│       ├── LiveScreenView.swift          # Interactive Mac screen canvas + gesture recognizer
│       ├── VirtualKeyboardBar.swift      # Mac modifier shortcuts & text injection bar
│       ├── HUDShellView.swift            # Main HUD: particle orb, previews, composer bar
│       ├── BroBuddyStartupView.swift     # Branded startup / server check screen
│       ├── SecurityApprovalModal.swift   # Mandatory HITL Approve / Deny / Secure Input modal
│       └── SettingsView.swift            # Connection settings, stream tuning & health check
├── BroBuddyApp.xcodeproj/
│   └── project.pbxproj                   # Xcode project (iOS 16.0+, unsigned build settings)
├── Tests/
│   └── BroBuddyAppTests/
│       └── BroBuddyAppTests.swift        # XCTest suite for coordinate mapping, protocol & decoder
├── Package.swift                         # SwiftPM manifest for building & running unit tests
├── project.yml                           # XcodeGen specification
└── build_ipa.sh                          # Automated unsigned .ipa builder script
```

---

## Building the Unsigned `BroBuddy.ipa`

Run the automated build script from `brobuddy-ios/`:

```bash
cd brobuddy-ios
chmod +x build_ipa.sh
./build_ipa.sh
```

This produces:

```text
brobuddy-ios/build/BroBuddy.ipa
```

### Running Unit Tests

```bash
cd brobuddy-ios
swift test
```

---

## Sideloading `BroBuddy.ipa` onto iPhone or iPad (No Paid Apple Developer Account Required)

### Option 1: AltStore / SideStore
1. Install [AltStore](https://altstore.io) or [SideStore](https://sidestore.io) on your iPhone/iPad.
2. AirDrop or save `brobuddy-ios/build/BroBuddy.ipa` to the **Files** app on your device.
3. Open **AltStore** or **SideStore** -> **My Apps** -> tap **`+`** in the top-left corner -> select `BroBuddy.ipa`.
4. Sign with your free Apple ID when prompted.

### Option 2: Sideloadly (macOS / Windows)
1. Open [Sideloadly](https://sideloadly.io) on your Mac and connect your iPhone/iPad via USB or Wi-Fi.
2. Drag `brobuddy-ios/build/BroBuddy.ipa` into the **IPA** slot.
3. Enter your Apple ID and click **Start**.
4. On your iPhone/iPad, navigate to **Settings -> General -> VPN & Device Management**, trust your Apple ID developer certificate, and enable **Developer Mode** under **Settings -> Privacy & Security -> Developer Mode** (iOS 16+).
