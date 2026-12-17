"""Stop everything: POST /api/agent/stop_all and {"type":"stop_all"} on /ws/agent, plus screen_capture events."""
from __future__ import annotations

import asyncio
import json
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from fastapi.testclient import TestClient

from brobuddy_core import screen_events
from brobuddy_core.events import EventBus
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_core.tools import pointer
from brobuddy_server.agent_channel.bridge import AgentEventBridge
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from tests.test_agent_channel import MockWebSocket
from tests.test_auth_hardening import app, device_token, master  # noqa: F401  (fixture)


class FakeAgent:
    """Runs until cancelled, like a real agent in the middle of a long task."""

    def __init__(self):
        self.started = asyncio.Event()
        self.work = None  # optional coroutine factory run inside the task (e.g. a tool call waiting on a human)
        self.speech_stopped = 0
        self._tasks = set()

    async def execute_task(self, prompt, language="en", conversation_id=""):
        self._tasks.add(asyncio.current_task())
        self.started.set()
        try:
            if self.work is not None:
                await self.work()
            await asyncio.Future()
        finally:
            self._tasks.discard(asyncio.current_task())

    def running_tasks(self):
        return [t for t in self._tasks if not t.done()]

    async def stop_speech(self):
        self.speech_stopped += 1


def build(macro_active=False):
    bus = EventBus()
    approvals = ApprovalManager(default_timeout=10)
    macros = SimpleNamespace(stop_all=AsyncMock(return_value=macro_active))
    state = SimpleNamespace(event_bus=bus, tools=SimpleNamespace(macro_service=macros))
    agent = FakeAgent()
    manager = AgentWebSocketManager(approval_manager=approvals, agent=agent, server_state=state)
    AgentEventBridge(event_bus=bus, ws_manager=manager).attach()
    return manager, bus, approvals, agent, macros


def sent(ws):
    return [json.loads(t) for t in ws.sent_texts]


@pytest.mark.asyncio
async def test_stop_all_stops_everything_fast_and_reports_it(tmp_path, monkeypatch):
    manager, bus, approvals, agent, macros = build(macro_active=True)
    ws_a, ws_b = MockWebSocket(), MockWebSocket()
    await manager.connect(ws_a)
    await manager.connect(ws_b)

    # 1. a running agent task, started the way the server starts it, that is stuck on a human's approval
    gate = SecurityGatekeeper(SecurityPolicy(), approvals, AuditLogger(log_path=tmp_path / "a.jsonl"), bus)
    resolved = []
    bus.subscribe("security_approval_resolved", lambda e: resolved.append((e.request_id, e.decision, e.reason)))
    agent.work = lambda: gate.verify_action("execute_shell", {"command": "echo in the agent task"})
    manager._current_task = asyncio.create_task(manager._run_agent_task("long job"))
    await asyncio.wait_for(agent.started.wait(), 2)

    # 2. a second approval pending for someone else (e.g. a macro run over REST)
    waiting = asyncio.create_task(gate.verify_action("execute_shell", {"command": "echo hi"}))
    for _ in range(50):
        if len(approvals.list_pending()) == 2:
            break
        await asyncio.sleep(0.01)
    assert len(approvals.list_pending()) == 2

    # 3. a pointer glide that is about to click
    clicks = []

    async def fake_click(gx, gy, button, double):
        clicks.append((gx, gy))
        return {"status": "success"}

    monkeypatch.setattr(pointer, "GLIDE_WAIT", 0.4)
    monkeypatch.setattr(pointer, "_click_at", fake_click)
    monkeypatch.setattr(pointer, "_mouse_location", lambda: (1, 1))
    monkeypatch.setattr(pointer, "_brobuddy_on_top_at", lambda x, y, s: False)
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: set())
    pointer.set_pointer_publisher(None)
    glide = asyncio.create_task(pointer._glide_then_click({"x": 1}, 5, 5, "left", False, {}))
    await asyncio.sleep(0.05)

    started = time.monotonic()
    result = await manager.stop_all()
    elapsed = time.monotonic() - started

    assert elapsed < 0.3
    assert result == {"stopped_tasks": 1, "denied_approvals": 2, "macro_stopped": True, "click_aborted": True}
    assert (await glide)["status"] == "cancelled" and clicks == []
    assert approvals.list_pending() == []
    ok, reason, _args = await waiting  # a waiter that is not cancelled is told the human "denied" it
    assert ok is False and reason == "stopped by you"
    assert manager._current_task is None and agent.running_tasks() == []
    macros.stop_all.assert_awaited_once()
    assert agent.speech_stopped == 1

    for ws in (ws_a, ws_b):
        types = [p["type"] for p in sent(ws)]
        assert {"type": "stop_all", "reason": "user"} in sent(ws)
        assert "draw_clear" in types  # overlays and drawings clear
        assert "task_cancelled" in types
    # every denied approval is told it was stopped by the user, exactly once
    reasons = [r for r in resolved if r[1] == "DENY"]
    assert len(reasons) == 2 and {r[2] for r in reasons} == {"stopped by you"}
    approval_resolved = [p for p in sent(ws_a) if p["type"] == "approval_resolved"]
    assert len(approval_resolved) == 2 and all(p["reason"] == "stopped by you" and p["decision"] == "DENY" for p in approval_resolved)


@pytest.mark.asyncio
async def test_stop_all_is_idempotent_and_safe_when_idle():
    manager, bus, approvals, agent, macros = build()
    ws = MockWebSocket()
    await manager.connect(ws)
    first = await manager.stop_all()
    second = await manager.stop_all()
    expected = {"stopped_tasks": 0, "denied_approvals": 0, "macro_stopped": False, "click_aborted": False}
    assert first == expected and second == expected
    assert sent(ws).count({"type": "stop_all", "reason": "user"}) == 2


@pytest.mark.asyncio
async def test_a_failing_part_does_not_stop_the_rest():
    manager, bus, approvals, agent, macros = build()
    macros.stop_all.side_effect = RuntimeError("recorder wedged")
    ws = MockWebSocket()
    await manager.connect(ws)
    manager._current_task = asyncio.create_task(manager._run_agent_task("job"))
    await asyncio.wait_for(agent.started.wait(), 2)
    result = await manager.stop_all()
    assert result["stopped_tasks"] == 1 and result["macro_stopped"] is False
    assert {"type": "stop_all", "reason": "user"} in sent(ws)


@pytest.mark.asyncio
async def test_websocket_message_stops_and_acks_the_sender():
    manager, bus, approvals, agent, macros = build()
    ws, other = MockWebSocket(), MockWebSocket()
    await manager.connect(ws)
    await manager.connect(other)
    manager._current_task = asyncio.create_task(manager._run_agent_task("job"))
    await asyncio.wait_for(agent.started.wait(), 2)
    await manager.handle_message(ws, {"type": "stop_all"})
    ack = [p for p in sent(ws) if p["type"] == "stop_all_ack"]
    assert ack == [{"type": "stop_all_ack", "stopped_tasks": 1, "denied_approvals": 0, "macro_stopped": False,
                    "click_aborted": False}]
    # The broadcast is fire-and-forget (bounded wait); on a loaded machine let it land before asserting.
    await asyncio.wait_for(manager._stop_announce, 5)
    assert {"type": "stop_all", "reason": "user"} in sent(other)  # a phone's stop reaches the Mac's overlays


# --- HTTP ---------------------------------------------------------------------------

def test_http_stop_all_needs_auth_and_accepts_a_paired_phone(app):  # noqa: F811
    client = TestClient(app)
    assert client.post("/api/agent/stop_all").status_code == 401
    assert client.post("/api/agent/stop_all", headers={"Authorization": "Bearer wrong"}).status_code == 401
    keys = {"stopped_tasks": 0, "denied_approvals": 0, "macro_stopped": False, "click_aborted": False}
    for headers in (master(), master(device_token(app))):
        response = client.post("/api/agent/stop_all", headers=headers)
        assert response.status_code == 200 and response.json() == keys


def test_http_stop_all_reaches_connected_clients(app):  # noqa: F811
    client = TestClient(app)
    with client.websocket_connect("ws://127.0.0.1/ws/agent", headers=master()) as socket:
        assert socket.receive_json()["type"] == "connected"
        response = client.post("/api/agent/stop_all", headers=master(device_token(app)))
        assert response.status_code == 200
        seen = []
        for _ in range(12):
            message = socket.receive_json()
            seen.append(message)
            if message["type"] == "stop_all":
                break
        assert {"type": "stop_all", "reason": "user"} in seen


def test_websocket_stop_all_over_the_real_endpoint(app):  # noqa: F811
    client = TestClient(app)
    with client.websocket_connect("ws://127.0.0.1/ws/agent", headers=master()) as socket:
        socket.receive_json()
        socket.send_text(json.dumps({"type": "stop_all"}))
        seen = []
        for _ in range(12):
            seen.append(socket.receive_json())
            if any(m["type"] == "stop_all_ack" for m in seen) and any(m["type"] == "stop_all" for m in seen):
                break
        assert {"type": "stop_all", "reason": "user"} in seen
        assert {"type": "stop_all_ack", "stopped_tasks": 0, "denied_approvals": 0, "macro_stopped": False,
                "click_aborted": False} in seen


# --- screen_capture over the wire ------------------------------------------------------

@pytest.mark.asyncio
async def test_bridge_forwards_screen_capture_events_flat():
    manager, bus, *_ = build()
    ws = MockWebSocket()
    await manager.connect(ws)
    screen_events.set_screen_event_bus(bus)
    try:
        async with screen_events.announce_capture("take_screenshot"):
            pass
        with pytest.raises(ValueError):
            async with screen_events.announce_capture("take_screenshot"):
                raise ValueError("capture failed")
    finally:
        screen_events.set_screen_event_bus(None)
    captured = [p for p in sent(ws) if p["type"] == "screen_capture"]
    assert captured == [{"type": "screen_capture", "phase": p, "source": "take_screenshot"}
                        for p in ("start", "end", "start", "end")]


def test_snapshot_route_announces_its_pixel_capture(app):  # noqa: F811
    state = app.state.server_state
    seen = []
    state.event_bus.subscribe("screen_capture", lambda e: seen.append((e.phase, e.source)))
    screen_events.set_screen_event_bus(state.event_bus)

    def no_screen():
        raise RuntimeError("no screen")

    state.screen_pipeline.capture_full_screen = no_screen
    try:
        with pytest.raises(RuntimeError):
            TestClient(app).get("/api/screen/snapshot", headers=master())
    finally:
        screen_events.set_screen_event_bus(None)
    assert seen == [("start", "screen_snapshot"), ("end", "screen_snapshot")]


@pytest.mark.asyncio
async def test_screen_stream_announces_one_session_not_every_frame():
    from brobuddy_core.screen import ScreenFrame
    from brobuddy_server.config import ScreenSettings
    from brobuddy_server.streaming.screen_stream import ScreenBroadcaster

    class Pipeline:
        def capture_full_screen(self):
            return ScreenFrame(image=None, width=10, height=10, timestamp=time.time(), raw_png_bytes=b"x")

        def encode_for_stream(self, frame, scale, quality):
            return b"jpeg"

    bus = EventBus()
    seen = []
    bus.subscribe("screen_capture", lambda e: seen.append((e.phase, e.source)))
    screen_events.set_screen_event_bus(bus)
    broadcaster = ScreenBroadcaster(screen_pipeline=Pipeline(), settings=ScreenSettings(fps=30))
    try:
        await broadcaster.start()
        await asyncio.sleep(0.3)
        assert seen == []  # nobody is watching: nothing is captured, nothing announced
        client = await broadcaster.register_client(MockWebSocket())
        await asyncio.sleep(0.4)
        assert seen == [("start", "screen_stream")]
        await broadcaster.unregister_client(client)
        await asyncio.sleep(0.4)
        assert seen == [("start", "screen_stream"), ("end", "screen_stream")]
        await broadcaster.register_client(MockWebSocket())
        await asyncio.sleep(0.3)
        await broadcaster.stop()  # "end" even when the loop is cancelled mid-session
    finally:
        screen_events.set_screen_event_bus(None)
    assert [p for p, _ in seen] == ["start", "end", "start", "end"]
