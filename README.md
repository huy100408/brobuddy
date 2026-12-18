<p align="center">
  <img src="website/public/assets/brand/normal.png" alt="BroBuddy, a small half-beige, half-white character wearing navy headphones" width="160">
</p>

<h1 align="center">BroBuddy</h1>

<p align="center">
  <b>A cute, free, open-source AI buddy that sees your screen and works your Mac or PC.<br>It always asks before it does anything risky.</b>
</p>

<p align="center">
  <a href="https://huy100408.github.io/jarvis-install/">Download</a> ·
  <a href="docs/AI_SETUP.md">Set up your AI</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="CONTRIBUTING.md">Contribute</a> ·
  <a href="https://apps.apple.com/app/id6844074715">iPhone app</a>
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue.svg"></a>
  <img alt="macOS 13.3+ (Apple silicon) and Windows 10/11" src="https://img.shields.io/badge/macOS%2013.3%2B%20%7C%20Windows%2010%2F11-lightgrey.svg">
</p>

<p align="center">
  <img src="docs/assets/brobuddy-hero.gif" width="640" alt="BroBuddy stands beside an Export Poster dialog, circles the Export button in blue and points at it with a Click Export label. The cursor comes in and clicks it, the button turns to Done with a burst of sparkles, and BroBuddy cheers, swooshes off and swoops back to point again.">
</p>

---

## What is BroBuddy?

BroBuddy lives on your computer. You talk or type; it looks at your screen, clicks, types, runs
commands, searches the web, and answers out loud in **English or Vietnamese**.

- **Asks first.** Anything risky (passwords, payments, keychain, destructive commands) stops and
  waits for your yes, on the desktop or from your iPhone.
- **Runs on your own AI.** Claude Code, Codex, Ollama, LM Studio, or your own API key.
- **Stays on your computer.** No account, no BroBuddy cloud, no tracking. Nothing leaves your
  machine except what the AI you chose needs to answer you.
- **Free and open source.** MIT licensed. Read it, change it, build it yourself.

It was made by [Brian Nguyen](https://github.com/huy100408).

> **Screenshots** — TODO: add current captures to `docs/screenshots/` (HUD, approval card, settings,
> iPhone app) and link them here. The old files in that folder are from an earlier version and
> should not be reused.

## Download

| | |
|---|---|
| **Mac** (Apple silicon, macOS 13.3 or later) | `BroBuddy.dmg` from the [download page](https://huy100408.github.io/jarvis-install/), or in Terminal: `curl -fsSL https://huy100408.github.io/jarvis-install/install.sh \| bash` |
| **Windows** (10 or 11, 64-bit) | `BroBuddy-Setup.exe` from the [download page](https://huy100408.github.io/jarvis-install/), or in PowerShell: `irm https://huy100408.github.io/jarvis-install/install.ps1 \| iex` |
| **iPhone / iPad** | [App Store](https://apps.apple.com/app/id6844074715): chat in the cloud, or pair with your laptop |

Step-by-step guides: [Mac](https://huy100408.github.io/jarvis-install/guides/install-brobuddy-mac.html) ·
[Windows](https://huy100408.github.io/jarvis-install/guides/install-brobuddy-windows.html) ·
[Tiếng Việt](https://huy100408.github.io/jarvis-install/vi/huong-dan-cai-dat.html).
Installers check a signed manifest and a SHA-256 before installing anything.

On first run on a Mac, allow **Screen Recording** and **Accessibility** in System Settings,
Privacy & Security. BroBuddy needs both to see and to act.

Everyday commands: `brobuddy launch`, `brobuddy status`, `brobuddy update`, `brobuddy uninstall`.

## Pick your AI

BroBuddy has no built-in model and no account. In Settings, choose one:

| Option | What you need |
|---|---|
| **Claude Code** | The official `claude` command-line tool, signed in with your own subscription |
| **Codex CLI** | The official `codex` command-line tool, signed in with your own subscription |
| **Ollama** | [Ollama](https://ollama.com) running locally, with a model that supports tools and images for best results |
| **LM Studio** | [LM Studio](https://lmstudio.ai) with its local server turned on |
| **Your own key** | Any OpenAI-compatible or Anthropic-compatible endpoint plus its API key |

Local models (Ollama, LM Studio) keep everything on your computer. Claude Code, Codex and API keys
send your messages, and screenshots when BroBuddy needs to look, to that provider under your own
account. Details and troubleshooting: [docs/AI_SETUP.md](docs/AI_SETUP.md).

## Privacy

- No accounts, no sign-in, no analytics, no telemetry on the desktop.
- Chats, memory, settings and logs stay in `~/.brobuddy` and `~/Library/Application Support/BroBuddy`.
- API keys you add live in the macOS Keychain.
- The update check asks GitHub Pages for the latest version number. That is the only request BroBuddy
  makes by itself.
- The live-screen stream to your iPhone goes straight from your computer to your phone over your local
  network or Tailscale, and only after you turn remote access on and pair a device.

The full text is in [legal/terms.md](legal/terms.md).

## The iPhone app

The iPhone and iPad app is separate from the desktop software. It can chat with an AI in the cloud
(sign in with Apple or Google, with a free daily limit), or **pair with your laptop** to show its live
screen, talk to it, approve requests and type passwords with Secure Input. The desktop never needs the
phone or the cloud. The iPhone source lives in [`brobuddy-ios`](brobuddy-ios).

## Security model

BroBuddy can control your computer, so safety is the core of the design. The short version:

- **Human-in-the-Loop approvals.** Every tool call passes `SecurityGatekeeper` before anything
  happens. Passwords, keys, 2FA codes, keychain, SSH keys, destructive shell commands, and payment
  buttons pause and ask. You see an approval card with **Approve**, **Deny** or **Secure Input**.
- **Secure Input.** Secrets you type go straight to the field, never to the AI, never to logs.
- **Prompt-injection shield.** After untrusted content (a web page, an email, on-screen text) enters a
  run, network and code-execution calls need a person.
- **Loopback by default.** The local server listens on `127.0.0.1`, checks Host and Origin, and uses
  tokens that are never accepted from URLs. Other devices pair with a one-time code and get their own
  revocable token.
- **Signed updates.** RSA-3072 signed manifests, hash checks, and no silent downgrades.

It is not a sandbox: shell commands run with your user's rights, and the risk rating is heuristic.
Read every approval. Details and how to report a problem: [SECURITY.md](SECURITY.md),
[docs/AUTH.md](docs/AUTH.md).

## Build from source

You need an Apple silicon Mac on macOS 13.3 or later, Xcode 16 or newer (Swift 6 toolchain),
Python 3.12 and Node 20 or newer.

```bash
git clone https://github.com/huy100408/brobuddy.git
cd brobuddy

# 1. Python: the agent (brobuddy-core) and the local server (brobuddy-server)
python3.12 -m venv .venv312
.venv312/bin/pip install -e "brobuddy-core[macos,dev]" -e "brobuddy-server[dev]"

# 2. Run the tests
R=$PWD
env -u PYTHONPATH PYTHONPATH=$R/brobuddy-core/src:$R/brobuddy-server/src \
  .venv312/bin/python -m pytest -q brobuddy-core/tests brobuddy-server/tests -p no:cacheprovider

# 3. Start the local server (port 20129, loopback only)
.venv312/bin/python -m brobuddy_server serve

# 4. The Mac app (SwiftUI): fetch the pinned whisper.cpp framework, build, test
cd brobuddy-ios
./scripts/fetch_whisper.sh
swift build -c release --product BroBuddyApp
swift test
```

`./build_mac_app.sh` in `brobuddy-ios` packages the app as `/Applications/BroBuddy.app`.
The website (`website/`) is `npm ci && npm run build`. Voices (Kokoro for English, VieNeu-TTS for
Vietnamese) are installed by `scripts/brobuddy install-package`, or on demand.
On Windows, the installer is built from `windows/BroBuddySetup.nsi` (NSIS); `install.ps1` is the
one-line installer.

## What is in the repo

| Folder | What it is |
|---|---|
| [`brobuddy-core`](brobuddy-core) | Python desktop agent: screen capture, mouse/keyboard, the approval gate, local voices |
| [`brobuddy-server`](brobuddy-server) | FastAPI + WebSocket server on port `20129`, the web HUD, pairing |
| [`brobuddy-ios`](brobuddy-ios) | SwiftUI app for Mac, iPhone and iPad |
| [`website`](website) | The three.js download site (English and Vietnamese) |
| [`voice-server`](voice-server) | Optional Vietnamese voice service for the iPhone app |
| [`docs`](docs) | Architecture, AI setup, auth, release process |

## Roadmap

No dates, just honest direction. Some of these already show on the website as "coming in the next
release".

- Ask-where: point at a control and circle it, then click only if you say yes
- Screen-drawing guidance: a lasso and numbered pins on your real screen
- Watch-and-Learn macros: record once, replay on request
- Skill packs (`.buddy` files)
- More polish for Windows and more AI options
- Better docs and more tests

Ideas and bug reports are welcome: [issues](https://github.com/huy100408/brobuddy/issues).

## Contributing

Please read [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). Small,
focused pull requests are the easiest to review.

## Credits

Built by **Brian Nguyen**. Thanks to the open-source projects BroBuddy stands on,
listed with their licenses in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md): three.js, Lenis, GSAP,
whisper.cpp, Kokoro, VieNeu-TTS, FastAPI, pydantic and many more.

## License

[MIT](LICENSE), Copyright (c) 2026 Brian Nguyen (huy100408). The BroBuddy name and mascot are Brian's;
please do not present a fork as the official BroBuddy. Third-party components keep their own licenses. The terms in [legal/terms.md](legal/terms.md) cover use of the app and download site only; the software license is the MIT License alone and the terms add no conditions to it.

---

### Tiếng Việt

**BroBuddy** là trợ lý AI miễn phí, mã nguồn mở, chạy ngay trên máy Mac và Windows. BroBuddy nhìn màn
hình, thao tác bằng chuột, bàn phím và dòng lệnh, đọc to bằng giọng tiếng Việt hoặc tiếng Anh, và luôn
hỏi trước khi làm việc có rủi ro. Không có tài khoản, không có đám mây của BroBuddy: bạn dùng AI của
riêng bạn (Claude Code, Codex, Ollama, LM Studio hoặc khóa API). Tải về và xem hướng dẫn tại
[trang tải](https://huy100408.github.io/jarvis-install/vi/). Ứng dụng iPhone có trên
[App Store](https://apps.apple.com/app/id6844074715). BroBuddy do Brian Nguyen xây dựng.
