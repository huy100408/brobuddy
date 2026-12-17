"""Auth hardening contract: random never-overwritten token, header-only credentials,
Origin/Host/peer gate, opt-in remote access, single-use pairing with revocable device
tokens, the saved-key origin rule, paired chat and the Discord owner gate."""

from __future__ import annotations

import asyncio
import os
import re
import stat
import sys
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

import pytest
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from brobuddy_server import config as server_config
from brobuddy_server import discord_bot, pairing
from brobuddy_server.app import create_app
from brobuddy_server.config import ConfigError, ServerConfig, effective_bind_host
from brobuddy_server.settings import ProviderSettings
from tests.test_settings import InMemorySecretStore, test_app  # noqa: F401  (fixture)

MASTER = "m" * 43
LEGACY_DEFAULT = "jarvis-dev-token"


def master(token: str = MASTER) -> dict:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def app(tmp_path):
    cfg = ServerConfig()
    cfg.server.auth_token = MASTER
    application = create_app(config=cfg)
    state = application.state.server_state
    state.pairing = pairing.PairingManager(store_path=tmp_path / "pairing.json")
    state.provider_settings = ProviderSettings(agent=state.agent, manager=state.agent_ws_manager,
                                               path=tmp_path / "provider-settings.json",
                                               secret_store=InMemorySecretStore())
    return application


def device_token(application) -> str:
    p = application.state.server_state.pairing
    return p.redeem(p.code, "test phone", ip="127.0.0.1")[0]


def remote_client(application) -> TestClient:
    return TestClient(application, base_url="http://mac.example.ts.net", client=("192.0.2.10", 50000))


# ---- token creation and persistence ------------------------------------------------

def test_no_default_token_random_file_0600(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    for name in ("BROBUDDY_SERVER_TOKEN", "JARVIS_SERVER_TOKEN"):
        monkeypatch.delenv(name, raising=False)
    mirrored = []
    monkeypatch.setattr(server_config, "mirror_token_to_keychain", mirrored.append)
    token = ServerConfig.load().server.auth_token
    token_file = tmp_path / ".brobuddy" / "server_token"
    assert len(token) >= 43 and token != LEGACY_DEFAULT
    assert token_file.read_text() == token
    assert stat.S_IMODE(token_file.stat().st_mode) == 0o600
    assert mirrored == [token]  # mirrored to the Keychain once, on creation
    assert ServerConfig.load().server.auth_token == token  # persisted, never overwritten
    assert mirrored == [token]


def test_strong_saved_token_is_kept_and_legacy_default_regenerated(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.delenv("BROBUDDY_SERVER_TOKEN", raising=False)
    token_file = tmp_path / ".brobuddy" / "server_token"
    token_file.parent.mkdir()
    token_file.write_text("s" * 40)
    assert server_config.resolve_or_create_token() == "s" * 40
    for weak in (LEGACY_DEFAULT, "", "short-token"):
        token_file.write_text(weak)
        fresh = server_config.resolve_or_create_token()
        assert fresh != weak and len(fresh) >= 43
        assert token_file.read_text() == fresh


def test_pre_rename_token_file_is_carried_over(tmp_path):
    legacy = tmp_path / ".jarvis" / "server_token"
    legacy.parent.mkdir()
    legacy.write_text("j" * 40)
    assert server_config.resolve_or_create_token(home=tmp_path) == "j" * 40
    assert (tmp_path / ".brobuddy" / "server_token").read_text() == "j" * 40


@pytest.mark.parametrize("weak", [LEGACY_DEFAULT, "too-short-token"])
def test_explicit_legacy_or_short_token_is_fatal(tmp_path, monkeypatch, weak):
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("BROBUDDY_SERVER_TOKEN", weak)
    with pytest.raises(ConfigError):
        ServerConfig.load()
    from brobuddy_server import __main__ as cli
    monkeypatch.setattr(sys, "argv", ["brobuddy-server", "token"])
    with pytest.raises(SystemExit) as exit_info:
        cli.main()
    assert exit_info.value.code == 2
    monkeypatch.delenv("BROBUDDY_SERVER_TOKEN")
    monkeypatch.setattr(sys, "argv", ["brobuddy-server", "serve", "--token", weak])
    with pytest.raises(SystemExit) as exit_info:
        cli.main()
    assert exit_info.value.code == 2


def test_no_legacy_literal_left_in_server_source():
    src = os.path.join(os.path.dirname(__file__), "..", "src")
    for root, _dirs, files in os.walk(src):
        for name in files:
            if name.endswith((".py", ".js", ".html")):
                with open(os.path.join(root, name), encoding="utf-8") as handle:
                    assert LEGACY_DEFAULT not in handle.read(), name


# ---- transport: headers and subprotocol only ------------------------------------------

def test_header_tokens_accepted_query_token_rejected(app):
    client = TestClient(app)
    assert client.post("/api/auth/verify", headers=master()).status_code == 200
    for name in ("X-BroBuddy-Token", "X-Jarvis-Token"):
        assert client.post("/api/auth/verify", headers={name: MASTER}).status_code == 200
    assert client.post(f"/api/auth/verify?token={MASTER}").status_code == 401
    assert client.post("/api/auth/verify", headers=master("x" * 43)).status_code == 401


@pytest.mark.parametrize("path", ["/ws/agent", "/ws/screen"])
def test_ws_query_token_rejected(app, path):
    client = TestClient(app)
    with pytest.raises(WebSocketDisconnect) as closed:
        with client.websocket_connect(f"ws://127.0.0.1{path}?token={MASTER}"):
            pass
    assert closed.value.code == 4401


def test_ws_header_and_subprotocol_accepted(app):
    client = TestClient(app)
    with client.websocket_connect("ws://127.0.0.1/ws/agent", headers=master()) as ws:
        assert ws.receive_json()["type"] == "connected"
    with client.websocket_connect("ws://127.0.0.1/ws/agent", subprotocols=["brobuddy.v1", f"token.{MASTER}"]) as ws:
        assert ws.accepted_subprotocol == "brobuddy.v1"  # never echoes the token
        assert ws.receive_json()["type"] == "connected"


# ---- Origin, Host and peer gate --------------------------------------------------------

def test_foreign_origin_rejected_on_http(app):
    client = TestClient(app)
    assert client.get("/api/health", headers={"Origin": "https://evil.example"}).status_code == 403
    assert client.post("/api/auth/verify", headers={**master(), "Origin": "https://evil.example"}).status_code == 403
    assert client.options("/api/auth/verify", headers={"Origin": "null",
                                                       "Access-Control-Request-Method": "POST"}).status_code == 403
    ok = client.post("/api/auth/verify", headers={**master(), "Origin": "http://127.0.0.1:20129"})
    assert ok.status_code == 200
    assert ok.headers["access-control-allow-origin"] == "http://127.0.0.1:20129"
    assert client.get("/api/health", headers={"Origin": "http://127.0.0.1"}).status_code == 200  # same origin


@pytest.mark.parametrize("path", ["/ws/agent", "/ws/screen"])
def test_foreign_origin_rejected_on_websockets_before_accept(app, path):
    client = TestClient(app)
    with pytest.raises(WebSocketDisconnect) as closed:
        with client.websocket_connect(f"ws://127.0.0.1{path}",
                                      headers={**master(), "Origin": "https://evil.example"}):
            pass
    assert closed.value.code == 1008


@pytest.mark.parametrize("host", ["evil.example", "evil.example:20129", "mac.example.ts.net", "192.0.2.55",
                                  "127.0.0.1:20129; script-src *"])
def test_bad_host_rejected(app, host):
    client = TestClient(app)
    assert client.get("/api/health", headers={"Host": host}).status_code == 403
    with pytest.raises(WebSocketDisconnect) as closed:
        with client.websocket_connect("ws://127.0.0.1/ws/agent", headers={**master(), "Host": host}):
            pass
    assert closed.value.code == 1008
    for good in ("localhost:20129", "127.0.0.1", "[::1]:20129"):
        assert client.get("/api/health", headers={"Host": good}).status_code == 200


# ---- bind and remote access -------------------------------------------------------------

def test_default_bind_is_loopback():
    assert ServerConfig().server.host == "127.0.0.1"
    assert effective_bind_host("127.0.0.1", False) == "127.0.0.1"
    assert effective_bind_host("0.0.0.0", False) == "127.0.0.1"  # old launchers pass 0.0.0.0
    assert effective_bind_host("127.0.0.1", True) == "0.0.0.0"
    assert ServerConfig().server.cors_origins == []


def test_remote_access_toggle(app, tmp_path):
    local = TestClient(app)
    phone = device_token(app)
    remote = remote_client(app)
    # Off by default: other computers are refused before auth.
    assert local.get("/api/settings/remote-access", headers=master()).json()["enabled"] is False
    assert remote.get("/api/health").status_code == 403
    assert remote.post("/api/auth/verify", headers=master(phone)).status_code == 403
    # Only the master token (this computer) can change it.
    assert local.put("/api/settings/remote-access", json={"enabled": True}, headers=master(phone)).status_code == 403
    assert local.put("/api/settings/remote-access", json={"enabled": "yes"}, headers=master()).status_code == 422
    view = local.put("/api/settings/remote-access", json={"enabled": True}, headers=master()).json()
    assert view["enabled"] is True and view["requires_restart"] is True and isinstance(view["addresses"], list)
    assert ProviderSettings.stored_remote_access(tmp_path / "provider-settings.json") is True
    # Remote peers may use device tokens only, never the master token.
    assert remote.post("/api/auth/verify", headers=master(phone)).status_code == 200
    assert remote.post("/api/auth/verify", headers=master()).status_code == 401
    assert remote.get("/api/settings/remote-access", headers=master(phone)).status_code == 403
    # A proxied local request (Tailscale serve, Funnel) is not "this computer" either.
    assert local.post("/api/auth/verify", headers={**master(), "X-Forwarded-For": "192.0.2.10"}).status_code == 401
    # Off again: blocked immediately, no restart needed for that.
    local.put("/api/settings/remote-access", json={"enabled": False}, headers=master())
    assert remote.post("/api/auth/verify", headers=master(phone)).status_code == 403


# ---- pairing -------------------------------------------------------------------------------

def test_pairing_code_single_use_and_expiry(tmp_path):
    p = pairing.PairingManager(store_path=tmp_path / "pairing.json")
    code = p.code
    assert re.fullmatch(r"\d{6}", code) and p.code_expires_at - time.time() <= pairing.CODE_TTL_SECONDS
    token, expires_at = p.redeem(code, "phone", ip="10.0.0.2")
    assert p.verify_device_token(token) and expires_at - time.time() > 29 * 24 * 3600
    assert token not in (tmp_path / "pairing.json").read_text()  # only the hash is stored
    assert stat.S_IMODE((tmp_path / "pairing.json").stat().st_mode) == 0o600
    assert p.redeem(code, "second phone", ip="10.0.0.3") is None  # single use
    code = p.code
    p._code_expires_at = time.time() - 1
    assert p.redeem(code, "late phone", ip="10.0.0.4") is None  # expired


def test_pairing_lockout_and_code_cap(tmp_path):
    p = pairing.PairingManager(store_path=tmp_path / "pairing.json")
    code = p.code
    wrong = "000000" if code != "000000" else "111111"
    for _ in range(pairing.MAX_FAILED_PER_IP):
        assert p.redeem_status(wrong, "x", ip="10.0.0.9")[0] == pairing.INVALID
    assert p.redeem_status(code, "x", ip="10.0.0.9")[0] == pairing.LOCKED  # even the right code
    assert p.redeem_status(code, "x", ip="10.0.0.8")[0] == pairing.OK
    # Many addresses together get at most MAX_FAILED_PER_CODE guesses at one code.
    code = p.code
    wrong = "000000" if code != "000000" else "111111"
    for i in range(pairing.MAX_FAILED_PER_CODE):
        p.redeem_status(wrong, "x", ip=f"10.1.0.{i}")
    assert p.redeem_status(code, "x", ip="10.2.0.1")[0] == pairing.INVALID


def test_pairing_routes_lockout_and_device_revoke(app):
    local = TestClient(app)
    code = local.get("/api/pairing/code", headers=master()).json()["code"]
    wrong = "000000" if code != "000000" else "111111"
    for _ in range(pairing.MAX_FAILED_PER_IP):
        assert local.post("/api/pairing/redeem", json={"code": wrong}).status_code == 401
    assert local.post("/api/pairing/redeem", json={"code": code}).status_code == 429

    phone = TestClient(app, client=("127.0.0.2", 50000))
    token = phone.post("/api/pairing/redeem", json={"code": code, "device_name": "Bro's iPhone"}).json()["token"]
    devices = local.get("/api/pairing/devices", headers=master()).json()["devices"]
    assert [d["device_name"] for d in devices] == ["Bro's iPhone"] and token not in str(devices)
    assert local.get("/api/pairing/devices", headers=master(token)).status_code == 403  # admin is master-only
    assert local.get("/api/pairing/code", headers=master(token)).status_code == 403
    assert local.post("/api/auth/verify", headers=master(token)).status_code == 200
    assert local.delete(f"/api/pairing/devices/{devices[0]['id']}", headers=master()).json()["status"] == "revoked"
    assert local.post("/api/auth/verify", headers=master(token)).status_code == 401
    assert local.delete(f"/api/pairing/devices/{devices[0]['id']}", headers=master()).status_code == 404


# ---- H2: the saved provider key only goes back to the saved provider ---------------------

def test_saved_key_reused_only_for_same_provider_origin(test_app):  # noqa: F811
    settings = test_app.state.server_state.provider_settings
    settings.save({"base_url": "https://api.saved.example/v1", "protocol": "openai", "model": "m",
                   "computer_use_enabled": False, "api_key": "saved-secret-key"})
    built = []

    class FakeClient:
        def __init__(self, base_url, protocol, model, api_key, **_kw):
            built.append((base_url, api_key))
            self.model, self.api_key = model, api_key

        async def test(self):
            return True

        async def models(self):
            return []

    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}
    with patch("brobuddy_core.provider.ProviderClient", FakeClient), \
            patch("brobuddy_server.settings.ProviderClient", FakeClient):
        for path in ("/api/settings/test", "/api/settings/models"):
            for other in ("https://evil.example/v1", "https://api.saved.example:8443/v1", "http://127.0.0.1:9/v1"):
                response = client.post(path, json={"base_url": other}, headers=headers)
                assert response.status_code == 422, (path, other)
            assert all(key != "saved-secret-key" or url.startswith("https://api.saved.example/")
                       for url, key in built)
            assert client.post(path, json={"base_url": "https://api.saved.example/v2"}, headers=headers).status_code == 200
            assert built[-1] == ("https://api.saved.example/v2", "saved-secret-key")
            ok = client.post(path, json={"base_url": "https://other.example/v1", "api_key": "draft"}, headers=headers)
            assert ok.status_code == 200 and built[-1][1] == "draft"


def test_pairing_is_sufficient_for_chat_and_revocation_is_enforced(app):
    local, remote = TestClient(app), remote_client(app)
    assert local.put("/api/settings/remote-access", headers=master(), json={"enabled": True}).status_code == 200
    info = local.get("/api/pairing/code", headers=master()).json()
    assert "code=" in info["pairing_uri"]
    data = {"code": info["code"], "device_name": "phone"}
    result = remote.post("/api/pairing/redeem", json=data)
    assert result.status_code == 200
    assert remote.post("/api/pairing/redeem", json=data).status_code == 401
    headers = master(result.json()["token"])
    assert remote.get("/api/pairing/code", headers=headers).status_code == 403
    manager = app.state.server_state.agent_ws_manager
    with patch.object(manager.agent, "execute_task", return_value="done") as run:
        with remote.websocket_connect("ws://mac.example.ts.net/ws/agent", headers=headers) as ws:
            assert ws.receive_json()["type"] == "connected"
            ws.send_json({"type": "command", "text": "hello", "conversation_id": "test"})
            assert ws.receive_json()["type"] == "status"
            assert ws.receive_json()["result"] == "done"
            assert ws.receive_json()["status"] == "idle"
            run.assert_awaited_once()
            device = local.get("/api/pairing/devices", headers=master()).json()["devices"][0]
            assert local.delete("/api/pairing/devices/" + device["id"], headers=master()).status_code == 200
            ws.send_json({"type": "ping"})
            with pytest.raises(WebSocketDisconnect):
                ws.receive_json()
    assert remote.post("/api/agent/command", headers=headers, json={"command": "hello"}).status_code == 401
    assert remote.get("/api/memory", headers=headers).status_code == 401
    with pytest.raises(WebSocketDisconnect):
        with remote.websocket_connect("ws://mac.example.ts.net/ws/agent", headers=headers):
            pytest.fail("revoked device was accepted")


# ---- HUD ----------------------------------------------------------------------------------

def test_hud_csp_has_no_inline_script_allowance(app):
    response = TestClient(app).get("/hud")
    csp = response.headers["content-security-policy"]
    script_src = re.search(r"script-src ([^;]+)", csp).group(1)
    assert "'unsafe-inline'" not in script_src and "'sha256-" in script_src
    assert "ws://127.0.0.1" in csp and "frame-ancestors 'none'" in csp


# ---- H5: Discord owner gate --------------------------------------------------------------

class FakeChannel:
    def __init__(self, channel_id):
        self.id, self.sent = channel_id, []

    async def send(self, text):
        self.sent.append(text)


@pytest.fixture
def bot(tmp_path, monkeypatch):
    monkeypatch.setattr(discord_bot, "CONFIG_PATH", tmp_path / "discord.json")
    (tmp_path / "discord.json").write_text('{"owner_user_ids": ["111", 222, "junk"]}')
    instance = discord_bot.DiscordVoiceBot(SimpleNamespace(event_bus=None))
    instance._handle_utterance = AsyncMock()
    return instance


def _message(bot_instance, author_id, text="open safari"):
    channel = FakeChannel(bot_instance.cfg["text_channel_id"])
    return SimpleNamespace(author=SimpleNamespace(bot=False, id=author_id), content=text, channel=channel,
                           guild=SimpleNamespace(id=bot_instance.cfg["guild_id"]))


def test_discord_owner_gate_text(bot):
    assert bot.cfg["owner_user_ids"] == [111, 222]
    stranger = _message(bot, 999)
    asyncio.run(bot.on_text_message(stranger))
    asyncio.run(bot.on_text_message(stranger))
    bot._handle_utterance.assert_not_awaited()
    assert len(stranger.channel.sent) == 1 and "owner" in stranger.channel.sent[0]  # polite, once
    owner = _message(bot, 222)
    asyncio.run(bot.on_text_message(owner))
    bot._handle_utterance.assert_awaited_once()


def test_discord_owner_gate_voice_and_no_owner_config(bot, tmp_path):
    queued = []
    bot._loop = SimpleNamespace(call_soon_threadsafe=lambda fn, uid, pcm: queued.append(uid))
    frame = SimpleNamespace(pcm=b"\x01\x00" * 8, packet=None)
    bot._on_voice(SimpleNamespace(id=999, bot=False), frame)
    bot._on_voice(SimpleNamespace(id=111, bot=False), frame)
    assert queued == [111]
    # An unknown speaker is never guessed when more than one person is in the channel.
    me = SimpleNamespace(id=1)
    channel = SimpleNamespace(members=[SimpleNamespace(id=111, bot=False), SimpleNamespace(id=999, bot=False), me])
    guild = SimpleNamespace(voice_client=SimpleNamespace(channel=channel), me=me)
    bot._bot = SimpleNamespace(get_guild=lambda _id: guild)
    assert bot._guess_speaker() is None
    (tmp_path / "discord.json").write_text("{}")
    assert discord_bot.load_config()["owner_user_ids"] == []
    bot.cfg = discord_bot.load_config()
    assert not bot.is_owner(111)  # no owners configured: nobody can command the bot
