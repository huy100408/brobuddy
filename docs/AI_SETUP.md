# Set up your AI

BroBuddy has **no built-in AI and no account**. It runs on an AI you already have. Pick one in
**Settings** (the AI section of the Mac app or the web HUD). You can change it any time.

> This page describes the choices and what each one needs. The exact labels in Settings can differ
> slightly between versions; if something does not match, open an issue.

## At a glance

| Choice | Where your messages go | Cost |
|---|---|---|
| Claude Code | Anthropic, through the official `claude` tool, under your account | Your Claude subscription |
| Codex CLI | OpenAI, through the official `codex` tool, under your account | Your ChatGPT/Codex subscription |
| Ollama | Stays on your computer | Free |
| LM Studio | Stays on your computer | Free |
| Your own API key | The provider you point it at | That provider's pay-as-you-go price |

BroBuddy never proxies, resells or stores these accounts. Keys you type are kept in the macOS Keychain.

## Claude Code or Codex CLI

1. Install the tool from its official page (Anthropic's Claude Code, OpenAI's Codex CLI) and sign in
   once in Terminal with your own subscription.
2. Check that it runs: `claude --version` or `codex --version`.
3. In BroBuddy Settings, choose **Claude Code** or **Codex** and press **Test**.

BroBuddy talks to the command-line tool you installed; it does not read or copy your login.

## Ollama (fully local)

1. Install [Ollama](https://ollama.com) and start it (`ollama serve`, or open the app).
2. Pull a model that supports tool calls and images, for example `ollama pull qwen2.5vl` or
   `ollama pull llama3.2-vision`. Bigger is better for computer use; small models make more mistakes.
3. In Settings choose **Ollama**. The address is `http://127.0.0.1:11434/v1`. Press **Discover** to list
   models, pick one, then **Test**.

## LM Studio (fully local)

1. Install [LM Studio](https://lmstudio.ai), download a vision-capable model, and turn on the
   **local server** (Developer tab).
2. In Settings choose **LM Studio**. The address is `http://127.0.0.1:1234/v1`. Press **Discover**, pick a
   model, then **Test**.

## Your own API key

1. In Settings choose **Custom endpoint**.
2. Enter the **base URL** (for example `https://api.openai.com/v1`, or any OpenAI-compatible or
   Anthropic-compatible service), choose the **protocol** (`openai` or `anthropic`), paste your **API
   key**, and enter a **model** name.
3. **Discover** lists the models the service offers (listing does not prove tool or image support), and
   **Test** sends one harmless text message to check the connection.

The key is write-only: it is never shown again, never put in logs or chats, and is stored in the
Keychain. The developer contract is in [SETTINGS_CONTRACT.md](SETTINGS_CONTRACT.md).

## Picking a model

BroBuddy looks at screenshots and calls tools, so use a model that supports **images and tool calls**.
If BroBuddy says it cannot see the screen or keeps failing to click, try a stronger model.

## Troubleshooting

- **"Test" fails with Ollama or LM Studio:** the server is not running, or the port is different. Open
  the address in a browser (`http://127.0.0.1:11434` or `http://127.0.0.1:1234`).
- **Claude Code or Codex not found:** BroBuddy looks on your normal `PATH`. Make sure the command works
  in a new Terminal window.
- **An API key is rejected:** check the base URL, the protocol and the key; some services need a
  different base URL for Anthropic-style requests.
- **Privacy question:** local models never leave your computer; every other choice sends your messages
  (and screenshots when BroBuddy looks at the screen) to that provider. Read its privacy policy.
