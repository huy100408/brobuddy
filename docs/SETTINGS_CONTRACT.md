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
