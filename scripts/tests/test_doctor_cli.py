"""`brobuddy doctor` run for real through the bash launcher, with a fake HOME and no server."""
import json
import os
import shutil
import socket
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
pytestmark = pytest.mark.skipif(shutil.which("bash") is None, reason="needs bash")


def closed_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def run(tmp_path, *args):
    home = tmp_path / "home"
    home.mkdir(exist_ok=True)
    env = {"HOME": str(home), "PATH": f"{Path(sys.executable).parent}:/usr/bin:/bin",
           "BROBUDDY_DOCTOR_PORT": str(closed_port())}
    return subprocess.run(["bash", str(REPO / "scripts/brobuddy"), "doctor", *args], env=env,
                          capture_output=True, text=True, timeout=60)


def test_doctor_json_without_server(tmp_path):
    r = run(tmp_path, "--json", "--no-ai", "--offline")
    data = json.loads(r.stdout)
    status = {c["id"]: c["status"] for c in data["checks"]}
    assert r.returncode == 1 and data["source"] == "local" and data["overall"] == "fail"
    assert status["server"] == "fail" and status["updates"] == "skip" and status["ai"] == "skip"
    assert status["voice_model"] == "warn"  # fake HOME has no model
    assert data["checks"][0]["fix"]["action"] == "restart_server"
    assert str(tmp_path) not in r.stdout


def test_doctor_text_en_and_vi(tmp_path):
    en = run(tmp_path, "--no-ai", "--offline")
    assert "BroBuddy · Check my setup" in en.stdout and "✗ BroBuddy server" in en.stdout and "→ Start server" in en.stdout
    assert "Server is down" in en.stdout and "\033[" not in en.stdout
    vi = run(tmp_path, "--no-ai", "--offline", "--vi")
    assert "Kiểm tra thiết lập" in vi.stdout and "mình" not in vi.stdout


def test_usage_lists_doctor(tmp_path):
    r = subprocess.run(["bash", str(REPO / "scripts/brobuddy"), "nope"], capture_output=True, text=True,
                       env={**os.environ, "HOME": str(tmp_path)})
    assert "doctor [--json]" in r.stdout
