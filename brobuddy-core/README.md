# BroBuddy Core (`brobuddy-core`)

> **Autonomous macOS Agent Daemon with a mandatory Human-in-the-Loop (HITL) Security Gatekeeper**

`brobuddy-core` is the local automation brain of the BroBuddy assistant on macOS. It perceives the display in real-time, reasons over multimodal screenshots and tool states, plans actions, and executes operating system control via native macOS APIs (Quartz CGEvents, AppleScript, and shell execution).

Every proposed agent action passes through the **Security Gatekeeper** before execution. If an action involves sensitive files, destructive commands, or secret entry, BroBuddy pauses and requires interactive approval or masked credential injection. Rating is heuristic (shlex-based shell analysis, path checks, taint tracking): CRITICAL-rated actions are never auto-approved, but a novel obfuscation can still be rated only DANGEROUS.

---

## Key Features

1. **Multimodal Screen Perception Pipeline**
   - Ultra-fast display capture using `mss`, native `Quartz.CGDisplayCreateImage`, or `/usr/sbin/screencapture`.
   - Automatic downscaling and compression via Pillow or native macOS `/usr/bin/sips` without requiring external libraries.
   - Target area cropping (`crop_region_base64`) for inspection in approval dialogs.

2. **Full macOS System Control**
   - **Input Simulation:** Native `Quartz.CGEvent` mouse moving, clicking, dragging, and keyboard typing/shortcuts with AppleScript fallbacks.
   - **Application Control:** Active window querying, application launching, and AppleScript automation via `/usr/bin/osascript`.
   - **Filesystem Tools:** Atomic file writing, paginated reading, regex search, and directory tree inspection.
   - **Shell Execution:** `/bin/zsh` with execution timeouts and a scrubbed environment (no API keys or tokens). Not sandboxed: commands run with your user's permissions.

3. **Human-in-the-Loop (HITL) Security Gatekeeper**
   - **Single choke point:** Every tool invocation is evaluated before dispatch; shell-capable tools (shell, terminal, background tasks, AppleScript `do shell script`, subagents, MCP) also need a one-shot approval ticket from `SecurityGatekeeper.verify_action`.
   - **Prompt-injection shield:** after untrusted content (web pages, mail, screen text, MCP or subagent output) enters a run, every network-egress or code-execution call needs a human; a credential read followed by egress is CRITICAL. Events are counted in `~/.brobuddy/brobuddy.db` (`security_events`).
   - **Sensitive Action Triggers:**
     - Destructive shell commands (`rm -rf`, `sudo`, disk formatting, process killing).
     - Modification or inspection of credential stores (`.env`, SSH keys, AWS credentials, keychain files).
     - Typing or modifying secrets (passwords, API keys, tokens, credit cards, 2FA codes).
   - **Action Severity Levels:** `SAFE` (auto-executable), `DANGEROUS` (requires user confirmation), `CRITICAL` (requires explicit confirmation and/or masked secret injection).
   - **Secure Input Injection (`SECURE_INPUT`):** Passwords and tokens are entered interactively into a masked prompt and injected into the target tool call at runtime, keeping secrets completely out of the LLM conversation history and audit logs.
   - **Audit Trail:** Append-only JSONL log (not tamper-evident) (`audit.jsonl`) with restricted permissions (`0600`) and automatic regex redaction of known token formats.

4. **Free Google Text-to-Speech (TTS) Voice Pipeline**
   - Local speech synthesis: Kokoro (English) and VieNeu-TTS (Vietnamese), with Fish Audio as an opt-in cloud voice and the system voice as fallback.
   - Audio playback via native macOS CoreAudio `/usr/bin/afplay` or `pygame`.
   - MP3 audio byte streaming for companion app transmission.

5. **Minimal Dependencies**
   - Built on standard library dataclasses, `asyncio`, and macOS CLI tools (`sips`, `afplay`, `osascript`, `screencapture`).
   - Requires Python 3.11+.

---

## Directory Structure

```
brobuddy-core/
├── config.example.toml          # Example configuration file
├── pyproject.toml               # Python packaging metadata
├── README.md                    # Core documentation
├── scripts/
│   └── install_launch_agent.sh  # LaunchAgent installer for background daemon
├── src/
│   └── brobuddy_core/
│       ├── __init__.py          # Module exports
│       ├── __main__.py          # CLI entry point
│       ├── agent.py             # Multimodal perception-action loop
│       ├── config.py            # Dataclass configuration loader
│       ├── daemon.py            # Background daemon runtime & terminal approval handler
│       ├── events.py            # Typed async event bus
│       ├── screen.py            # Screen capture & downscaling pipeline
│       ├── security/
│       │   ├── approvals.py     # Approval request coordinator & timeouts
│       │   ├── audit.py         # Append-only audit logger
│       │   ├── gatekeeper.py    # Mandatory HITL tool interceptor
│       │   ├── policy.py        # Severity classifier & regex trigger rules
│       │   └── secrets.py       # Secret pattern redaction engine
│       ├── tools/
│       │   ├── __init__.py      # Tool registry & schema builder
│       │   ├── applications.py  # macOS App & window management
│       │   ├── filesystem.py    # File read/write/search tools
│       │   ├── input.py         # Quartz & AppleScript mouse/keyboard input
│       │   └── shell.py         # /bin/zsh execution tool
│       └── voice/
│           ├── speech.py        # Google TTS & afplay player
│           └── wake.py          # Wake word detection & audio processor
└── tests/
    ├── test_agent.py            # Agent loop & prompt assembly tests
    ├── test_approvals.py        # Approval manager & timeout tests
    ├── test_gatekeeper.py       # Gatekeeper policy & redaction tests
    ├── test_tools.py            # Filesystem & shell tool tests
    └── test_voice.py            # Voice & wake word tests
```

---

## macOS Permissions (TCC) Setup

To allow BroBuddy to automate macOS, grant your terminal (Terminal, iTerm2, or VS Code) permissions in **System Settings > Privacy & Security**:

1. **Screen Recording:** Required for screen capture (`CGDisplayCreateImage` / `screencapture`).
2. **Accessibility:** Required for synthetic mouse and keyboard events (`Quartz.CGEvent`).
3. **Automation:** Required for AppleScript control of applications (`osascript`).

Verify permissions using the CLI:
```bash
python3 -m brobuddy_core check-permissions
```

---

## Configuration

Copy `config.example.toml` to `~/Library/Application Support/BroBuddy/core/config.toml` or `~/.config/brobuddy/core.toml` (a `config.toml` in the working directory is ignored), pass `--config`, or configure via environment variables:

```toml
[provider]
# Keep credentials out of this file. Use Settings for system credential storage.
base_url = "http://127.0.0.1:11434/v1"
model = "llama3.2"  # replace with your installed model ID
timeout_seconds = 60

[security]
strict_mode = true
auto_approve_reads = true
approval_timeout_seconds = 120
audit_log_path = "~/.brobuddy/audit.jsonl"

[screen]
capture_cursor = true
scale = 0.5
quality = 75
fps = 15

[voice]
enabled = true
language = "en"
wake_word = "hey brobuddy"
```

---

## Running the Daemon

### 1. Interactive Foreground Mode
Starts the agent daemon with real-time terminal approval prompts:
```bash
PYTHONPATH=src python3 -m brobuddy_core run
```

When BroBuddy attempts an action that triggers the Security Gatekeeper (e.g. running a shell command or typing a secret), execution pauses and a prompt appears:
```
============================================================
[SECURITY GATEKEEPER] INTERACTIVE APPROVAL REQUIRED
Request ID: 7d6c5b2a-1e4f-4a3b-9c8d-0e1f2a3b4c5d
Tool Name:  type_text
Severity:   CRITICAL
Reason:     Agent attempted to type password, 2FA code, API key, or personal credential
============================================================
Options: [A]pprove / [D]eny / [S]ecure Input > s
Enter secret value (input hidden): ********
[APPROVED] Secure input masked and forwarded directly to tool execution.
```

### 2. Single Task Execution
Run a one-off autonomous task:
```bash
PYTHONPATH=src python3 -m brobuddy_core exec "Check free disk space and tell me"
```

### 3. Background Service (LaunchAgent)
Install BroBuddy as a persistent user LaunchAgent:
```bash
./scripts/install_launch_agent.sh
launchctl load ~/Library/LaunchAgents/com.brobuddy.core.plist
```

To view daemon logs:
```bash
tail -f ~/Library/Application\ Support/BroBuddy/core/daemon.stdout.log
tail -f ~/Library/Application\ Support/BroBuddy/core/daemon.stderr.log
```

---

## Running Unit Tests

Run the full automated test suite:
```bash
PYTHONPATH=src python3 -m unittest discover -s tests -v
```
All tests verify zero external dependency operation, policy triggers, secret redaction, and approval injection.
