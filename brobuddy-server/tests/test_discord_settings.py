"""Master-only Discord settings route, and read-only phone access to shield + knowledge graph."""

from __future__ import annotations

import json
import stat
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from brobuddy_server import discord_bot, pairing
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig

MASTER = "m" * 43
BOT_TOKEN = "SECRET-BOT-TOKEN.abc.def"
OWNER_A, OWNER_B = "111111111111111111", "222222222222222222"


def master(token: str = MASTER) -> dict:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def cfg_path(tmp_path, monkeypatch):
    path = tmp_path / "discord.json"
    monkeypatch.setattr(discord_bot, "CONFIG_PATH", path)
    monkeypatch.setattr(discord_bot, "load_token", lambda: BOT_TOKEN)  # never touch the Keychain
    path.write_text(json.dumps({"owner_user_ids": [OWNER_A], "guild_id": 5, "token": BOT_TOKEN, "extra": {"k": 1}}))
    return path


@pytest.fixture
def app(tmp_path, cfg_path):
    config = ServerConfig()
    config.server.auth_token = MASTER
    application = create_app(config=config)
    application.state.server_state.pairing = pairing.PairingManager(store_path=tmp_path / "pairing.json")
    return application


def device_token(application) -> str:
    p = application.state.server_state.pairing
    return p.redeem(p.code, "test phone", ip="127.0.0.1")[0]


def test_discord_requires_master_token(app):
    client = TestClient(app)
    phone = device_token(app)
    for call in (lambda h: client.get("/api/settings/discord", headers=h),
                 lambda h: client.put("/api/settings/discord", json={"owner_user_ids": [OWNER_B]}, headers=h)):
        assert call({}).status_code == 401
        assert call(master("x" * 43)).status_code == 401
        assert call(master(phone)).status_code == 403
    assert [str(i) for i in json.loads(discord_bot.CONFIG_PATH.read_text())["owner_user_ids"]] == [OWNER_A]  # nothing was written


def test_discord_get_never_returns_token(app):
    body = TestClient(app).get("/api/settings/discord", headers=master()).json()
    assert body["owner_user_ids"] == [OWNER_A]
    assert body["token_configured"] is True and body["bot_configured"] is True
    assert body["guild_id"] == "5" and "text_channel_id" in body and "voice_channel_id" in body
    assert BOT_TOKEN not in json.dumps(body) and "token" not in {k for k in body if k != "token_configured"}


def test_discord_get_without_token_or_owners(app, monkeypatch):
    monkeypatch.setattr(discord_bot, "load_token", lambda: "")
    body = TestClient(app).get("/api/settings/discord", headers=master()).json()
    assert body["token_configured"] is False and body["bot_configured"] is False


@pytest.mark.parametrize("bad", [
    ["123"], ["1" * 16], ["1" * 21], ["abc" * 6], ["١" * 18], [111111111111111111], [None], [True],
    ["9" * 20], "111111111111111111", {"a": 1}, None,
    [str(10 ** 17 + i) for i in range(21)],
])
def test_discord_put_validation(app, cfg_path, bad):
    before = cfg_path.read_text()
    r = TestClient(app).put("/api/settings/discord", json={"owner_user_ids": bad}, headers=master())
    assert r.status_code == 422 and BOT_TOKEN not in r.text
    assert cfg_path.read_text() == before


@pytest.mark.parametrize("body", [{}, {"owner_user_ids": [], "token": "x"}, {"token": "x"}, {"guild_id": "1"}])
def test_discord_put_rejects_other_fields(app, cfg_path, body):
    before = cfg_path.read_text()
    assert TestClient(app).put("/api/settings/discord", json=body, headers=master()).status_code == 422
    assert cfg_path.read_text() == before


def test_discord_put_dedupes_trims_and_limits(app, cfg_path):
    client = TestClient(app)
    ids = [f" {OWNER_B} ", OWNER_A, OWNER_B]
    r = client.put("/api/settings/discord", json={"owner_user_ids": ids}, headers=master())
    assert r.status_code == 200 and r.json()["owner_user_ids"] == [OWNER_B, OWNER_A]
    twenty = [str(10 ** 17 + i) for i in range(20)]
    assert client.put("/api/settings/discord", json={"owner_user_ids": twenty}, headers=master()).status_code == 200
    assert client.put("/api/settings/discord", json={"owner_user_ids": twenty + twenty[:1]},
                      headers=master()).status_code == 422  # max 20 as sent
    assert client.put("/api/settings/discord", json={"owner_user_ids": []}, headers=master()).json()["owner_user_ids"] == []


def test_discord_put_writes_atomically_keeping_other_keys_and_0600(app, cfg_path, monkeypatch):
    cfg_path.chmod(0o644)
    replaced = []
    real_replace = discord_bot.os.replace
    monkeypatch.setattr(discord_bot.os, "replace", lambda a, b: (replaced.append((a, b)), real_replace(a, b))[1])
    r = TestClient(app).put("/api/settings/discord", json={"owner_user_ids": [OWNER_B]}, headers=master())
    assert r.status_code == 200 and BOT_TOKEN not in r.text
    assert len(replaced) == 1 and replaced[0][1] == cfg_path and replaced[0][0] != cfg_path  # temp file + os.replace
    saved = json.loads(cfg_path.read_text())
    assert saved["owner_user_ids"] == [OWNER_B]
    assert saved["token"] == BOT_TOKEN and saved["guild_id"] == 5 and saved["extra"] == {"k": 1}
    assert stat.S_IMODE(cfg_path.stat().st_mode) == 0o600
    assert [p.name for p in cfg_path.parent.glob(".discord-*")] == []  # no temp files left behind


def test_discord_failed_write_keeps_old_file(app, cfg_path, monkeypatch):
    before = cfg_path.read_text()

    def boom(a, b):
        raise OSError("disk full")
    monkeypatch.setattr(discord_bot.os, "replace", boom)
    r = TestClient(app).put("/api/settings/discord", json={"owner_user_ids": [OWNER_B]}, headers=master())
    assert r.status_code == 500 and cfg_path.read_text() == before
    assert [p.name for p in cfg_path.parent.glob(".discord-*")] == []


def test_discord_running_bot_picks_up_new_owners(app, cfg_path):
    bot = app.state.server_state.discord_bot
    assert bot.is_owner(OWNER_A) and not bot.is_owner(OWNER_B)
    r = TestClient(app).put("/api/settings/discord", json={"owner_user_ids": [OWNER_B]}, headers=master())
    assert r.status_code == 200
    assert bot.is_owner(OWNER_B) and not bot.is_owner(OWNER_A)
    TestClient(app).put("/api/settings/discord", json={"owner_user_ids": []}, headers=master())
    assert not bot.is_owner(OWNER_B)  # empty list: nobody commands the bot


def test_bot_startup_save_keeps_unknown_keys(cfg_path):
    discord_bot.DiscordVoiceBot(SimpleNamespace(event_bus=None))
    saved = json.loads(cfg_path.read_text())
    assert saved["token"] == BOT_TOKEN and saved["extra"] == {"k": 1}
    assert stat.S_IMODE(cfg_path.stat().st_mode) == 0o600


# ---- phone read access: shield + knowledge graph -------------------------------------------

@pytest.fixture
def graph_store(tmp_path, monkeypatch):
    from brobuddy_core import knowledge
    store = knowledge.KnowledgeStore(tmp_path / "knowledge.db")
    for path in ("/Users/me/secret-project/notes.md", "/Users/me/other/shot.png"):
        store.record_file(path, run_id="r1")
    monkeypatch.setattr(knowledge, "default_store", lambda: store)
    return store


def test_phone_reads_shield_but_unauthenticated_cannot(app):
    client = TestClient(app)
    assert client.get("/api/security/shield").status_code == 401
    assert client.get("/api/security/shield", headers=master("x" * 43)).status_code == 401
    for headers in (master(), master(device_token(app))):
        r = client.get("/api/security/shield", headers=headers)
        assert r.status_code == 200 and "blocked_injections" in r.json()


def test_phone_graph_hides_absolute_paths_master_keeps_them(app, graph_store):
    client = TestClient(app)
    assert client.get("/api/knowledge/graph").status_code == 401
    full = client.get("/api/knowledge/graph", headers=master()).json()
    assert {n["id"] for n in full["nodes"]} == {"file:/Users/me/secret-project/notes.md", "file:/Users/me/other/shot.png"}
    phone = client.get("/api/knowledge/graph", headers=master(device_token(app)))
    assert phone.status_code == 200
    body = phone.json()
    assert "/Users" not in phone.text and "secret-project" not in phone.text
    assert sorted((n["label"], n["kind"]) for n in body["nodes"]) == [("notes.md", "file"), ("shot.png", "image")]
    ids = {n["id"] for n in body["nodes"]}
    assert len(ids) == 2 and all(i.startswith("file:") for i in ids)
    assert len(body["edges"]) == 1 and {body["edges"][0]["source"], body["edges"][0]["target"]} == ids
    assert body == client.get("/api/knowledge/graph", headers=master(device_token(app))).json()  # stable ids
    assert client.get("/api/knowledge/graph?limit=1001", headers=master(device_token(app))).status_code == 422


def test_phone_stays_read_only_for_security_and_knowledge(app):
    client = TestClient(app)
    phone = master(device_token(app))
    assert client.post("/api/knowledge/graph", headers=phone).status_code == 405
    assert client.put("/api/security/shield", headers=phone).status_code == 405
