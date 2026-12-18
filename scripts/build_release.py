#!/usr/bin/env python3
"""Build the installable BroBuddy package (no source tree) and the release site.

Run from the repo with the 3.12 venv:  .venv312/bin/python scripts/build_release.py [--allow-dirty] <site-dir>
       (or --website-only <site-dir>; --help prints this text)
The git tree must be clean (the build records the full commit) unless --allow-dirty is given.
Every latest*.json pointer is signed (RSA-3072 + SHA-256, detached latest*.json.sig) with the
private key in $BROBUDDY_UPDATE_SIGNING_KEY (default ~/.appstoreconnect/signing/brobuddy-update.key,
mode 0600, never inside the repo). The build refuses to finish unsigned. The matching public key
is scripts/update-public-key.pem, embedded in install.sh, install.ps1 and the launchers.
Before running: build the Mac HUD (swift build -c release --product BroBuddyApp, copied to
brobuddy-ios/bin/mac, then strip -x and install_name_tool -add_rpath @executable_path/../Frameworks).

Writes into <site-dir>:
  releases/brobuddy-<version>.tar.gz  package, unpacks to Jarvis/ (see PACKAGE_ROOT); with
                                      BROBUDDY_DEVELOPER_ID it carries a signed, notarized
                                      brobuddy-ios/bin/mac/BroBuddy.app the installer keeps as is
  manifests/<version>.json            sha256 of every packaged file (integrity check) + commit
  latest.json (+ .sig)                {version, file, sha256, commit}
  requirements.lock (in each package) hash-locked runtime dependencies (pip --require-hashes)
  install.sh, uninstall.sh            one-line installer and uninstaller
  releases/brobuddy-windows-<version>-win.zip, manifests/<version>-win.json,
  latest-windows.json (+ .sig), latest-mac.json (+ .sig), install.ps1, downloads/Install-BroBuddy.cmd   Windows build
  index.html, assets/                 website (from website/)
  downloads/BroBuddy.ipa              iPhone app, if brobuddy-ios/build/BroBuddy.ipa exists
"""
from __future__ import annotations

import compileall
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import tomllib
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "brobuddy-core/src"))
from brobuddy_core.branding import env  # noqa: E402  BROBUDDY_* with JARVIS_* fallback

# Top folder inside the release archives. It stays "Jarvis" on purpose: an existing
# user's pre-rename `jarvis update` (Mac) unpacks the new release and runs
# `bash <tmp>/pkg/Jarvis/scripts/jarvis install-package <tmp>/pkg/Jarvis`, and the old
# Windows launcher runs `<tmp>\pkg\Jarvis\scripts\jarvis.ps1 install-package ...`.
# Keeping the folder name plus the scripts/jarvis shim (which execs scripts/brobuddy)
# lets every old install update itself; nothing inside the folder depends on its name.
PACKAGE_ROOT = "Jarvis"

if sys.version_info[:2] != (3, 12):
    sys.exit("Build with Python 3.12 (.venv312/bin/python): the package ships 3.12 bytecode.")


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


# ---- update signing ----------------------------------------------------------------------
PUBLIC_KEY = REPO / "scripts/update-public-key.pem"
DEFAULT_SIGNING_KEY = Path.home() / ".appstoreconnect/signing/brobuddy-update.key"
POINTERS = ("latest.json", "latest-windows.json", "latest-mac.json")


def _openssl() -> str:
    return "/usr/bin/openssl" if Path("/usr/bin/openssl").exists() else (shutil.which("openssl") or "openssl")


def signing_key_path() -> Path:
    """The private signing key, checked: exists, mode 0600-ish, outside the repo."""
    key = Path(env("UPDATE_SIGNING_KEY") or DEFAULT_SIGNING_KEY).expanduser().resolve()
    if not key.is_file():
        sys.exit(f"Missing update signing key: {key}\nRefusing to build an unsigned release. "
                 "Set BROBUDDY_UPDATE_SIGNING_KEY to the key's path.")
    if key.is_relative_to(REPO):
        sys.exit(f"The signing key must live outside the repo: {key}")
    if key.stat().st_mode & 0o077:
        sys.exit(f"The signing key must not be readable by others (chmod 600 {key}).")
    return key


def public_pem_of(key: Path) -> str:
    out = subprocess.run([_openssl(), "rsa", "-in", str(key), "-pubout"], capture_output=True, text=True)
    if out.returncode:
        sys.exit("Cannot read the signing key (is it an RSA private key?).")
    return out.stdout.strip()


def sign_file(path: Path, key: Path) -> Path:
    """Write <path>.sig: detached RSA PKCS#1 v1.5 signature over SHA-256 of the file bytes."""
    sig = path.with_name(path.name + ".sig")
    run = subprocess.run([_openssl(), "dgst", "-sha256", "-sign", str(key), "-out", str(sig), str(path)],
                         capture_output=True, text=True)
    if run.returncode:
        sys.exit(f"Signing {path.name} failed: {run.stderr.strip()}")
    return sig


def verify_signature(path: Path, sig: Path, public_pem: Path | None = None) -> bool:
    """True only when <sig> is a valid signature of <path> under <public_pem>."""
    if not sig.is_file():
        return False
    run = subprocess.run([_openssl(), "dgst", "-sha256", "-verify", str(public_pem or PUBLIC_KEY), "-signature", str(sig), str(path)],
                         capture_output=True, text=True)
    return run.returncode == 0


def sign_site(site: Path, key: Path) -> list[str]:
    """Sign every pointer in the site and re-verify with the committed public key."""
    done = []
    for name in POINTERS:
        pointer = site / name
        if not pointer.is_file():
            continue
        sig = sign_file(pointer, key)
        if not verify_signature(pointer, sig):
            sys.exit(f"{name}: the signature does not verify against scripts/update-public-key.pem")
        done.append(name)
    if "latest.json" not in done or "latest-windows.json" not in done:
        sys.exit("Release is missing a signed latest.json or latest-windows.json. Refusing to publish.")
    return done


# ---- clean tree, commit, dependency lock ---------------------------------------------------
def git_commit(allow_dirty: bool) -> str:
    """Full HEAD commit; refuses a dirty tree (the package is copied from the working tree)."""
    git = ["git", "-C", str(REPO)]
    commit = subprocess.run(git + ["rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    dirty = subprocess.run(git + ["status", "--porcelain"], capture_output=True, text=True, check=True).stdout.strip()
    if dirty and not allow_dirty:
        sys.exit("Refusing to build from a dirty git tree (commit or stash first, or pass --allow-dirty):\n"
                 + "\n".join(dirty.splitlines()[:15]))
    return commit + ("-dirty" if dirty else "")


def _wheel_pin(name: str) -> tuple[str, str]:
    dist, version = name.split("-")[:2]
    return dist.replace("_", "-").lower(), version


def build_lock(requirements_txt: Path, out: Path, uv_platform: str, pip_platform: str) -> None:
    """Hash-locked requirements for one platform: uv if installed, else pip download + sha256."""
    uv = shutil.which("uv") or str(Path.home() / ".local/bin/uv")
    if Path(uv).exists():
        run = subprocess.run([uv, "pip", "compile", str(requirements_txt), "--generate-hashes", "--no-header", "-q",
                              "--python-version", "3.12", "--python-platform", uv_platform, "-o", str(out)],
                             capture_output=True, text=True)
        if run.returncode:
            sys.exit(f"uv pip compile failed:\n{run.stderr[-2000:]}")
        return
    with tempfile.TemporaryDirectory() as tmp:
        run = subprocess.run([sys.executable, "-m", "pip", "download", "-q", "--only-binary=:all:", "--platform", pip_platform,
                              "--python-version", "3.12", "--implementation", "cp", "-r", str(requirements_txt), "-d", tmp],
                             capture_output=True, text=True)
        if run.returncode:
            sys.exit(f"pip download failed while building requirements.lock:\n{run.stderr[-2000:]}")
        pins: dict[tuple[str, str], list[str]] = {}
        for whl in sorted(Path(tmp).glob("*.whl")):
            pins.setdefault(_wheel_pin(whl.name), []).append(sha256(whl))
    out.write_text("".join(
        f"{name}=={version} \\\n" + " \\\n".join(f"    --hash=sha256:{h}" for h in hashes) + "\n"
        for (name, version), hashes in sorted(pins.items())))


def copy(rel: str, out: Path) -> None:
    src = REPO / rel
    dst = out / rel
    if src.is_dir():
        shutil.copytree(src, dst, ignore=shutil.ignore_patterns("__pycache__", ".DS_Store", "*.egg-info"))
    else:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)


def compile_without_source(src_dir: Path) -> None:
    """Replace every .py with its 3.12 .pyc beside it (importable without source)."""
    if not compileall.compile_dir(str(src_dir), quiet=1, legacy=True, optimize=0):
        sys.exit(f"Byte-compile failed in {src_dir}")
    for py in src_dir.rglob("*.py"):
        py.unlink()
    for cache in src_dir.rglob("__pycache__"):
        shutil.rmtree(cache)


def requirements(windows: bool = False) -> list[str]:
    reqs: list[str] = []
    for project in ("brobuddy-core", "brobuddy-server"):
        meta = tomllib.loads((REPO / project / "pyproject.toml").read_text())["project"]
        deps = list(meta.get("dependencies", []))
        if project == "brobuddy-core":
            extras = meta.get("optional-dependencies", {})
            deps += extras.get("input", []) + ["pycaw>=20240210"] if windows else extras.get("macos", [])
        reqs += [d for d in deps if not d.replace("_", "-").lower().startswith("brobuddy-")]
    reqs += ["python-multipart>=0.0.9", "keyring>=24.0.0"]
    return sorted(set(reqs))


def build_windows(site: Path, version: str, commit: str) -> str:
    """Windows package: Python code and the launcher. No Mac app."""
    from PIL import Image

    version += "-win"
    for script in ("install.ps1", "uninstall.ps1", "scripts/jarvis.ps1", "scripts/jarvis.cmd", "scripts/brobuddy.cmd",
                   "windows/Install-BroBuddy.cmd", "windows/BroBuddySetup.nsi", "windows/BroBuddyLicense.txt"):
        if not (REPO / script).read_text().isascii():
            sys.exit(f"{script} must stay ASCII: Windows PowerShell 5.1 misreads anything else.")
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / PACKAGE_ROOT
        out.mkdir()
        # The Windows launcher keeps its pre-rename file name (jarvis.ps1): live installs
        # and their `jarvis` command run it by path. brobuddy.cmd is the new command.
        for rel in ("brobuddy-core/src", "brobuddy-server/src", "scripts/jarvis.ps1", "uninstall.ps1"):
            copy(rel, out)
        # A half-written HUD rewrite must not ship. Use the last committed page.
        hud_rel = "brobuddy-server/src/brobuddy_server/static/hud.html"
        if subprocess.run(["git", "-C", str(REPO), "diff", "--quiet", "HEAD", "--", hud_rel]).returncode != 0:
            (out / hud_rel).write_bytes(subprocess.check_output(["git", "-C", str(REPO), "show", f"HEAD:{hud_rel}"]))
        for cmd in ("scripts/jarvis.cmd", "scripts/brobuddy.cmd"):
            (out / cmd).write_bytes(crlf(REPO / cmd))
        compile_without_source(out / "brobuddy-core/src")
        compile_without_source(out / "brobuddy-server/src")
        Image.open(REPO / "brobuddy-ios/Assets/Icons/BroBuddy-256.png").save(
            out / "BroBuddy.ico", sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
        (out / "requirements.txt").write_text("\n".join(requirements(windows=True)) + "\n")
        build_lock(out / "requirements.txt", out / "requirements.lock", "x86_64-pc-windows-msvc", "win_amd64")
        (out / "VERSION").write_text(version + "\n")
        (out / "COMMIT").write_text(commit + "\n")
        files = {p.relative_to(out).as_posix(): sha256(p) for p in sorted(out.rglob("*")) if p.is_file()}
        archive = site / "releases" / f"brobuddy-windows-{version}.zip"
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zf:
            for path in sorted(out.rglob("*")):
                if path.is_file():
                    zf.write(path, PACKAGE_ROOT + "/" + path.relative_to(out).as_posix())
    (site / "manifests" / f"{version}.json").write_text(
        json.dumps({"version": version, "commit": commit, "files": files}, indent=1) + "\n")
    (site / "latest-windows.json").write_text(json.dumps({
        "version": version,
        "file": f"releases/{archive.name}",
        "sha256": sha256(archive),
        "commit": commit,
        **exe_pointer(site),
    }, indent=1) + "\n")
    shutil.copy2(REPO / "install.ps1", site / "install.ps1")
    shutil.copy2(REPO / "uninstall.ps1", site / "uninstall.ps1")
    (site / "downloads").mkdir(exist_ok=True)
    (site / "downloads/Install-BroBuddy.cmd").write_bytes(crlf(REPO / "windows/Install-BroBuddy.cmd"))
    return f"Windows {version}: {archive.stat().st_size // 1024} KB, {len(files)} files"


def exe_pointer(site: Path) -> dict:
    """Build the Windows setup exe with NSIS (brew install makensis) and publish it.

    Without makensis, an exe already in <site>/downloads is kept as is.
    """
    exe = site / "downloads" / "BroBuddy-Setup.exe"
    if shutil.which("makensis"):
        from PIL import Image
        exe.parent.mkdir(exist_ok=True)
        Image.open(REPO / "brobuddy-ios/Assets/Icons/BroBuddy-256.png").save(
            REPO / "windows/BroBuddy.ico", sizes=[(16, 16), (32, 32), (48, 48), (256, 256)])
        subprocess.run(["makensis", "-V2", "BroBuddySetup.nsi"],
                       cwd=REPO / "windows", check=True, capture_output=True, text=True)
        shutil.move(REPO / "windows" / "BroBuddy-Setup.exe", exe)
    if exe.is_file():
        return {"exe_sha256": sha256(exe)}
    return {}


# Mach-O magics: 64/32-bit both byte orders, and fat (universal) binaries.
_MACHO = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce"}
_FAT = {b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


def _is_macho(head: bytes) -> bool:
    if head[:4] in _MACHO:
        return True
    # 0xcafebabe is also a Java class file; a fat Mach-O has a small arch count next.
    return head[:4] in _FAT and len(head) >= 8 and 0 < int.from_bytes(head[4:8], "big") < 20


def _codesign(paths: list[Path], attempts: int = 4) -> None:
    identity = env("DEVELOPER_ID") or ""
    args = ["codesign", "--force", "--timestamp", "--options", "runtime", "--sign", identity]
    if env("SIGNING_KEYCHAIN"):
        args += ["--keychain", env("SIGNING_KEYCHAIN") or ""]
    for i in range(0, len(paths), 40):
        batch = args + [str(p) for p in paths[i:i + 40]]
        for attempt in range(1, attempts + 1):
            result = subprocess.run(batch, capture_output=True, text=True)
            if result.returncode == 0:
                break
            # Apple's timestamp server fails now and then; a retry after a pause fixes it.
            print(f"codesign failed (attempt {attempt}/{attempts}): {result.stderr.strip()[-400:]}", file=sys.stderr)
            if attempt == attempts:
                raise subprocess.CalledProcessError(result.returncode, batch, result.stdout, result.stderr)
            time.sleep(5 * attempt)


def _resign_wheel(whl: Path) -> int:
    """Sign the native libraries inside a wheel and rewrite its RECORD hashes to match."""
    import base64
    import csv
    import io
    import zipfile
    with zipfile.ZipFile(whl) as z:
        infos = z.infolist()
        data = {i.filename: z.read(i.filename) for i in infos}
    native = [n for n, b in data.items() if _is_macho(b[:8])]
    if not native:
        return 0
    with tempfile.TemporaryDirectory() as tmp:
        files = []
        for n in native:
            f = Path(tmp) / n
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(data[n])
            files.append(f)
        _codesign(files)
        for n, f in zip(native, files):
            data[n] = f.read_bytes()
    record = next(n for n in data if n.endswith(".dist-info/RECORD"))
    rows = list(csv.reader(io.StringIO(data[record].decode())))
    for row in rows:
        if row and row[0] in native:
            digest = base64.urlsafe_b64encode(hashlib.sha256(data[row[0]]).digest()).rstrip(b"=").decode()
            row[1], row[2] = f"sha256={digest}", str(len(data[row[0]]))
    out = io.StringIO()
    csv.writer(out, lineterminator="\n").writerows(rows)
    data[record] = out.getvalue().encode()
    tmp_whl = whl.with_suffix(".signing")
    with zipfile.ZipFile(tmp_whl, "w", zipfile.ZIP_DEFLATED) as z:
        for i in infos:
            z.writestr(i, data[i.filename])
    tmp_whl.replace(whl)
    return len(native)


def sign_payload(pkg: Path) -> int:
    """Developer ID-sign every native binary the dmg carries (Apple's notary service
    unpacks the payload and its wheels and rejects unsigned code). No-op without
    BROBUDDY_DEVELOPER_ID (or the pre-rename JARVIS_DEVELOPER_ID). Returns how many
    binaries were signed."""
    if not env("DEVELOPER_ID"):
        return 0
    loose, bundles = [], set()
    for f in pkg.rglob("*"):
        if not f.is_file() or f.is_symlink() or f.suffix == ".whl":
            continue
        if any(p.suffix == ".app" for p in f.parents):
            continue  # BroBuddy.app is already signed whole (build_signed_app); re-signing breaks its seal
        with open(f, "rb") as fh:
            if not _is_macho(fh.read(8)):
                continue
        framework = next((p for p in f.parents if p.suffix == ".framework"), None)
        if framework:
            bundles.add(framework)
        else:
            loose.append(f)
    _codesign(loose)
    _codesign(sorted(bundles))
    count = len(loose) + len(bundles)
    for whl in sorted((pkg / "wheels").glob("*.whl")):
        count += _resign_wheel(whl)
    return count


# ---- Developer ID-signed Mac app --------------------------------------------------------------
MAC_INFO_PLIST = REPO / "scripts/mac/Info.plist"          # also read by install_app in scripts/brobuddy
MAC_ENTITLEMENTS = REPO / "scripts/mac/BroBuddy.entitlements"
WHISPER = REPO / "brobuddy-ios/Vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework"
SPM_BUNDLE = REPO / "brobuddy-ios/.build/out/Products/Release/BroBuddyApp_BroBuddyApp.bundle"


def _dmg_sign_args() -> list[str]:
    """tools/build_dmg.py sign_args(), loaded lazily (that module imports Pillow)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("build_dmg", REPO / "tools/build_dmg.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.sign_args()


def _run(args: list[str]) -> subprocess.CompletedProcess:
    run = subprocess.run(args, capture_output=True, text=True)
    if run.returncode:
        sys.exit(f"{Path(args[0]).name} {args[1]} failed:\n{run.stdout[-1500:]}\n{run.stderr[-1500:]}")
    return run


def notarize_app(app: Path) -> bool:
    """Notarize and staple the app (offline Gatekeeper). False when no notary key is set."""
    key = env("NOTARY_KEY") or ""
    if not key:
        print("BroBuddy.app signed but NOT notarized: set BROBUDDY_NOTARY_KEY/_KEY_ID/_ISSUER", file=sys.stderr)
        return False
    with tempfile.TemporaryDirectory() as tmp:
        zipped = Path(tmp) / "BroBuddy.zip"
        _run(["ditto", "-c", "-k", "--keepParent", str(app), str(zipped)])
        result = subprocess.run(["xcrun", "notarytool", "submit", str(zipped), "--wait", "--output-format", "json",
                                 "--key", key, "--key-id", env("NOTARY_KEY_ID") or "",
                                 "--issuer", env("NOTARY_ISSUER") or ""], capture_output=True, text=True)
    status = json.loads(result.stdout or "{}").get("status")
    if status != "Accepted":
        sys.exit(f"BroBuddy.app notarization failed ({status}): {result.stdout[-800:]} {result.stderr[-400:]}")
    _run(["xcrun", "stapler", "staple", str(app)])
    return True


def build_signed_app(dest: Path, mac_bin: Path, notarize: bool = True) -> Path | None:
    """Assemble BroBuddy.app exactly like install_app() in scripts/brobuddy and Developer ID-sign it.

    Returns None without BROBUDDY_DEVELOPER_ID (forks, dev builds: the installer then assembles
    and ad-hoc signs on the user's Mac). Signs inside-out, never --deep: whisper.framework first,
    then the app with scripts/mac/BroBuddy.entitlements under the hardened runtime.
    """
    if not env("DEVELOPER_ID"):
        return None
    app = dest / "BroBuddy.app"
    shutil.rmtree(app, ignore_errors=True)
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Resources").mkdir()
    shutil.copy2(mac_bin, contents / "MacOS/BroBuddyApp")
    (contents / "MacOS/BroBuddyApp").chmod(0o755)
    shutil.copytree(WHISPER, contents / "Frameworks/whisper.framework", symlinks=True)
    shutil.copy2(REPO / "brobuddy-ios/Assets/Icons/BroBuddy.icns", contents / "Resources/BroBuddy.icns")
    shutil.copytree(REPO / "brobuddy-ios/BroBuddyApp/Resources", contents / "Resources", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".DS_Store"))
    if SPM_BUNDLE.is_dir():
        shutil.copytree(SPM_BUNDLE, contents / "Resources" / SPM_BUNDLE.name, ignore=shutil.ignore_patterns(".DS_Store"))
    shutil.copy2(MAC_INFO_PLIST, contents / "Info.plist")
    (contents / "PkgInfo").write_text("APPL????")
    sign = ["codesign", "--force", *_dmg_sign_args()]
    _run(sign + [str(contents / "Frameworks/whisper.framework")])
    _run(sign + ["--entitlements", str(MAC_ENTITLEMENTS), str(app)])
    _run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)])
    if notarize and notarize_app(app):
        _run(["spctl", "-a", "-vv", "-t", "exec", str(app)])
    return app


def build_mac_dmg(site: Path, version: str, archive: Path, commit: str) -> str:
    """Mac disk image: drag BroBuddy to Applications, open it, it installs itself.

    The dmg carries the release package plus its Python wheels, so setup needs no
    download except Python 3.12 when missing.
    """
    dmg = site / "downloads" / "BroBuddy.dmg"
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        with tarfile.open(archive) as tar:
            tar.extractall(tmp, filter="data")
        pkg = tmp / PACKAGE_ROOT
        # Wheels for any Apple Silicon Mac on macOS 13+ (the app's minimum), Python 3.12, at the
        # exact versions requirements.lock pins (pip checks their hashes while downloading).
        subprocess.run([sys.executable, "-m", "pip", "download", "-q", "--only-binary=:all:",
                        "--platform", "macosx_13_0_arm64", "--python-version", "3.12",
                        "--implementation", "cp", "-r", str(pkg / "requirements.lock"),
                        "-d", str(pkg / "wheels")], check=True)
        signed = sign_payload(pkg)
        if signed:
            print(f"Developer ID signed {signed} binaries in the dmg payload")
        payload = tmp / "payload.tar.gz"
        with tarfile.open(payload, "w:gz") as tar:
            tar.add(pkg, arcname="BroBuddy")  # only tools/dmg_setup.sh reads this payload
        built = subprocess.run([sys.executable, str(REPO / "tools/build_dmg.py"), str(dmg), str(payload)],
                               capture_output=True, text=True)
        if built.returncode:
            sys.exit(f"dmg build failed:\n{built.stdout[-2000:]}\n{built.stderr[-2000:]}")
    pointer = {"version": version, "dmg_sha256": sha256(dmg), "commit": commit}
    (site / "latest-mac.json").write_text(json.dumps(pointer, indent=1) + "\n")
    return f"Mac dmg: {dmg.stat().st_size // 1024} KB"


def crlf(path: Path) -> bytes:
    return path.read_bytes().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")


def publish_website(site: Path) -> None:
    """Copy the built website (website/dist); the page reads latest.json itself.

    The site is a Vite build: run `cd website && npm ci && npm run build` first, so the
    release itself never needs npm. Release-owned files are never taken from dist.
    """
    dist = REPO / "website/dist"
    if not (dist / "index.html").is_file():
        sys.exit("website/dist is missing: run `cd website && npm ci && npm run build` first")
    shutil.copytree(dist, site, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("latest*.json*", "terms.md", "downloads", "manifests", "releases"))
    shutil.copy2(REPO / "legal/terms.md", site / "terms.md")  # read by assets/terms-gate.js
    ipa = REPO / "brobuddy-ios/build/BroBuddy.ipa"
    if ipa.is_file():
        (site / "downloads").mkdir(exist_ok=True)
        shutil.copy2(ipa, site / "downloads/BroBuddy.ipa")


def main() -> None:
    args = sys.argv[1:]
    allow_dirty = "--allow-dirty" in args
    args = [a for a in args if a != "--allow-dirty"]
    if args in (["-h"], ["--help"]):
        print(__doc__)
        return
    if len(args) == 2 and args[0] == "--website-only":
        publish_website(Path(args[1]).resolve())
        print("Website copied")
        return
    if len(args) != 1:
        sys.exit(__doc__)
    site = Path(args[0]).resolve()
    key = signing_key_path()
    if public_pem_of(key) != PUBLIC_KEY.read_text().strip():
        sys.exit("The signing key does not match scripts/update-public-key.pem (installed clients would reject the release).")
    commit = git_commit(allow_dirty)
    sha = commit[:8]
    version = time.strftime("%Y.%m.%d.%H%M", time.gmtime()) + "-" + sha

    mac_bin = REPO / "brobuddy-ios/bin/mac/BroBuddyApp"
    bundle = SPM_BUNDLE
    if not mac_bin.exists():
        sys.exit(f"Missing build output: {mac_bin.relative_to(REPO)}")
    # Refuse to ship a Mac binary older than its sources: this script packages the
    # tracked binary as-is, so a forgotten rebuild would publish stale behavior.
    # shortcut: 2 s mtime slack so a fresh checkout is not read as an edit,
    # replace with a content-hash stamp if this ever misfires.
    mac_sources = [REPO / "brobuddy-ios/Package.swift",
                   *REPO.glob("brobuddy-ios/BroBuddyApp/**/*.swift")]
    newer = [s for s in mac_sources if s.stat().st_mtime > mac_bin.stat().st_mtime + 2]
    if newer:
        sys.exit("Stale Mac binary: newer than brobuddy-ios/bin/mac/BroBuddyApp is "
                 f"{newer[0].relative_to(REPO)}. Rebuild first:\n"
                 "  (cd brobuddy-ios && swift build -c release --product BroBuddyApp \\\n"
                 "     && cp .build/release/BroBuddyApp bin/mac/BroBuddyApp)")
    # Debug object paths sit in __LINKEDIT, where `strings` never looks. Scan bytes.
    leaked = mac_bin.read_bytes().count(b"/Users/")
    if leaked:
        sys.exit(f"Mac binary embeds {leaked} developer paths (/Users/...). Strip it first:\n"
                 "  strip -x brobuddy-ios/bin/mac/BroBuddyApp")
    # The HUD links whisper.framework (offline push-to-talk). The installer copies it to
    # BroBuddy.app/Contents/Frameworks, which the binary must list as an rpath, or it will not launch.
    whisper = WHISPER
    if not whisper.is_dir():
        sys.exit("Missing whisper.framework. Run: bash brobuddy-ios/scripts/fetch_whisper.sh")
    load_cmds = subprocess.run(["otool", "-l", str(mac_bin)], capture_output=True, text=True, check=True).stdout
    if "@executable_path/../Frameworks" not in load_cmds:
        sys.exit("Mac binary has no Frameworks rpath. Add it:\n"
                 "  install_name_tool -add_rpath @executable_path/../Frameworks brobuddy-ios/bin/mac/BroBuddyApp")

    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / PACKAGE_ROOT
        out.mkdir()
        # scripts/jarvis is the compatibility shim the old `jarvis update` runs (see PACKAGE_ROOT).
        for rel in ("brobuddy-core/src", "brobuddy-core/vieneu-requirements.txt",
                    "brobuddy-server/src", "brobuddy-server/scripts",
                    "scripts/brobuddy", "scripts/jarvis", "scripts/mac/Info.plist", "uninstall.sh",
                    "LICENSE", "THIRD_PARTY_NOTICES.md", "licenses",
                    "brobuddy-ios/bin/mac/BroBuddyApp", "brobuddy-ios/Assets/Icons/BroBuddy.icns",
                    "brobuddy-ios/BroBuddyApp/Resources"):
            copy(rel, out)
        if bundle.is_dir():
            shutil.copytree(bundle, out / "brobuddy-ios/bundles" / bundle.name)
        shutil.copytree(whisper, out / "brobuddy-ios/bin/mac/whisper.framework", symlinks=True)
        # The raw binary above stays byte-equal to the committed one (ad-hoc fallback path);
        # the signed app is an extra artefact install_app() prefers when its signature checks out.
        if build_signed_app(out / "brobuddy-ios/bin/mac", mac_bin):
            print("Developer ID signed BroBuddy.app")
        compile_without_source(out / "brobuddy-core/src")
        compile_without_source(out / "brobuddy-server/src")
        (out / "requirements.txt").write_text("\n".join(requirements()) + "\n")
        build_lock(out / "requirements.txt", out / "requirements.lock", "aarch64-apple-darwin", "macosx_13_0_arm64")
        (out / "VERSION").write_text(version + "\n")
        (out / "COMMIT").write_text(commit + "\n")

        files = {p.relative_to(out).as_posix(): sha256(p)
                 for p in sorted(out.rglob("*")) if p.is_file()}

        (site / "releases").mkdir(parents=True, exist_ok=True)
        (site / "manifests").mkdir(parents=True, exist_ok=True)
        archive = site / "releases" / f"brobuddy-{version}.tar.gz"
        with tarfile.open(archive, "w:gz") as tar:
            tar.add(out, arcname=PACKAGE_ROOT)

    (site / "manifests" / f"{version}.json").write_text(
        json.dumps({"version": version, "commit": commit, "files": files}, indent=1) + "\n")
    (site / "latest.json").write_text(json.dumps({
        "version": version,
        "file": f"releases/{archive.name}",
        "sha256": sha256(archive),
        "commit": commit,
    }, indent=1) + "\n")
    shutil.copy2(REPO / "install.sh", site / "install.sh")
    shutil.copy2(REPO / "uninstall.sh", site / "uninstall.sh")
    (site / ".nojekyll").write_text("")
    windows = build_windows(site, version, commit)
    dmg = build_mac_dmg(site, version, archive, commit)
    publish_website(site)
    signed = sign_site(site, key)  # last: nothing may change a pointer after it is signed
    print(windows)
    print(dmg)
    print(f"Signed {', '.join(signed)}")
    print(f"Built {version}: {archive.stat().st_size // 1024} KB, {len(files)} files")


if __name__ == "__main__":
    main()
