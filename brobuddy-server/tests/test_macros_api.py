import json
import pytest
from fastapi.testclient import TestClient
from brobuddy_core.macros import packs
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


@pytest.fixture
def api(monkeypatch, tmp_path):
    monkeypatch.setenv("HOME", str(tmp_path))
    config = ServerConfig()
    config.server.auth_token = "m" * 43
    app = create_app(config)
    state = app.state.server_state
    from unittest.mock import AsyncMock
    monkeypatch.setattr(state.agent, "_say", AsyncMock())
    state.core_config.computer_use_enabled = True
    state.core_config.safe_mode = False
    state.gatekeeper.auto_approve = True
    state.gatekeeper.turbo_mode = True
    state.approvals.default_timeout = 1
    client = TestClient(app, headers={"Authorization": "Bearer " + config.server.auth_token})
    return state, client


def test_master_only_and_review(api, tmp_path, monkeypatch):
    state, client = api
    monkeypatch.setattr(state.pairing, "verify_device_token", lambda t: t == "paired")
    for path in ("/api/macros", "/api/packs"):
        assert client.get(path, headers={"Authorization":""}).status_code == 401
        assert client.get(path, headers={"Authorization":"Bearer paired"}).status_code == 403
        assert client.get(path).status_code == 200
    pack = dict(format_version=1, name="Demo", id="demo", version="1.0", author="Test", description="Test",
                homepage="https://example.org", macros=[], prompts=[dict(name="one", text="do not trust")],
                theme=dict(accessories=[], colors={}))
    pack["sha256"] = packs.digest(pack)
    path = tmp_path / "demo.buddy"
    path.write_text(json.dumps(pack))
    reviewed = client.post("/api/packs", json={"source":str(path)}).json()
    assert reviewed["pack"] == pack and reviewed["confirmation_required"]
    assert not packs.list_packs()
    requests = []
    async def approve(event):
        requests.append(event)
        await state.approvals.resolve_request(event.request_id, "APPROVE")
    state.event_bus.subscribe("security_approval_required", approve)
    body = {"confirm_sha256":pack["sha256"], "review_id":reviewed["review_id"]}
    assert client.post("/api/packs", json=body).status_code == 200
    assert requests[0].severity == "CRITICAL"
    assert client.post("/api/packs", json=body).status_code != 200
    assert client.post("/api/packs", json={"action":"disable", "id":"demo"}).status_code == 200
    assert not packs.enabled("demo")
    assert client.delete("/api/packs?id=demo").status_code == 200
    assert not packs.list_packs()


def test_api_records_replays_and_broadcasts(api, monkeypatch):
    from brobuddy_core.tools import macro_tools
    from brobuddy_core.macros import ax
    state, client = api
    state.event_bridge.attach()
    messages, actions, approvals = [], [], []
    async def broadcast(data):
        messages.append(data)
    async def approve(event):
        approvals.append(event.tool_name)
        await state.approvals.resolve_request(event.request_id, "APPROVE")
    monkeypatch.setattr(state.agent_ws_manager, "broadcast_json", broadcast)
    state.event_bus.subscribe("security_approval_required", approve)
    loc = {"bundle_id":"test.app", "role":"AXButton", "title":"OK"}
    class Tap:
        def __init__(self, recorder, expired):
            self.recorder = recorder
        def start(self):
            self.recorder.feed("press", loc)
        def stop(self):
            return self.recorder.steps
    class AX:
        def candidates(self, locator):
            return [dict(loc, node=1)]
        def perform(self, step, node, args):
            actions.append(step["action"])
    monkeypatch.setattr(macro_tools, "EventTap", Tap)
    monkeypatch.setattr(ax, "MacAX", AX)
    assert client.post("/api/macros/record/start").status_code == 200
    assert client.post("/api/macros/record/stop", json={"name":"demo"}).status_code == 200
    assert client.post("/api/macros/demo/run", json={"params":{}}).status_code == 200
    assert actions == ["press"] and approvals == ["start_macro_recording", "run_macro", "click_element"]
    assert [e["status"] for e in messages if e["type"] == "macro_step"] == ["pending", "done"]
    assert any(e["type"] == "macro_recording" and e["state"] == "stopped" for e in messages)
    state.core_config.safe_mode = True
    assert client.post("/api/macros/record/start").status_code == 403
