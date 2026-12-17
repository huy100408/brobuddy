# BroBuddy architecture

BroBuddy's desktop software is **local only**: one program on your computer, no accounts, no BroBuddy
cloud. You bring your own AI. An optional iPhone app can pair with the computer.

```
 iPhone / iPad app (optional, paired)              Web HUD / Mac app (SwiftUI)
   live screen · chat · voice · approvals              chat · approvals · settings
             │  /ws/screen  /ws/agent                          │
             └───────────────┬─────────────────────────────────┘
                             ▼
              brobuddy-server  (FastAPI, 127.0.0.1:20129)
              token auth · pairing · host/origin guard · REST + WebSockets
                             │ in-process
                             ▼
              brobuddy-core  (Python agent)
              ReAct loop: screenshot + accessibility tree → tool call → verify
              SecurityGatekeeper (human approval) · local voices · memory
                             │
              ┌──────────────┼───────────────────────────────┐
              ▼              ▼                               ▼
        Claude Code /     Ollama / LM Studio          Your own API key
        Codex CLI         (127.0.0.1)                 (OpenAI- or Anthropic-compatible)
        (official CLIs,   everything stays            goes to the provider you chose
        your subscription) on your computer
```

The part you pick (bottom row) is the only thing that can send data off your computer. See
[AI_SETUP.md](AI_SETUP.md).

## Modules

| Directory | Role |
|---|---|
| [`brobuddy-core`](../brobuddy-core) | The agent: screen capture (`mss`, Quartz), mouse and keyboard (Quartz, AppleScript), shell, files, web, memory, voices, and the **SecurityGatekeeper** |
| [`brobuddy-server`](../brobuddy-server) | The local gateway: `/ws/screen` (JPEG frames and remote input), `/ws/agent` (events, approvals, audio), REST `/api/*`, pairing, the web HUD, and the loopback/Host/Origin guard |
| [`brobuddy-ios`](../brobuddy-ios) | SwiftUI app (`BroBuddyApp`) for Mac, iPhone and iPad; the Mac build is the desktop shell |
| [`website`](../website) | The three.js download site (EN/VI) |
| [`voice-server`](../voice-server) | Optional cloud voice for the iPhone app when no computer is paired (Vietnamese, VieNeu-TTS) |

## Security gatekeeper (human in the loop)

Every tool call in `brobuddy-core` passes `SecurityGatekeeper.inspect_tool_call()` **before** any side
effect. Sensitive actions (passwords, keys, 2FA, keychain, SSH keys, destructive shell commands, payment
buttons, secure text fields) pause on an `asyncio.Event` and broadcast `approval_required` with a
cropped screenshot. You answer **Approve**, **Deny** or **Secure Input** on the desktop or on a paired
iPhone. Shell-capable tools also need a one-shot approval ticket. After untrusted content enters a run
(web pages, mail, screen text, tool output), network and code-execution calls need a human. Rating is
heuristic, so read what you approve. See [../SECURITY.md](../SECURITY.md).

## Voice

- **English:** Kokoro-82M, local.
- **Vietnamese:** VieNeu-TTS v3 Turbo (voice "Hải Đăng"), local, in its own virtual environment.
- **Opt-in cloud:** Fish Audio with your own key. **Last fallback:** the system voice.
- **Speech to text:** offline whisper.cpp on the Mac, or Apple's speech services.

## Where data lives

| What | Where |
|---|---|
| Chats, memory, logs, pairing | `~/.brobuddy` |
| Settings, server state | `~/Library/Application Support/BroBuddy` |
| Server token | `~/.brobuddy/server_token` (mode `0600`) |
| Provider API keys | macOS Keychain |

## Phone pairing

Off by default. When you turn on remote access, the server also listens on your LAN or Tailscale
address. A phone redeems a 6-digit, 10-minute, single-use code (or QR) and receives its own revocable
device token. Details, limits and endpoints: [AUTH.md](AUTH.md).

## Releases

Signed manifests on GitHub Pages, hash-locked dependencies, rollback. See [RELEASE.md](RELEASE.md).
