"""Wave 5 approval modes (Auto / Safe / Full Control) and BroBuddy staying out of its own way."""
from __future__ import annotations

import asyncio
import itertools
import time

import pytest

from brobuddy_core import self_aside
from brobuddy_core.events import EventBus
from brobuddy_core.security import approval_mode as am
from brobuddy_core.security import frontmost
from brobuddy_core.security import gatekeeper as gatekeeper_module
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import ActionSeverity, PolicyEvaluation, SecurityPolicy

SAFARI = "com.apple.Safari"
OWN = "com.jarvis.autonomous.mac"


# ------------------------------------------------------------------------------------------ decision table

def ev(severity, human=False, masked=False, sensitive=False):
    return PolicyEvaluation(severity=severity, is_sensitive=sensitive, reason="", requires_human=human,
                            requires_masked_input=masked)


def expected(mode, severity, human, masked, acting, escalated):
    if mode == am.FULL:
        return "refuse" if masked else "ask" if escalated else "preview" if acting else "run"
    if mode == am.SAFE and acting:
        return "ask"
    return "run" if severity == ActionSeverity.SAFE and not human else "ask"


def test_decision_table_is_exhaustive():
    combos = itertools.product(am.MODES, list(ActionSeverity), (False, True), (False, True), (False, True), (False, True))
    seen = set()
    for mode, severity, human, masked, acting, escalated in combos:
        got = am.decide(mode, ev(severity, human, masked), acting, escalated)
        assert got == expected(mode, severity, human, masked, acting, escalated), (mode, severity, human, masked, acting)
        seen.add(got)
    assert seen == {"run", "ask", "preview", "refuse"}
    # Spot checks in words: Full never asks except the shield; Safe asks for every acting tool.
    assert am.decide(am.FULL, ev(ActionSeverity.CRITICAL, human=True), acting=True) == "preview"
    assert am.decide(am.SAFE, ev(ActionSeverity.SAFE), acting=True) == "ask"
    assert am.decide(am.SAFE, ev(ActionSeverity.SAFE), acting=False) == "run"
    assert am.decide(am.AUTO, ev(ActionSeverity.DANGEROUS), acting=True) == "ask"


def test_loud_only_for_cant_undo():
    assert am.is_loud(ev(ActionSeverity.CRITICAL)) and am.is_loud(ev(ActionSeverity.DANGEROUS, human=True))
    assert am.is_loud(ev(ActionSeverity.DANGEROUS, sensitive=True))
    assert not am.is_loud(ev(ActionSeverity.DANGEROUS)) and not am.is_loud(ev(ActionSeverity.SAFE))


def test_migration_and_normalize():
    assert am.migrate({}) == am.AUTO
    assert am.migrate({"turbo_mode": True}) == am.AUTO and am.migrate({"auto_approve": True}) == am.AUTO
    assert am.migrate({"strict_mode": True}) == am.SAFE
    assert am.migrate({"approval_mode": "full", "strict_mode": True}) == am.FULL
    assert am.migrate({"approval_mode": "yolo"}) == am.AUTO
    assert am.normalize("full") == am.FULL and am.normalize(None) == am.AUTO


# ------------------------------------------------------------------------------------------ gatekeeper

def make_gate(tmp_path, monkeypatch, mode, bundle=SAFARI, answer=None):
    monkeypatch.setattr(gatekeeper_module, "frontmost_bundle_id", lambda: bundle)
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(), ApprovalManager(default_timeout=2),
                              AuditLogger(log_path=tmp_path / "audit.jsonl"), bus)
    gate.set_approval_mode(mode)
    previews, cards = [], []

    async def on_preview(event):
        previews.append(event)
        if answer and event.hold_ms:
            gate.preview.resolve(event.preview_id, answer)

    async def on_card(event):
        cards.append(event)
        await gate.approvals.resolve_request(event.request_id, ApprovalDecisionType.APPROVE)

    bus.subscribe("action_preview", on_preview)
    bus.subscribe("security_approval_required", on_card)
    return gate, previews, cards


async def test_full_control_previews_3s_and_never_asks(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.FULL, answer="now")
    ok, _r, _a = await gate.verify_action("execute_shell", {"command": "ls"})
    assert ok and cards == []
    (event,) = previews
    assert event.hold_ms == am.FULL_CONTROL_HOLD_MS == 3000 and event.loud is False
    ok, _r, _a = await gate.verify_action("press_key", {"key": "q", "modifiers": ["command"]})  # quit app: can't undo
    assert ok and cards == [] and previews[-1].loud is True
    ok, _r, _a = await gate.verify_action("get_battery_status", {})  # look-only: nothing to preview
    assert ok and len(previews) == 2


async def test_full_control_cancel_aborts(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.FULL, answer="cancel")
    ok, reason, _a = await gate.verify_action("mouse_scroll", {"clicks": -3})
    assert not ok and "cancelled" in reason and cards == []


async def test_full_control_timeout_runs(tmp_path, monkeypatch):
    monkeypatch.setattr(am, "FULL_CONTROL_HOLD_MS", 60)
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.FULL)
    start = time.monotonic()
    ok, _r, _a = await gate.verify_action("execute_shell", {"command": "ls"})
    assert ok and cards == [] and time.monotonic() - start >= 0.05 and previews[0].hold_ms == 60


async def test_full_control_never_types_private_fields(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.FULL, answer="now")

    async def probe():
        return {"sensitive": True}
    gate.focus_probe = probe
    ok, reason, _a = await gate.verify_action("type_text", {"text": "hunter2"})
    assert not ok and "private field" in reason and cards == [] and previews == []


async def test_full_control_stop_all_cancels_the_hold(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.FULL)
    task = asyncio.create_task(gate.verify_action("mouse_scroll", {"clicks": -3}))
    for _ in range(100):
        if gate.preview.pending:
            break
        await asyncio.sleep(0.01)
    assert gate.preview.cancel_all() == 1  # what stop_all / Esc does
    ok, _r, _a = await task
    assert not ok


@pytest.mark.parametrize("tool,args", [("mouse_scroll", {"clicks": -3}), ("execute_shell", {"command": "ls"}),
                                       ("open_application", {"name": "Notes"}), ("type_text", {"text": "hi"})])
async def test_safe_mode_asks_for_every_acting_tool(tmp_path, monkeypatch, tool, args):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.SAFE)
    ok, _r, _a = await gate.verify_action(tool, args)
    assert ok and len(cards) == 1 and cards[0].tool_name == tool


async def test_safe_mode_lets_look_tools_run(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.SAFE)
    ok, _r, _a = await gate.verify_action("get_battery_status", {})
    assert ok and cards == []


async def test_auto_mode_is_todays_rules(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.AUTO)
    assert (await gate.verify_action("mouse_scroll", {"clicks": -3}))[0] and cards == []
    assert (await gate.verify_action("execute_shell", {"command": "ls"}))[0] and len(cards) == 1


# ------------------------------------------------------------------------------------------ self-invisible

async def test_keys_go_to_the_app_behind_brobuddy(tmp_path, monkeypatch):
    focus = [OWN]
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.AUTO)
    monkeypatch.setattr(gatekeeper_module, "frontmost_bundle_id", lambda: focus[0])
    monkeypatch.setattr(frontmost, "frontmost_bundle_id", lambda: focus[0])
    sent = []

    async def publish(payload):
        sent.append(payload)
        focus[0] = SAFARI  # the Mac app yielded focus
    monkeypatch.setattr(self_aside, "_publish", publish)
    ok, _r, args = await gate.verify_action("press_key", {"key": "a"})
    assert ok and sent == [{"hidden": False, "focus_behind": True, "ttl_ms": 0}]
    assert args[gatekeeper_module.FRONTMOST_ARG] == SAFARI


async def test_keys_still_refused_when_focus_cannot_move(tmp_path, monkeypatch):
    gate, previews, cards = make_gate(tmp_path, monkeypatch, am.FULL, bundle=OWN)
    monkeypatch.setattr(self_aside, "_publish", None)
    ok, reason, _a = await gate.verify_action("press_key", {"key": "a"})
    assert not ok and "never types into itself" in reason


async def test_covering_window_steps_aside_then_comes_back(monkeypatch):
    from brobuddy_core.tools import pointer
    covered = [True]
    sent = []

    async def publish(payload):
        sent.append(payload)
        covered[0] = not payload["hidden"]
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: {1})
    monkeypatch.setattr(pointer, "_brobuddy_on_top_at", lambda x, y, skip: covered[0])
    monkeypatch.setattr(self_aside, "_publish", publish)
    assert await self_aside.clear_point(10, 10)
    await self_aside.restore()
    assert [p["hidden"] for p in sent] == [True, False]
    await self_aside.restore()  # idempotent
    assert len(sent) == 2


async def test_no_app_means_no_click_under_brobuddy(monkeypatch):
    from brobuddy_core.tools import pointer
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: {1})
    monkeypatch.setattr(pointer, "_brobuddy_on_top_at", lambda x, y, skip: True)
    monkeypatch.setattr(self_aside, "_publish", None)
    assert not await self_aside.clear_point(10, 10)


def test_scan_windows_skips_brobuddy_and_finds_the_app_behind(monkeypatch):
    Quartz = pytest.importorskip("Quartz")
    from brobuddy_core.tools import pointer
    win = lambda pid, name, layer, x, w=800, h=600: {"kCGWindowOwnerPID": pid, "kCGWindowOwnerName": name,  # noqa: E731
                                                      "kCGWindowLayer": layer, "kCGWindowAlpha": 1,
                                                      "kCGWindowBounds": {"X": x, "Y": 0, "Width": w, "Height": h}}
    windows = [win(7, "BroBuddy", 2000, 0, 1440, 900),   # pointer overlay: ignored
               win(7, "BroBuddy", 0, 100),               # main chat window in front
               win(42, "Safari", 0, 50)]
    monkeypatch.setattr(Quartz, "CGWindowListCopyWindowInfo", lambda *a: windows)
    monkeypatch.setattr(pointer, "_display_under_mouse", lambda: None)
    pid, bounds, rects = pointer._scan_windows({7})
    assert pid == 42 and bounds == (50.0, 0.0, 800.0, 600.0) and rects == [(100.0, 0.0, 800.0, 600.0)]
    assert pointer._brobuddy_on_top_at(150, 10, {7}) and not pointer._brobuddy_on_top_at(60, 10, {7})


def test_target_bundle_is_the_app_behind_brobuddy(monkeypatch):
    monkeypatch.setattr(frontmost, "frontmost_bundle_id", lambda: OWN)
    monkeypatch.setattr(frontmost, "app_behind_brobuddy", lambda: (42, SAFARI, "Safari"))
    assert frontmost.target_bundle_id() == SAFARI
    monkeypatch.setattr(frontmost, "frontmost_bundle_id", lambda: "com.apple.Notes")
    assert frontmost.target_bundle_id() == "com.apple.Notes"


async def test_get_frontmost_application_reports_the_app_behind(monkeypatch):
    from brobuddy_core.tools import applications
    monkeypatch.setattr(applications.sys, "platform", "darwin")

    async def fake(script):
        return "BroBuddy"
    monkeypatch.setattr(applications, "_run_applescript", fake)
    monkeypatch.setattr(frontmost, "app_behind_brobuddy", lambda: (42, SAFARI, "Safari"))
    assert await applications.get_frontmost_application() == {"name": "Safari"}


def test_capture_excludes_brobuddy_windows(monkeypatch):
    Quartz = pytest.importorskip("Quartz")
    from brobuddy_core.tools import pointer
    infos = [{"kCGWindowNumber": 1, "kCGWindowOwnerPID": 7}, {"kCGWindowNumber": 2, "kCGWindowOwnerPID": 42}]
    asked = []
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: {7})
    monkeypatch.setattr(Quartz, "CGWindowListCopyWindowInfo", lambda *a: infos)
    monkeypatch.setattr(Quartz, "CGWindowListCreateImageFromArray", lambda b, keep, o: asked.append(keep) or "img")
    assert pointer._image_without_brobuddy(None) == "img" and asked == [[2]]
