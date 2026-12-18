"""/api/privacy: master token only, live facts, per-category deletion on temp dirs."""
from __future__ import annotations

import sqlite3

import pytest
from fastapi.testclient import TestClient

from tests.test_auth_hardening import app, device_token, master  # noqa: F401  (fixture)


@pytest.fixture
def home(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    support = tmp_path / "Library" / "Application Support" / "BroBuddy"
    (support / "core").mkdir(parents=True)
    (support / "core" / "memory.json").write_text('{"accounts":{}}')
    (support / "reminders").mkdir()
    (support / "reminders" / "a.json").write_text("{}")
    (support / "voice-cache").mkdir()
    (support / "voice-cache" / "x.wav").write_bytes(b"1234")
    (support / "server").mkdir()
    (support / "server" / "provider-settings.json").write_text("{}")
    data = tmp_path / ".brobuddy"
    (data / "macros").mkdir(parents=True)
    (data / "macros" / "m.buddy").write_text("x")
    (data / "server_token").write_text("secret")
    (data / "audit.jsonl").write_text("{}\n")
    with sqlite3.connect(data / "brobuddy.db") as c:
        c.execute("CREATE TABLE files (path TEXT)")
        c.execute("CREATE TABLE security_events (id TEXT)")
        c.execute("INSERT INTO files VALUES ('/a')")
        c.execute("INSERT INTO security_events VALUES ('e')")
    return tmp_path


def test_auth_401_and_device_403(app, home):  # noqa: F811
    client = TestClient(app)
    assert client.get("/api/privacy").status_code == 401
    assert client.delete("/api/privacy/memory?confirm=true").status_code == 401
    dev = master(device_token(app))
    assert client.get("/api/privacy", headers=dev).status_code == 403
    assert client.delete("/api/privacy/memory?confirm=true", headers=dev).status_code == 403


def test_live_picture(app, home):  # noqa: F811
    res = TestClient(app).get("/api/privacy", headers=master())
    assert res.status_code == 200
    body = res.json()
    cats = {c["id"]: c for c in body["categories"]}
    assert cats["chats"]["client_side"] is True
    assert cats["memory"]["paths"][0] == "~/Library/Application Support/BroBuddy/core/memory.json"
    assert cats["voice_cache"]["bytes"] == 4 and cats["documents"]["items"] == 1
    assert body["voice"]["stt"] == "apple" and body["voice"]["stt_uploaded"] is None  # no model installed
    assert body["voice"]["tts_cloud"] is False
    assert body["telemetry"] is False and "keychain" in body["never_leaves"]
    assert "secret" not in res.text and str(home) not in res.text


def test_fish_key_means_cloud_voice(app, home):  # noqa: F811
    app.state.server_state.provider_settings._data["fish_secret_account"] = "fish-x"
    voice = TestClient(app).get("/api/privacy", headers=master()).json()["voice"]
    assert voice["tts_cloud"] and voice["tts_cloud_name"] == "Fish Audio" and voice["tts_cloud_when"] == "vietnamese"


def test_delete_needs_confirm_and_known_category(app, home):  # noqa: F811
    client = TestClient(app)
    assert client.delete("/api/privacy/memory", headers=master()).status_code == 422
    assert TestClient(app).delete("/api/privacy/nope?confirm=true", headers=master()).status_code == 404
    assert TestClient(app).delete("/api/privacy/provider-settings?confirm=true", headers=master()).status_code == 404
    assert (home / "Library/Application Support/BroBuddy/core/memory.json").exists()


@pytest.mark.parametrize("cat,gone", [("memory", "Library/Application Support/BroBuddy/core/memory.json"),
                                      ("reminders", "Library/Application Support/BroBuddy/reminders/a.json"),
                                      ("voice_cache", "Library/Application Support/BroBuddy/voice-cache/x.wav"),
                                      ("macros", ".brobuddy/macros/m.buddy"), ("logs", ".brobuddy/audit.jsonl")])
def test_delete_category(app, home, cat, gone):  # noqa: F811
    res = TestClient(app).delete(f"/api/privacy/{cat}?confirm=true", headers=master())
    assert res.status_code == 200 and res.json()["deleted_items"] >= 1
    assert not (home / gone).exists()
    # secrets and settings are never touched
    assert (home / ".brobuddy/server_token").read_text() == "secret"
    assert (home / "Library/Application Support/BroBuddy/server/provider-settings.json").exists()


def test_documents_delete_keeps_security_events(app, home):  # noqa: F811
    res = TestClient(app).delete("/api/privacy/documents?confirm=true", headers=master())
    assert res.json()["deleted_items"] == 1
    with sqlite3.connect(home / ".brobuddy/brobuddy.db") as c:
        assert c.execute("SELECT COUNT(*) FROM files").fetchone()[0] == 0
        assert c.execute("SELECT COUNT(*) FROM security_events").fetchone()[0] == 1


def test_symlink_not_followed(app, home, tmp_path_factory):  # noqa: F811
    outside = tmp_path_factory.mktemp("outside")
    (outside / "keep.txt").write_text("keep")
    (home / "Library/Application Support/BroBuddy/reminders/link").symlink_to(outside)
    TestClient(app).delete("/api/privacy/reminders?confirm=true", headers=master())
    assert (outside / "keep.txt").read_text() == "keep"


def test_whisper_model_means_local_speech(app, home, tmp_path, monkeypatch):  # noqa: F811
    model = tmp_path / "w.bin"
    model.write_bytes(b"x")
    from brobuddy_core.voice import transcription
    monkeypatch.setattr(transcription, "_whisper_model_path", lambda: model)
    voice = TestClient(app).get("/api/privacy", headers=master()).json()["voice"]
    assert voice["stt"] == "local-whisper" and voice["stt_uploaded"] is False


def test_website_privacy_pages_list_every_real_path(app, home):  # noqa: F811
    """The static pages cannot drift from the folders the server really reports."""
    from pathlib import Path
    root = Path(__file__).resolve().parents[2] / "website/public"
    pages = [(root / "privacy.html").read_text(), (root / "vi/quyen-rieng-tu.html").read_text()]
    cats = TestClient(app).get("/api/privacy", headers=master()).json()["categories"]
    paths = {p for c in cats for p in c["paths"]}
    assert len(paths) >= 8
    for page in pages:
        for p in paths:
            assert p in page, p
