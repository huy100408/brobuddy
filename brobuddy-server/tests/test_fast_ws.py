"""Wave 5 on the server: fast_config, speech_partial (act while talking), command adjust, action_step bridge."""
from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace

import pytest

from brobuddy_core import early_start, fastloop
from brobuddy_core.events import EventBus
from brobuddy_core.guide import modes
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.ticker import ActionStepEvent
from brobuddy_server.agent_channel.bridge import AgentEventBridge
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from tests.test_agent_channel import MockWebSocket


class FakeFast:
    def __init__(self):
        self.settings = fastloop.FastSettings()
        self.opened = []

        async def act(tool, args):
            self.opened.append((tool, args["name"]))
            return True

        async def front():
            return "Finder"
        self.early = early_start.EarlyStarter(act, front, resolve=lambda n: "Safari" if n.casefold() == "safari" else None)
        self.busy = False

    def can_start_early(self, conversation_id=""):
        return not self.busy and modes.STORE.get(conversation_id) == modes.ACT


class FakeAgent:
    def __init__(self):
        self.fast = FakeFast()
        self.prompts = []

    async def execute_task(self, prompt, **kwargs):
        self.prompts.append(prompt)
        return "ok"


@pytest.fixture(autouse=True)
def _fresh_modes(monkeypatch):
    monkeypatch.setattr(modes, "STORE", modes.ModeStore())


def build():
    bus = EventBus()
    agent = FakeAgent()
    manager = AgentWebSocketManager(approval_manager=ApprovalManager(default_timeout=5), agent=agent,
                                    server_state=SimpleNamespace(event_bus=bus))
    AgentEventBridge(event_bus=bus, ws_manager=manager).attach()
    return manager, bus, agent


def sent(ws):
    return [json.loads(t) for t in ws.sent_texts]


@pytest.mark.asyncio
async def test_fast_config_sets_speed_and_ignores_junk():
    manager, _bus, agent = build()
    ws = MockWebSocket()
    await manager.handle_message(ws, {"type": "fast_config", "speed": "fastest", "enabled": True, "act_while_talking": False})
    await manager.handle_message(ws, {"type": "fast_config", "speed": "warp", "enabled": "no"})
    assert (agent.fast.settings.speed, agent.fast.settings.enabled, agent.fast.settings.act_while_talking) == ("fastest", True, False)
    assert ws.sent_texts == []  # fire-and-forget


@pytest.mark.asyncio
async def test_partial_opens_the_app_and_the_final_command_says_it_is_done():
    manager, _bus, agent = build()
    ws = MockWebSocket()
    await manager.connect(ws)
    await manager.handle_message(ws, {"type": "speech_partial", "text": "open Safari and search"})
    await asyncio.sleep(0)
    assert agent.fast.opened == [("open_application", "Safari")]
    await manager.handle_message(ws, {"type": "command", "text": "open Safari and search for cats", "language": "en"})
    await manager._current_task
    assert agent.prompts[0].startswith("open Safari and search for cats\n\n(BroBuddy already opened Safari")
    status = [m for m in sent(ws) if m.get("type") == "status"][0]
    assert status["detail"] == "Executing: open Safari and search for cats"  # the note never shows in the UI


@pytest.mark.asyncio
async def test_changed_mind_switches_back_and_guide_mode_never_starts_early():
    manager, _bus, agent = build()
    ws = MockWebSocket()
    await manager.handle_message(ws, {"type": "speech_partial", "text": "open safari and"})
    await asyncio.sleep(0)
    await manager.handle_message(ws, {"type": "speech_partial_cancel"})
    assert agent.fast.opened == [("open_application", "Safari"), ("activate_application", "Finder")]
    modes.STORE.set("", "guide")
    agent.fast.opened.clear()
    await manager.handle_message(ws, {"type": "speech_partial", "text": "open safari and"})
    for bad in (None, "", "x" * 501, 7):
        await manager.handle_message(ws, {"type": "speech_partial", "text": bad})
    assert agent.fast.opened == [] and agent.fast.early.current is None


@pytest.mark.asyncio
async def test_bridge_forwards_action_step_fields_only():
    manager, bus, _agent = build()
    ws = MockWebSocket()
    await manager.connect(ws)
    await bus.publish(ActionStepEvent(run_id="r1", step=2, state="doing", label_en="Opening Safari", label_vi="Mở Safari",
                                      tool="open_application", point=None))
    await asyncio.sleep(0.01)
    out = [m for m in sent(ws) if m["type"] == "action_step"]
    assert out == [{"type": "action_step", "run_id": "r1", "step": 2, "state": "doing", "label_en": "Opening Safari",
                    "label_vi": "Mở Safari", "tool": "open_application", "point": None}]
