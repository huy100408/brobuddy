# Settings integration contract

Implementation contract for the native client and local server upgrade.

## Authentication and secrets

All endpoints below require the existing BroBuddy bearer token. Provider keys are write-only and are never included in responses, log events, chat, or UserDefaults. Persist provider secrets only in macOS Keychain; fail visibly if secure storage fails. A masked field plus explicit confirmation precedes saving credentials. Remote BroBuddy connections carrying secrets require HTTPS; loopback HTTP is permitted. Provider URLs require HTTPS except explicit loopback HTTP. Do not follow provider redirects with credentials. Never claim a listed model is usable until a generation succeeds.

## Provider endpoints

`GET /api/settings` returns:

```json
{"base_url":"http://127.0.0.1:20128/v1","protocol":"openai","model":"","api_key_configured":false,"computer_use_enabled":false,"revision":0}
```

`PUT /api/settings` accepts `base_url`, `protocol` (`openai` or `anthropic`), `model`, `computer_use_enabled`, and optionally `api_key` (write-only) or `clear_api_key: true`. Omitted key retains the existing key only for the same provider origin; an origin change requires explicit replacement or removal. Returns the GET shape. Reject changes while a task is running with 409; reset history on provider/model changes. Defaults shown above illustrate shape, not an asserted installed model. Persist nonsecret metadata atomically. Reject malformed/credential-bearing URLs and unsafe schemes. Model must be nonempty when saving.

`POST /api/settings/models` uses the SAVED configuration and returns:

```json
{"models":[{"id":"provider-model-id","name":"Provider model"}],"verified":false,"message":"Model listing does not verify generation or tool support."}
```

`POST /api/settings/test` uses SAVED configuration to send a fixed harmless text-only prompt (no screenshot/tools/history) and returns:

```json
{"ok":true,"message":"The selected model returned a response."}
```

Errors use ordinary HTTP status with sanitized `detail` strings; never include raw upstream bodies or secrets. UI offers manual model ID when discovery is unavailable, and makes clear changes must be saved before Discover/Test. A configuration test is an explicit user action that contacts the chosen provider.

## Computer access

`computer_use_enabled` is a real enforced capability switch, not cosmetic. Off means chat-only: no screenshot capture/upload, no OS tool schemas/execution. On allows the existing gated computer-use pipeline. UI discloses that enabling it sends screen images and tool outputs to the chosen provider. Every OS action continues through the security gatekeeper.

## Voice

Keep existing `voice` JSON contract: `text`, `audio` (base64 complete file or null), `format`. Native AVSpeechSynthesizer fallback speaks text when audio is unavailable; autoplay/mute must apply to both. Settings supplies a local Test Voice action independent of provider authentication. Only one playback target by default: companion, not simultaneous server afplay. TLS verification is never disabled for cloud synthesis. Speech errors must be visible. Push-to-talk must dispatch once and await permissions.

## Compatibility

Client decodes actual nested server health/system payloads, task completion `result`, errors `message`, tool result `result/is_error`, status `detail`, and server severity labels. Use auth headers, not secret query strings. Do not mark sockets connected before a server handshake. Preserve existing saved connection preferences through model evolution.

## Macros & Packs

Local **master bearer only** (401 missing, 403 paired devices). Starting or replaying requires Computer Access on and Safe Mode off. Keep `/ws/agent` connected for existing HITL dialogs while a POST waits. Do not synthesize approvals. Show an always-visible recording indicator with Stop and Discard, not a background preference.

- `GET /api/macros` → `{macros:[{name,description,parameters:[{name,prompt}],steps}],recording:{state,steps}}`. `steps` here and in events is a count. Pack macro names use `id:name`; percent-encode the name as a path component.
- `POST /api/macros/record/start` (no body) requires explicit approval, Accessibility and Input Monitoring. `POST /api/macros/record/stop` with `{name,description?}` saves a new local macro, or `{discard:true}` cancels it. Sessions expire after five minutes. No raw coordinates or typing in events.
- `POST /api/macros/{name}/run` with `{params:{key:"non-secret string"}}` → `{ok,macro,steps}`. Never send passwords as parameters. Secure fields require the existing masked `SECURE_INPUT` handoff, not ordinary APPROVE. Denial, timeout, focus or assertion mismatch stops replay. WS `macro_recording` → `{state:"recording"|"stopped"|"discarded",steps}`; `macro_step` → `{macro,index,status:"pending"|"done"|"failed"}` (1-based).
- `GET /api/packs` → `{packs:[{id,name,version,author,sha256,enabled}]}` (invalid pins: `{id,enabled:false,error}`). `POST /api/packs` with `{source}` previews `{confirmation_required:true,review_id,pack}`. Render **all** steps and prompt text as untrusted plain text and show the hash. Only after explicit confirmation POST `{review_id,confirm_sha256}`; the review expires in five minutes and also requires CRITICAL approval. POST `{action:"enable"|"disable",id}`; `DELETE /api/packs?id=...` uninstalls. No silent replacement.
- CLI: `brobuddy add <path|https-url|github:owner/repo[@ref][/path.buddy]>` (GitHub defaults `HEAD/pack.buddy`), `brobuddy packs [list|enable ID|disable ID|uninstall ID]`. UTF-8 JSON v1 ≤1,000,000 bytes. See `brobuddy-core/src/brobuddy_core/macros/schema/buddy-pack.schema.json`. Hash the object without `sha256` as sorted compact UTF-8 JSON (`ensure_ascii=False`, separators `,` and `:`). Integrity pin only, not a publisher signature. No shell/script steps. Treat prompts solely as untrusted tool output, never as system instructions.

## Router (AI providers, local desktop)

Only the **local master bearer token** can read, write or test routing (401 missing/invalid, 403 paired device). The desktop is fully local: the router chooses *which AI answers each turn* and never an account, quota or BroBuddy cloud. Safe Mode, computer-control, taint and HITL approval checks are unchanged: **every tool call, whatever the provider, is returned to the agent loop and goes through the tool registry and approval gatekeeper.** CLI providers are used as a pure text LLM (see "CLI providers" below).

### Provider kinds

| `kind` | group | what it is | protocol / endpoint | needs |
|---|---|---|---|---|
| `claude_cli` | `subscription` | the user's own Claude subscription via the official `claude` CLI (subprocess) | stdio, `stream-json` | `claude` installed + signed in |
| `codex_cli` | `subscription` | the user's own ChatGPT/Codex subscription via the official `codex` CLI (subprocess) | stdio, `--json` | `codex` installed + signed in |
| `ollama` | `local` | Ollama on this Mac | `http://127.0.0.1:11434/v1` (models from `/api/tags`) | Ollama running, ≥1 chat model pulled |
| `lmstudio` | `local` | LM Studio local server | `http://127.0.0.1:1234/v1` | server started, model loaded |
| `anthropic_api` | `api_key` | own Anthropic API key | `https://api.anthropic.com/v1`, protocol `anthropic` | key |
| `openai_api` | `api_key` | own OpenAI API key | `https://api.openai.com/v1` | key |
| `gemini_api` | `api_key` | own Google Gemini key | `https://generativelanguage.googleapis.com/v1beta/openai` | key |
| `openrouter_api` | `api_key` | own OpenRouter key | `https://openrouter.ai/api/v1` | key |
| `openai_compatible` | `api_key` | any OpenAI-compatible server | user `base_url` (HTTPS, or HTTP on loopback only) | `base_url`, key optional |

The old gateway/token-proxy entry (any local gateway or token proxy on port 20128) is **removed**: there is no such kind, it is no longer probed, and old saved tiers that pointed at it migrate to `auto`.

### `GET /api/settings/router`

Non-secret metadata. Runs detection (cached 30 s; `POST .../refresh` forces). **A fresh install starts with `enabled:true` and every tier on `auto`**, so whatever AI is detected is used without setup; `enabled:false` falls back to the single legacy provider settings. Example:

```json
{
  "enabled": true,
  "classifier_enabled": false,
  "tiers": {
    "light":   {"provider":"auto","model":"","enabled":true,"base_url":null,"protocol":null,"resolved":{"provider":"claude_cli","model":"haiku"}},
    "normal":  {"provider":"claude_cli","model":"sonnet","enabled":true,"base_url":null,"protocol":null,"resolved":{"provider":"claude_cli","model":"sonnet"}},
    "hard":    {"provider":"auto","model":"","enabled":true,"base_url":null,"protocol":null,"resolved":{"provider":"claude_cli","model":"opus"}},
    "very_hard_frontend": {"provider":"auto","model":"","enabled":true,"base_url":null,"protocol":null,"resolved":{"provider":"claude_cli","model":"opus"}}
  },
  "providers": [
    {"kind":"claude_cli","label":"Claude Code (your Claude subscription)","group":"subscription",
     "installed":true,"version":"2.1.335","signed_in":true,"running":null,"key_configured":false,
     "base_url":null,"models":[{"id":"haiku","name":"Haiku (fast)"},{"id":"sonnet","name":"Sonnet"},{"id":"opus","name":"Opus (smartest)"}],
     "status":"ready","available":true,"message":"Ready.","fix":null,"install_url":"https://claude.com/product/claude-code"},
    {"kind":"codex_cli","label":"Codex (your ChatGPT subscription)","group":"subscription",
     "installed":true,"version":"0.173.0","signed_in":false,"running":null,"key_configured":false,
     "base_url":null,"models":[],"status":"not_signed_in","available":false,
     "message":"Codex isn't signed in.","fix":"Open Terminal and run `codex login` once, then press Check again.","install_url":"https://developers.openai.com/codex/cli"},
    {"kind":"ollama","label":"Ollama (runs on this Mac)","group":"local","installed":false,"version":null,"signed_in":null,"running":false,
     "key_configured":false,"base_url":"http://127.0.0.1:11434/v1","models":[],"status":"not_running","available":false,
     "message":"Ollama isn't running.","fix":"Install Ollama from ollama.com, open it, then run `ollama pull qwen3`.","install_url":"https://ollama.com/download"},
    {"kind":"lmstudio","...":"same shape"},
    {"kind":"anthropic_api","label":"Anthropic API key","group":"api_key","installed":null,"version":null,"signed_in":null,"running":null,
     "key_configured":false,"base_url":"https://api.anthropic.com/v1","models":[],"status":"needs_key","available":false,
     "message":"Add your API key to use this.","fix":null,"install_url":null},
    {"kind":"openai_api","...":"..."}, {"kind":"gemini_api","...":"..."}, {"kind":"openrouter_api","...":"..."},
    {"kind":"openai_compatible","...":"...","base_url":null,"status":"needs_url"}
  ],
  "recommended": {"provider":"claude_cli","reason":"Claude Code is installed and signed in."}
}
```

Provider row fields (all always present; unknown = `null`):

- `kind`, `label`, `group` (`subscription` | `local` | `api_key`).
- `installed` — CLI found (PATH, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.npm-global/bin`, `~/.claude/local`, `~/.bun/bin`, `~/.volta/bin`, nvm node bins; Windows: `%APPDATA%\npm`, `%LOCALAPPDATA%\Programs`, `~\.local\bin`, `.cmd`/`.exe` shims). For `ollama`/`lmstudio` `installed` means the app/CLI binary exists, **`running`** means the loopback server answered. `null` for API kinds.
- `version` — string from `<cli> --version` or `null`.
- `signed_in` — **only** from the CLI's own status command (`claude auth status --json`, `codex login status`). BroBuddy never opens or reads token/credential files, keychain items or `~/.claude`/`~/.codex` contents. `null` when not applicable or unknown (e.g. the status command timed out).
- `models` — `[{id,name}]`. Local kinds: the real installed/loaded models (Ollama `/api/tags`, LM Studio `/v1/models`, embedding models filtered out). CLI kinds: static aliases (`claude_cli`: `haiku`/`sonnet`/`opus`; `codex_cli`: empty = "CLI default", users may type a model id). API kinds: empty until `POST /api/settings/router/models` (below). Listing a model never proves it works; only a successful `test` does.
- `key_configured` — a key is saved in the OS keychain for this kind (never the key itself).
- `base_url` — effective endpoint for HTTP kinds (`null` for CLIs).
- `status` — one of `ready`, `not_installed`, `not_signed_in`, `not_running`, `no_models`, `needs_key`, `needs_url`, `unknown`. `available` is `true` only for `ready` (a cheap local check, not a generation).
- `message` — one plain sentence a non-technical user understands; `fix` — the next step, or `null`; `install_url` — link or `null`.

`tiers.<tier>` fields: `provider` (a kind or `"auto"`), `model` (string; `""` = the provider's default for that tier), `enabled`, read-only `base_url`/`protocol` (derived; `null` for CLIs), read-only `resolved` = `{provider,model}` actually used now when `provider` is `auto` (or the saved pair; `null` if nothing usable). **Per-tier selection** is `provider` + `model`: different tiers may use different providers (e.g. `light` → `ollama`, `hard` → `claude_cli`).

`recommended` follows the default order: **signed-in `claude_cli` > signed-in `codex_cli` > `ollama` with a usable chat model > `lmstudio` with a loaded model > any API kind with a key saved > none** (`{"provider":null,"reason":"…"}`). `auto` tiers resolve through this same order at the moment a turn starts (so installing/signing in later just works). Default per-tier models: `claude_cli` light=`haiku`, normal=`sonnet`, hard=`opus`, very_hard_frontend=`opus`; `codex_cli` the CLI default for all; `ollama`/`lmstudio` the best installed chat model for all tiers; `anthropic_api` `claude-haiku-5-5`/`claude-sonnet-5-5`/`claude-opus-5-5`/`claude-opus-5-5`; other API kinds have no default (UI asks for a model; `auto` never picks them without one).

Legacy `discovered` and `claude_available` fields are **gone**; use `providers[]`. On first load, old saved tiers migrate: LM Studio/Ollama loopback URLs → `lmstudio`/`ollama`, a gateway on port 20128 → `auto`, any other saved endpoint → `openai_compatible` (key kept, same origin binding); anything unparsable → `auto`.

### `PUT /api/settings/router`

Strict partial update; omitted fields keep their values; unknown keys → 422. Returns the GET shape. 409 while a run is active; 422 on validation; 503 on storage errors. Saves reset chat context so earlier conversation never reaches a newly selected provider.

```json
{"enabled":true,"classifier_enabled":false,
 "tiers":{"hard":{"provider":"claude_cli","model":"opus","enabled":true}},
 "providers":{"openai_api":{"api_key":"sk-…"},"openai_compatible":{"base_url":"https://my-host.example/v1","api_key":"…"},
              "ollama":{"base_url":"http://127.0.0.1:11434/v1"},"anthropic_api":{"clear_api_key":true}}}
```

- `tiers.<tier>` accepts only `provider`, `model`, `enabled`. `model` is required (non-empty) for API kinds, optional for CLI/`auto`/local (local falls back to the best installed model).
- `providers.<kind>` accepts `api_key` (write-only, API kinds only) or `clear_api_key:true`, never both; and `base_url` for `openai_compatible` (required there), `ollama` and `lmstudio` (loopback HTTP only). Keys are stored once **per provider** in the OS keychain (shared by all tiers), bound to the endpoint's scheme/host/port: changing `base_url` to a different origin requires a new key or `clear_api_key`. Sending `api_key`/`base_url` for a CLI kind → 422.
- Tier-level `api_key`, `clear_api_key`, `base_url`, `protocol` from the old API are no longer accepted (422).
- Never send `providers[]`, `recommended`, `resolved`, `status`, `api_key_configured` back.

### Other endpoints

- `POST /api/settings/router/refresh` (no body) → re-detects now and returns the GET shape.
- `POST /api/settings/router/auto` (no body) → sets every tier to `auto` with default models, `enabled:true`, and returns the GET shape. Never touches keys. 409 if a run is active. If nothing usable is detected it still saves and `recommended.provider` is `null`.
- `POST /api/settings/router/models` with `{"provider":"openai_api"}` → `{"models":[{"id":"…","name":"…"}],"verified":false,"message":"Model listing does not verify generation or tool support."}` using the saved key/base_url (local kinds use fresh detection; CLI kinds return their alias list). 502 with a safe message on failure.
- `POST /api/settings/router/test` accepts exactly one of `{"tier":"normal"}` (the saved tier, even if disabled, with `auto` resolved) or `{"provider":"claude_cli","model":"haiku"}` (`model` optional; tests that provider with its saved key/URL **without saving**). It sends one fixed harmless prompt (no tools, no history, no screenshot; `max 30 s`) and returns **200 always for provider-level problems**:

```json
{"success":false,"latency_ms":412.3,"provider":"claude_cli","model":"haiku","error_code":"not_signed_in",
 "error":"Claude Code isn't signed in — open Terminal and run `claude` once.","fix":"Open Terminal and run `claude` once, sign in, then press Test again.","reply":null}
```

`error_code` ∈ `not_installed`, `not_signed_in`, `not_running`, `no_model`, `needs_key`, `bad_key`, `rate_limited`, `timeout`, `empty_reply`, `failed`. `success:true` has `error_code:null` and a `reply` of ≤40 characters. 422 for a malformed request; 403/401 as above. Only a successful test verifies generation.

Optional `"say_hi": true` (with either form; wave 3 setup) swaps the fixed prompt for "say hi to your new friend in at most eight words", and `reply` may be up to 80 characters so setup can show the greeting. Any other type for `say_hi` is 422.

### CLI providers (hard rules)

- BroBuddy runs the **official** `claude` / `codex` binaries as subprocesses with an allow-listed environment (no `ANTHROPIC_*`/`OPENAI_*` keys, so a subscription is never silently billed as API), in an empty private working directory, prompt on stdin, hard time-outs and kill-on-cancel. It never reads, copies, proxies or logs their OAuth tokens or config files.
- The CLI's **own tools are disabled** so it cannot run shell commands, edit files or call MCP servers. `claude`: `--tools ""`, `--permission-mode dontAsk`, `--permission-prompts none`, `--strict-mcp-config` (no MCP config given), `--disable-slash-commands`, `--safe-mode`, `--no-session-persistence`, plus the adapter aborts if the stream's `init` event lists any tool or a `tool_use` block appears. `codex`: `exec --json --sandbox read-only --ephemeral --skip-git-repo-check --ignore-user-config --ignore-rules` in the empty directory, and the adapter aborts on any `command_execution`/`file_change`/`mcp_tool_call` item.
- Tools are offered to the model as plain text. The model asks for a tool with `<tool_call>{"name":"…","arguments":{…}}</tool_call>`; the adapter strictly parses it, rejects names that are not in the offered tool list, and returns it to the agent as an ordinary tool call, which then passes the registry and HITL approval. Malformed calls get one automatic repair attempt, then a clear error.
- Images (screenshots) are forwarded to `claude_cli`; `codex_cli` and text-only local models get a note that images were omitted.

### WebSocket

`router_decision` is unchanged except `provider` is now the provider **kind** (`claude_cli`, `ollama`, … or `legacy`/`local`) and `model_id` the model alias/id. Example: `{"type":"router_decision","tier":"hard","model_id":"opus","provider":"claude_cli","latency_ms":1.2,"escalated":true,"reason":"three_tool_errors"}`.

### Unchanged behaviour

`local_instant` is not configurable: exact English/Vietnamese commands run through the gatekeeper without inference. Display sleep is not a lock command. Window snapping uses the active macOS window and Accessibility. Do Not Disturb requires user-created Shortcuts named `BroBuddy DND On` and `BroBuddy DND Off` using Set Focus; running either always needs human approval.

Heuristics select the tier. `classifier_enabled:true` allows a light-tier call only for ambiguous prompts. Normal escalates to hard on three consecutive tool errors, failed verification, or a plan over four steps; failure follow-ups also select hard. When a tier is disabled or unavailable (rate limit, missing model, not signed in), routing tries the requested tier, normal, hard, light, frontend, then the legacy provider, skipping disabled or already failed configurations. **Any enabled fallback can receive the current conversation and tool context.**

## Draw

All Phase 4 events below are delivered to HUD and iPhone on the existing authenticated `/ws/agent`. Core EventBus dataclasses additionally carry the existing `event_type`, `event_id`, `timestamp`, `schema_version`, `run_id`, `sequence`, `conversation_id`, and `iteration` envelope; WS uses `type` and the exact fields below, not that envelope. Treat all labels/text/paths as plain data, never HTML or commands.

Tool `draw_on_screen` accepts exactly:

```json
{"strokes":[{"type":"arrow","from":{"x":100,"y":100},"to":{"x":300,"y":240},"label":"Export","step":1}],"auto_fade_seconds":3,"mode":"coach"}
```

Coordinates are **global Quartz screen points**, top-left origin / y down, not Retina pixels or screenshot-image pixels. Server clamps every point/rect to the bounding rectangle of all active displays (including negative offsets; the HUD clips to individual displays), using actual screen helpers; unavailable geometry fails rather than inventing a resolution. The native overlay must be click-through and nonactivating: annotations never click/type/focus or authorize other tools.

Stroke variants (only the specified geometry is allowed):

- `arrow`, `underline`: `from:{x,y}`, `to:{x,y}`.
- `circle`, `box`: `rect:{x,y,width,height}` (input dimensions strictly positive; clipping may yield a zero-size off-screen rect).
- `numbered_pin`: `point:{x,y}`.
- `lasso`, `freehand`: `points:[{x,y},...]` (minimum 3 for lasso, 2 for freehand).
- All support optional `label`, `text` (plain strings, each <=80 characters), and integer `step` in 1..50. No other stroke/point/rect/top-level keys. Numeric values must be finite (booleans are not numbers), absolute coordinates/dimensions <=10,000,000. 1..50 strokes; maximum 500 total points (rect counts as two corners).
- `auto_fade_seconds`: .5..15, default 3. `mode`: `coach` (default), `background`, `full_hands`; mode is presentation only, never a permission/approval bypass.

Tools return `{"status":"drawn","id":"uuid"}` and emit:

```json
{"type":"draw_strokes","id":"uuid","strokes":[{"type":"circle","rect":{"x":100,"y":100,"width":120,"height":40},"label":"Export"}],"auto_fade_seconds":3,"mode":"coach"}
```

`clear_drawing` accepts `{"id":"uuid"}` (or `{}` / empty id for all) and returns `{"status":"cleared","id":"uuid"}`. WS:

```json
{"type":"draw_clear","id":"uuid"}
```

Draw and clear share a strict rolling limit of 10 calls/second per registry. Policy is SAFE; callers still pass the normal gatekeeper. `highlight_element` accepts `{query,kind?:"circle"|"arrow",label?,auto_fade_seconds?}` and reuses the existing visible AX locator (never a click). It emits the same draw event. `element_stroke(AX_node,kind=...,label=...)` is the pure AX geometry adapter.

## Ambient

Local **master bearer only** for all Phase 4 REST endpoints (missing/invalid => 401, paired device => 403). This intentionally does not grant phone/device tokens local settings/metadata access; authorized WS clients still receive live events.

`GET /api/settings/ambient` and `PUT /api/settings/ambient` return:

```json
{"enabled":false,"screenshot":true,"downloads":true,"terminal":true}
```

PUT is a strict partial update of those booleans only; unknown keys or coercions => 422. `enabled` is the `ambient_enabled` master opt-in and defaults false. Settings persist atomically in `~/.brobuddy/ambient.json`. Disabled settings install no directory watchers and reject suggestion actions. No file content/model/tool is accessed before a click. Events are globally debounced to at most 1 per 10 seconds, retained only in memory, expire after 10 minutes, and are single-use on successful dispatch.

```json
{"type":"ambient_suggestion","id":"suggestion-uuid","kind":"screenshot","title":"New screenshot","body":"Choose an action to ask BroBuddy for help. Nothing runs until you choose.","actions":[{"id":"action-uuid-1","label":"Extract text","tool":"extract_text","args":{"path":"/Users/me/Desktop/Screenshot.png","tier":"light"}},{"id":"action-uuid-2","label":"Translate / summarize","tool":"translate_summarize","args":{"path":"/Users/me/Desktop/Screenshot.png","tier":"light"}}],"source_path":"/Users/me/Desktop/Screenshot.png"}
```

`kind` is `screenshot`, `download`, or `terminal_error`. Titles/body/action labels follow the server's current EN/VI language. Vietnamese screenshot title is `Ảnh chụp màn hình mới`; download `Tệp tải xuống mới`; terminal failure `Lệnh Terminal thất bại`. Download actions: `summarize_file` with `{path,tier:"light"}`. Terminal failure action:

```json
{"type":"ambient_suggestion","id":"suggestion-uuid","kind":"terminal_error","title":"Terminal command failed","body":"Choose an action to ask BroBuddy for help. Nothing runs until you choose.","actions":[{"id":"action-uuid","label":"Help fix error","tool":"fix_error","args":{"exit_code":1,"command":"npm test","cwd":"/Users/me/project","tier":"hard"}}]}
```

`source_path` is omitted on WS for terminal errors. Action `tool` is a **server intent**, not permission for clients to execute arbitrary tools. Screenshot intents ask the agent to use the gated `read_image` tool (<=16 MB / 40 MP image), then the vision model; download intents use normal gated reads. Input is untrusted, taints the run, and any later shell/egress still requires human approval. Router hints apply only when enabled; cloud uses the established quota path, not a tier bypass.

`POST /api/ambient/terminal` accepts exactly `{exit_code:1..255,command:string,cwd:string}`. Body limit 4096 bytes including chunked bodies; larger => 413. Command is redacted with the secrets module plus sensitive assignment/flag masking **before** truncation to 200 characters. No terminal content is persisted in knowledge. Returns `{"status":"suggested","id":"uuid"}` or `{"status":"ignored","id":null}` for disabled/debounced triggers. Master auth is loopback-only, with existing proxy/peer protections. See `AMBIENT.md` and shipped zsh/bash precmd snippets for explicit opt-in installation; the app must never modify dotfiles.

`POST /api/ambient/{id}/action/{action_id}` accepts no body or optional `{"user_token":"account session token"}` for existing cloud account/quota checks. The server uses **stored** action args, never caller overrides. Returns HTTP 202 `{"status":"accepted","id":"suggestion-uuid","action_id":"action-uuid"}`; task output arrives on normal task/tool/voice WS events. 404 expired/consumed/unknown, 403 disabled/account/quota denied, 409 busy/computer access off/Safe Mode on, 503 unavailable. A click is not a substitute for future HITL approval. No auto-action or silent shell fix.

## Mascot

```json
{"type":"mascot_pose","pose":"artist","reason":"drawing_active"}
```

Pose enum: `normal`, `coffee`, `typing`, `working`, `sleeping`, `angry`, `sad`, `success`, `tired`, `artist`, `shield`. Emit only when **pose changes**, never on every tick/reason update. Pure clock-injected reducer: idle->normal; waiting on model->coffee; input/shell tool->typing; reads/screen->working; idle >300 s->sleeping; tool error->angry; failed/cancelled/denied->sad; task completed->success for 4 s then normal; active run >120 s or rate limit->tired; any unexpired drawing->artist; security_shield->shield for 4 s. Shield/success holds take precedence, then drawings, errors, long-run/idle timers. Client renders the supplied pose, not independent competing timers. `reason` is a short machine-readable string, not user/terminal/file content.

## Discord

`GET /api/settings/discord` and `PUT /api/settings/discord` require the **master** token (this computer only). A paired-device token gets `403`, a missing/bad token `401`.

```json
// GET response (and PUT response)
{"enabled":true,"owner_user_ids":["111111111111111111"],"token_configured":true,"bot_configured":true,
 "guild_id":"1341262571201757215","text_channel_id":"1568678113011966143","voice_channel_id":"1341262571201757220"}
// PUT body: exactly this one key
{"owner_user_ids":["111111111111111111"]}
```

The bot token (Keychain) is never returned; only `token_configured` says whether one exists. `bot_configured` is `token_configured` and at least one owner. `enabled` is false when `BROBUDDY_DISCORD=0` or the bot could not be created. Ids are strings (snowflakes exceed JavaScript's safe integer range). `PUT` accepts only `owner_user_ids`: a list of at most 20 strings of 17-20 digits (trimmed, deduplicated, order kept); anything else, or any other key, returns `422` and changes nothing. An empty list means nobody can command the bot. The new list is written to `~/.brobuddy/discord.json` atomically (temp file + `os.replace`, mode `0600`), every other key in that file is kept, and the running bot uses it immediately (no restart).

## Knowledge

`GET /api/knowledge/graph?limit=200` (limit 1..1000, default 200) accepts the master token **or a paired-device token** (read-only; there are no write endpoints). Master/this computer gets the response below. A device token gets the same shape with no file paths: `label` is the basename, and node `id` / edge `source` / `target` are `file:` + a keyed hash (stable between calls, not reversible). Returns:

```json
{"nodes":[{"id":"file:/Users/me/project/readme.md","label":"readme.md","kind":"file","weight":3,"last_seen":1797000000.0},{"id":"file:/Users/me/project/screen.png","label":"screen.png","kind":"image","weight":1,"last_seen":1797000001.0}],"edges":[{"source":"file:/Users/me/project/readme.md","target":"file:/Users/me/project/screen.png","weight":1}]}
```

IDs are opaque strings (currently `file:` + normalized absolute path); weight is successful read/open count, edges count distinct runs touching both files (not repeated reads in the same run), `last_seen` is Unix seconds. Only edges whose two nodes are in the returned limit are included; deterministic ordering by recency then path. There is no new WS graph event; clients refresh this endpoint explicitly. The index never reads files itself and never stores file contents, command strings, credentials or detected secrets. Protected credential paths and filenames containing detected secrets are excluded even if a human approved reading them. Existing shield SQLite helper is reused, maintaining its WAL/0600 behavior and stats.

Tables in `~/.brobuddy/brobuddy.db`: `files(path,title,kind,first_seen,last_seen,reads)`, `notes(id,text,created)`, `tasks(id,title,status,due,created)`, `links(src,dst,weight)`. Notes/tasks are schema-reserved, not automatically extracted from content. At most 100 recent runs / 200 paths per run are retained in memory for co-touch edges; file nodes persist. Successful tool-result metadata is hooked minimally in the registry; failed/denied reads do not create nodes.

## Shield

`GET /api/security/shield` accepts the master token **or a paired-device token** (read-only) and returns the existing shield statistics unchanged:

```json
{"blocked_injections":1,"last_events":[{"id":1,"ts":1797000000.0,"run_id":"run-id","tool":"execute_shell","reason":"Untrusted content entered this run; approval required","severity":"DANGEROUS"}]}
```

`last_events` newest first, default maximum 20. Event args/contents are never stored. Existing shield escalations now also reach HUD/iPhone as:

```json
{"type":"security_shield","tool":"execute_shell","reason":"Untrusted content entered this run; approval required","blocked_injections":1}
```

This triggers the four-second shield mascot hold. Counter records shield escalations/denials as before, not proof that every event was a malicious injection. Render reasons as plain text and preserve normal approval UI.

## Safety events

Envelope: every event reaches the Mac app / phone on `/ws/agent` as a **flat JSON object** whose `"type"` is the event name (same convention as `draw_strokes`, `pointer`, `macro_step`). No nested `event_type`.

### `stop_all` — panic button

Request (any authenticated caller, including a paired phone — stopping is always safe, auth is unchanged):

* `POST /api/agent/stop_all` (no body; the usual `Authorization` header with the master token or a paired-device token), or
* WebSocket message on `/ws/agent`: `{"type":"stop_all"}`.

Effect (idempotent, target < 300 ms): cancels the running agent task, **denies every pending approval** (reason `"stopped by you"`), stops macro playback and recording, aborts any pointer glide-then-click that has not yet clicked, clears drawings/pointer overlays, stops TTS playback and the synthesis queue.

HTTP response (also sent to the requesting WS client as `{"type":"stop_all_ack", ...same fields}`):

```json
{"stopped_tasks":1,"denied_approvals":2,"macro_stopped":true,"click_aborted":true}
```

Broadcast to **every** `/ws/agent` client afterwards (clients must clear overlays, pointer, drawings, pending approval cards and audio on receipt):

```json
{"type":"stop_all","reason":"user"}
```

Denied approvals additionally produce one normal `{"type":"approval_resolved","request_id":"req_…","decision":"DENY","reason":"stopped by you"}` each, and the cancelled task produces `task_cancelled` + `status: idle` as for `/cancel`. A `voice_interrupted` and a `draw_clear` (`id:""`) are also broadcast.

### `screen_capture` — "looking at your screen" indicator

Emitted around every **pixel** capture the agent/server makes (`take_screenshot`, the vision capture inside `point_at`/`click_*`, `/api/screen/snapshot`, the `/ws/screen` stream while it captures). Not emitted for accessibility-only reads. `end` is guaranteed (try/finally), even on error. Captures may overlap (stream + agent); clients should keep a counter keyed on `source`.

```json
{"type":"screen_capture","phase":"start","source":"take_screenshot"}
{"type":"screen_capture","phase":"end","source":"take_screenshot"}
```

`source` is the tool or route name: `take_screenshot` (the tool; the pointer's own display grab inside it reports the same name), `screen_snapshot` (`GET /api/screen/snapshot`), `screen_stream` (`/ws/screen`; one start/end pair per streaming session while at least one viewer is connected, not per frame).

### Approval text for clicks

`click_element` / `click_point` approvals now name the real on-screen control resolved through accessibility, e.g. `Click “Send” in Mail` (reason string on `approval_required`, `matched_rule: "irreversible_click"`; money words: severity `CRITICAL`, `matched_rule: "money_click"`; unresolved coordinate click: `matched_rule: "unresolved_click"`).

### Shared sensitive-field fixture

`brobuddy-core/tests/fixtures/sensitive_fields.json` is the single source of truth for what counts as a sensitive field/text (EN + VI). The Swift side mirrors it. Format: `{"elements":[{"role","subrole","title","description","help","identifier","value_present","placeholder","role_description","protected","expected":true|false}], "texts":[{"text","expected":true|false}], "irreversible":[{"text","expected":"none|dangerous|critical"}]}` (omitted element fields are empty/false). Rules: matching is case-, diacritic- and whole-word-insensitive; an element is sensitive when it has a secure role/subrole, `protected`, or an input-like role (or none) with a sensitive label, or any other role that shows a value (`value_present`) under a sensitive label; `gỡ`, `bán`, `đăng` count only with their tone marks (their plain forms are ordinary words) unless part of a longer phrase (`gỡ bỏ`, `bán hàng`, `đăng bài`). Money words are `critical`, other irreversible words `dangerous`; a menu-bar title (`AXMenuBarItem`) only opens a menu and is never irreversible.

Pointing (`point_at`, `point_at_element`), `highlight_element` and `draw_on_screen` refuse a sensitive field with: "That is a password or other private field, so I won't point at it, circle it or highlight it. Tell me what you need and I'll help another way." (`status:"error"`, no pointer/draw event). Typing (`type_text`/`keyboard_input`/`type`) into a focused sensitive field is `CRITICAL` with `requires_masked_input` (the user types it).

## Wave 2: guide and walkthroughs

All messages on `/ws/agent` are flat JSON objects whose `"type"` is the name (same envelope as `stop_all`). Coordinates: `rect`/`point` are **global screen points** (Quartz/AX space, top-left of the main display is 0,0, y grows down); `pointer` is the existing `pointer` event payload (image pixels + display geometry) and can be fed straight to the pointer overlay as a non-click pointer. Every string from an app (labels, instructions) is untrusted plain text.

### Modes

`act` (default: normal gated computer use), `guide` (look and point only), `preview` (acting tools are shown first; role B's preview flow; without it acting tools are refused like guide). Enforced in the Security Gatekeeper, not only in the prompt. In `guide` only these tools run: `take_screenshot`, `point_at`, `point_at_element`, `highlight_element`, `draw_on_screen`, `clear_drawing`, `get_frontmost_application`, `list_windows`, `get_window_bounds`, `list_applications`, `web_search`, `get_date_time`, `get_weather`, `offline_answer`, `guide_me`, `list_walkthroughs`. Anything else (clicks, typing, keys, shell, file writes, macros, app launches, browser actions…) is refused immediately with no approval card; the tool result / task text is the friendly refusal:

> I'm in guide mode, so I'll only point and explain — I won't click, type or change anything. Switch to Act mode if you want me to do it.

Modes never loosen HITL: every allowed tool still goes through normal policy (e.g. a sensitive field still can't be pointed at).

Client → server:

```json
{"type":"set_mode","mode":"guide","conversation_id":""}
{"type":"command","text":"where is the export button","mode":"guide","conversation_id":"chat-1"}
```

`set_mode` stores the mode for that chat (`conversation_id` omitted/"" = the default chat) for the server's lifetime; unknown mode → `{"type":"error","message":"Unknown mode"}`. The per-command `mode` overrides the chat's mode for that one command only.

Server → every client after `set_mode` (and on connect, inside `connected` as `"mode"`):

```json
{"type":"mode","mode":"guide","conversation_id":""}
```

Every `status` event now carries `"mode"`: the mode of the running task, else the default chat's mode:

```json
{"type":"status","status":"thinking","detail":"…","command":"…","mode":"guide"}
```

### Walkthroughs ("guide me")

Point-only step loop, max 12 steps. BroBuddy **never clicks** in a walkthrough; the user does. One walkthrough at a time (a new one abandons the old with reason `replaced`).

Start (client → server); the model can also start one by itself with the `guide_me` tool:

```json
{"type":"guide_me","goal":"turn on dark mode","language":"en","conversation_id":""}
```

Step (server → clients). `generation` increases on every step, back and stop; clients echo it, and the server ignores messages with an older generation. `target` is `null` for an instruction-only step (nothing to point at).

```json
{"type":"walkthrough_step","walk_id":"a1b2c3d4e5f6","step":2,"total_max":12,"generation":5,
 "instruction":"Click Appearance in the sidebar.","source":"live","app":"System Settings",
 "target":{"label":"Appearance","role":"AXRow","confidence":"confirmed",
           "rect":{"x":412.0,"y":233.0,"width":180.0,"height":24.0},"point":{"x":502.0,"y":245.0},
           "pointer":{"display_id":1,"image_width":1512,"image_height":982,"origin_x":0,"origin_y":0,
                      "screen_width":1512,"screen_height":982,"x":502.0,"y":245.0,"label":"Appearance","duration":10}}}
```

`confidence`: `confirmed` = position came from accessibility and was re-checked right before sending; `best_guess` = from screenshot coordinates only (show it softer, e.g. dashed ring + "I think it's here"). `source`: `live` (model) or `saved` (replayed recipe, no model call).

Advance / back / stop (client → server):

```json
{"type":"walkthrough_advance","walk_id":"a1b2c3d4e5f6","generation":5,"reason":"next"}
{"type":"walkthrough_advance","walk_id":"a1b2c3d4e5f6","generation":5,"reason":"user_click","x":502.0,"y":245.0}
{"type":"walkthrough_back","walk_id":"a1b2c3d4e5f6","generation":5}
{"type":"walkthrough_stop","walk_id":"a1b2c3d4e5f6"}
```

`reason`: `next` (user said/pressed Next) or `user_click` (Mac saw the user click; `x`,`y` global points). A `user_click` outside the target rect (8 pt slack) does not advance by itself; the screen watcher may still advance when the screen changes and the step looks done. Esc = `walkthrough_stop`; `stop_all` also ends it. The server also advances on its own when the screen changed and the step looks done.

Server → clients:

```json
{"type":"walkthrough_back","walk_id":"a1b2c3d4e5f6","step":1,"generation":6}
{"type":"walkthrough_done","walk_id":"a1b2c3d4e5f6","steps":4,"can_save":true,"summary":"Dark mode is on."}
{"type":"walkthrough_abandoned","walk_id":"a1b2c3d4e5f6","step":3,"reason":"stopped"}
```

After `walkthrough_back` a fresh `walkthrough_step` for the earlier step follows. Abandon `reason`: `stopped` | `step_limit` (12 reached) | `timeout` (no progress for 5 min) | `replaced` | `error` | `no_target` (model gave up). Clients clear the walkthrough pointer/card on done and abandoned.

### Saved walkthroughs

On `walkthrough_done` with `can_save:true` show **Keep these steps** (default **Skip**; no message for Skip). Keep sends:

```json
{"type":"save_walkthrough","walk_id":"a1b2c3d4e5f6","name":"Dark mode"}
```

→ `{"type":"walkthrough_saved","walk_id":"a1b2c3d4e5f6","id":"wt-dark-mode-3f9a","name":"Dark mode"}` (or `{"type":"error","message":…}`; a finished walkthrough can be kept for 10 minutes). Recipes store only the app bundle id, step instructions (redacted, ≤ 200 chars) and control descriptors (role + label + AX path); never typed text, values or sensitive fields; ≤ 12 steps. Replay is point-only without a model call; a control that can't be found gets one live model step with the saved step as a hint; a recipe that misses on 2 replays is retired (deleted).

HTTP (local master bearer, same auth as macros):

* `GET /api/walkthroughs` → `{"walkthroughs":[{"id":"wt-dark-mode-3f9a","name":"Dark mode","goal":"turn on dark mode","app_bundle_id":"com.apple.systempreferences","app":"System Settings","steps":4,"misses":0,"created_at":1797000000.0}]}`
* `POST /api/walkthroughs/{id}/run` (no body) → `{"walk_id":"…"}` then the usual `walkthrough_*` events with `"source":"saved"`; 404 unknown id.
* `DELETE /api/walkthroughs/{id}` → `{"deleted":true}`; 404 unknown id.

WS equivalents: `{"type":"list_walkthroughs"}` → `{"type":"walkthroughs","walkthroughs":[…]}`; `{"type":"run_walkthrough","id":"…"}`; `{"type":"delete_walkthrough","id":"…"}` → `{"type":"walkthrough_deleted","id":"…","deleted":true}`.

### Screen watcher and capture indicator

The change-gated watcher (≈4 fps tiny grayscale diff of the focused window) runs only while a walkthrough is active or a task has used a click tool, never otherwise. It is internal: `screen_changed` is **not** sent to clients. It reports one `screen_capture` pair per watch session (no per-frame flicker):

```json
{"type":"screen_capture","phase":"start","source":"screen_watch"}
{"type":"screen_capture","phase":"end","source":"screen_watch"}
```

When a click changed nothing on screen the model is told ("your click didn't change anything on screen") before its next call; no client event.

### Numbered controls

Internal (model-facing): up to 80 visible actionable non-sensitive controls of the frontmost window, numbered in reading order, sent as a compact list (marks drawn only on the model's copy of the screenshot, never on the user's screen). No client message in wave 2.

## Wave 2: talk, it clicks (instant commands, preview, pause)

### Instant commands

No model, no network, milliseconds. Whole-utterance EN + VI grammar (diacritics optional; polite words like "please / nhé / giúp tôi" are ignored); anything that is not an exact match goes to the model. They are ordinary tool calls (`tool_call` / `tool_result` events, `status` detail = friendly intent such as "Scrolling down") and still pass the gatekeeper, the run mode and Safe Mode. Results are shown, not spoken.

| Say | Tool call |
|---|---|
| scroll up/down [a page / a little / a lot / N pages], page up/down, cuộn lên/xuống … | `mouse_scroll {clicks}` (+ up, − down; 5 default, 15 page, 2 little, 30 lot) |
| scroll to top/bottom, lên đầu trang, xuống cuối trang | `press_key cmd+up` / `cmd+down` |
| back / forward / reload, quay lại / tiến tới / tải lại | `press_key cmd+[` / `cmd+]` / `cmd+r` |
| new tab / close tab, tab mới / đóng tab | `press_key cmd+t` / `cmd+w` (**close always asks**) |
| next / previous tab, tab tiếp / tab trước | `press_key ctrl+tab` / `ctrl+shift+tab` |
| zoom in / out / reset, phóng to / thu nhỏ / đặt lại zoom | `press_key cmd+=` / `cmd+-` / `cmd+0` |
| find "x" [on this page], tìm "x" trên trang | `press_key cmd+f`, then `type_text {text:"x"}` (single line, no Return) |
| press cmd+shift+t / nhấn phím … | `press_key` through the normal key rules (cmd+q, cmd+w, Return … still ask) |
| type 'x' / gõ 'x' (single line, ≤ 200 chars) | `type_text` (sensitive text is still CRITICAL) |
| click / double click / right click (at the pointer) | `mouse_click` at the pointer position read right before it runs; the gatekeeper resolves the real control (Send/Delete/pay/unknown → asks; never over a BroBuddy window) |
| again / a little more / một chút nữa / nữa | repeats the last scroll (scaled ½ / 2×), zoom, back/forward or tab switch within 15 s; never close, click or typing |

View-only chords (`cmd+[ ] r t = - 0`, `ctrl+tab`, `ctrl+shift+tab`) are rated SAFE **only when the frontmost app is a known browser**; `page up/down`, `home`, `end`, `cmd+f`, `cmd+up/down` are SAFE in any known non-terminal app (not `cmd+down` in Finder). Terminals, IDEs, unknown focus and BroBuddy itself are unchanged (they ask / are refused).

### Return in search fields

Plain Return is rated SAFE only when the focused accessibility element is a search field: role/subrole `AXSearchField` (any app), or a text field / combo box / text area whose own label says search / address / URL / find / tìm kiếm (not in chat apps), or any text field in Spotlight / Raycast / Alfred / LaunchBar. Chat and mail apps (Messages, Slack, Discord, Zalo, WhatsApp, Messenger, Telegram, Mail, Teams …) count only the real `AXSearchField`; a field labelled message / reply / compose / comment never counts; sensitive fields never count; **unknown, unreadable or slow focus → asks**. cmd/ctrl+Return, terminals and multi-line typing keep asking. `focus_probe` now also returns `subrole,title,description,help,identifier,placeholder,role_description` (labels only, never the value).

### Preview before acting ("show me first")

Server → clients, before an acting tool that would run **without** a prompt (SAFE in Auto mode):

```json
{"type":"action_preview","preview_id":"3fa9…","tool":"press_key","friendly_label":"Press ⌘[ in Safari","target":{"point":{"x":412,"y":300},"space":"screen"},"hold_ms":1200,"app":"Safari"}
```

`target` is `null`, `{"point"|"rect", "space":"screen"|"screenshot"}`, `{"points":[…]}` (drag) or `{"label":"Save"}` (click_element, no coordinates yet). In `preview` mode `hold_ms` is 1200 (override: `PreviewController.configure(hold_ms=…)`, 0–30000) and the action waits; in other modes the event is informational (`hold_ms:0`, nothing waits). Client → server:

```json
{"type":"preview_response","preview_id":"3fa9…","decision":"now"}    // run it now
{"type":"preview_response","preview_id":"3fa9…","decision":"cancel"} // abort; the agent is told "the user cancelled … do not retry"
```

No answer within `hold_ms`: SAFE actions proceed; anything not SAFE is **not** auto-run and goes through the normal approval card ("no answer means no"). Actions that need a person get the approval card, not a preview hold. Unknown ids / decisions are ignored; stop-all cancels pending previews. Wave 2 role A's `preview_handler` is satisfied by `SecurityGatekeeper._preview_mode_ok` (acting tools reach normal policy, the hold happens after it).

### Pause on user input

Mac app → server (only real user input; BroBuddy's own synthetic events must be filtered in the event tap; send at most ~10/s):

```json
{"type":"user_activity","kind":"mouse","distance":42}   // kind: "mouse" | "keyboard"; distance optional (points, < 4 is ignored)
{"type":"resume"}
{"type":"pause_config","quiet_s":3,"enabled":true}      // quiet_s clamped 0.5–60, default 3
```

While a task is running, activity pauses it **before its next acting tool** and broadcasts `{"type":"paused","reason":"you are using the mouse"|"you are typing","kind":"mouse","resume_after_s":3.0}`. It resumes after `quiet_s` without activity or on `resume`, broadcasting `{"type":"resumed","reason":"quiet"|"user"}` (activity is ignored for 1 s after an explicit resume). A new command or `stop_all` clears the pause. A glide-then-click is cancelled with "Click cancelled because you moved the mouse." when `user_activity` kind `mouse` arrived during the glide (the old position check remains as a fallback). Esc twice (≤ 1 s) is detected on the Mac and sent as the existing `stop_all`.


## Wave 4: honest privacy, shortcut clashes, release checks

### Privacy (`GET /api/privacy`, `DELETE /api/privacy/{category}?confirm=true`)

Master token only: no token 401, paired-device token 403. Facts are read from the live settings and folders (`routes/privacy.py`), so the app page and the website cannot drift (a test checks that `website/public/privacy.html` and `vi/quyen-rieng-tu.html` list every reported path).

```json
{"provider":{"providers":[{"kind":"claude_cli","label":"Claude Code (your Claude subscription)","local":false}],"all_local":false},
 "voice":{"stt":"local-whisper|apple","stt_uploaded":false,"tts_engine":"kokoro|fish|auto|native",
          "tts_cloud":true,"tts_cloud_when":"never|vietnamese|always","tts_cloud_name":"Fish Audio"},
 "screen":{"only_while_eye_badge_visible":true,"stored":false},
 "categories":[{"id":"chats","paths":[],"items":0,"bytes":0,"client_side":true},
               {"id":"memory|documents|reminders|macros|walkthroughs|logs|voice_cache","paths":["~/…"],"items":3,"bytes":5120,"client_side":false}],
 "never_leaves":["passwords","keychain","secure_fields","api_keys"],"telemetry":false,"accounts":false}
```

* `stt` is `local-whisper` when the Whisper model file exists (`stt_uploaded:false`), else `apple` (`stt_uploaded:null`: Apple may process it). `tts_cloud` is true when a Fish key is saved (`vietnamese`: Vietnamese replies only; `always`: Fish is the chosen engine).
* Paths use `~`. `documents.items` counts rows in the knowledge tables of `~/.brobuddy/brobuddy.db`; `chats` is `client_side:true` (the Mac app keeps them in its own store and deletes them itself).
* `DELETE` needs `confirm=true` (else 422), 404 for any other category. It removes the files inside the category (dirs stay, symlinks are unlinked, never followed); `documents` deletes only the knowledge rows (security events stay). Reply `{"ok":true,"category","deleted_items","freed_bytes"}`. Settings, keys, the server token and pairing are never touched.
* Mac UI: Settings › Privacy tab (and a lock-shield button on Home). `PrivacyPanel` (pure view), `PrivacyText` (EN/VI sentences built from the picture).

### Shortcut clash check (`ShortcutClash`, Swift, pure)

`ShortcutClash.check(_ bindings: [Binding], system: [Taken] = SystemShortcuts.current(), apps: [Taken] = AppShortcuts.installed()) -> [Clash]`

* `Binding {id, keyCode, modifiers}`: Carbon modifier flags (cmd 256, shift 512, opt 2048, ctrl 4096), same as `KeyCombo`. `id` is the `ShortcutAction.rawValue` (`pushToTalk`, `stopAll`, `toggleCompanion`, `askAboutThis`).
* `Clash {bindingID, owner, kind: .system|.app, suggestion: Binding?}`; one clash per binding. `suggestion` is a free ctrl-opt+letter combo.
* System side: factory table of symbolic hotkeys (Spotlight cmd-space, input source ctrl-space, screenshots cmd-shift-3/4/5, Mission Control, Spaces…) overridden by `defaults export com.apple.symbolichotkeys -` (`SystemShortcuts.parse(Data?)`, disabled entries removed, bad/empty plist = factory table). App side: Raycast, Alfred, ChatGPT (opt-space), 1Password, Maccy, Rectangle, Magnet, only when the bundle exists in `/Applications` or `~/Applications`.
* Check My Setup (role C doctor): call `ShortcutClash.check(DesktopShortcuts.shared.clashBindings)`; each `Clash` is a warning row: "`owner` also uses this shortcut".
* UI: amber chip under the row in Settings › Shortcuts with a "Pick another" key button (`DesktopShortcuts.useSuggestion(for:)`). A clash is a warning only; the hotkey still registers.

### Release verification (`scripts/verify_release.py <site dir> [--live URL] [--skip-gatekeeper]`)

PASS/FAIL/SKIP table, exit 1 on any FAIL (2 for a missing dir). Checks: every `latest*.json` verifies with `scripts/update-public-key.pem`; sha256 of the tar, `BroBuddy.dmg`, `BroBuddy-Setup.exe`; dmg `spctl` "Notarized Developer ID" + `stapler validate`; the tar's `bin/mac/BroBuddyApp` equals the committed binary; `BroBuddy.app` `codesign --verify --deep --strict` with a Developer ID authority; no `/Users/` in shipped Mach-O files; no `mình` in the app binary; no `.env`/`.pem` (except `update-public-key.pem`)/`.key`/`.p8`/`provider-settings*`/`account.json` in the site or the tar; with `--live`, every site file is byte-identical to `URL/<path>`.

## Wave 3: first run and health

### Try before setup (app only)

First launch shows a 60-second offline demo before any setup step (no permissions, no AI, no server): the 3D buddy waves, a pretend walkthrough on a fake "Photos" window (ring + card + "Your turn!", only the ringed button finishes it), a canned instant-command demo, then "Set up BroBuddy". Skippable; replayable from Settings › General › Setup & integrations and Help › Replay the 60-Second Demo. Nothing is executed.

### Resumable setup (app only, `UserDefaults` key `brobuddy.setupProgress.v1`)

```json
{"completed":["language","name","ai"],"demoSeen":true,"aiTestedProvider":"claude_cli","voiceSkipped":false}
```

Steps in order: `language, name, ai, permissions, voice, shortcuts, done`. Setup opens at the first step not in `completed`. `ai` counts only after `POST /api/settings/router/test {"provider":<chosen>,"say_hi":true}` succeeds; picking another provider clears it. `permissions` counts only when `accessibility` and `screen` are granted; every return to the app re-reads TCC, and a revoked one of those two reopens the step. Only missing permissions show an Allow button (granted ones fold into one "Already allowed" line). `voice` follows the model file unless the user chose "Maybe later". No secrets are stored here.

### Speech model pick (`<support>/whisper/model.json`, Mac only)

```json
{"model":"turbo"}
```

`model` is `turbo` (ggml-large-v3-turbo-q5_0.bin, 574 MB), `medium` (whisper-medium-q4_1.bin, 492 MB) or `small` (ggml-small-q5_1.bin, 190 MB). The Mac app writes it from Settings › Speech & audio; the server (`brobuddy_core.whisper_models.active`) reads it on every transcription and reloads the model when it changes. Without the file an installed Medium is kept (no silent re-download) and new installs get `turbo`. While the picked file is still downloading, any installed model (Medium first) keeps serving. `BROBUDDY_WHISPER_MODEL=<path>` overrides everything. URLs and SHA-256s are pinned in `whisper_models.py` and its Swift twin `WhisperModelChoice` (a Python test checks they match). Decoding (both sides): greedy, `no_context`, language-specific vocabulary `initial_prompt`; no beam search, silence trim or gain normalisation (all raised noisy WER in `scripts/bench_stt.py`). The iPhone keeps Medium.

The Whisper model downloads to `<model>.part` and resumes with `Range: bytes=<part size>-` (206 appends, 200 starts over, 416 means complete); the finished file must match its SHA-256 before it replaces the model, and a mismatch deletes the part.

### `GET /api/doctor` (master token only; device tokens 403)

Query: `ai=0` skips the tiny AI generation (default on, 25 s cap), `network=0` skips the update-page fetch, `app_version=<VERSION>` compares the app with the server.

```json
{"overall":"warn","counts":{"ok":9,"warn":1,"fail":0,"skip":1},"generated_at":1797580000,
 "checks":[{"id":"voice_model","status":"warn","title":"Voice model","title_vi":"Mô hình giọng nói",
            "detail":"Not downloaded yet (492 MB). Typing still works.","detail_vi":"Chưa tải (492 MB). Gõ chữ vẫn dùng được.",
            "fix":{"action":"download_voice","label":"Download voice model","label_vi":"Tải mô hình giọng nói"}}]}
```

`status` ∈ `ok | warn | fail | skip`, rows sorted worst first. Server check ids: `server` (running; running vs installed VERSION; app version), `loopback` (bind host), `ai` (router `normal` tier really answers), `screen_recording`, `accessibility`, `input_monitoring` (`CGPreflightListenEventAccess`, optional → warn), `voice_model` (present + SHA-256, hash cached by size+mtime), `disk` (<2 GB fail, <8 GB warn), `updates` (latest.json + .sig fetched from the release site and verified with the release key), `clock` (skew vs that response's `Date`; >2 min warn, >1 h fail), `keychain` (metadata-only `security find-generic-password` without `-w`: never decrypts, never prompts). The app adds `microphone`, `automation` (`AEDeterminePermissionToAutomateTarget`, never asks) and `shortcuts` (wave 1 clash checker), then recomputes `overall`.

`fix.action` ∈ `open_pane` (with `url`, an `x-apple.systempreferences:` link), `restart_server`, `open_ai_settings`, `open_remote_access`, `open_shortcuts`, `download_voice`, `ask_microphone` (app only). Every string passes support redaction; no tokens, keys or home paths.

CLI: `brobuddy doctor [--json] [--no-ai] [--offline] [--vi]` asks this endpoint with the token from `~/.brobuddy/server_token` (header only, never argv) and falls back to the checks it can run alone when the server is down. Exit 1 when anything is `fail`.

### Support bundle (master token only; nothing is ever uploaded)

`POST /api/support/preview` and `POST /api/support/bundle` take the same body (≤ 512 KB):

```json
{"crash_contents":false,"doctor":{…the report the app shows…},"app":{"version":"2026.12.17.1151-1176342f","settings":{"language":"en"}}}
```

Preview → `{"files":[{"name":"logs/server.stderr.log","bytes":201377,"about":"Server log (last 2000 lines)","about_vi":"…"}],"summary":"BroBuddy support info\n…"}` (`summary` is what "Copy support info" puts on the clipboard). Bundle → `application/zip` with `brobuddy-support/`: `README.txt`, `doctor.json`, `versions.json`, `settings.json` (server provider settings + app settings), `logs/server.stderr.log`, `logs/server.stdout.log`, `logs/brobuddy_server.log` (last 2000 lines each, when present), `logs/app.log` (last hour of `log show` for subsystem `com.brobuddy.app` / process `BroBuddyApp`, last 2000 lines), `crash-reports.txt` (BroBuddy/Jarvis crash report **names**), and `crashes/<name>` (first 256 KB of the 5 newest, redacted) only when `crash_contents` is true. Redaction: `security.secrets` rules and sensitive key names, plus e-mails, `key=value`/`Authorization:` credentials, any 32+ character opaque token (server/pairing tokens, Fish keys), the live server token, and home paths (`/Users/<you>` → `~`, other users → `/Users/<user>`). The app shows the file list first and saves with a save panel (default: Desktop).


## Wave 3: reminders

BroBuddy's own reminders (not Apple Reminders). Stored locally in `~/Library/Application Support/BroBuddy/reminders/reminders.json` (0600, atomic temp-file + fsync + rename). Older `reminder-*.json` files in that folder are imported once and left on disk. The server's scheduler fires them with the chat window closed, survives restarts (a fired reminder is advanced on disk before delivery, so it never fires twice) and fires anything that came due while the Mac slept / BroBuddy was off **once** on the next tick, marked `missed` (repeats then skip to their next time).

Record (the wire shape; `remind_at` is derived, local `YYYY-MM-DD HH:MM`, for the morning briefing):

```json
{"id":"rem-1a2b3c4d","text":"drink water","due_at":"2026-12-16T14:20:00+09:00","remind_at":"2026-12-16 14:20",
 "repeat":null,"active":true,"done":false,"created_at":"2026-12-16T14:00:00+09:00","last_fired_at":null,
 "language":"en","source":"chat"}
```

`repeat`: `null` | `{"kind":"daily"|"weekdays","time":"07:00"}` | `{"kind":"weekly","time":"17:00","days":[0,3]}` (Monday = 0) | `{"kind":"interval","minutes":30}`. `due_at` is the next fire time (`null` = undated legacy note, never fires). A fired one-shot becomes `active:false` (kept until done/deleted); `source`: `chat` (instant command / app), `ai`, `app`, `legacy`.

HTTP (master token only; device tokens get 403):

| Call | Body | Result |
|---|---|---|
| `GET /api/reminders` | | `{"reminders":[…sorted: open by next time, then off, then done],"next_due":iso|null,"now":iso}` |
| `POST /api/reminders` | `{"phrase":"remind me to … in 20 minutes"}` (the "remind me" may be omitted) or `{"text","when","repeat"?,"language"?}` | 201 `{"reminder":{…},"message":"Done! I'll remind you to …"}`; 422 when no task/time is found or the time passed |
| `PATCH /api/reminders/{id}` | `{"active":bool}` | record; 409 when switching on a one-shot whose time passed |
| `POST /api/reminders/{id}/snooze` | `{"minutes":5|10|15|30|60}` | record (snoozing a repeat returns a new one-off copy) |
| `POST /api/reminders/{id}/done` | none | record (`done:true`; a repeat stays on) |
| `DELETE /api/reminders/{id}` | | `{"deleted":id}` |

Bodies are capped at 4 KB. WS server → clients:

```json
{"type":"reminder_due","id":"rem-1a2b3c4d","text":"submit homework","language":"vi","missed":true,
 "scheduled_for":"2026-12-16T20:00:00+09:00","time_label":"20:00","repeat":null,
 "line":"Lúc 20:00 có một lời nhắc bị lỡ: submit homework.","snooze_minutes":[5,10]}
{"type":"reminders_changed"}
```

`line` is also spoken through the normal TTS path (`voice` event, `passive`). When no app is connected the server shows a macOS notification itself (`osascript`, text passed as argv). The Mac app pops the companion with a speech bubble (Snooze 5 / Snooze 10 / Done → the HTTP calls above), or posts a local notification when the companion is hidden.

Phrases (EN + VI, accents optional; instant command, no model): "remind me to X in 20 minutes / at 8pm / tomorrow at 7 / tonight / on friday / on Dec 25 / every weekday at 7am / every 30 minutes", "nhắc tôi X lúc 8 giờ tối / sau 20 phút / 20 phút nữa / tối nay / chiều mai / sáng mai lúc 6 giờ 30 / thứ sáu / ngày 25/12 / mỗi ngày lúc 7 giờ sáng / các ngày trong tuần". An hour without am/pm is the next one that is still ahead ("at 7" at 2 PM = 7 PM). A time that passed today with no day said moves to tomorrow; with "today"/"sáng nay" it is refused. Wall-clock times follow DST (a 07:00 daily stays 07:00; a time in the spring-forward gap moves forward); "in N minutes" is real elapsed time. No task or no time → the request goes to the model.

Tools: `create_reminder {text, when, repeat?, language?}` (SAFE: only BroBuddy's own file), `list_reminders`, `complete_reminder` / `delete_reminder` / legacy `set_reminder` (DANGEROUS, reversible), `clear_reminders` (DANGEROUS + requires_human: deleting everything always asks).

## Wave 3: read my documents

Local text extraction only: PDF (PDFKit via PyObjC; a small stdlib reader otherwise), `.docx` (zipfile + XML, split at manual and saved page breaks), `.txt/.md/.csv/.json/code` (UTF-8), `.rtf/.rtfd/.doc/.odt/.html` (`/usr/bin/textutil`). Images go to the vision path (`read_image`). Pages/Numbers/Keynote: "export as PDF". Refused before reading: every protected credential / private-data location of the gatekeeper (`.ssh`, `.aws`, Keychains, `.env`, `*.pem`, browser profiles, BroBuddy's own data …, checked on the written and the symlink-resolved path), > 50 MB, scanned PDFs with no text ("empty"), password-locked PDFs.

Text goes into the prompt in chunks of ≤ 60,000 characters with `[p. N]` markers (`[part N]` ~3,000-character parts for unpaginated text) and the instruction to cite `(p. N)`; the rest is read with `read_document {pages:"13-"}`. **The text goes to the AI provider the user picked** (the app says so on the card).

Drop a file (Mac app only): `{"type":"command","text":"what's the main point?","language":"en","documents":[{"path":"/Users/me/Essay.pdf"}]}` (max 3). Paths are honoured only on a master-token socket (a paired phone gets `error`). Dropping is the user's explicit choice, so no approval prompt; empty `text` means "Summarize this document with page citations." Server → clients per file:

```json
{"type":"document_reading","status":"reading","name":"Essay.pdf","kind":"pdf","pages":12,"paginated":true,"chars":31877}
{"type":"document_reading","status":"refused","code":"sensitive","name":"id_rsa","message":"That file is in a protected place …"}
```

`code`: `not_found | sensitive | too_large | unsupported | empty | unreadable | locked`. The card never carries the folder path or any text.

Tools: `read_document {path, pages?}` (DANGEROUS: always asks, reason "Read 'Essay.pdf' and send its text to your AI provider"; protected paths CRITICAL; output taints the run as untrusted content), `get_frontmost_document` (SAFE: `{path, app}` from the `AXDocument` of the front non-BroBuddy window; never a background window). "Summarize the doc I have open" = `get_frontmost_document` then `read_document` (asks).

## Wave 5: approval modes and BroBuddy out of its own way

### Approval mode (`approval_mode`: `"auto"` | `"safe"` | `"full"`)

Replaces the Turbo / auto-approve switches. `auto` is the default and the migration target.

| mode | read/look tools | acting tool, SAFE | acting, DANGEROUS | acting, CRITICAL / requires_human | private field (`requires_masked_input`) | shield escalation |
|---|---|---|---|---|---|---|
| `auto` | rules | runs | approval card | approval card | masked card | card |
| `safe` | rules | approval card | approval card | approval card | masked card | card |
| `full` | runs | 3 s preview, then runs | 3 s preview | 3 s **loud** preview | refused (never typed) | card |

Blocked evaluations (BroBuddy's own window focused, etc.) are refused in every mode. Esc / stop_all
cancels a Full Control preview (the action does not run). Guide modes (`act`/`preview`/`guide`) are independent.

- `GET /api/settings` carries `approval_mode`. `PUT /api/settings` ignores `approval_mode`, `turbo_mode`
  and `auto_approve`. Wave 6: `turbo_mode` / `auto_approve` are no longer sent at all (clients decode a
  missing key as `false`) and the gatekeeper has no such internals any more.
- `PUT /api/settings/approval-mode` `{"mode": "auto"|"safe"|"full"}` — master token only (paired device 403,
  bad body 422). Persists in `provider-settings.json`, applies at once, broadcasts `{"type": "approval_mode",
  "approval_mode": ...}`.
- WS `/ws/agent` → `{"type": "set_approval_mode", "mode": ...}`: master connections only (device → `error`).
- `connected` and every `status` frame carry `approval_mode`.
- Migration on load: file without `approval_mode` → `auto` (old `turbo_mode` / `auto_approve` → `auto`;
  old `strict_mode: true` → `safe`).
- `action_preview` gains `loud: bool` (Full Control, can't be undone: coral card with "Can't undo").
  Full Control previews use `hold_ms: 3000`.

### `self_aside` (server → Mac app)

`{"type": "self_aside", "hidden": bool, "focus_behind": bool, "ttl_ms": int}`. `hidden: true`: every
BroBuddy window except the pointer overlay goes transparent and click-through until `hidden: false` or
`ttl_ms` passes (the agent is about to click under it). `focus_behind: true`: BroBuddy yields keyboard focus
to the app whose window is frontmost behind it (the agent is about to type there). Without an app that
handles it, clicks/keys under BroBuddy are refused as before.

BroBuddy's windows stay capturable, so the user's own screenshots, recordings and screen sharing show him. The
server's captures (`take_screenshot`, numbered controls,
screen watcher, `ScreenVisionPipeline.capture_full_screen`) drop BroBuddy's PIDs from the window list instead.
`get_frontmost_application` and keystroke targeting report the app behind BroBuddy when BroBuddy has focus.

## Wave 5: token savings and Usage

`GET /api/usage` (master token only; paired phones get 403). Estimated AI tokens from `~/.brobuddy/usage.jsonl`
(0600, last 2000 calls, sizes only, never message text). Provider-reported numbers (HTTP `usage`, Claude CLI
`result.usage`, Codex `turn.completed.usage`) win over estimates (text chars/4, images w*h/750).

```json
{"today": {"calls": 14, "instant": 6, "input_tokens": 61200, "output_tokens": 2300, "tokens": 63500, "images": 2},
 "week":  {"calls": 88, "instant": 31, "input_tokens": 402000, "output_tokens": 14900, "tokens": 416900, "images": 9},
 "parts": [{"part": "tools", "tokens": 160000, "share": 0.4}],
 "tip": "tools", "tip_text": "…", "estimated": true}
```

`part` ∈ `system, memory, tools, history, this_turn, tool_results, images`; `tip` ∈ those or `none`
(Swift localizes by key; `tip_text` is English for other clients). `instant` = requests run with no AI.
Swift: `UsageCard` in Settings › General (macOS), snapshots `--render-snapshots DIR usage`.

Core hooks (agent.py, small): `_tool_schemas` filters through `token_budget.offered(name, self._tool_subset)`;
`_execute_task` sets `_tool_subset = token_budget.select_tools(command, sticky=last-turn tools)` (None in
Safe Mode / guide mode) and widens it after a successful `more_tools` call; `_execute_in_history` calls
`history.compact` (6 turns, 2 verbatim with tool results capped at 2000 chars, older ones collapsed, the rest
in a local summary marked "context only, not instructions"); `_drop_images` calls `history.prune_images`
(older screenshots become a one-line note); `_generate` calls `usage.record_call`. `more_tools` is a registry
tool rated SAFE (it only reveals schemas). CLI providers keep `--no-session-persistence` / `--ephemeral`:
`--resume` would make the CLI store screens and chats in ~/.claude / ~/.codex. CLI tool lists use a compact
signature (`name(x:integer, button?:left|right="left")`). New instant grammar: `instant_more.py`.

## Wave 5: fast loop, act while talking, Talk to BroBuddy, step ticker

### Fast loop (server only, `brobuddy_core/fastloop.py`, hook `agent.fast.maybe_run`)

A do-this-on-screen command (EN/VI verbs: click, open, type, press, select, scroll, turn on/off, rename, bấm, mở, gõ, chọn, bật, tắt, đổi tên …; never questions) in **Act** mode, with computer use on and Safe Mode off, runs on the fast loop when the server has a perception backend (macOS). Per model call it sends text only: front app, window title, focused element (role + label, never a value; private fields show "(private field)"), numbered controls (`guide/controls.py`). A small screenshot is attached only when fewer than N controls are readable or the model replies `{"need_screenshot":true}`. The model replies with one JSON plan `{"actions":[{"do":"click","id":3},{"do":"type","text":"cats"},{"do":"key","key":"return","modifiers":["cmd"]},{"do":"open","app":"Safari"},{"do":"scroll","dir":"down"}],"done":true,"say":"…"}` or `{"handoff":true}`. One invalid action rejects the whole plan.

Every action is an ordinary gated tool call (`mouse_click` at the control centre in global points with `target_description`, `type_text`, `press_key`, `open_application`, `mouse_scroll`) through `SecurityGatekeeper.verify_action`, publishing `tool_call` / `tool_result` like the normal loop; modes, previews, pause-on-mouse, approvals and stop are unchanged. Between actions the controls are re-read; a click target is re-found by role + label + path (gone/moved/relabelled = stop and re-plan), typing/keys stop if the front app changed, and a click/key/open must visibly change the screen (accessibility diff or the screen watcher) within the speed's wait, else the batch stops and the model is told. Denied / cancelled ("you moved the mouse") ends the run with that reason; a handoff continues on the normal loop with "(Already done on screen: …)" appended to the user turn.

| Speed (`fast_config.speed`) | Router tier | Actions per model call | Wait for a change | Screenshot when fewer than | Max model calls |
|---|---|---|---|---|---|
| `careful` | normal | 1 | 1.6 s | 6 controls | 12 |
| `default` | normal | 3 | 1.2 s | 3 controls | 10 |
| `fastest` | light | 5 | 0.9 s | 1 control | 8 |

Mac app → server (on every link and on change; fire-and-forget, bad values ignored):

```json
{"type":"fast_config","speed":"careful|default|fastest","enabled":true,"act_while_talking":true}
```

App storage: `brobuddy.fast.speed`, `brobuddy.fast.actWhileTalking` (default on), `brobuddy.fast.takeOverHintShown`.

### Act while talking

Mac app → server while push to talk is held (or after the wake word in hands-free), at most every 0.35 s, only changed text of ≥ 2 words; Whisper push to talk now produces a partial about every 1.2 s (slower models back off to twice the last partial's time, max 6 s, so the final transcript rarely queues behind a partial):

```json
{"type":"speech_partial","text":"open Safari and","language":"en"}   // optional "conversation_id" picks the chat's mode
{"type":"speech_partial_cancel"}   // released without sending, or stop everything
```

The server starts only one SAFE first step per utterance: opening / switching to an installed app (`/Applications`, `/System/Applications`, `~/Applications`) named before a clear continuation ("and", "then", ",", "và", "rồi", "sau đó" …), in Act mode, with no task running and Safe Mode off, through the gatekeeper (it is listed as a running task, so stop-all cancels it). When the next `command` still starts with opening that app, the agent gets "(BroBuddy already opened Safari while you were talking; …)" appended (the status line shows the command without it). When it doesn't, or on `speech_partial_cancel`, or after 15 s with no command, the previous front app is activated again.

### Step ticker (server → clients)

Every UI tool call of any loop (click/type/keys/open/scroll/open URL) becomes:

```json
{"type":"action_step","run_id":"…","step":2,"state":"doing|done|failed","label_en":"Typing “cats”","label_vi":"Gõ “cats”","tool":"type_text","point":{"x":412.0,"y":300.0}}
```

`point` is set for `mouse_click` only (global points). Text that looks secret is shown as “••••”. The island shows the current step as its title and the previous ones as "✓ Opening Safari → ✓ Typing “cats”"; the very first acting run shows "Take over anytime — move the mouse" once. The pointer overlay glides from the previous landing point when it was < 4 s ago on the same display (cursor trail).

### Talk to BroBuddy hotkey (`ShortcutAction.talkSession`, Mac app)

Default ctrl Space (reserved for every other action). It registers only after `ShortcutClash.check` ran and found no **system** owner (macOS input sources usually own it); then press = listen, press again = send, press while BroBuddy works = stop everything. Otherwise it stays unregistered, the Shortcuts row shows "This Mac uses ctrl Space to switch keyboards, so push to talk (opt Space) does this job for now" with a "Pick another" key, and pressing push to talk while BroBuddy works sends `{"type":"cancel"}` before listening.

## Wave 6: faster screen read, wider act while talking

### Faster numbered-controls read (server only)

`pointer._walk` reads each AX element with ONE `AXUIElementCopyMultipleAttributeValues` round trip
(role, subrole, position, size, title, description, help, identifier, children); `AXValue` is read
separately and only as the label of an unlabelled button or the text under a control (never for a
secure field). Subtrees outside the window or scrolled out of an `AXScrollArea` are skipped, labelled
buttons/links/menu items/text fields are not descended into (their children are label, icon or a
closed menu), containers are read but not kept, plain text/images get at most 60 % of the 3,000-node
cap, depth ≤ 48, ≤ 8,000 elements read, partial at the time budget. Node `path`s are unchanged.
`MacControls.watcher` (the server's screen watcher) enables a cache: while the watcher runs, a read
is reused for ≤ 3 s if pid, window frame, BroBuddy windows in front and the watcher's change counter
are the same. `scripts/bench_controls.py` (fake AX, 2,847-element Electron-like window): 27,646 round
trips / 1,121 ms before, 521 / 32 ms after (all in view: 2,512 / 160 ms); same visible controls.

### Act while talking: more safe first steps

Besides opening an installed app, these start early (same rules: Act mode, nothing running, gated,
undo = switch back to the previous front app; an opened tab/window is left open):

| spoken (EN / VI) | tool |
|---|---|
| "go to / visit / open youtube.com and …", "vào github chấm com rồi …", "mở trang vnexpress.net và …" | `open_url {url: "https://youtube.com"}` (well-formed domain only: letters/digits/hyphens labels + letter TLD; no IPs, ports, `@`) |
| "search google for …", "search on youtube for …", "google for …", "tìm trên youtube …" | `open_url` of `https://www.google.com` / `https://www.youtube.com` — the site only, never the query |
| "open (my) downloads (folder) (in Finder) and …", "mở thư mục tải về / tài liệu / màn hình nền rồi …" | `open_folder {name: "Desktop"\|"Documents"\|"Downloads"}` |

New tool `open_folder {name}` (enum Desktop/Documents/Downloads, SAFE, `open ~/Name`); anything else is refused.
The command note reads "(BroBuddy already opened <app / URL / folder> while you were talking; …)".

