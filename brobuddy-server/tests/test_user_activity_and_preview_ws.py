"""/ws/agent: user_activity pauses a running task, resume, pause_config, preview_response, stop_all clears both."""
from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from brobuddy_core.events import EventBus
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_server.agent_channel.bridge import AgentEventBridge
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from tests.test_agent_channel import MockWebSocket

pytestmark = pytest.mark.asyncio


def build(tmp_path):
    bus = EventBus()
    approvals = ApprovalManager(default_timeout=5)
    gate = SecurityGatekeeper(SecurityPolicy(), approvals, AuditLogger(log_path=tmp_path / "a.jsonl"), bus)
    started = asyncio.Event()

    class Agent:
        gatekeeper = gate

        async def execute_task(self, prompt, language="en", conversation_id=""):
            started.set()
            await asyncio.Future()

        def running_tasks(self):
            return []

        async def stop_speech(self):
            pass

    state = SimpleNamespace(event_bus=bus, tools=SimpleNamespace(macro_service=SimpleNamespace(stop_all=AsyncMock(return_value=False))))
    manager = AgentWebSocketManager(approval_manager=approvals, agent=Agent(), server_state=state)
    AgentEventBridge(event_bus=bus, ws_manager=manager).attach()
    return manager, gate, started


def sent(ws):
    return [json.loads(t) for t in ws.sent_texts]


async def wait_for(predicate, timeout=2.0):
    end = asyncio.get_running_loop().time() + timeout
    while not predicate():
        assert asyncio.get_running_loop().time() < end, "timed out"
        await asyncio.sleep(0.005)


async def test_activity_without_a_running_task_does_nothing(tmp_path):
    manager, gate, _ = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    await manager.handle_message(ws, {"type": "user_activity", "kind": "mouse"})
    assert not gate.pause.paused and not [m for m in sent(ws) if m["type"] == "paused"]


async def test_activity_pauses_a_running_task_and_resume_continues_it(tmp_path):
    manager, gate, started = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    manager._current_task = asyncio.create_task(manager._run_agent_task("do things"))
    await asyncio.wait_for(started.wait(), 2)
    await manager.handle_message(ws, {"type": "user_activity", "kind": "mouse", "distance": 30})
    await wait_for(lambda: any(m["type"] == "paused" for m in sent(ws)))
    paused = next(m for m in sent(ws) if m["type"] == "paused")
    assert paused["reason"] == "you are using the mouse" and paused["kind"] == "mouse" and paused["resume_after_s"] == 3.0
    await manager.handle_message(ws, {"type": "resume"})
    await wait_for(lambda: any(m["type"] == "resumed" and m["reason"] == "user" for m in sent(ws)))
    assert not gate.pause.paused
    await manager.stop_all()


async def test_bad_activity_messages_are_ignored_and_config_is_clamped(tmp_path):
    manager, gate, started = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    manager._current_task = asyncio.create_task(manager._run_agent_task("x"))
    await asyncio.wait_for(started.wait(), 2)
    for bad in ({"type": "user_activity"}, {"type": "user_activity", "kind": "gamepad"}, {"type": "user_activity", "kind": ["mouse"]},
                {"type": "user_activity", "kind": "mouse", "distance": 0.5}):
        await manager.handle_message(ws, bad)
    assert not gate.pause.paused
    await manager.handle_message(ws, {"type": "pause_config", "quiet_s": 9999})
    assert gate.pause.quiet_s == 60.0
    await manager.handle_message(ws, {"type": "pause_config", "quiet_s": 5, "enabled": False})
    await manager.handle_message(ws, {"type": "user_activity", "kind": "keyboard"})
    assert gate.pause.quiet_s == 5.0 and not gate.pause.paused
    assert not [m for m in sent(ws) if m["type"] == "error"]
    await manager.stop_all()


async def test_preview_event_reaches_the_client_and_preview_response_answers_it(tmp_path, monkeypatch):
    from brobuddy_core.guide import modes
    from brobuddy_core.security import gatekeeper as gatekeeper_module
    monkeypatch.setattr(gatekeeper_module, "frontmost_bundle_id", lambda: "com.apple.Safari")
    manager, gate, _ = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    gate.preview.configure(hold_ms=5000)

    async def act():
        with modes.run_mode(modes.PREVIEW):
            return await gate.verify_action("mouse_scroll", {"clicks": -5})
    task = asyncio.create_task(act())
    await wait_for(lambda: any(m["type"] == "action_preview" for m in sent(ws)))
    event = next(m for m in sent(ws) if m["type"] == "action_preview")
    assert set(event) >= {"preview_id", "tool", "friendly_label", "target", "hold_ms", "app"} and event["hold_ms"] == 5000
    await manager.handle_message(ws, {"type": "preview_response", "preview_id": "wrong", "decision": "cancel"})
    await asyncio.sleep(0.02)
    assert not task.done()
    await manager.handle_message(ws, {"type": "preview_response", "preview_id": event["preview_id"], "decision": "cancel"})
    ok, reason, _ = await asyncio.wait_for(task, 2)
    assert not ok and "cancelled" in reason


async def test_stop_all_clears_a_pause_and_a_pending_preview(tmp_path):
    manager, gate, started = build(tmp_path)
    ws = MockWebSocket()
    await manager.connect(ws)
    manager._current_task = asyncio.create_task(manager._run_agent_task("x"))
    await asyncio.wait_for(started.wait(), 2)
    await manager.handle_message(ws, {"type": "user_activity", "kind": "mouse"})
    await wait_for(lambda: gate.pause.paused)
    waiter = asyncio.create_task(gate.pause.checkpoint())
    gate.preview.configure(hold_ms=5000)
    pending = asyncio.create_task(gate.preview.preview("mouse_scroll", {}, hold=True))
    await asyncio.sleep(0.01)
    await manager.stop_all()
    assert await asyncio.wait_for(waiter, 1) is True and not gate.pause.paused
    assert await asyncio.wait_for(pending, 1) == "cancel"
