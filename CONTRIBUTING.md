# Contributing to BroBuddy

Thanks for helping. BroBuddy is a small, friendly project by a student; every fix, idea and
typo report counts. By contributing you agree your work is released under the
[MIT License](LICENSE). Please follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Ground rules

- **Local only on the desktop.** The Mac and Windows app and the local server never need an
  account, a payment or a BroBuddy cloud. Please do not add sign-in, telemetry, ads or paid
  features to them.
- **People stay in charge.** Do not weaken the approval gate (`SecurityGatekeeper`). Any change
  that lets an action run without the user's yes needs a very good reason and a test.
- **No secrets in the repo.** Never commit API keys, tokens, signing keys, certificates or
  personal data. The CI runs a secret scanner (`.gitleaks.toml`).
- **Small pull requests** are easier to review than big ones. One idea per PR.

## Report a bug or ask for a feature

Open an issue at https://github.com/huy100408/brobuddy/issues. Say what you did, what you
expected, what happened, your OS version and BroBuddy version. Do **not** paste passwords, API
keys or screenshots with private information. For security problems, read
[SECURITY.md](SECURITY.md) instead.

## Set up

macOS (Apple silicon, macOS 13.3 or later), Xcode with Swift 6 tooling, Python 3.12, Node 20+.

```bash
git clone https://github.com/huy100408/brobuddy.git
cd brobuddy

# Python: core agent + local server
python3.12 -m venv .venv312
.venv312/bin/pip install -e "brobuddy-core[dev]" -e "brobuddy-server[dev]"

# Swift app (iPhone, iPad and Mac share one package)
cd brobuddy-ios && ./scripts/fetch_whisper.sh && swift build && cd ..

# Website
cd website && npm ci && npm run build && cd ..
```

## Run the checks

```bash
R=$PWD
# Python tests
env -u PYTHONPATH PYTHONPATH=$R/brobuddy-core/src:$R/brobuddy-server/src \
  .venv312/bin/python -m pytest -q brobuddy-core/tests brobuddy-server/tests -p no:cacheprovider

# Swift tests
(cd brobuddy-ios && swift test)

# Website build (the Python website test reads website/dist)
(cd website && npm ci && npm run build)
env -u PYTHONPATH PYTHONPATH=$R/brobuddy-core/src:$R/brobuddy-server/src \
  .venv312/bin/python -m pytest -q brobuddy-server/tests/test_website.py -p no:cacheprovider
```

Add or update a test with your change when it is more than a typo. Tests must not touch your
real home folder, Keychain or network; use temporary folders and fakes like the existing tests.

## Style

- Python: type hints, small functions, no new dependency for something the standard library does.
- Swift: SwiftUI, Swift concurrency, no force-unwraps in app code.
- Website: plain HTML/CSS and small scripts. Every English text needs its Vietnamese pair
  (`lang="en"` and `lang="vi"` siblings), and `vi/index.html` is generated from `index.html`.
- Keep user-facing text short and kind. Vietnamese should read naturally, not like a translation.

## Pull request checklist

- [ ] Tests pass locally (see above).
- [ ] No secrets, personal paths or generated build output in the diff.
- [ ] User-facing text is available in English and Vietnamese.
- [ ] Docs updated if behavior changed.
