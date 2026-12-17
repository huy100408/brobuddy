"""screen_capture start/end events (including on error) and the core pieces of stop-everything."""
from __future__ import annotations

import asyncio
import threading
import time
from unittest.mock import AsyncMock

import pytest

from brobuddy_core import screen_events
from brobuddy_core.events import EventBus
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.tools import pointer, screen_tool
from brobuddy_core.tools.registry import ToolRegistry


@pytest.fixture
def captures():
    bus = EventBus()
    seen = []
    bus.subscribe_all(lambda e: seen.append((e.event_type, e.phase, e.source)) if e.event_type == "screen_capture" else None)
    screen_events.set_screen_event_bus(bus)
    yield seen
    screen_events.set_screen_event_bus(None)


@pytest.mark.asyncio
async def test_take_screenshot_announces_start_and_end(captures, monkeypatch):
    monkeypatch.setattr(screen_tool, "_capture", lambda w, q: {"status": "captured", "image_base64": "x"})
    assert (await screen_tool.take_screenshot())["status"] == "captured"
    assert captures == [("screen_capture", "start", "take_screenshot"), ("screen_capture", "end", "take_screenshot")]


@pytest.mark.asyncio
async def test_end_is_emitted_when_the_capture_raises(captures, monkeypatch):
    def boom(w, q):
        raise RuntimeError("capture failed")

    monkeypatch.setattr(screen_tool, "_capture", boom)
    with pytest.raises(RuntimeError):
        await screen_tool.take_screenshot()
    assert [c[1] for c in captures] == ["start", "end"]


@pytest.mark.asyncio
async def test_end_is_emitted_when_the_capture_is_cancelled(captures, monkeypatch):
    release = threading.Event()
    monkeypatch.setattr(screen_tool, "_capture", lambda w, q: release.wait(2) and {"status": "captured"})
    task = asyncio.create_task(screen_tool.take_screenshot())
    await asyncio.sleep(0.05)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    release.set()
    assert [c[1] for c in captures] == ["start", "end"]


@pytest.mark.asyncio
async def test_pointer_capture_announces_once_and_on_error(captures, monkeypatch):
    registry = ToolRegistry()
    original = AsyncMock(return_value={"status": "captured"})
    registry.register("take_screenshot", "", {})(original)
    pointer.register_pointer_tools(registry)
    geometry = dict(display_id=1, image_width=10, image_height=10, origin_x=0, origin_y=0, screen_width=10, screen_height=10,
                    captured_at=time.monotonic())
    monkeypatch.setattr(pointer, "_capture_identified", lambda *a: ({"status": "captured"}, geometry))
    await registry.execute("take_screenshot", {})
    assert captures == [("screen_capture", "start", "take_screenshot"), ("screen_capture", "end", "take_screenshot")]
    original.assert_not_awaited()

    captures.clear()

    def boom(*a):
        raise OSError("display gone")

    monkeypatch.setattr(pointer, "_capture_identified", boom)
    with pytest.raises(OSError):
        await registry.execute("take_screenshot", {})
    assert [c[1] for c in captures] == ["start", "end"]


@pytest.mark.asyncio
async def test_no_bus_means_no_events_and_no_failure(monkeypatch):
    screen_events.set_screen_event_bus(None)
    monkeypatch.setattr(screen_tool, "_capture", lambda w, q: {"status": "captured"})
    assert (await screen_tool.take_screenshot())["status"] == "captured"


@pytest.mark.asyncio
async def test_a_broken_subscriber_cannot_break_a_capture(monkeypatch):
    bus = EventBus()

    async def broken(event):
        raise RuntimeError("subscriber bug")

    bus.subscribe("screen_capture", broken)
    screen_events.set_screen_event_bus(bus)
    monkeypatch.setattr(screen_tool, "_capture", lambda w, q: {"status": "captured"})
    try:
        assert (await screen_tool.take_screenshot())["status"] == "captured"
    finally:
        screen_events.set_screen_event_bus(None)


# --- stop-everything building blocks ---------------------------------------------------

@pytest.mark.asyncio
async def test_deny_all_denies_every_pending_request_and_is_idempotent():
    approvals = ApprovalManager(default_timeout=5)
    first = await approvals.create_request("execute_shell", {}, "DANGEROUS", "r")
    second = await approvals.create_request("click_point", {}, "CRITICAL", "r")
    waiters = [asyncio.create_task(approvals.wait_for_decision(r.request_id)) for r in (first, second)]
    await asyncio.sleep(0)
    denied = await approvals.deny_all("stopped by you")
    assert sorted(denied) == sorted([first.request_id, second.request_id])
    decisions = await asyncio.gather(*waiters)
    assert all(d.decision == ApprovalDecisionType.DENY and d.user_note == "stopped by you" for d in decisions)
    assert approvals.list_pending() == [] and await approvals.deny_all() == []
    assert await approvals.cancel_request(first.request_id) is False  # already gone: callers publish nothing twice


@pytest.mark.asyncio
async def test_macro_service_stop_all_cancels_playback_and_discards_a_recording():
    from brobuddy_core.tools.macro_tools import MacroTools

    published = []

    class Bus:
        async def publish(self, event):
            published.append((event.event_type, event.state))

    class Gate:
        event_bus = Bus()

    service = MacroTools(Gate(), lambda: True)
    assert await service.stop_all() is False  # nothing to stop

    stopped = threading.Event()

    class Tap:
        def stop(self):
            time.sleep(0.5)  # a slow recorder join must never delay the stop button
            stopped.set()

    service.tap = Tap()
    play = asyncio.create_task(asyncio.sleep(30))
    service._play_task = play
    started = time.monotonic()
    assert await service.stop_all() is True
    assert time.monotonic() - started < 0.2
    with pytest.raises(asyncio.CancelledError):
        await play
    assert service.tap is None and ("macro_recording", "discarded") in published
    assert stopped.wait(2)
    assert await service.stop_all() is False


@pytest.mark.asyncio
async def test_speech_stop_playback_kills_running_audio():
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer

    killed = []

    class Proc:
        async def wait(self):
            await asyncio.sleep(5)

        def kill(self):
            killed.append(True)

    speech = GoogleSpeechSynthesizer()
    proc = Proc()
    waiter = asyncio.create_task(speech._wait_tracked(proc))
    await asyncio.sleep(0)
    assert proc in speech._playback_procs
    await speech.stop_playback()
    assert killed == [True] and not speech._playback_procs
    waiter.cancel()
    await asyncio.gather(waiter, return_exceptions=True)
