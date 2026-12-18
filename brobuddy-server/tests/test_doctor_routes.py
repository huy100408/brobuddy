"""GET /api/doctor and the support bundle: master token only, fakes for every probe, nothing secret out."""
from __future__ import annotations

import io
import json
import zipfile
from unittest.mock import patch

from fastapi.testclient import TestClient

from brobuddy_core import doctor
from tests.test_auth_hardening import MASTER, app, device_token, master  # noqa: F401  (fixture)


def fake_probes(request, ai):
    async def ai_test():
        return {"success": True, "provider": "ollama", "latency_ms": 42}
    return doctor.Probes(server_up=lambda: True, running_version=lambda: "v1", installed_version=lambda: "v1",
                         host=lambda: request.app.state.server_state.config.server.host,
                         ai_test=ai_test if ai else None,
                         permissions=lambda: {"screen_recording": False, "accessibility": True, "input_monitoring": True},
                         voice=lambda: (False, None), disk_free=lambda: 40 * doctor.GB,
                         update=lambda: {"reachable": True, "signature_ok": True, "version": "v2", "skew_seconds": 1},
                         keychain=lambda: "found")


def test_doctor_is_master_only(app):  # noqa: F811
    client = TestClient(app)
    assert client.get("/api/doctor").status_code == 401
    assert client.get("/api/doctor", headers=master(device_token(app))).status_code == 403
    for path in ("/api/support/preview", "/api/support/bundle"):
        assert client.post(path, json={}).status_code == 401
        assert client.post(path, json={}, headers=master(device_token(app))).status_code == 403


def test_doctor_results(app):  # noqa: F811
    client = TestClient(app)
    with patch("brobuddy_server.routes.doctor.probes", fake_probes):
        res = client.get("/api/doctor?app_version=v0", headers=master())
        quick = client.get("/api/doctor?ai=0&network=0", headers=master())
    assert res.status_code == 200
    data = res.json()
    status = {c["id"]: c["status"] for c in data["checks"]}
    assert data["overall"] == "fail" and status["screen_recording"] == "fail" and status["ai"] == "ok"
    assert status["server"] == "warn"  # app v0 vs server v1
    assert status["voice_model"] == "warn" and status["loopback"] == "ok"
    assert MASTER not in res.text
    q = {c["id"]: c["status"] for c in quick.json()["checks"]}
    assert q["ai"] == "skip" and q["updates"] == "skip"


def test_support_preview_and_zip_redacted(app, tmp_path, monkeypatch):  # noqa: F811
    monkeypatch.setenv("HOME", str(tmp_path))
    log = tmp_path / "Library/Application Support/BroBuddy/server"
    log.mkdir(parents=True)
    (log / "server.stderr.log").write_text(f"token={MASTER}\nopen {tmp_path}/Documents\nsk-ant-api03-{'z' * 40}\n")
    client = TestClient(app)
    body = {"crash_contents": False, "app": {"version": "v1", "settings": {"apiKey": "sk-" + "q" * 40, "theme": "sky"}},
            "doctor": {"overall": "ok", "checks": [{"id": "x", "status": "ok", "title": "T", "detail": f"{tmp_path}/a"}]}}
    with patch("brobuddy_core.support_bundle.app_log", lambda *a, **k: "app hello"):
        prev = client.post("/api/support/preview", json=body, headers=master())
        z = client.post("/api/support/bundle", json=body, headers=master())
    assert prev.status_code == 200 and z.status_code == 200
    names = [f["name"] for f in prev.json()["files"]]
    assert "logs/server.stderr.log" in names and "settings.json" in names and "logs/app.log" in names
    assert "[ok] T: ~/a" in prev.json()["summary"]
    assert z.headers["content-type"] == "application/zip"
    with zipfile.ZipFile(io.BytesIO(z.content)) as archive:
        everything = "".join(archive.read(n).decode() for n in archive.namelist())
    assert MASTER not in everything and str(tmp_path) not in everything and "sk-ant" not in everything
    assert "q" * 40 not in everything and '"theme": "sky"' in everything


def test_support_rejects_bad_bodies(app):  # noqa: F811
    client = TestClient(app)
    for bad in ([1], {"crash_contents": "yes"}, {"doctor": [1]}):
        assert client.post("/api/support/preview", json=bad, headers=master()).status_code == 422
    big = {"app": {"settings": {"x": "y" * (600 * 1024)}}}
    assert client.post("/api/support/preview", json=big, headers=master()).status_code == 413


def test_router_say_hi_flag(app):  # noqa: F811
    client = TestClient(app)
    seen = {}

    async def run_test(**kw):
        seen.update(kw)
        return {"success": True, "reply": "Hi friend!"}

    rs = app.state.server_state.provider_settings.router
    with patch.object(rs, "run_test", run_test):
        res = client.post("/api/settings/router/test", json={"provider": "auto", "say_hi": True}, headers=master())
        assert res.status_code == 200 and seen["say_hi"] is True
        assert client.post("/api/settings/router/test", json={"tier": "normal", "say_hi": True}, headers=master()).status_code == 200
        assert client.post("/api/settings/router/test", json={"provider": "auto", "say_hi": "yes"}, headers=master()).status_code == 422
    assert json.loads(res.text)["reply"] == "Hi friend!"
