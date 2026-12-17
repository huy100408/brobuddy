# BroBuddy server authentication

The contract between `brobuddy-server` and its clients (Mac app, paired iPhone app, web HUD).
The desktop software has no user accounts or sign-in: access is a local master token plus revocable
device tokens for phones you pair.
Code: `brobuddy-server/src/brobuddy_server/{config,auth,guard,pairing}.py`,
`routes/{pairing,settings}.py`. Tests: `brobuddy-server/tests/test_auth_hardening.py`,
`brobuddy-ios/Tests/BroBuddyAppTests/AuthContractTests.swift`.

## Master server token

- Created once by the server (or by the Mac app just before it first starts the server) as
  `secrets.token_urlsafe(32)` (43 base64url characters) in `~/.brobuddy/server_token`, mode `0600`.
  A usable `~/.jarvis/server_token` from before the rename is copied over instead.
- Mirrored to the login Keychain when created: service `com.jarvis.companion.auth`,
  account `jarvis_server_token`.
- Never overwritten on restart or update. A saved token that is empty, shorter than 24
  characters, or the old shipped default is replaced once (logged without the value).
- A token passed explicitly (`BROBUDDY_SERVER_TOKEN`, `server_config.toml`, `--token`) that is
  shorter than 24 characters (this includes the old default) stops startup with exit code 2.
- The Mac app reads `~/.brobuddy/server_token`, then `~/.jarvis/server_token`, then the
  Keychain (`KeychainHelper.serverTokenFromFiles`, `ServerConnectionSettings.authToken`).
- The master token is accepted **only from this computer**: a loopback peer with no
  `Forwarded`/`X-Forwarded-*`/`X-Real-IP` header. Other devices use device tokens.

## Transport

| Channel | How to send the token |
|---|---|
| HTTP | `Authorization: Bearer <t>`, or `X-BroBuddy-Token: <t>` (legacy `X-Jarvis-Token`) |
| WebSocket (`/ws/agent`, `/ws/screen`) | the same headers, or `Sec-WebSocket-Protocol: brobuddy.v1, token.<t>`; the server accepts with `brobuddy.v1` and never echoes the token |

Tokens are never accepted from the URL (`?token=` and `?user_token=` are ignored) and never
logged.

Failures: HTTP `401` (bad/missing token), `403` (master-only endpoint called with a device
token). WebSocket close `4401` (bad token).

## Network gate (every HTTP request and WebSocket upgrade)

Applied by `guard.RequestGuard` before routing and CORS. Rejections: HTTP `403`
`{"detail": ...}`; WebSockets are closed with `1008` before accept.

1. **Peer**: a non-loopback peer (or any proxied request) is refused unless remote access is on.
2. **Host** (anti DNS-rebinding): `localhost`, `127.x.x.x`, `::1` always; this machine's own
   LAN/Tailscale IPv4 addresses, its hostname / `<name>.local`, and `*.ts.net` only while
   remote access is on. Anything else, a missing Host, or odd characters: rejected.
3. **Origin** (when sent): the page's own origin (`scheme://<validated Host>`), or exactly
   `http://127.0.0.1:<port>`, `http://localhost:<port>`, or an origin listed in
   `server.cors_origins`. `null` and everything else: rejected.

CORS uses the same exact list (`allow_credentials=True` only with it). No wildcard.

## Bind address and remote access

- Default bind `127.0.0.1`. Old launchers that pass `--host 0.0.0.0` are overridden while
  remote access is off.
- Remote access is a persisted setting (`remote_access_enabled`, default `false`) in
  `~/Library/Application Support/BroBuddy/server/provider-settings.json`. When on, the
  server binds `0.0.0.0` at its next start; turning it off blocks other devices immediately.

`GET /api/settings/remote-access` and `PUT /api/settings/remote-access` (master token only):

```json
// PUT body
{"enabled": true}
// response (both)
{"enabled": true, "requires_restart": true, "addresses": ["192.168.1.20", "100.101.102.103"]}
```

`requires_restart` is true when the running bind does not match the setting.
`PUT` with anything but exactly `{"enabled": <bool>}` returns `422`.

## Pairing (iPhone)

- Codes: 6 digits, created when the owner asks for one, valid 10 minutes, single use.
- Brute force: per IP, 5 wrong codes in 10 minutes lock that IP out for 10 minutes (`429`);
  10 wrong codes in total cancel the current code. At most 10 guesses per shown code.
- A redeemed code returns a device token (`token_urlsafe(32)`, stored only as SHA-256 in
  `~/.brobuddy/pairing.json`, mode `0600`), valid 30 days, revocable.
- QR URI: `jarvis://pair?host=<LAN or Tailscale IP>&port=<port>&code=<6 digits>`. The iPhone
  accepts only private/local hosts (RFC 1918, `100.64.0.0/10`, loopback, `*.local`, `*.ts.net`)
  unless the user confirms (`PairingURI.parse(_:allowUntrustedHost:)`).

| Endpoint | Auth | Request | Response |
|---|---|---|---|
| `POST /api/pairing/redeem` | none | `{"code": "123456", "device_name": "iPhone"}` | `{"token", "expires_at", "message"}`; `401` wrong/expired/used; `429` locked out |
| `GET /api/pairing/code` | master | | `{"code", "expires_at", "pairing_uri", "remote_access_enabled"}` |
| `POST /api/pairing/rotate` | master | | same as `/code` (old code dies) |
| `GET /api/pairing/connection-info` | master | | `{"host_ips", "port", "use_tls": false, "pairing_uri", "remote_access_enabled"}` |
| `GET /api/pairing/devices` | master | | `{"devices": [{"id", "device_name", "created_at", "expires_at"}]}` |
| `DELETE /api/pairing/devices/{id}` | master | | `{"status": "revoked", "id"}`; `404` unknown id |

Every other authenticated endpoint accepts either the master token (this computer) or a
device token, except these master-only ones: `/api/settings/remote-access`,
`/api/settings/discord` (owner ids; the bot token is never returned), `/api/pairing/*` admin
routes, and other administration. A device token may read `GET /api/security/shield` and
`GET /api/knowledge/graph` (the phone gets file basenames and opaque ids, never absolute paths). HITL approvals and route auth are unchanged.

## Provider key reuse (`/api/settings/test`, `/api/settings/models`)

With no `api_key` in the request, the saved Keychain provider key is used only when the
draft `base_url` has the same scheme, host and port as the saved provider. Otherwise `422`
"Enter the API key for this provider URL to test it."

## Discord bot

Only Discord user ids in `owner_user_ids` of `~/.brobuddy/discord.json` can run tasks (text
channel, `/call`, voice). Everyone else gets one polite refusal; their voice audio is dropped
before transcription. With no owners configured the bot takes no commands. Voice from an
unidentified speaker is attributed only when exactly one person is in the channel.

```json
{"guild_id": 123, "text_channel_id": 456, "voice_channel_id": 789, "owner_user_ids": ["111111111111111111"]}
```

The owner list can be changed from the app with `GET`/`PUT /api/settings/discord` (master
token only, see `SETTINGS_CONTRACT.md`); the running bot picks it up immediately and the file
is rewritten atomically with mode `0600`, keeping its other keys.

## Web HUD

- The launcher opens `http://127.0.0.1:<port>/hud#token=<t>`; the fragment never reaches a server
  and is removed at once. The token is kept in `sessionStorage` (an old `localStorage` copy is
  moved and deleted) and sent as a header or WebSocket subprotocol.
- CSP: `script-src 'self'` plus SHA-256 hashes of the page's own inline script (no
  `'unsafe-inline'` for scripts), `connect-src 'self' ws://<host> wss://<host>`,
  `object-src 'none'`, `base-uri 'none'`, `frame-ancestors 'none'`.
