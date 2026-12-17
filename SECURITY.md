# BroBuddy Security

BroBuddy can see your screen and control your computer, so security is the core of the design:
nothing risky runs without your yes, and the desktop app has no cloud service that could leak
your data.

## Report a vulnerability

Please **do not open a public issue** for a security problem.

- Use GitHub's private vulnerability reporting: https://github.com/huy100408/brobuddy/security/advisories/new

Include what you found, how to reproduce it, and the affected version. You will get a reply as
soon as a student with homework can manage, normally within a week. Please give a reasonable
time to fix the problem before you talk about it in public. There is no bug bounty, but
reporters are happy to be credited in the release notes.

Supported version: the latest release published on
https://huy100408.github.io/jarvis-install/ .

## Security model

### 1. Threat model and boundaries

| Component | Trust boundary | Protections |
|---|---|---|
| **brobuddy-core** | Your computer | Human-in-the-Loop gatekeeper, command checks, sensitive-file protection, scrubbed shell environment |
| **brobuddy-server** | Loopback by default; your LAN or Tailscale only if you turn on remote access | Token authentication, host/origin checks (anti DNS-rebinding), pairing codes with rate limits |
| **BroBuddy app (Mac and iPhone)** | Your devices | Keychain token storage, secrets typed in Secure Input never enter the AI conversation |
| **AI provider you choose** | Outside your computer | You decide who gets your messages and screenshots; a local model (Ollama, LM Studio) keeps everything on your machine |

### 2. Human-in-the-Loop gatekeeper

Every tool call in `brobuddy-core` passes `SecurityGatekeeper` before any side effect.

- Passwords, API keys, tokens, 2FA codes, `.env` files, SSH keys, cloud credentials and Keychain
  access stop and ask.
- Destructive shell commands (`sudo`, `rm -rf`, disk tools, shutdown, `launchctl`) stop and ask.
- Payment and checkout buttons and password fields stop and ask.
- You see an approval card on the desktop or on your paired iPhone: **Approve**, **Deny** or
  **Secure Input**. Secure Input sends a secret straight to the field, never to the AI or the logs.
- Actions rated `CRITICAL` are never auto-approved. The rating is heuristic, so a novel
  obfuscation could be rated lower. Read every approval before you accept it.

### 3. Prompt-injection shield

After untrusted content (web pages, mail, on-screen text, tool output) enters a run, any
network-egress or code-execution call needs a human. A credential read followed by egress is
`CRITICAL`. Events are counted locally.

### 4. Local server

- Binds to `127.0.0.1`. Remote access (for your own iPhone) is off until you enable it.
- The master token lives in `~/.brobuddy/server_token` (mode `0600`) and is only accepted from
  this computer. Other devices get their own revocable device tokens after pairing.
- Tokens are never accepted in URLs and never logged.
- Details: [docs/AUTH.md](docs/AUTH.md).

### 5. Updates

Updates are signed: the manifest carries an RSA-3072 / SHA-256 signature checked against a key
embedded in the installer, and downgrades are refused. Details: [docs/RELEASE.md](docs/RELEASE.md).

### 6. What this does not protect against

- A malicious or compromised AI provider that you pointed BroBuddy at.
- Software you approve yourself. The shell is not sandboxed; commands run with your user's rights.
- Someone with physical access to an unlocked computer.
