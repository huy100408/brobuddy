"""Wave 2 guide on the server: set_mode/status mode, walkthrough WS messages, bridge fields, routes, stop_all."""
from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from fastapi.testclient import TestClient

from brobuddy_core.events import EventBus, ScreenChangedEvent, WalkthroughStepEvent
from brobuddy_core.guide import modes, recipes
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_server.agent_channel.bridge import AgentEventBridge
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from tests.test_agent_channel import MockWebSocket
from tests.test_auth_hardening import app, device_token, master  # noqa: F401  (fixture)


class FakeEngine:
    def __init__(self):
        self.calls = []

    async def advance(self, *a):
        self.calls.append(("advance", *a))
        return True

    async def back(self, *a):
        self.calls.append(("back", *a))

    async def stop(self, *a, **k):
        self.calls.append(("stop", *a))

    def save(self, walk_id, name):
        if walk_id != "w1":
            raise FileNotFoundError(walk_id)
        return {"id": "wt-x-0000", "name": name or "x"}


class FakeGuide:
    def __init__(self, store):
        self.engine = FakeEngine()
        self.store = store
        self.started = []
        self.stopped = 0

    async def start(self, goal, language):
        if not goal:
            raise ValueError("Tell me what you want to do")
        self.started.append((goal, language))
        return "w1"

    async def run_saved(self, recipe_id, language="en"):
        self.store.load(recipe_id)
        return "w2"

    async def stop_all(self):
        self.stopped += 1


class FakeAgent:
    def __init__(self, store):
        self.guide = FakeGuide(store)
        self.kwargs = None

    async def execute_task(self, prompt, **kwargs):
        self.kwargs = kwargs
        return "ok"


@pytest.fixture(autouse=True)
def _fresh_modes(monkeypatch):
    monkeypatch.setattr(modes, "STORE", modes.ModeStore())


def build(tmp_path):
    bus = EventBus()
    agent = FakeAgent(recipes.RecipeStore(tmp_path))
    state = SimpleNamespace(event_bus=bus, tools=SimpleNamespace(macro_service=SimpleNamespace(stop_all=AsyncMock(return_value=False))))
    manager = AgentWebSocketManager(approval_manager=ApprovalManager(default_timeout=5), agent=agent, server_state=state)
    AgentEventBridge(event_bus=bus, ws_manager=manager).attach()
    return manager, bus, agent


def sent(ws):
    return [json.loads(t) for t in ws.sent_texts]


@pytest.mark.asyncio
async def test_set_mode_is_broadcast_and_every_status_carries_the_mode(tmp_path):
    manager, _bus, agent = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    assert sent(ws)[0]["mode"] == "act"
    await manager.handle_message(ws, {"type": "set_mode", "mode": "guide"})
    await manager.handle_message(ws, {"type": "set_mode", "mode": "drive"})
    await manager.broadcast_json({"type": "status", "status": "idle"})
    out = sent(ws)
    assert {"type": "mode", "mode": "guide", "conversation_id": ""} in out
    assert {"type": "error", "message": "Unknown mode"} in out
    assert out[-1] == {"type": "status", "status": "idle", "mode": "guide", "approval_mode": "auto"}

    await manager._run_agent_task("where is export", "en", "", "preview")
    assert agent.kwargs["mode"] == "preview" and modes.STORE.get("") == "guide"  # per-command only
    await manager._run_agent_task("hi", "en", "", "nonsense")
    assert "mode" not in agent.kwargs


@pytest.mark.asyncio
async def test_walkthrough_messages_reach_the_engine_and_saved_list_works(tmp_path):
    manager, _bus, agent = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    await manager.handle_message(ws, {"type": "guide_me", "goal": "dark mode", "language": "vi"})
    await manager.handle_message(ws, {"type": "guide_me", "goal": ""})
    await manager.handle_message(ws, {"type": "walkthrough_advance", "walk_id": "w1", "generation": 3,
                                      "reason": "user_click", "x": 5, "y": 6})
    await manager.handle_message(ws, {"type": "walkthrough_back", "walk_id": "w1", "generation": 3})
    await manager.handle_message(ws, {"type": "walkthrough_stop", "walk_id": "w1"})
    await manager.handle_message(ws, {"type": "save_walkthrough", "walk_id": "w1", "name": "Dark"})
    await manager.handle_message(ws, {"type": "save_walkthrough", "walk_id": "old"})
    assert agent.guide.started == [("dark mode", "vi")]
    assert agent.guide.engine.calls == [("advance", "w1", 3, "user_click", 5, 6), ("back", "w1", 3), ("stop", "w1")]
    out = sent(ws)
    assert {"type": "walkthrough_saved", "walk_id": "w1", "id": "wt-x-0000", "name": "Dark"} in out
    assert {"type": "error", "message": "Tell me what you want to do"} in out
    assert {"type": "error", "message": "That walkthrough isn't available any more."} in out

    store = agent.guide.store
    recipe = recipes.build({"goal": "g", "steps": [{"instruction": "Click A", "control": None}]})
    store.save(recipe)
    await manager.handle_message(ws, {"type": "list_walkthroughs"})
    assert sent(ws)[-1]["walkthroughs"][0]["id"] == recipe["id"]
    await manager.handle_message(ws, {"type": "delete_walkthrough", "id": recipe["id"]})
    assert sent(ws)[-1] == {"type": "walkthrough_deleted", "id": recipe["id"], "deleted": True}
    await manager.handle_message(ws, {"type": "run_walkthrough", "id": recipe["id"]})
    assert sent(ws)[-1]["type"] == "error"


@pytest.mark.asyncio
async def test_bridge_forwards_walkthrough_fields_only_and_keeps_screen_changed_internal(tmp_path):
    manager, bus, _agent = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    event = WalkthroughStepEvent(walk_id="w1", step=1, generation=2, instruction="Click A",
                                 target={"label": "A", "confidence": "best_guess"})
    event.run_id = "secret-run"
    await bus.publish(event)
    await bus.publish(ScreenChangedEvent(seq=1, magnitude=3.0, region={"x": 0, "y": 0, "width": 1, "height": 1}))
    await asyncio.sleep(0.01)
    out = [m for m in sent(ws) if m["type"] != "connected"]
    assert out == [{"type": "walkthrough_step", "walk_id": "w1", "step": 1, "total_max": 12, "generation": 2,
                    "instruction": "Click A", "target": {"label": "A", "confidence": "best_guess"},
                    "source": "live", "app": ""}]


@pytest.mark.asyncio
async def test_stop_all_ends_the_walkthrough(tmp_path):
    manager, _bus, agent = build(tmp_path)
    await manager.stop_all()
    assert agent.guide.stopped == 1


def test_walkthrough_routes_are_master_only(app, tmp_path):  # noqa: F811
    guide = app.state.server_state.agent.guide
    guide.store = recipes.RecipeStore(tmp_path / "wt")
    recipe = recipes.build({"goal": "g", "steps": [{"instruction": "Click A", "control": None}]})
    guide.store.save(recipe)
    client = TestClient(app)
    assert client.get("/api/walkthroughs").status_code == 401
    assert client.get("/api/walkthroughs", headers=master(device_token(app))).status_code == 403
    listed = client.get("/api/walkthroughs", headers=master()).json()["walkthroughs"]
    assert [r["id"] for r in listed] == [recipe["id"]]
    app.state.server_state.core_config.computer_use_enabled = False
    assert client.post(f"/api/walkthroughs/{recipe['id']}/run", headers=master()).status_code == 403
    app.state.server_state.core_config.computer_use_enabled = True
    app.state.server_state.core_config.safe_mode = False
    assert client.post("/api/walkthroughs/wt-nope-0000/run", headers=master()).status_code == 404
    assert client.delete(f"/api/walkthroughs/{recipe['id']}", headers=master()).json() == {"deleted": True}
    assert client.delete(f"/api/walkthroughs/{recipe['id']}", headers=master()).status_code == 404
