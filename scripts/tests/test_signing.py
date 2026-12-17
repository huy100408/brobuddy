"""Signed-update tests: signing, verification (Python + the bash functions), downgrade rules.

Run: env -u PYTHONPATH PYTHONPATH=brobuddy-core/src:brobuddy-server/src \
     .venv312/bin/python -m pytest -q scripts/tests -p no:cacheprovider
Uses throwaway keys only; the real private key is never read.
"""
import base64
import importlib.util
import re
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
OPENSSL = "/usr/bin/openssl"
PUBKEY = REPO / "scripts/update-public-key.pem"


def _load_build_release():
    spec = importlib.util.spec_from_file_location("build_release", REPO / "scripts/build_release.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


build_release = _load_build_release()


def _keypair(tmp_path, name="k"):
    key, pub = tmp_path / f"{name}.key", tmp_path / f"{name}.pub.pem"
    subprocess.run([OPENSSL, "genrsa", "-out", str(key), "3072"], check=True, capture_output=True)
    key.chmod(0o600)
    subprocess.run([OPENSSL, "rsa", "-in", str(key), "-pubout", "-out", str(pub)], check=True, capture_output=True)
    return key, pub


@pytest.fixture(scope="module")
def keys(tmp_path_factory):
    tmp = tmp_path_factory.mktemp("keys")
    return _keypair(tmp, "a"), _keypair(tmp, "b")


def _manifest(tmp_path, version="2026.12.12.1030-abcd1234"):
    path = tmp_path / "latest.json"
    path.write_text('{"version": "%s", "file": "releases/x.tar.gz", "sha256": "%s"}\n' % (version, "0" * 64))
    return path


# ---- Python signing -----------------------------------------------------------------------
def test_sign_and_verify_ok(tmp_path, keys):
    (key, pub), _ = keys
    manifest = _manifest(tmp_path)
    sig = build_release.sign_file(manifest, key)
    assert sig.name == "latest.json.sig"
    assert build_release.verify_signature(manifest, sig, pub)


def test_tampered_manifest_fails(tmp_path, keys):
    (key, pub), _ = keys
    manifest = _manifest(tmp_path)
    sig = build_release.sign_file(manifest, key)
    manifest.write_text(manifest.read_text().replace("0" * 64, "1" * 64))
    assert not build_release.verify_signature(manifest, sig, pub)


def test_wrong_key_and_missing_sig_fail(tmp_path, keys):
    (key, _), (_, other_pub) = keys
    manifest = _manifest(tmp_path)
    sig = build_release.sign_file(manifest, key)
    assert not build_release.verify_signature(manifest, sig, other_pub)
    assert not build_release.verify_signature(manifest, tmp_path / "nope.sig", other_pub)


def test_signature_is_rsa3072_pkcs1_sha256(tmp_path, keys):
    (key, pub), _ = keys
    sig = build_release.sign_file(_manifest(tmp_path), key)
    assert sig.stat().st_size == 384  # 3072-bit RSA; also what .NET VerifyData(..., SHA256, Pkcs1) expects


def test_sign_site_requires_both_pointers(tmp_path, keys, monkeypatch):
    (key, pub), _ = keys
    monkeypatch.setattr(build_release, "PUBLIC_KEY", pub)
    (tmp_path / "latest.json").write_text("{}")
    with pytest.raises(SystemExit):
        build_release.sign_site(tmp_path, key)
    (tmp_path / "latest-windows.json").write_text("{}")
    assert build_release.sign_site(tmp_path, key) == ["latest.json", "latest-windows.json"]
    assert (tmp_path / "latest-windows.json.sig").is_file()


def test_signing_key_must_exist_and_be_private(tmp_path, monkeypatch):
    monkeypatch.setenv("BROBUDDY_UPDATE_SIGNING_KEY", str(tmp_path / "missing.key"))
    with pytest.raises(SystemExit):
        build_release.signing_key_path()
    loose = tmp_path / "loose.key"
    loose.write_text("x")
    loose.chmod(0o644)
    monkeypatch.setenv("BROBUDDY_UPDATE_SIGNING_KEY", str(loose))
    with pytest.raises(SystemExit):
        build_release.signing_key_path()


def test_dirty_tree_refused(tmp_path, monkeypatch):
    run = lambda *a: subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)  # noqa: E731
    run("init", "-q")
    run("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "x")
    monkeypatch.setattr(build_release, "REPO", tmp_path)
    full = build_release.git_commit(False)
    assert re.fullmatch(r"[0-9a-f]{40}", full)
    (tmp_path / "stray.txt").write_text("x")
    with pytest.raises(SystemExit):
        build_release.git_commit(False)
    assert build_release.git_commit(True) == full + "-dirty"


# ---- committed key matches every embedded copy -------------------------------------------
def test_embedded_public_keys_match():
    pem = PUBKEY.read_text().strip()
    assert "PRIVATE" not in pem
    for rel in ("install.sh", "scripts/brobuddy", "install.ps1", "scripts/jarvis.ps1"):
        assert pem in (REPO / rel).read_text(), f"{rel} embeds a different public key"


def _block(rel, begin="# BEGIN update-verify", end="# END update-verify"):
    text = (REPO / rel).read_text()
    return text[text.index(begin):text.index(end) + len(end)]


def test_verify_blocks_identical():
    assert _block("install.sh") == _block("scripts/brobuddy")
    assert _block("install.ps1") == _block("scripts/jarvis.ps1")


def test_windows_files_ascii_and_no_dev_token():
    for rel in ("install.ps1", "scripts/jarvis.ps1", "uninstall.ps1", "scripts/brobuddy.cmd", "scripts/jarvis.cmd",
                "windows/BroBuddySetup.nsi", "windows/Install-BroBuddy.cmd"):
        assert (REPO / rel).read_text().isascii(), rel
    for rel in ("scripts/brobuddy", "scripts/jarvis", "scripts/jarvis.ps1", "install.sh", "install.ps1",
                "uninstall.sh", "uninstall.ps1", "scripts/build_release.py"):
        assert "jarvis-dev-token" not in (REPO / rel).read_text(), rel


def test_powershell_der_parse_matches_openssl():
    """Port of ConvertFrom-PublicKeyPem (install.ps1): same walk over the DER, same result as openssl."""
    der = base64.b64decode("".join(PUBKEY.read_text().splitlines()[1:-1]))
    pos = 0

    def length():
        nonlocal pos
        n = der[pos]
        pos += 1
        if n >= 128:
            count, n = n & 127, 0
            for _ in range(count):
                n, pos = n * 256 + der[pos], pos + 1
        return n

    def integer():
        nonlocal pos
        pos += 1
        total = length()
        start, size = pos, total
        if der[start] == 0:
            start, size = start + 1, size - 1
        value = der[start:start + size]
        pos += total
        return value

    pos += 1; length()
    pos += 1; skip = length(); pos += skip
    pos += 1; length(); pos += 1
    pos += 1; length()
    modulus, exponent = integer(), integer()
    shown = subprocess.run([OPENSSL, "rsa", "-pubin", "-in", str(PUBKEY), "-noout", "-modulus"],
                           capture_output=True, text=True, check=True).stdout.strip().split("=")[1]
    assert modulus.hex().upper() == shown and len(modulus) == 384
    assert int.from_bytes(exponent, "big") == 65537 and pos == len(der)


# ---- the bash functions (install.sh / scripts/brobuddy share one block) ---------------------
def _function(rel, name):
    text = (REPO / rel).read_text()
    start = text.index(f"\n{name}() {{") + 1
    return text[start:text.index("\n}\n", start) + 3]


def _bash(tmp_path, pub, body, rel="scripts/brobuddy", also=()):
    funcs = _block(rel) + "\n" + "\n".join(_function(rel, n) for n in also)
    script = f"{funcs}\nUPDATE_PUBKEY=\"$(cat '{pub}')\"\nSITE=https://example.invalid\n{body}"
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True, cwd=tmp_path)


@pytest.mark.parametrize("rel", ["scripts/brobuddy", "install.sh"])
def test_bash_verify_ok_tampered_wrong_key(tmp_path, keys, rel):
    (key, pub), (_, other_pub) = keys
    manifest = _manifest(tmp_path)
    sig = build_release.sign_file(manifest, key)
    ok = lambda p: _bash(tmp_path, p, f"verify_manifest '{manifest}' '{sig}'", rel).returncode == 0  # noqa: E731
    assert ok(pub)
    assert not ok(other_pub)
    manifest.write_text(manifest.read_text().replace("abcd1234", "evil5678"))
    assert not ok(pub)


def test_bash_version_stamp_and_downgrade(tmp_path, keys):
    (_, pub), _ = keys
    def run(body):
        return _bash(tmp_path, pub, body)
    assert run("version_stamp 2026.12.12.1030-abcd1234-win").stdout.strip() == "202612121030"
    assert run("version_stamp none").stdout.strip() == ""
    older, newer = "2026.12.11.2359-aaaaaaaa", "2026.12.12.0001-bbbbbbbb"
    assert run(f"is_downgrade {newer} {older}").returncode == 0      # offered is older: refuse
    assert run(f"is_downgrade {older} {newer}").returncode != 0
    assert run(f"is_downgrade {older} {older}").returncode != 0      # same build: not a downgrade
    assert run(f"is_downgrade none {older}").returncode != 0         # nothing installed
    assert run("is_downgrade 2026.12.12.1030-a garbage").returncode != 0  # unreadable: handled by caller


def test_bash_fetch_verified_refuses_unsigned_and_forged(tmp_path, keys):
    (key, pub), (other_key, _) = keys
    site = tmp_path / "site"
    site.mkdir()
    manifest = _manifest(site)
    out = tmp_path / "out"
    out.mkdir()
    # curl stand-in: serves files from $SITE_DIR, fails (as curl -f does) when a file is missing
    mock = 'curl() { local o="" u=""; while [ $# -gt 0 ]; do case "$1" in -o) o="$2"; shift;; https://*) u="$1";; esac; shift; done; ' \
           f'cp "{site}/${{u##*/}}" "$o" 2>/dev/null; }}\n'
    call = f"{mock}fetch_verified latest.json '{out}'"
    assert _bash(tmp_path, pub, call, also=("fetch_verified",)).returncode != 0                      # no .sig published
    build_release.sign_file(manifest, other_key)                           # signed by the wrong key
    assert _bash(tmp_path, pub, call, also=("fetch_verified",)).returncode != 0
    build_release.sign_file(manifest, key)
    assert _bash(tmp_path, pub, call, also=("fetch_verified",)).returncode == 0
