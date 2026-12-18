"""Developer ID-signed BroBuddy.app: one Info.plist, inside-out signing, payload signing skips it.

subprocess is mocked; nothing is signed for real.
"""
import importlib.util
import plistlib
import re
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("build_release_mac", REPO / "scripts/build_release.py")
br = importlib.util.module_from_spec(spec)
spec.loader.exec_module(br)


def test_info_plist_is_the_single_source():
    plist = plistlib.loads((REPO / "scripts/mac/Info.plist").read_bytes())
    script = (REPO / "scripts/brobuddy").read_text()
    assert plist["CFBundleIdentifier"] == re.search(r'^BUNDLE_ID="([^"]+)"', script, re.M).group(1)
    assert plist["CFBundleExecutable"] == "BroBuddyApp" and "NSMicrophoneUsageDescription" in plist
    assert "<plist" not in script  # no second, drifting copy in the installer
    ents = plistlib.loads((REPO / "scripts/mac/BroBuddy.entitlements").read_bytes())
    assert ents == {"com.apple.security.device.audio-input": True,
                    "com.apple.security.personal-information.calendars": True,
                    "com.apple.security.automation.apple-events": True}


def test_no_identity_no_signed_app(tmp_path, monkeypatch):
    for k in ("BROBUDDY_DEVELOPER_ID", "JARVIS_DEVELOPER_ID"):
        monkeypatch.delenv(k, raising=False)
    assert br.build_signed_app(tmp_path, tmp_path / "bin") is None
    assert not (tmp_path / "BroBuddy.app").exists()


def test_build_signed_app_layout_and_order(tmp_path, monkeypatch):
    monkeypatch.setenv("BROBUDDY_DEVELOPER_ID", "Developer ID Application: Test (ABCDE12345)")
    fw = tmp_path / "whisper.framework"
    (fw / "Versions/A").mkdir(parents=True)
    (fw / "Versions/A/whisper").write_bytes(b"lib")
    (fw / "whisper").symlink_to("Versions/A/whisper")
    exe = tmp_path / "BroBuddyApp"
    exe.write_bytes(b"exe")
    monkeypatch.setattr(br, "WHISPER", fw)
    monkeypatch.setattr(br, "SPM_BUNDLE", tmp_path / "missing.bundle")
    monkeypatch.setattr(br, "_dmg_sign_args", lambda: ["-s", "ID", "--options", "runtime", "--timestamp"])
    calls = []

    class Done:
        returncode, stdout, stderr = 0, "", ""

    monkeypatch.setattr(br.subprocess, "run", lambda args, **kw: calls.append(args) or Done())
    out = tmp_path / "out"
    out.mkdir()
    app = br.build_signed_app(out, exe, notarize=False)
    c = app / "Contents"
    assert (c / "MacOS/BroBuddyApp").read_bytes() == b"exe"
    assert (c / "Info.plist").read_bytes() == (REPO / "scripts/mac/Info.plist").read_bytes()
    assert (c / "Frameworks/whisper.framework/whisper").is_symlink()
    assert (c / "Resources/BroBuddy.icns").is_file() and (c / "PkgInfo").read_text() == "APPL????"
    fw_sign, app_sign, verify = calls
    assert fw_sign[-1].endswith("Frameworks/whisper.framework") and "--deep" not in fw_sign
    assert app_sign[-1] == str(app) and "--deep" not in app_sign
    assert app_sign[app_sign.index("--entitlements") + 1] == str(br.MAC_ENTITLEMENTS)
    assert verify[:4] == ["codesign", "--verify", "--deep", "--strict"]


def test_sign_payload_leaves_signed_app_alone(tmp_path, monkeypatch):
    monkeypatch.setenv("BROBUDDY_DEVELOPER_ID", "x")
    macho = b"\xcf\xfa\xed\xfe" + b"\0" * 8
    (tmp_path / "bin").mkdir()
    (tmp_path / "bin/tool").write_bytes(macho)
    inner = tmp_path / "BroBuddy.app/Contents/MacOS"
    inner.mkdir(parents=True)
    (inner / "BroBuddyApp").write_bytes(macho)
    signed = []
    monkeypatch.setattr(br, "_codesign", lambda paths: signed.extend(paths))
    assert br.sign_payload(tmp_path) == 1
    assert signed == [tmp_path / "bin/tool"]
