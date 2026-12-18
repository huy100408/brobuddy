<p align="center">
  <img src="docs/assets/brobuddy-wave.gif" width="140" alt="BroBuddy, a small half-beige, half-white character with navy headphones, waving hello">
</p>

<h1 align="center">BroBuddy</h1>

<p align="center"><b>A cute AI buddy for your Mac that shows you where to click, or clicks for you.</b></p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-1F85FF.svg"></a>
  <img alt="macOS 13.3+ Apple silicon" src="https://img.shields.io/badge/macOS-13.3%2B%20Apple%20silicon-0B1221.svg">
  <img alt="Local-first" src="https://img.shields.io/badge/local--first-no%20account-22A55B.svg">
  <img alt="English and Vietnamese" src="https://img.shields.io/badge/EN%20%7C%20VI-bilingual-CBE4FF.svg">
  <a href="https://huy100408.github.io/jarvis-install/"><img alt="Download" src="https://img.shields.io/badge/download-free-1F85FF.svg"></a>
</p>

<p align="center">
  <img src="docs/assets/brobuddy-hero.gif" width="640" alt="BroBuddy points at an Export button with a blue ring and a Click Export label. The cursor clicks it, the button turns to Done with sparkles, and BroBuddy cheers.">
</p>

## What it does

<table>
  <tr>
    <td width="50%"><img src="docs/assets/guide-me.gif" width="100%" alt="BroBuddy guides a walkthrough: step 1 click Export, step 2 pick PDF and Save, then a You did it card while he cheers."><br><b>Talk, it clicks.</b> Step-by-step help, right on your screen.</td>
    <td width="50%"><img src="docs/assets/three-modes.gif" width="100%" alt="The mode switch moves from Do it to Show me first, with a countdown card before a click, to Just guide me."><br><b>You pick how.</b> Do it · Show me first · Just guide me.</td>
  </tr>
  <tr>
    <td><img src="docs/assets/reminders.gif" width="100%" alt="BroBuddy pops up with a Drink water reminder, the cursor clicks Done and he cheers."><br><b>Reminders.</b> He pops up when it's time: snooze, or done.</td>
    <td><img src="docs/assets/documents.gif" width="100%" alt="A PDF is dropped on BroBuddy, then he answers a question about it with page numbers."><br><b>Reads your files.</b> Drop a PDF or Word doc, get answers with pages.</td>
  </tr>
  <tr>
    <td><img src="docs/assets/safety.gif" width="100%" alt="An approval card asks before deleting a file and the user clicks Deny. Then ctrl opt esc stops everything and the island says Stopped."><br><b>Asks first.</b> Risky steps wait for your OK; <kbd>ctrl</kbd> <kbd>opt</kbd> <kbd>esc</kbd> stops all.</td>
    <td><img src="docs/assets/english-vietnamese.gif" width="100%" alt="The EN/VI switch slides and the same step card and greeting change between English and Vietnamese while BroBuddy waves."><br><b>English + Tiếng Việt.</b> Every screen, and his voice too.</td>
  </tr>
</table>

## Get started

1. **Download** from the [download page](https://huy100408.github.io/jarvis-install/), or in Terminal:
   ```bash
   curl -fsSL https://huy100408.github.io/jarvis-install/install.sh | bash
   ```
2. **Allow** Screen Recording and Accessibility when BroBuddy asks, so he can see and click.
3. **Check** that everything works:
   ```bash
   brobuddy doctor
   ```

## Bring your own AI

**Claude Code** · **Codex** · **Ollama** · **LM Studio** · **your own API key**. Pick one in Settings; guide: [docs/AI_SETUP.md](docs/AI_SETUP.md).

## Private by design

- 🏠 **Runs on your Mac.** No account, no BroBuddy cloud, no analytics.
- 🤖 **Only your AI sees your stuff.** Messages (and screenshots when he needs to look) go to the AI you picked. Ollama and LM Studio keep it all local.
- 🔑 **Keys stay in the Keychain.** Save or remove them; they are never shown again.
- 🗂️ **Your data stays in your folders.** Chats, memory and settings live in `~/.brobuddy`.

Full details: [privacy page](https://huy100408.github.io/jarvis-install/privacy.html) · [Tiếng Việt](https://huy100408.github.io/jarvis-install/vi/quyen-rieng-tu.html).

## Safe by default

- ✋ **Approval first.** Passwords, payments, deleting files and shell commands stop and wait for **Approve** or **Deny**.
- 🛑 **Stop anytime.** <kbd>esc</kbd> stops a walkthrough or preview; <kbd>ctrl</kbd> <kbd>opt</kbd> <kbd>esc</kbd> stops everything.
- 🔒 **Secrets never reach the AI.** Secure Input types them straight into the field.

More: [SECURITY.md](SECURITY.md).

<details>
<summary><b>More install options</b> (Windows, iPhone, voices)</summary>

- **Windows 10/11:** `BroBuddy-Setup.exe` from the [download page](https://huy100408.github.io/jarvis-install/), or `irm https://huy100408.github.io/jarvis-install/install.ps1 | iex` in PowerShell.
- **Guides:** [Mac](https://huy100408.github.io/jarvis-install/guides/install-brobuddy-mac.html) · [Windows](https://huy100408.github.io/jarvis-install/guides/install-brobuddy-windows.html) · [Tiếng Việt](https://huy100408.github.io/jarvis-install/vi/huong-dan-cai-dat.html).
- **iPhone / iPad:** the [App Store app](https://apps.apple.com/app/id6844074715) can pair with your Mac to see its screen and approve requests. The Mac never needs it.
- Installers check a signed manifest and a SHA-256 before installing anything.
- Everyday commands: `brobuddy launch`, `brobuddy status`, `brobuddy doctor`, `brobuddy update`, `brobuddy uninstall`.
- Voices: Kokoro (English) and VieNeu-TTS (Vietnamese) run on your Mac. If you add your own Fish Audio key, the text to speak goes to Fish Audio.

</details>

<details>
<summary><b>How it works</b> (architecture and security model)</summary>

| Folder | What it is |
|---|---|
| [`brobuddy-core`](brobuddy-core) | Python agent: screen capture, mouse/keyboard, the approval gate, local voices |
| [`brobuddy-server`](brobuddy-server) | FastAPI + WebSocket server on `127.0.0.1:20129`, pairing |
| [`brobuddy-ios`](brobuddy-ios) | SwiftUI app for Mac, iPhone and iPad, with the three.js 3D buddy |
| [`website`](website) | The download site (English and Vietnamese) |
| [`docs`](docs) | [Architecture](docs/ARCHITECTURE.md), [AI setup](docs/AI_SETUP.md), [auth](docs/AUTH.md), release process |

- **Human-in-the-loop.** Every tool call passes `SecurityGatekeeper` first. Risky ones are never auto-approved.
- **Prompt-injection shield.** After untrusted content (a web page, an email, on-screen text) enters a run, network and code-execution calls need a person.
- **Loopback only.** The server listens on `127.0.0.1`, checks Host and Origin, and never takes tokens from URLs. Paired devices get their own revocable token.
- **Signed updates.** RSA-3072 signed manifests, hash checks, no silent downgrades.
- The update check asks GitHub Pages for the latest version number: the only request BroBuddy makes by itself.

It is not a sandbox: shell commands run with your user's rights and the risk rating is heuristic. Read every approval.

</details>

<details>
<summary><b>Build from source</b></summary>

Apple silicon Mac on macOS 13.3+, Xcode 16+ (Swift 6), Python 3.12, Node 20+.

```bash
git clone https://github.com/huy100408/brobuddy.git && cd brobuddy

# Python: the agent and the local server
python3.12 -m venv .venv312
.venv312/bin/pip install -e "brobuddy-core[macos,dev]" -e "brobuddy-server[dev]"
R=$PWD; env -u PYTHONPATH PYTHONPATH=$R/brobuddy-core/src:$R/brobuddy-server/src \
  .venv312/bin/python -m pytest -q brobuddy-core/tests brobuddy-server/tests -p no:cacheprovider
.venv312/bin/python -m brobuddy_server serve   # port 20129, loopback only

# The Mac app
cd brobuddy-ios && ./scripts/fetch_whisper.sh
swift build -c release --product BroBuddyApp && swift test
./build_mac_app.sh   # packages /Applications/BroBuddy.app
```

The website is `npm ci && npm run build` in `website/`. The README GIFs are rebuilt from the real 3D model
and app cards by `scripts/readme_media/build.py` (the hero: `brobuddy-ios/scripts/companion3d/hero.mjs`).

</details>

<details>
<summary><b>Contributing and FAQ</b></summary>

Read [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). Small, focused pull requests
are easiest to review. Ideas and bugs: [issues](https://github.com/huy100408/brobuddy/issues).

- **Does it cost money?** BroBuddy is free. Your AI may have its own plan, or run free and local with Ollama or LM Studio.
- **Does it need the internet?** Only if the AI you pick is online.
- **Can it act without asking?** Anything risky always waits for you, in every mode.

</details>

<details>
<summary><b>Tiếng Việt</b></summary>

**BroBuddy** là bạn AI dễ thương, miễn phí, mã nguồn mở cho máy Mac. BroBuddy chỉ cho bạn chỗ cần bấm hoặc
tự bấm giúp, nhắc việc, đọc tài liệu và trả lời kèm số trang, nói được tiếng Việt và tiếng Anh, và luôn hỏi
trước khi làm việc có rủi ro. Không có tài khoản, không có đám mây của BroBuddy: bạn dùng AI của riêng bạn
(Claude Code, Codex, Ollama, LM Studio hoặc khóa API). Tải về và xem hướng dẫn tại
[trang tải](https://huy100408.github.io/jarvis-install/vi/), quyền riêng tư tại
[trang này](https://huy100408.github.io/jarvis-install/vi/quyen-rieng-tu.html).

</details>

## Credits and license

Built by **Brian Nguyen**. Thanks to three.js, whisper.cpp, Kokoro, VieNeu-TTS, FastAPI and many more:
see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

[MIT](LICENSE), Copyright (c) 2026 Brian Nguyen (huy100408). The BroBuddy name and mascot are Brian's; please
don't present a fork as the official BroBuddy. Third-party components keep their own licenses.
[legal/terms.md](legal/terms.md) covers the app and download site only and adds no conditions to the MIT License.
