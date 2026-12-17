# BroBuddy Communication Server (`brobuddy-server`)

> **FastAPI + WebSockets Real-Time Communication Server for macOS and iOS Companion App**

`brobuddy-server` connects the macOS autonomous agent daemon (`brobuddy-core`) to the native SwiftUI iOS companion app (`BroBuddy.ipa`) over local Wi-Fi or Tailscale. It provides dual real-time WebSocket channels (low-latency binary screen streaming and bidirectional agent control) alongside secure REST endpoints.

---

## Architecture Overview

```
                      ┌───────────────────────────────────────────────┐
                      │              BroBuddy.ipa (iOS)                 │
                      │   - Live Screen Viewer (Touch / Drag / Zoom)  │
                      │   - Voice HUD & Live Agent Thoughts           │
                      │   - HITL Security Gatekeeper Approval Modal   │
                      └──────────────┬──────────────────▲─────────────┘
                                     │                  │
                Binary Screen Frames │                  │ Commands, Thoughts,
              & Remote Touch Events  │                  │ Voice Audio & HITL Alerts
                                     ▼                  │
                      ┌─────────────────────────────────┴─────────────┐
                      │         brobuddy-server (FastAPI / WS)          │
                      │   Port: 20129 (Wi-Fi / Tailscale / Loopback)  │
                      │   Pre-Shared Bearer Token Authentication      │
                      │                                               │
                      │  • /ws/screen: 10-30 FPS JPEG Stream + Inputs │
                      │  • /ws/agent:  Bidirectional Control & HITL   │
                      │  • /api/*:     Health, Snapshots, Approvals   │
                      └──────────────┬──────────────────▲─────────────┘
                                     │                  │
                      ┌──────────────▼──────────────────┴─────────────┐
                      │                 brobuddy-core                   │
                      │  • ScreenVisionPipeline (mss / Quartz / sips) │
                      │  • SecurityGatekeeper (HITL Policy & Redact)  │
                      │  • InputController (Quartz CGEvents)          │
                      │  • BroBuddyAgent (Local Agent Tool Loop)       │
                      └───────────────────────────────────────────────┘
```

---

## Dual WebSocket Channels

### 1. Screen Streaming Channel (`/ws/screen`)
- **Protocol:** Binary WebSocket (`ws://127.0.0.1:20129/ws/screen`, token in a header or subprotocol)
- **Framerate:** 10–30 FPS configurable (default 20 FPS).
- **Zero-Lag Guarantee (Frame Dropping):** Each connected client uses an internal bounded queue (`maxsize=1`). When network congestion or client latency occurs, stale frames are dropped immediately so the mobile viewer never buffers latency.
- **Remote Input Simulation:** Receives JSON touch/input messages and translates them into native macOS `Quartz.CGEvent` actions:
  - **Single / Double Tap:** `{"type": "tap", "x": 0.5, "y": 0.5, "normalized": true, "double": false}`
  - **Right Click / Long Press:** `{"type": "click", "x": 500, "y": 300, "button": "right"}`
  - **Drag / Move:** `{"type": "drag", "from_x": 0.2, "from_y": 0.2, "to_x": 0.5, "to_y": 0.5, "normalized": true}`
  - **Scroll:** `{"type": "scroll", "dx": 0, "dy": -10}`
  - **Virtual Keyboard:** `{"type": "type_text", "text": "Hello Mac"}` or `{"type": "key", "key": "return"}`
  - **Hotkeys:** `{"type": "hotkey", "keys": ["cmd", "space"]}`

### 2. Bidirectional Agent Channel (`/ws/agent`)
- **Protocol:** JSON WebSocket (`ws://127.0.0.1:20129/ws/agent`, token in a header or subprotocol)
- **Inbound Client Messages:**
  - `{"type": "command", "text": "Search Safari for flight tickets"}`: Dispatches task to the agent.
  - `{"type": "approval_response", "request_id": "req_...", "decision": "APPROVE"|"DENY"|"SECURE_INPUT", "secret_value": "..."}`: Instantly resolves a paused Security Gatekeeper prompt.
  - `{"type": "cancel"}`: Halts the currently active agent task.
  - `{"type": "ping"}`: Round-trip latency heartbeat.
- **Outbound Server Broadcasts:**
  - `{"type": "thought", "thought": "..."}`: Real-time agent thought stream.
  - `{"type": "tool_call", "tool_name": "...", "args": {...}}`: OS tool interaction events.
  - `{"type": "voice", "text": "...", "audio": "<base64_mp3>", "format": "mp3"}`: Google TTS audio stream.
  - `{"type": "approval_required", "request_id": "...", "tool_name": "...", "severity": "CRITICAL", "reason": "...", "screen_snapshot": "<base64_jpeg>"}`: High-priority HITL modal alert.

---

## Authentication & Security

All WebSocket handshakes and HTTP requests require a token, sent in headers only
(never in the URL). Full contract: [`docs/AUTH.md`](../docs/AUTH.md).

1. **Bearer Token:** `Authorization: Bearer <TOKEN>`
2. **Custom Header:** `X-BroBuddy-Token: <TOKEN>` (apps built before the rename send `X-Jarvis-Token`, which is still accepted)
3. **WebSocket subprotocol (browsers):** `Sec-WebSocket-Protocol: brobuddy.v1, token.<TOKEN>`; the server answers `brobuddy.v1`.

The server token (`~/.brobuddy/server_token`) works only from this computer. Paired
devices use their own revocable device token.

Tokens are validated using constant-time comparison (`hmac.compare_digest`) to prevent timing side-channels.

---

## REST Endpoints

| Method | Endpoint | Auth | Description |
|---|---|:---:|---|
| `GET` | `/health` | No | Operational status, uptime, FPS, and connected client counts |
| `POST` | `/api/auth/verify` | Yes | Validates token and returns server version |
| `GET` | `/api/system/info` | Yes | Mac hostname, OS release, CPU, disk, and battery percentage |
| `GET` | `/api/screen/snapshot` | Yes | Direct single-frame JPEG image response |
| `POST` | `/api/agent/command` | Yes | Dispatches an autonomous task via REST |
| `POST` | `/api/agent/cancel` | Yes | Cancels the currently executing agent task |
| `GET` | `/api/security/pending` | Yes | Lists all active Human-in-the-Loop approval requests |
| `POST` | `/api/security/approve` | Yes | Resolves a pending approval with `APPROVE`, `DENY`, or `SECURE_INPUT` |

---

## Configuration

Copy `config.example.toml` to `~/.brobuddy/server_config.toml` or configure via environment variables:

```toml
[server]
host = "127.0.0.1"   # all interfaces only when Remote access is on
port = 20129
cors_origins = []    # exact extra origins; the server token is generated, not configured

[screen]
fps = 20
scale = 0.5
quality = 70
format = "jpeg"
capture_cursor = true

[agent]
voice_enabled = true
tts_language = "en"
approval_timeout_seconds = 120
```

---

## Running the Server

### 1. Start Server Directly
```bash
PYTHONPATH=src:../brobuddy-core/src python3 -m brobuddy_server serve --port 20129
```

### 2. Check Server Authentication (does not print the token)
```bash
PYTHONPATH=src python3 -m brobuddy_server token
```

### 3. Run as a Persistent macOS LaunchAgent
```bash
./scripts/install_launch_agent.sh
launchctl load ~/Library/LaunchAgents/com.brobuddy.server.plist
```

To tail server logs:
```bash
tail -f ~/Library/Application\ Support/BroBuddy/server/server.stdout.log
tail -f ~/Library/Application\ Support/BroBuddy/server/server.stderr.log
```

---

## Running Unit Tests

Run the full automated test suite (17 tests covering auth, routes, screen broadcasting, input mapping, and event bridging):
```bash
PYTHONPATH=src:../brobuddy-core/src python3 -m unittest discover -s tests -v
```
