"""Preview before acting, pause on user input, and the glide-then-click abort."""
from __future__ import annotations

import asyncio
import time

import pytest

from brobuddy_core import pause as pause_module
from brobuddy_core.events import EventBus
from brobuddy_core.guide import modes
from brobuddy_core.pause import PauseController
from brobuddy_core.preview import PreviewController, friendly_label, is_acting, target_for
from brobuddy_core.security import gatekeeper as gatekeeper_module
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy

SAFARI = "com.apple.Safari"


def make_gate(tmp_path, monkeypatch, bundle=SAFARI, **kw):
    monkeypatch.setattr(gatekeeper_module, "frontmost_bundle_id", lambda: bundle)
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(), ApprovalManager(default_timeout=2),
                              AuditLogger(log_path=tmp_path / "audit.jsonl"), bus, **kw)
    seen, cards = [], []
    for name in ("action_preview", "paused", "resumed"):
        bus.subscribe(name, lambda e: seen.append(e))

    async def decide(event):
        cards.append(event)
        await gate.approvals.resolve_request(event.request_id, ApprovalDecisionType.APPROVE)

    bus.subscribe("security_approval_required", decide)
    return gate, seen, cards


def previews(seen):
    return [e for e in seen if e.event_type == "action_preview"]


# ------------------------------------------------------------------------------------------------ helpers


def test_acting_and_labels_and_targets():
    assert is_acting("press_key") and is_acting("mouse_click") and is_acting("execute_shell")
    assert not is_acting("take_screenshot") and not is_acting("get_battery_status") and not is_acting("list_windows")
    assert friendly_label("press_key", {"key": "[", "modifiers": ["command"]}, "Safari") == "Press \u2318[ in Safari"
    assert friendly_label("mouse_scroll", {"clicks": -5}) == "Scroll down"
    assert friendly_label("type_text", {"text": "hi"}) == "Type \u201chi\u201d"
    assert target_for("mouse_click", {"x": 10, "y": 20}) == {"point": {"x": 10.0, "y": 20.0}, "space": "screen"}
    assert target_for("click_point", {"x": 1, "y": 2})["space"] == "screenshot"
    assert target_for("click_element", {"query": "Save | button"}) == {"label": "Save"}
    assert target_for("press_key", {"key": "a"}) is None
    assert target_for("mouse_click", {"x": "bad", "y": float("nan")}) is None


# ------------------------------------------------------------------------------------------------ preview


async def test_other_modes_emit_an_informational_event_with_zero_hold(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    start = time.monotonic()
    ok, _r, _a = await gate.verify_action("mouse_scroll", {"clicks": -5})
    assert ok and time.monotonic() - start < 0.5
    (event,) = previews(seen)
    assert event.hold_ms == 0 and event.tool == "mouse_scroll" and event.friendly_label == "Scroll down"
    assert gate.preview.pending == 0
    await gate.verify_action("get_battery_status", {})
    assert len(previews(seen)) == 1, "read-only tools are not previewed"


async def test_preview_mode_waits_then_proceeds_for_safe_actions(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    gate.preview.configure(hold_ms=80)
    with modes.run_mode(modes.PREVIEW):
        start = time.monotonic()
        ok, _r, _a = await gate.verify_action("mouse_scroll", {"clicks": -5})
    assert ok and not cards and time.monotonic() - start >= 0.07
    assert previews(seen)[0].hold_ms == 80


async def test_preview_default_hold_is_1200ms():
    assert PreviewController().hold_ms == 1200


async def test_preview_now_runs_immediately_and_cancel_aborts_with_a_reason(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    gate.preview.configure(hold_ms=5000)

    async def answer(decision):
        for _ in range(100):
            if previews(seen):
                break
            await asyncio.sleep(0.005)
        assert gate.preview.resolve(previews(seen)[-1].preview_id, decision)

    with modes.run_mode(modes.PREVIEW):
        asyncio.create_task(answer("now"))
        start = time.monotonic()
        ok, _r, _a = await gate.verify_action("press_key", {"key": "[", "modifiers": ["command"]})
        assert ok and time.monotonic() - start < 1.0
        seen.clear()
        asyncio.create_task(answer("cancel"))
        ok, reason, _a = await gate.verify_action("press_key", {"key": "r", "modifiers": ["command"]})
    assert not ok and "cancelled" in reason and not cards
    assert gate.preview.pending == 0


async def test_preview_timeout_never_auto_runs_something_that_needs_approval(tmp_path, monkeypatch):
    # turbo would normally run a DANGEROUS shell command without a card; with no answer it must ask instead
    gate, seen, cards = make_gate(tmp_path, monkeypatch, turbo_mode=True)
    gate.preview.configure(hold_ms=30)
    with modes.run_mode(modes.PREVIEW):
        ok, _r, _a = await gate.verify_action("write_file", {"path": str(tmp_path / "a.txt"), "content": "x"})
    assert ok and len(cards) == 1, "no answer on a non-SAFE action goes through the approval card"
    # and an answered "now" lets turbo proceed
    cards.clear()
    seen.clear()

    async def answer():
        while not previews(seen):
            await asyncio.sleep(0.005)
        gate.preview.resolve(previews(seen)[0].preview_id, "now")
    gate.preview.configure(hold_ms=5000)
    with modes.run_mode(modes.PREVIEW):
        asyncio.create_task(answer())
        ok, _r, _a = await gate.verify_action("write_file", {"path": str(tmp_path / "b.txt"), "content": "x"})
    assert ok and not cards


async def test_cancel_works_for_auto_approve_too(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch, auto_approve=True)
    gate.preview.configure(hold_ms=5000)

    async def answer():
        while not previews(seen):
            await asyncio.sleep(0.005)
        gate.preview.resolve(previews(seen)[0].preview_id, "cancel")
    with modes.run_mode(modes.PREVIEW):
        asyncio.create_task(answer())
        ok, reason, _a = await gate.verify_action("write_file", {"path": str(tmp_path / "c.txt"), "content": "x"})
    assert not ok and "cancelled" in reason and not cards


async def test_actions_that_need_a_person_get_the_card_not_a_preview_hold(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    gate.preview.configure(hold_ms=5000)
    with modes.run_mode(modes.PREVIEW):
        start = time.monotonic()
        ok, _r, _a = await gate.verify_action("press_key", {"key": "w", "modifiers": ["command"]})
    assert ok and len(cards) == 1 and not previews(seen) and time.monotonic() - start < 1.0


async def test_bad_preview_answers_are_ignored():
    controller = PreviewController()
    assert not controller.resolve("nope", "now")
    assert not controller.resolve(None, "now") and not controller.resolve("x", "maybe")
    controller.configure(hold_ms=40)
    task = asyncio.create_task(controller.preview("mouse_scroll", {"clicks": 1}, hold=True))
    await asyncio.sleep(0.005)
    (pid,) = list(controller._pending)
    assert not controller.resolve(pid, "yes") and not controller.resolve(pid, 1)
    assert await task == "timeout"
    assert not controller.resolve(pid, "now"), "resolved ids are forgotten"


async def test_stop_all_style_cancel_clears_pending_previews():
    controller = PreviewController()
    controller.configure(hold_ms=5000)
    task = asyncio.create_task(controller.preview("mouse_scroll", {}, hold=True))
    await asyncio.sleep(0.005)
    assert controller.cancel_all() == 1 and await task == "cancel"


async def test_preview_mode_still_enforced_by_normal_policy(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    gate.preview.configure(hold_ms=10)
    with modes.run_mode(modes.PREVIEW):
        ok, _r, _a = await gate.verify_action("type_text", {"text": "my password is hunter2"})
    assert ok and len(cards) == 1 and cards[0].severity == "CRITICAL"


# ------------------------------------------------------------------------------------------------ pause


async def test_user_activity_pauses_before_the_next_acting_tool_and_auto_resumes(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    gate.pause.configure(quiet_s=0.5)
    gate.pause.quiet_s = 0.15  # below the public minimum, test only
    assert await gate.pause.note_activity("mouse")
    paused = [e for e in seen if e.event_type == "paused"]
    assert len(paused) == 1 and paused[0].reason == "you are using the mouse" and paused[0].kind == "mouse"
    start = time.monotonic()
    ok, _r, _a = await gate.verify_action("mouse_scroll", {"clicks": -5})
    waited = time.monotonic() - start
    assert ok and 0.1 <= waited < 1.0
    assert [e.reason for e in seen if e.event_type == "resumed"] == ["quiet"]


async def test_more_activity_extends_the_pause_and_keyboard_has_its_own_reason():
    bus = EventBus()
    events = []
    bus.subscribe("paused", events.append)
    controller = PauseController(bus, quiet_s=0.2)
    await controller.note_activity("keyboard")
    for _ in range(3):
        await asyncio.sleep(0.1)
        await controller.note_activity("keyboard")
    assert controller.paused and len(events) == 1 and events[0].reason == "you are typing"
    await asyncio.sleep(0.4)
    assert not controller.paused


async def test_explicit_resume_continues_now_and_ignores_activity_for_the_grace_period():
    bus = EventBus()
    resumed = []
    bus.subscribe("resumed", resumed.append)
    controller = PauseController(bus, quiet_s=30, grace_s=0.3)
    await controller.note_activity("mouse")
    waiter = asyncio.create_task(controller.checkpoint())
    await asyncio.sleep(0.02)
    assert not waiter.done()
    assert await controller.resume("user") and await waiter
    assert [e.reason for e in resumed] == ["user"]
    assert not await controller.note_activity("mouse"), "the mouse is still moving: not an instant re-pause"
    assert not await controller.resume("user"), "resume when not paused is a no-op"
    await asyncio.sleep(0.35)
    assert await controller.note_activity("mouse")
    controller.reset()


async def test_activity_only_pauses_a_running_task_and_tiny_jitter_is_ignored():
    running = {"on": False}
    controller = PauseController(EventBus(), is_running=lambda: running["on"])
    assert not await controller.note_activity("mouse")
    running["on"] = True
    assert not await controller.note_activity("mouse", distance=1.5)
    assert not await controller.note_activity("scroll") and not await controller.note_activity("")
    assert not controller.paused
    assert await controller.note_activity("mouse", distance=40)
    controller.reset()
    assert not controller.paused and await controller.checkpoint() is False


async def test_pause_can_be_configured_and_disabled():
    controller = PauseController(EventBus())
    controller.configure(quiet_s=10)
    assert controller.quiet_s == 10
    controller.configure(quiet_s=0.01)
    assert controller.quiet_s == pause_module.MIN_QUIET_S
    controller.configure(quiet_s="x", enabled="no")
    assert controller.quiet_s == pause_module.MIN_QUIET_S and controller.enabled
    controller.configure(enabled=False)
    assert not await controller.note_activity("mouse")


async def test_default_quiet_period_is_three_seconds():
    assert PauseController().quiet_s == 3.0


async def test_reading_tools_are_not_held_by_a_pause(tmp_path, monkeypatch):
    gate, seen, cards = make_gate(tmp_path, monkeypatch)
    await gate.pause.note_activity("mouse")
    ok, *_ = await asyncio.wait_for(gate.verify_action("get_battery_status", {}), 0.5)
    assert ok
    gate.pause.reset()


# ------------------------------------------------------------------------------------------------ glide-then-click


async def test_glide_then_click_aborts_when_the_mac_app_reports_user_mouse_movement(monkeypatch):
    from brobuddy_core.tools import pointer
    clicks = []

    async def fake_click(gx, gy, button, double):
        clicks.append((gx, gy))
        return {"status": "success"}

    monkeypatch.setattr(pointer, "GLIDE_WAIT", 0.2)
    monkeypatch.setattr(pointer, "_click_at", fake_click)
    monkeypatch.setattr(pointer, "_mouse_location", lambda: (5, 5))  # the cursor "did not move" by position
    monkeypatch.setattr(pointer, "_brobuddy_on_top_at", lambda x, y, s: False)
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: set())
    controller = PauseController(EventBus())

    task = asyncio.create_task(pointer._glide_then_click({"x": 1, "y": 1}, 100, 100, "left", False, {}))
    await asyncio.sleep(0.05)
    await controller.note_activity("mouse", distance=50)
    result = await task
    assert result["status"] == "cancelled" and "moved the mouse" in result["error"] and not clicks

    # activity from before the glide, or keyboard-only activity, does not cancel it
    await controller.note_activity("keyboard")
    result = await pointer._glide_then_click({"x": 1, "y": 1}, 100, 100, "left", False, {})
    assert result["status"] == "clicked" and clicks == [(100, 100)]
