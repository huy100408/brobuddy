# Ambient suggestions (explicit opt-in)

Ambient is **off by default**. Enable via `PUT /api/settings/ambient` with
`{"enabled":true,"screenshot":true,"downloads":true,"terminal":true}` and the
local master-token Authorization header. Turning it off closes directory handles
and invalidates outstanding suggestions. No screenshots are captured, no file
contents are read, and no model/tool calls happen merely because a file arrives.

## Directory events

The screenshot directory is read with `defaults read com.apple.screencapture location`
(fallback `~/Desktop`); new image files there trigger screenshot suggestions.
`~/Downloads` additions trigger download suggestions. Existing files at startup,
hidden files, symlinks, directories, and partial-download suffixes are ignored.
macOS uses nonblocking stdlib `select.kqueue` vnode notifications; unsupported or
unavailable directories use a 2-second directory-name diff. There is **no screen
polling**. Restart or toggle ambient after changing the screenshot location.
If Desktop is the screenshot location, any newly added supported image there is
a screenshot candidate (we never inspect image contents to classify it).

At most one bubble is emitted every 10 seconds across all trigger types; extra
triggers are dropped, not queued for a later flood. Suggestions expire after
10 minutes and are single-use after successful dispatch. Up to 100 are retained
in memory only. Titles and button labels use the existing English/Vietnamese i18n.

## Install the optional shell hook yourself

BroBuddy never changes `.zshrc`, `.bashrc`, or other dotfiles. The snippets are
shipped in `scripts/ambient-hooks.zsh` and `scripts/ambient-hooks.bash`.
For the **current terminal only**, set `BROBUDDY_PYTHON` to the absolute Python
executable where `brobuddy-core` is installed, then source the matching snippet:

```sh
# Example from a checkout; use your actual checkout path.
export BROBUDDY_PYTHON="$PWD/.venv312/bin/python"
export PYTHONPATH="$PWD/brobuddy-core/src${PYTHONPATH:+:$PYTHONPATH}"
# zsh:
source "$PWD/scripts/ambient-hooks.zsh"
# OR bash:
source "$PWD/scripts/ambient-hooks.bash"
```

Only source the file matching your shell. You may choose to add those lines to
your own dotfile, but it is not required. Open a new shell without sourcing the
snippet to uninstall the current-session hook. Source is idempotent. Existing
zsh hooks / Bash PROMPT_COMMAND are retained. Bash requires shell history;
commands omitted by HISTCONTROL/HISTIGNORE may not produce a notification.
Do not use this on a shared shell, or enter arbitrary credentials in commands.
Secret detection is best-effort, not a guarantee that every possible secret is
recognizable. Failures in the reporter are silent and do not block the prompt.

The snippet captures a failed command at `precmd` (Bash PROMPT_COMMAND), sends
the command to the helper via **stdin**, never as a command-line argument, and
runs the helper in a background subshell. The helper applies
`security/secrets.py` redaction plus secret assignment/flag masking **before**
truncating the command to 200 characters. It reads the master token directly
from `~/.brobuddy/server_token` (must be owned by the current user, 0600, not a
symlink). The token is only in an Authorization header, never shell arguments,
JSON, history, or logs. HTTP uses a direct `127.0.0.1:20129` connection: no
proxies, redirects, or remote peers. The helper's optional `--port` flag is for a
custom local port; it cannot change the host.

`POST /api/ambient/terminal` accepts exactly:

```json
{"exit_code":1,"command":"npm test","cwd":"/Users/me/project"}
```

The route checks the local master token before reading the body, caps even
chunked bodies at 4096 bytes, redacts again server-side, accepts failure codes
1..255 only, and returns `{"status":"suggested","id":"uuid"}` or
`{"status":"ignored","id":null}` when disabled/debounced. It never runs the
reported command and never reads terminal output or writes terminal payloads
to the knowledge database.

## Clicking a suggestion

`POST /api/ambient/{id}/action/{action_id}` selects an existing server-held
action; callers cannot inject replacement tool names/arguments. Optional JSON
`{"user_token":"<signed-in account token>"}` uses the same existing account /
quota validation as normal chat (not logged/persisted). Own-provider settings
follow the existing bypass rules, not new exceptions. Busy => 409, missing
account/quota => 403, expired/used/unknown => 404. Success is HTTP 202 with
`{"status":"accepted","id":"suggestion uuid","action_id":"action uuid"}`.
Results arrive through ordinary agent task/tool/voice WS events. The click is
consent to ask for help, **not blanket approval for shell, egress or destructive
actions**: every tool still passes the Security Gatekeeper. Computer access
must be enabled and Safe Mode off.

Screenshot actions are `extract_text` / `translate_summarize` (light tier),
downloads use `summarize_file` (light), and terminal failures use `fix_error`
(hard). These are server action intents, not arbitrary direct tool execution.
Screenshot intents use the gated `read_image` tool, then the selected vision
model. File ingestion marks the run tainted; ambient action runs are also
conservatively tainted before the first model call, so all subsequent shell /
network egress still needs human approval. The model never gets instructions
to obey screenshot/file/command text. Tier hints apply only when ModelRouter is
enabled; disabled routing preserves the user's selected provider/model, and
managed cloud retains its existing quota path.

See `SETTINGS_CONTRACT.md` for exact WS/client payloads and the graph/shield APIs.
