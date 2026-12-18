"""verify_release.py on fake release dirs: throwaway keys, no network, no real binaries."""
import hashlib
import importlib.util
import json
import subprocess
import tarfile
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
OPENSSL = "/usr/bin/openssl"
spec = importlib.util.spec_from_file_location("verify_release", REPO / "scripts/verify_release.py")
vr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vr)
MACHO = b"\xcf\xfa\xed\xfe" + b"\0" * 32


@pytest.fixture(scope="module")
def keys(tmp_path_factory):
    d = tmp_path_factory.mktemp("k")
    key, pub = d / "k.key", d / "k.pub.pem"
    subprocess.run([OPENSSL, "genrsa", "-out", str(key), "2048"], check=True, capture_output=True)
    subprocess.run([OPENSSL, "rsa", "-in", str(key), "-pubout", "-out", str(pub)], check=True, capture_output=True)
    return key, pub


def sign(path, key):
    subprocess.run([OPENSSL, "dgst", "-sha256", "-sign", str(key), "-out", str(path) + ".sig", str(path)], check=True)


def build(tmp, key, binary=MACHO, extra=None):
    """A site with tar + signed latest.json; returns (site, committed binary path)."""
    site, src = tmp / "site", tmp / "src"
    (src / "Jarvis/brobuddy-ios/bin/mac/BroBuddy.app/Contents").mkdir(parents=True)
    (src / "Jarvis/brobuddy-ios/bin/mac/BroBuddyApp").write_bytes(binary)
    for rel, data in (extra or {}).items():
        (src / "Jarvis" / rel).parent.mkdir(parents=True, exist_ok=True)
        (src / "Jarvis" / rel).write_bytes(data)
    (site / "releases").mkdir(parents=True)
    tar = site / "releases/brobuddy-1.tar.gz"
    with tarfile.open(tar, "w:gz") as t:
        t.add(src / "Jarvis", arcname="Jarvis")
    (site / "latest.json").write_text(json.dumps({"version": "1", "file": "releases/brobuddy-1.tar.gz",
                                                   "sha256": hashlib.sha256(tar.read_bytes()).hexdigest()}))
    sign(site / "latest.json", key)
    committed = tmp / "committed"
    committed.write_bytes(binary)
    return site, committed


def run(site, committed, pub, **kw):
    res = vr.verify(site, skip_gatekeeper=True, committed=committed, pubkey=pub, **kw)
    return {name: (status, detail) for name, status, detail in res}


def test_good_release_passes(tmp_path, keys):
    site, committed = build(tmp_path, keys[0])
    r = run(site, committed, keys[1])
    assert not [n for n, (s, _) in r.items() if s == "FAIL"], r
    assert r["latest.json signature"][0] == "PASS" and r["tar BroBuddyApp == committed"][0] == "PASS"
    assert vr.main([str(site), "--skip-gatekeeper"]) == 1  # real repo key + binary: the fake site must not pass


def test_tampered_pointer_and_hash_fail(tmp_path, keys):
    site, committed = build(tmp_path, keys[0])
    (site / "latest.json").write_text((site / "latest.json").read_text().replace('"1"', '"2"'))
    assert run(site, committed, keys[1])["latest.json signature"][0] == "FAIL"
    (site / "releases/brobuddy-1.tar.gz").write_bytes(b"other")
    assert run(site, committed, keys[1])["latest.json sha256"][0] == "FAIL"


def test_wrong_key_fails(tmp_path, keys):
    site, committed = build(tmp_path, keys[0])
    assert run(site, committed, vr.PUBLIC_KEY)["latest.json signature"][0] == "FAIL"


def test_binary_differs_from_committed(tmp_path, keys):
    site, committed = build(tmp_path, keys[0])
    committed.write_bytes(MACHO + b"x")
    assert run(site, committed, keys[1])["tar BroBuddyApp == committed"][0] == "FAIL"


def test_users_path_and_minh_fail(tmp_path, keys):
    site, committed = build(tmp_path, keys[0], binary=MACHO + b"/Users/brian/x " + "mình".encode())
    r = run(site, committed, keys[1])
    assert r["no '/Users/' in binaries"][0] == "FAIL" and r["no 'mình' in app binary"][0] == "FAIL"


@pytest.mark.parametrize("name", [".env", "x/secret.pem", "a/AuthKey.p8", "k.key", "provider-settings.json", "account.json"])
def test_secret_files_fail(tmp_path, keys, name):
    site, committed = build(tmp_path, keys[0], extra={name: b"s"})
    assert run(site, committed, keys[1])["no secret-looking files"][0] == "FAIL"


def test_public_key_allowed_and_site_files_scanned(tmp_path, keys):
    site, committed = build(tmp_path, keys[0], extra={"scripts/update-public-key.pem": b"pub"})
    assert run(site, committed, keys[1])["no secret-looking files"][0] == "PASS"
    (site / "oops.p8").write_text("k")
    assert run(site, committed, keys[1])["no secret-looking files"][0] == "FAIL"


def test_live_compares_bytes(tmp_path, keys):
    site, committed = build(tmp_path, keys[0])
    files = {"https://x/" + p.relative_to(site).as_posix(): p.read_bytes() for p in site.rglob("*") if p.is_file()}
    assert run(site, committed, keys[1], live="https://x", fetch=files.get)["live == local"][0] == "PASS"
    files["https://x/latest.json"] = b"{}"
    assert run(site, committed, keys[1], live="https://x", fetch=files.get)["live == local"][0] == "FAIL"
    del files["https://x/latest.json"]
    assert run(site, committed, keys[1], live="https://x", fetch=files.get)["live == local"][0] == "FAIL"


def test_cli_exit_codes_and_table(tmp_path, keys, capsys):
    assert vr.main([str(tmp_path / "missing")]) == 2
    site, _ = build(tmp_path, keys[0])
    assert vr.main([str(site), "--skip-gatekeeper"]) == 1
    out = capsys.readouterr().out
    assert "FAIL" in out and "latest.json signature" in out


def test_upstream_ci_paths_are_not_a_leak(tmp_path, keys):
    """whisper.cpp's prebuilt framework carries /Users/runner/… from its CI; that is not our home folder."""
    site, committed = build(tmp_path, keys[0], binary=MACHO + b"/Users/runner/work/whisper.cpp/ggml.c ")
    r = run(site, committed, keys[1])
    assert r["no '/Users/' in binaries"][0] == "PASS"
