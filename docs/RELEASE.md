# Releasing BroBuddy

Build (3.12 venv, clean git tree, Mac HUD already built and stripped):

    .venv312/bin/python scripts/build_release.py <site-dir>          # --allow-dirty to override

The build refuses a dirty tree (it packages the working tree) and records the full commit in
`COMMIT` (inside each package), `manifests/<version>.json` and every `latest*.json`.

## Signed updates

- `latest.json`, `latest-windows.json`, `latest-mac.json` each get a detached `<name>.sig`:
  RSA-3072, PKCS#1 v1.5, SHA-256 over the exact file bytes.
- Private key: `$BROBUDDY_UPDATE_SIGNING_KEY`, a file
  (mode 0600, outside the repo; the build refuses a key inside the repo or readable by others, a
  missing key, or one that does not match `scripts/update-public-key.pem`). Back it up: losing it
  means shipping a new public key through a new installer, because old installs trust only the
  embedded key.
- Public key: `scripts/update-public-key.pem`, embedded verbatim in `install.sh`, `scripts/brobuddy`,
  `install.ps1`, `scripts/jarvis.ps1` (tests check all four).
- Clients download manifest + `.sig`, verify, and only then read `file` / `sha256`; the artifact
  hash from the signed manifest is checked next. Unsigned or badly signed releases are refused.
- Downgrades are refused by comparing the `YYYY.MM.DD.HHMM` part of the version. Override:
  `brobuddy update --allow-downgrade` (Mac, Windows), `curl ... | bash -s -- --allow-downgrade` (install.sh),
  `BROBUDDY_ALLOW_DOWNGRADE=1` for `install.ps1`.
- Old installs ignore the `.sig` and the new `commit` field; `latest*.json` keeps its old fields.
  They only gain verification after updating once (that first hop is still hash-only).
- Verify by hand: `/usr/bin/openssl dgst -sha256 -verify scripts/update-public-key.pem -signature latest.json.sig latest.json`

## Dependencies

Each package carries `requirements.lock` (hashes, built with `uv pip compile --generate-hashes`
for macOS arm64 / Windows x64, or pip download + sha256 when uv is missing). Installers use
`pip install --require-hashes -r requirements.lock`; a package without a lock installs as before
with a warning. The dmg's offline wheels are downloaded at the locked versions, but Developer ID
re-signing changes wheel bytes, so that path installs from `wheels/` without hash checking (the
dmg itself is notarized).

## Rollback

`brobuddy install-package` keeps the previous install in `~/Documents/BroBuddy.previous` with its
own Python environment (APFS clone, no extra space). `brobuddy rollback` swaps the two folders
(run it again to go forward). If pip or the import check fails during an install, the previous
install is restored automatically. Windows: same layout in `%LOCALAPPDATA%\Jarvis.previous`,
`brobuddy rollback`; failed installs restore automatically.

## Tests

    R=$PWD; env -u PYTHONPATH PYTHONPATH=$R/brobuddy-core/src:$R/brobuddy-server/src \
      .venv312/bin/python -m pytest -q scripts/tests -p no:cacheprovider

`scripts/tests/test_install_flow.py` runs install-package, rollback and failure-restore against a
fake HOME with stubbed `launchctl`/`pkill`/etc.; nothing outside the temp folder is touched.
