"""install-package / rollback / auto-restore, run for real against a fake HOME and mock packages.

Everything the script could touch outside the fake HOME is redirected or stubbed: launchctl, pkill,
killall, open, codesign, ... are no-op stubs on PATH; BROBUDDY_APPS_DIR and BROBUDDY_SYS_BIN point at
scratch folders. pip runs offline (PIP_NO_INDEX), so the package locks are empty or deliberately bad.
"""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
PY312 = shutil.which("python3.12") or ("/opt/homebrew/bin/python3.12" if Path("/opt/homebrew/bin/python3.12").exists() else None)
pytestmark = pytest.mark.skipif(PY312 is None or shutil.which("bash") is None, reason="needs python3.12")


@pytest.fixture()
def box(tmp_path):
    home, stubs = tmp_path / "home", tmp_path / "stubs"
    for d in (home, stubs, tmp_path / "apps"):
        d.mkdir()
    for name in ("launchctl", "pkill", "killall", "brew", "open", "codesign", "xattr", "security", "nohup"):
        (stubs / name).write_text("#!/bin/sh\nexit 0\n")
        (stubs / name).chmod(0o755)
    env = {
        "HOME": str(home), "PATH": f"{stubs}:{Path(PY312).parent}:/usr/bin:/bin:/usr/sbin:/sbin",
        "BROBUDDY_APPS_DIR": str(tmp_path / "apps"), "BROBUDDY_SYS_BIN": str(tmp_path / "no-such-bin"),
        "BROBUDDY_SKIP_LAUNCH": "1", "PIP_NO_INDEX": "1", "PIP_DISABLE_PIP_VERSION_CHECK": "1",
    }
    return tmp_path, home, env


def _package(root: Path, version: str, lock: str = "") -> Path:
    pkg = root / f"pkg-{version}"
    for rel in ("scripts", "brobuddy-server/scripts"):
        (pkg / rel).mkdir(parents=True)
    shutil.copy2(REPO / "scripts/brobuddy", pkg / "scripts/brobuddy")
    shutil.copy2(REPO / "scripts/jarvis", pkg / "scripts/jarvis")
    (pkg / "scripts/mac").mkdir()
    shutil.copy2(REPO / "scripts/mac/Info.plist", pkg / "scripts/mac/Info.plist")
    shutil.copy2(REPO / "brobuddy-server/scripts/install_launch_agent.sh", pkg / "brobuddy-server/scripts")
    for mod in ("brobuddy-core/src/brobuddy_core", "brobuddy-server/src/brobuddy_server"):
        (pkg / mod).mkdir(parents=True)
        (pkg / mod / "__init__.py").write_text(f"VERSION = {version!r}\n")
    (pkg / "brobuddy-ios/bin/mac").mkdir(parents=True)
    (pkg / "brobuddy-ios/bin/mac/BroBuddyApp").write_text("#!/bin/sh\n")
    (pkg / "brobuddy-ios/Assets/Icons").mkdir(parents=True)
    (pkg / "brobuddy-ios/Assets/Icons/BroBuddy.icns").write_text("icns")
    (pkg / "brobuddy-ios/BroBuddyApp/Resources").mkdir(parents=True)
    (pkg / "requirements.txt").write_text("")
    (pkg / "requirements.lock").write_text(lock)
    (pkg / "VERSION").write_text(version + "\n")
    return pkg


def _run(env, *args, cwd=None):
    return subprocess.run(["bash", str(REPO / "scripts/brobuddy"), *args], env=env, cwd=cwd,
                          capture_output=True, text=True, timeout=240)


def _install(env, root, version, lock=""):
    return _run(env, "install-package", str(_package(root, version, lock)))


def test_install_rollback_and_auto_restore(box):
    root, home, env = box
    dest, prev = home / "Documents/BroBuddy", home / "Documents/BroBuddy.previous"

    first = _install(env, root, "2026.01.01.0100-aaaaaaaa")
    assert first.returncode == 0, first.stdout + first.stderr
    assert (dest / "VERSION").read_text().strip() == "2026.01.01.0100-aaaaaaaa" and not prev.exists()
    # the CLI never writes a token (the server makes its own random one)
    assert not (home / ".brobuddy/server_token").exists() and not (home / ".jarvis/server_token").exists()

    second = _install(env, root, "2026.01.02.0100-bbbbbbbb")
    assert second.returncode == 0, second.stdout + second.stderr
    assert (dest / "VERSION").read_text().strip() == "2026.01.02.0100-bbbbbbbb"
    # the previous install keeps its own, intact Python environment
    assert (prev / "VERSION").read_text().strip() == "2026.01.01.0100-aaaaaaaa"
    assert (prev / ".venv312/bin/python3").exists()
    assert "requirements.lock" not in second.stderr  # lock present: no unpinned-install warning

    rolled = _run(env, "rollback")
    assert rolled.returncode == 0, rolled.stdout + rolled.stderr
    assert (dest / "VERSION").read_text().strip() == "2026.01.01.0100-aaaaaaaa"
    assert (prev / "VERSION").read_text().strip() == "2026.01.02.0100-bbbbbbbb"  # roll forward still possible
    smoke = subprocess.run([str(dest / ".venv312/bin/python3"), "-c", "import brobuddy_core as c; print(c.VERSION)"],
                           env={"PATH": "/usr/bin"}, capture_output=True, text=True)
    assert smoke.stdout.strip() == "2026.01.01.0100-aaaaaaaa", smoke.stderr

    # pip fails after the swap (bad hash lock, offline): the running install is restored
    bad = "no-such-package-xyz==1.0 --hash=sha256:" + "0" * 64 + "\n"
    failed = _install(env, root, "2026.01.03.0100-cccccccc", bad)
    assert failed.returncode != 0
    assert (dest / "VERSION").read_text().strip() == "2026.01.01.0100-aaaaaaaa"
    assert not (home / "Documents/BroBuddy.failed").exists() and not (home / "Documents/BroBuddy.new").exists()
    assert (dest / ".venv312/bin/python3").exists()


def test_rollback_without_previous(box):
    _, _, env = box
    out = _run(env, "rollback")
    assert out.returncode != 0 and "No previous install" in out.stdout


def test_missing_lock_warns_but_installs(box):
    root, home, env = box
    pkg = _package(root, "2026.01.01.0100-aaaaaaaa")
    (pkg / "requirements.lock").unlink()
    done = _run(env, "install-package", str(pkg))
    assert done.returncode == 0, done.stdout + done.stderr
    assert "no requirements.lock" in done.stderr


# codesign shim: logs every call; reports a valid Developer ID signature only when FAKE_SIGNED=1.
CODESIGN_SHIM = """#!/bin/bash
echo "$*" >> "$CODESIGN_LOG"
[ "${FAKE_SIGNED:-}" = 1 ] || exit 1
if [ "$1" = -dv ]; then
  printf 'Identifier=com.jarvis.autonomous.mac\\nAuthority=Developer ID Application: Test (ABCDE12345)\\nTeamIdentifier=ABCDE12345\\n' >&2
fi
exit 0
"""


def _shims(root, env):
    stubs = Path(env["PATH"].split(":")[0])
    (stubs / "codesign").write_text(CODESIGN_SHIM)
    (stubs / "ditto").write_text('#!/bin/sh\ncp -R "$1" "$2"\n')
    for name in ("codesign", "ditto"):
        (stubs / name).chmod(0o755)
    env["CODESIGN_LOG"] = str(root / "codesign.log")


def _with_prebuilt(root, version):
    pkg = _package(root, version)
    app = pkg / "brobuddy-ios/bin/mac/BroBuddy.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "MacOS/BroBuddyApp").write_text("signed build\n")
    (app / "_CodeSignature").mkdir()
    return pkg


@pytest.mark.parametrize("signed", [True, False])
def test_install_app_prefers_valid_signed_app(box, signed):
    root, _, env = box
    _shims(root, env)
    if signed:
        env["FAKE_SIGNED"] = "1"
    apps = Path(env["BROBUDDY_APPS_DIR"])
    stale = apps / "BroBuddy.app/Contents/MacOS"  # an earlier ad-hoc install is replaced whole
    stale.mkdir(parents=True)
    (stale / "BroBuddySetup").write_text("old")
    done = _run(env, "install-package", str(_with_prebuilt(root, "2026.01.01.0100-aaaaaaaa")))
    assert done.returncode == 0, done.stdout + done.stderr
    app = apps / "BroBuddy.app/Contents"
    log = (root / "codesign.log").read_text()
    assert not (apps / "BroBuddy.app.new").exists() and not (apps / "BroBuddy.app.old").exists()
    if signed:  # installed unchanged, never re-signed
        assert (app / "MacOS/BroBuddyApp").read_text() == "signed build\n"
        assert not (app / "MacOS/BroBuddySetup").exists() and (app / "_CodeSignature").is_dir()
        assert "-s -" not in log and "--verify --deep --strict" in log
    else:  # signature invalid: assembled from the raw binary and signed ad hoc, as before
        assert (app / "MacOS/BroBuddyApp").read_text() == "#!/bin/sh\n"
        assert (app / "Info.plist").read_bytes() == (REPO / "scripts/mac/Info.plist").read_bytes()
        assert "-s - --force --deep" in log
