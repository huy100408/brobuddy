#!/usr/bin/env python3
"""Verify a built release site before (and after) publishing it. Exit 0 only when nothing FAILs.

    python3 scripts/verify_release.py <release-site dir> [--live https://site] [--skip-gatekeeper]

Checks: signed latest*.json pointers (scripts/update-public-key.pem), sha256 of the tar, dmg and exe,
dmg Gatekeeper + stapler (macOS), the tar's raw BroBuddyApp equals the committed binary, the signed
BroBuddy.app verifies with a Developer ID authority, no "/Users/" in shipped binaries, no Vietnamese
"mình" in the app binary, no secret-looking files, and with --live every file matches the server byte for byte.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path
from typing import Callable

REPO = Path(__file__).resolve().parents[1]
PUBLIC_KEY = REPO / "scripts/update-public-key.pem"
POINTERS = ("latest.json", "latest-windows.json", "latest-mac.json")
MACHO = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce",
         b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}
SECRET_SUFFIXES = (".pem", ".key", ".p8", ".p12")
SECRET_NAMES = {".env", "account.json"}
MINH = ("mình".encode(), "mi\u0300nh".encode())  # precomposed and decomposed
PASS, FAIL, SKIP = "PASS", "FAIL", "SKIP"

Result = tuple[str, str, str]  # name, status, detail


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _run(cmd: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True)


def _openssl() -> str:
    return "/usr/bin/openssl" if Path("/usr/bin/openssl").exists() else (shutil.which("openssl") or "openssl")


def is_macho(path: Path) -> bool:
    try:
        with path.open("rb") as f:
            return f.read(4) in MACHO
    except OSError:
        return False


def is_secret_name(rel: str) -> bool:
    name = rel.rsplit("/", 1)[-1].lower()
    if name == "update-public-key.pem":
        return False
    return (name in SECRET_NAMES or name.startswith(".env.") or name.endswith(SECRET_SUFFIXES)
            or name.startswith("provider-settings"))


def check_pointers(site: Path, pubkey: Path) -> list[Result]:
    out: list[Result] = []
    found = [p for p in POINTERS if (site / p).is_file()]
    if "latest.json" not in found:
        out.append(("latest.json present", FAIL, "missing"))
    for name in found:
        sig = site / (name + ".sig")
        if not sig.is_file():
            out.append((f"{name} signature", FAIL, "no .sig file"))
            continue
        ok = _run([_openssl(), "dgst", "-sha256", "-verify", str(pubkey), "-signature", str(sig), str(site / name)])
        out.append((f"{name} signature", PASS if ok.returncode == 0 else FAIL, "RSA-3072 / update-public-key.pem"))
        try:
            data = json.loads((site / name).read_text())
        except ValueError:
            out.append((f"{name} sha256", FAIL, "not JSON"))
            continue
        targets = {"sha256": data.get("file"), "dmg_sha256": "downloads/BroBuddy.dmg",
                   "exe_sha256": "downloads/BroBuddy-Setup.exe"}
        for key in ("sha256", "dmg_sha256", "exe_sha256"):
            if key not in data:
                continue
            target = site / str(targets[key] or "")
            if not target.is_file():
                out.append((f"{name} {key}", FAIL, f"{targets[key]} missing"))
            else:
                out.append((f"{name} {key}", PASS if sha256(target) == data[key] else FAIL, str(targets[key])))
    return out


def check_dmg(site: Path, skip: bool) -> list[Result]:
    dmg = site / "downloads/BroBuddy.dmg"
    if not dmg.is_file():
        return [("dmg present", SKIP, "no downloads/BroBuddy.dmg")]
    if skip or sys.platform != "darwin":
        return [("dmg Gatekeeper", SKIP, "macOS only"), ("dmg stapler", SKIP, "macOS only")]
    spctl = _run(["spctl", "-a", "-vv", "-t", "open", "--context", "context:primary-signature", str(dmg)])
    text = spctl.stdout + spctl.stderr
    stapler = _run(["xcrun", "stapler", "validate", str(dmg)])
    return [("dmg Gatekeeper", PASS if spctl.returncode == 0 and "Notarized Developer ID" in text else FAIL,
             "Notarized Developer ID" if "Notarized Developer ID" in text else text.strip()[:80]),
            ("dmg stapler", PASS if stapler.returncode == 0 else FAIL, "ticket stapled" if stapler.returncode == 0 else "not stapled")]


def check_secret_names(site: Path, members: list[str]) -> Result:
    bad = sorted({p.relative_to(site).as_posix() for p in site.rglob("*") if p.is_file()
                  and is_secret_name(p.relative_to(site).as_posix())} | {m for m in members if is_secret_name(m)})
    return ("no secret-looking files", FAIL if bad else PASS, ", ".join(bad[:5]) if bad else "clean")


def check_tar(site: Path, committed: Path, skip_codesign: bool) -> list[Result]:
    latest = site / "latest.json"
    try:
        rel = json.loads(latest.read_text())["file"]
    except (OSError, ValueError, KeyError):
        return [("release tar", FAIL, "latest.json has no file")]
    archive = site / rel
    if not archive.is_file():
        return [("release tar", FAIL, f"{rel} missing")]
    out: list[Result] = []
    with tempfile.TemporaryDirectory() as tmp:
        try:
            with tarfile.open(archive) as tar:
                tar.extractall(tmp, filter="data")
        except (tarfile.TarError, OSError) as exc:
            return [("release tar opens", FAIL, str(exc).splitlines()[0][:80])]
        root = Path(tmp)
        members = [p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()]
        out.append(check_secret_names(site, members))
        mac = next(iter(root.glob("*/brobuddy-ios/bin/mac")), None)
        binary = mac / "BroBuddyApp" if mac else None
        if not binary or not binary.is_file():
            out.append(("tar BroBuddyApp", FAIL, "bin/mac/BroBuddyApp missing"))
        else:
            same = committed.is_file() and sha256(binary) == sha256(committed)
            out.append(("tar BroBuddyApp == committed", PASS if same else FAIL, "byte-identical" if same else "differs"))
            leaked = any(m in binary.read_bytes() for m in MINH)
            out.append(("no 'mình' in app binary", FAIL if leaked else PASS, "found" if leaked else "clean"))
        app = mac / "BroBuddy.app" if mac else None
        if not app or not app.is_dir():
            out.append(("tar BroBuddy.app signed", FAIL, "BroBuddy.app missing"))
        elif skip_codesign or sys.platform != "darwin":
            out.append(("tar BroBuddy.app signed", SKIP, "macOS only"))
        else:
            ver = _run(["codesign", "--verify", "--deep", "--strict", str(app)])
            info = _run(["codesign", "-dvv", str(app)])
            dev = "Authority=Developer ID Application" in (info.stdout + info.stderr)
            out.append(("tar BroBuddy.app codesign", PASS if ver.returncode == 0 else FAIL, ver.stderr.strip()[:80] or "verifies"))
            out.append(("tar BroBuddy.app Developer ID", PASS if dev else FAIL, "Developer ID Application" if dev else "ad-hoc or other"))
        # Upstream CI build paths (/Users/runner/…, e.g. whisper.cpp's release) are not ours; any other
        # home folder in a shipped binary leaks a developer's account name.
        home = re.compile(rb"/Users/(?!runner/|Shared/)[A-Za-z0-9._-]+")
        hits = [p.relative_to(root).as_posix() for p in root.rglob("*")
                if p.is_file() and not p.is_symlink() and is_macho(p) and home.search(p.read_bytes())]
        out.append(("no '/Users/' in binaries", FAIL if hits else PASS, ", ".join(hits[:3]) if hits else "clean"))
    return out


def fetch_url(url: str) -> bytes | None:
    try:
        with urllib.request.urlopen(url, timeout=60) as res:  # noqa: S310  (https URL from the owner's command line)
            return res.read()
    except OSError:
        return None


def check_live(site: Path, base: str, fetch: Callable[[str], bytes | None] = fetch_url) -> list[Result]:
    files = sorted(p for p in site.rglob("*") if p.is_file() and p.name != ".DS_Store")
    bad = []
    for p in files:
        rel = p.relative_to(site).as_posix()
        remote = fetch(base.rstrip("/") + "/" + rel)
        if remote is None or hashlib.sha256(remote).hexdigest() != sha256(p):
            bad.append(rel)
    return [("live == local", FAIL if bad else PASS, f"{len(bad)} differ: {', '.join(bad[:4])}" if bad else f"{len(files)} files identical")]


def verify(site: Path, *, live: str | None = None, skip_gatekeeper: bool = False, committed: Path | None = None,
           pubkey: Path = PUBLIC_KEY, fetch: Callable[[str], bytes | None] = fetch_url) -> list[Result]:
    results = check_pointers(site, pubkey) + check_dmg(site, skip_gatekeeper)
    results += check_tar(site, committed or REPO / "brobuddy-ios/bin/mac/BroBuddyApp", skip_gatekeeper)
    if live:
        results += check_live(site, live, fetch)
    return results


def table(results: list[Result]) -> str:
    width = max(len(r[0]) for r in results)
    return "\n".join(f"{status:<4}  {name:<{width}}  {detail}" for name, status, detail in results)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("site", type=Path)
    ap.add_argument("--live", metavar="URL")
    ap.add_argument("--skip-gatekeeper", action="store_true", help="skip spctl/stapler/codesign (not macOS)")
    args = ap.parse_args(argv)
    if not args.site.is_dir():
        print(f"not a directory: {args.site}", file=sys.stderr)
        return 2
    results = verify(args.site, live=args.live, skip_gatekeeper=args.skip_gatekeeper)
    print(table(results))
    failed = [r for r in results if r[1] == FAIL]
    print(f"\n{'FAIL' if failed else 'PASS'}: {len(failed)} failed, {sum(r[1] == PASS for r in results)} passed, "
          f"{sum(r[1] == SKIP for r in results)} skipped")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
