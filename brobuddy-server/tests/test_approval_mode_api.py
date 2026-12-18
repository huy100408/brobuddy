"""Wave 5 approval mode: master-only route and WS message, persistence, migration, status fields."""
from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_server import pairing
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from brobuddy_server.app import create_app
from brobuddy_server.auth import DEVICE, MASTER
from brobuddy_server.config import ServerConfig
from brobuddy_server.settings import ProviderSettings

TOKEN = "m" * 43


class Secrets:
    def get(self, account):
        return None

    def set(self, account, value):
        pass

    def delete(self, account):
        pass


@pytest.fixture
def app(tmp_path):
    config = ServerConfig()
    config.server.auth_token = TOKEN
    application = create_app(config=config)
    state = application.state.server_state
    state.pairing = pairing.PairingManager(store_path=tmp_path / "pairing.json")
    state.provider_settings = ProviderSettings(agent=state.agent, manager=state.agent_ws_manager,
                                               path=tmp_path / "provider-settings.json", secret_store=Secrets())
    return application


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def test_default_is_auto_and_master_can_switch(app, tmp_path):
    client = TestClient(app)
    state = app.state.server_state
    assert client.get("/api/settings", headers=bearer(TOKEN)).json()["approval_mode"] == "auto"
    assert state.agent.gatekeeper.approval_mode == "auto"
    resp = client.put("/api/settings/approval-mode", json={"mode": "full"}, headers=bearer(TOKEN))
    assert resp.status_code == 200 and resp.json() == {"approval_mode": "full"}
    assert state.agent.gatekeeper.approval_mode == "full"
    assert json.loads((tmp_path / "provider-settings.json").read_text())["approval_mode"] == "full"
    reloaded = ProviderSettings(agent=state.agent, manager=state.agent_ws_manager,
                                path=tmp_path / "provider-settings.json", secret_store=Secrets())
    assert reloaded.approval_mode == "full"


def test_paired_phone_cannot_switch(app):
    client = TestClient(app)
    p = app.state.server_state.pairing
    phone = p.redeem(p.code, "test phone", ip="127.0.0.1")[0]
    for mode in ("full", "safe", "auto"):
        assert client.put("/api/settings/approval-mode", json={"mode": mode}, headers=bearer(phone)).status_code == 403
    assert client.put("/api/settings/approval-mode", json={"mode": "full"}).status_code == 401
    assert app.state.server_state.agent.gatekeeper.approval_mode == "auto"


def test_bad_bodies_are_422(app):
    client = TestClient(app)
    for body in ({"mode": "yolo"}, {"mode": "full", "x": 1}, {}):
        assert client.put("/api/settings/approval-mode", json=body, headers=bearer(TOKEN)).status_code == 422


def test_settings_put_cannot_change_it(app):
    client = TestClient(app)
    current = client.get("/api/settings", headers=bearer(TOKEN)).json()
    client.put("/api/settings", json={**current, "approval_mode": "full", "auto_approve": True}, headers=bearer(TOKEN))
    assert app.state.server_state.agent.gatekeeper.approval_mode == "auto"
    assert app.state.server_state.agent.gatekeeper.auto_approve is False


@pytest.mark.parametrize("saved,mode", [({"turbo_mode": True}, "auto"), ({"auto_approve": True}, "auto"),
                                        ({"strict_mode": True}, "safe"), ({}, "auto"),
                                        ({"approval_mode": "safe"}, "safe")])
def test_migration_from_old_switches(app, tmp_path, saved, mode):
    state = app.state.server_state
    path = tmp_path / "old.json"
    path.write_text(json.dumps({"base_url": "https://api.openai.com/v1", "protocol": "openai", "model": "m",
                                "computer_use_enabled": True, **saved}))
    s = ProviderSettings(agent=state.agent, manager=state.agent_ws_manager, path=path, secret_store=Secrets())
    assert s.public()["approval_mode"] == mode and state.agent.gatekeeper.approval_mode == mode
    assert state.agent.gatekeeper.turbo_mode is False and state.agent.gatekeeper.auto_approve is False


class WS:
    def __init__(self, kind):
        self.sent = []
        self.state = SimpleNamespace(auth_kind=kind)

    async def accept(self, subprotocol=None):
        pass

    async def send_text(self, text):
        self.sent.append(json.loads(text))


def test_ws_status_carries_mode_and_only_master_sets_it(app):
    state = app.state.server_state

    async def go():
        manager = AgentWebSocketManager(ApprovalManager(), agent=state.agent, server_state=state)
        phone, mac = WS(DEVICE), WS(MASTER)
        await manager.connect(phone)
        await manager.connect(mac)
        assert phone.sent[0]["approval_mode"] == "auto"
        await manager.handle_message(phone, {"type": "set_approval_mode", "mode": "full"})
        assert phone.sent[-1]["type"] == "error" and state.agent.gatekeeper.approval_mode == "auto"
        await manager.handle_message(mac, {"type": "set_approval_mode", "mode": "nope"})
        assert mac.sent[-1]["type"] == "error"
        await manager.handle_message(mac, {"type": "set_approval_mode", "mode": "safe"})
        assert state.agent.gatekeeper.approval_mode == "safe"
        assert phone.sent[-1] == {"type": "approval_mode", "approval_mode": "safe"}
        await manager.broadcast_json({"type": "status", "status": "idle"})
        assert phone.sent[-1]["approval_mode"] == "safe"
    asyncio.run(go())
