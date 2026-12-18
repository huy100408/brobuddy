# Third-party notices

BroBuddy itself is released under the [MIT License](LICENSE) (Copyright (c) 2026 Brian Nguyen
(huy100408)). **The root MIT license covers only BroBuddy's original code and assets.** It does
not relicense anything below: each item keeps its own license (GSAP, for example, is under GSAP's
own "Standard 'no charge' License", not MIT). The terms in `legal/terms.md` cover use of the app and
website only and add no conditions to the MIT grant. BroBuddy uses the open-source software, models and fonts listed below. Each keeps its
own license. This file is a good-faith summary, not legal advice; the license shipped with each
project wins. Versions are the ones pinned or tested when this file was written.

## Not plain MIT: read this

| Item | License | What it means for BroBuddy |
|---|---|---|
| **GSAP** (website animation) | GSAP "Standard 'no charge' License" (Webflow). **Not** MIT and not OSI-approved: the repository's MIT license does not apply to GSAP. | Free for commercial and non-commercial use, but it may not be used in a tool that competes with Webflow's visual animation builder, and its notices must stay. The repo does **not** contain GSAP's source: `gsap` is an npm dependency that `npm ci` downloads, and the built website bundles `gsap` and `ScrollTrigger`. For a purely OSI-licensed website, replace GSAP with another scroll library. https://gsap.com/standard-license |
| **pygame** (optional audio extra) | LGPL-2.1 | Optional (`brobuddy-core[audio]`). Installed from PyPI by the user, not copied into this repo. |
| **espeak-ng** (phonemizer fallback used by Kokoro, only if you install it) | GPL-3.0-or-later | Not bundled and not required. Install it yourself (for example with Homebrew) only if you want it. |
| **MouseInfo, PyMsgBox** (pulled in by `pyautogui`) | GPL-3.0-or-later (MouseInfo; PyMsgBox metadata also says GPLv3+) | Installed from PyPI by the installer as pyautogui dependencies; not copied into this repo and not part of the MIT claim. BroBuddy does not import either directly. |
| **phonemizer** (optional, with espeak-ng; used by some Kokoro setups) | GPL-3.0 | Optional and user-installed only. Not bundled and not required. |
| **BroBuddy startup chime** (`startup.mp3`) | Original work (MIT) | Synthesized from plain sine waves by `tools/make_startup_chime.py`; no samples or third-party audio. |
| **BroBuddy 3D model** (`BroBuddy.glb`) and brand art | Brian's own work | Released under this repo's MIT license unless a file says otherwise. The **BroBuddy name, mascot and logo** belong to Brian: MIT lets you reuse the files, but please do not present a fork as the official BroBuddy. |

## Models, voices and speech engines

| Component | License | Notes |
|---|---|---|
| [VieNeu-TTS v3 Turbo](https://github.com/pnnbao97/VieNeu-TTS) and the `vieneu` Python SDK (3.8.x), by Phạm Nguyễn Ngọc Bảo | Apache-2.0 (code, and the model card for v3 Turbo; PyPI classifier "Apache Software License") | Local Vietnamese voice, including the preset voice "Hải Đăng" (preset voices ship under the SDK's Apache-2.0 license). Installed into its own virtual environment by the installer, **not** copied into the repo. Commercial use is allowed. Its audio codec [MOSS-Audio-Tokenizer-Nano](https://huggingface.co/OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano) (OpenMOSS-Team) is Apache-2.0. Its phonemizer `sea-g2p` is by the same author. The older VieNeu-TTS 0.3B model is deprecated and not used. |
| [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) and the `kokoro` package 0.9.x, by hexgrad | Apache-2.0 (model, voices and code) | Local English voice. Voices used by default: `af_heart`, `af_bella`, `af_nicole`, `am_fenrir`. Kokoro's training data includes datasets under CC BY (Koniwa, CC BY 3.0; SIWIS, CC BY 4.0), credited here as the model card asks. Only some non-English voice packs are marked CC BY on the model page; none of them are used. Downloaded on demand, not in the repo. |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (release b5907 XCFramework) and `pywhispercpp` | MIT | Offline speech recognition. `brobuddy-ios/scripts/fetch_whisper.sh` downloads the XCFramework with a pinned SHA-256; it is not committed. The MIT notice is `licenses/whisper.cpp-LICENSE`; every release package ships `licenses/`, `LICENSE` and this file (`scripts/build_release.py`). |
| OpenAI Whisper model weights: large-v3 turbo q5_0 and small q5_1 ggml files from [ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp) (pinned commit), and the Whisper Medium file shared with [Handy](https://github.com/cjpais/Handy) | MIT; Handy is MIT | Downloaded on demand by the app (the user picks one in Settings), SHA-256 pinned. Not in the repo. |
| Fish Audio (optional cloud voice) | Their service terms | Opt-in, with your own key. Not part of this repository. |

## JavaScript (website and the desktop companion page)

Resolved from `website/package-lock.json`. The desktop companion page
(`brobuddy-ios/scripts/companion3d`) is built with the same `three` and `vite` from
`website/node_modules`.

| Package | Version | License |
|---|---|---|
| [three](https://threejs.org) (with `three/addons`) | 0.187.0 | MIT; notice in `brobuddy-ios/BroBuddyApp/Resources/Companion3D/LICENSE-three.txt` and the `companion3d.js` banner |
| Draco decoder (`draco_decoder.wasm`, `draco_wasm_wrapper.js`, copied from `three/examples/jsm/libs/draco`) | as shipped with three 0.187.0 | Apache-2.0 (Google); `LICENSE-draco.txt` and `NOTICE-draco.txt` sit next to the files |
| [lenis](https://github.com/darkroomengineering/lenis) | 1.3.30 | MIT |
| [gsap](https://gsap.com) (core and ScrollTrigger) | 3.15.1 | GSAP Standard "no charge" License (see above) |
| [vite](https://vitejs.dev) (build tool only) | 8.x | MIT |
| [lightningcss](https://lightningcss.dev) (build tool only, via vite; not shipped) | as locked | MPL-2.0 |

## Fonts (`website/public/assets/fonts`)

| Font | License | Copyright |
|---|---|---|
| Bricolage Grotesque | SIL Open Font License 1.1 (`OFL-BricolageGrotesque.txt`) | Copyright 2022 The Bricolage Grotesque Project Authors (https://github.com/ateliertriay/bricolage) |
| JetBrains Mono | SIL Open Font License 1.1 (`OFL-JetBrainsMono.txt`) | Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono) |

The OFL allows bundling and redistributing the fonts with software as long as the license text
travels with them and the fonts are not sold on their own. Both texts sit next to the font files.

## Python (`brobuddy-core`, `brobuddy-server`, `voice-server`)

Declared in `pyproject.toml` and `requirements*.txt`; licenses read from installed package metadata.

| Package | License |
|---|---|
| pydantic | MIT |
| aiohttp | Apache-2.0 AND MIT |
| Pillow | MIT-CMU (HPND) |
| mss | MIT |
| pyobjc (core, Quartz, Cocoa, ApplicationServices) | MIT |
| pywhispercpp | MIT |
| pyautogui | BSD-3-Clause |
| PyAudio | MIT |
| pygame (optional) | LGPL-2.1 |
| camoufox (optional web extra) | MIT (it downloads a patched Firefox, which is MPL-2.0) |
| composio (optional) | Apache-2.0 |
| FastAPI | MIT |
| Starlette | BSD-3-Clause |
| uvicorn | BSD-3-Clause |
| websockets | BSD-3-Clause |
| python-multipart | Apache-2.0 |
| keyring | MIT |
| httpx | BSD-3-Clause |
| soundfile | BSD-3-Clause (wrapper); its libsndfile is LGPL-2.1-or-later, dynamically loaded, not modified |
| soxr (python-soxr, libsoxr) | LGPL-2.1-or-later (dynamically linked, not modified) |
| certifi | MPL-2.0 |
| orjson | Apache-2.0 OR MIT |
| tqdm | MPL-2.0 AND MIT |
| typing-extensions | PSF-2.0 |
| llvmlite (via numba/librosa) | BSD-2-Clause, plus Apache-2.0 WITH LLVM-exception for LLVM |
| MouseInfo, PyMsgBox (pyautogui dependencies) | GPL-3.0-or-later; see the table above |
| NumPy, ONNX Runtime, SciPy, librosa, scikit-learn, Gradio and the rest of the pinned VieNeu environment (`brobuddy-core/vieneu-requirements.txt`) | BSD, MIT or Apache-2.0; see each package |
| pytest, pytest-asyncio (development only) | MIT |

Python packages are installed from PyPI by the installer. They are not vendored in this repository.

## Swift

`brobuddy-ios/Package.swift` has one dependency: the whisper.cpp XCFramework (MIT, above). The apps
use Apple system frameworks (SwiftUI, AVFoundation, Speech, WebKit and others), which fall under
Apple's SDK license and are not redistributed here.

## AI tools you bring yourself (not bundled)

BroBuddy can talk to **Claude Code** and **Codex CLI** (through their official command-line tools
and your own subscription), **Ollama**, **LM Studio**, and any OpenAI- or Anthropic-compatible
endpoint with your own key. Each is governed by its own license and terms. BroBuddy does not include,
redistribute or proxy them, and is not affiliated with Anthropic, OpenAI, Ollama or LM Studio.

## Open items for the maintainer

- Re-read GSAP's license before you publish, and again if you ever add a visual animation editor.
- The GPL packages above (espeak-ng, phonemizer, MouseInfo, PyMsgBox) are installed or optional on the user's machine, never copied into this repository. Re-check if that ever changes.

## Refresh this list

```bash
(cd website && npm ls --all --omit=dev && grep '"license"' node_modules/{three,lenis,gsap}/package.json)
.venv312/bin/python -m pip list --format=freeze   # then read each package's metadata License
```
