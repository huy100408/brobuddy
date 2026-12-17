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
