"""Irreversible clicks need approval, judged by the REAL control under the click, not the model's words."""
from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path
from unittest.mock import AsyncMock

import pytest

from brobuddy_core.events import EventBus
from brobuddy_core.security import gatekeeper as gatekeeper_module
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import CLICK_GATE_ARG, ActionSeverity, SecurityPolicy
from brobuddy_core.tools import pointer
from brobuddy_core.tools.registry import ToolRegistry

FIXTURE = json.loads((Path(__file__).parent / "fixtures" / "sensitive_fields.json").read_text(encoding="utf-8"))
POLICY = SecurityPolicy()


def real(*labels, role="AXButton", app="Mail", status="found", sensitive=False):
    return {"click_target": {"status": status, "resolved": bool(labels) or sensitive, "labels": list(labels),
                             "role": role, "app": app, "sensitive": sensitive}}


# --- policy: the real label wins -------------------------------------------------

def test_model_says_open_but_the_real_control_is_send():
    for tool, args in (("click_element", {"query": "Open"}), ("click_point", {"x": 5, "y": 5, "label": "Open"}),
                       ("mouse_click", {"x": 5, "y": 5, "target_description": "Open"})):
        evaluation = POLICY.evaluate(tool, args, real("Send"))
        assert evaluation.severity == ActionSeverity.DANGEROUS, tool
        assert evaluation.risk_category == "irreversible_click" and evaluation.click_level == 1
        assert "\u201cSend\u201d" in evaluation.reason and "in Mail" in evaluation.reason
        assert "\u201cOpen\u201d" in evaluation.reason  # the card shows what the AI claimed too
    assert POLICY.evaluate("click_point", {"x": 5, "y": 5, "label": "Open"}, real("Open")).severity == ActionSeverity.SAFE


def test_card_text_names_the_real_label_and_app():
    evaluation = POLICY.evaluate("click_element", {"query": "send|post"}, real("Send", app="Mail"))
    assert evaluation.reason.startswith("Click \u201cSend\u201d in Mail")


@pytest.mark.parametrize("case", [c for c in FIXTURE["irreversible"]], ids=lambda c: f"{c['expected']}:{c['text']}")
def test_every_fixture_word_is_rated_by_the_real_label(case):
    expected = {"none": ActionSeverity.SAFE, "dangerous": ActionSeverity.DANGEROUS, "critical": ActionSeverity.CRITICAL}[case["expected"]]
    # The model only says "Continue": the control's own label decides.
    got = POLICY.evaluate("click_point", {"x": 5, "y": 5, "label": "Continue"}, real(case["text"], role="AXButton"))
    assert got.severity == expected, (case["text"], got.reason)
    if expected == ActionSeverity.CRITICAL:
        assert got.is_sensitive  # never auto-approved
    if expected == ActionSeverity.DANGEROUS:
        assert not got.is_sensitive and got.click_level == 1


def test_money_words_are_critical_and_never_auto_approved():
    for word in ("Pay now", "Buy", "Purchase", "Checkout", "Transfer", "Thanh to\u00e1n", "Mua", "Chuy\u1ec3n kho\u1ea3n", "Chuy\u1ec3n ti\u1ec1n", "\u0110\u1eb7t h\u00e0ng"):
        got = POLICY.evaluate("click_point", {"x": 1, "y": 1}, real(word))
        assert got.severity == ActionSeverity.CRITICAL and got.risk_category == "money_click" and got.click_level == 2, word


def test_a_sensitive_control_is_critical():
    got = POLICY.evaluate("click_point", {"x": 1, "y": 1, "label": "field"}, real(sensitive=True))
    assert got.severity == ActionSeverity.CRITICAL and got.is_sensitive
    assert POLICY.evaluate("click_point", {"x": 1, "y": 1}, real("Card number")).severity == ActionSeverity.CRITICAL
    assert POLICY.evaluate("click_element", {"query": "password"}).severity == ActionSeverity.CRITICAL  # model words still count


def test_unresolved_coordinate_click_needs_approval():
    for tool, args in (("click_point", {"x": 1, "y": 1, "label": "OK"}), ("mouse_click", {"x": 1, "y": 1}),
                       ("click", {"x": 1, "y": 1}), ("mouse_drag", {"start_x": 1, "start_y": 1, "end_x": 2, "end_y": 2}),
                       ("drag", {})):
        for context in (None, {"click_target": {"status": "error", "resolved": False}},
                        {"click_target": {"status": "not_found", "resolved": False}},
                        real()):  # resolved to nothing with a label
            got = POLICY.evaluate(tool, args, context)
            assert got.severity == ActionSeverity.DANGEROUS and got.risk_category == "unresolved_click", (tool, context)
            assert got.click_level == 0 and not got.requires_human  # a human can still approve it (turbo may too)


def test_click_element_unresolved_only_asks_when_the_lookup_failed():
    assert POLICY.evaluate("click_element", {"query": "Refresh"}, {"click_target": {"status": "error"}}).risk_category == "unresolved_click"
    # Nothing found: the tool itself will say so and click nothing.
    assert POLICY.evaluate("click_element", {"query": "Refresh"}, {"click_target": {"status": "not_found"}}).severity == ActionSeverity.SAFE
    assert POLICY.evaluate("click_element", {"query": "Refresh|Reload"}).severity == ActionSeverity.SAFE


def test_a_menu_bar_title_only_opens_a_menu():
    assert POLICY.evaluate("click_element", {"query": "Format"}, real("Format", role="AXMenuBarItem", app="TextEdit")).severity == ActionSeverity.SAFE
    assert POLICY.evaluate("click_element", {"query": "Format"}, real("Format", role="AXButton")).severity == ActionSeverity.DANGEROUS


def test_scroll_and_move_stay_safe():
    assert POLICY.evaluate("mouse_scroll", {"clicks": 3}).severity == ActionSeverity.SAFE
    assert POLICY.evaluate("mouse_move", {"x": 1, "y": 1}).severity == ActionSeverity.SAFE
    assert POLICY.evaluate("mouse_move", {"x": 1, "y": 1, "target_description": "bank login"}).severity == ActionSeverity.CRITICAL


# --- macros keep their per-step approvals ------------------------------------------

def test_macro_step_is_rated_by_its_own_resolved_label_without_a_second_lookup():
    step = {"macro_action": "press", "bundle_id": "com.apple.mail", "label": "Send",
            "target_description": "Delete account Settings AXButton send-button Send"}
    got = POLICY.evaluate("click_element", dict(step))
    assert got.severity == ActionSeverity.DANGEROUS and got.requires_human and got.risk_category == "irreversible_click"
    pay = POLICY.evaluate("click_element", dict(step, label="Pay now"))
    assert pay.severity == ActionSeverity.CRITICAL and pay.requires_human
    # A window title ("Delete account") must not flag every harmless button inside it.
    harmless = POLICY.evaluate("click_element", dict(step, label="Next"))
    assert harmless.severity == ActionSeverity.DANGEROUS and harmless.requires_human
    assert harmless.risk_category != "irreversible_click" and "Review this macro step" in harmless.reason


def test_a_macro_marker_never_makes_a_coordinate_click_trusted():
    got = POLICY.evaluate("click_point", {"x": 1, "y": 1, "label": "Open", "macro_action": "press"})
    assert got.risk_category == "unresolved_click" and got.requires_human


# --- gatekeeper: resolution is time-bounded and fails closed ------------------------

def make_gate(tmp_path, resolver, **kw):
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(), ApprovalManager(default_timeout=2),
                              AuditLogger(log_path=tmp_path / "audit.jsonl"), bus, **kw)
    gate.click_resolver = resolver
    cards = []

    async def decide(event):
        cards.append(event)
        await gate.approvals.resolve_request(event.request_id, ApprovalDecisionType.APPROVE)

    bus.subscribe("security_approval_required", decide)
    return gate, cards


@pytest.mark.asyncio
async def test_gatekeeper_shows_the_real_label_and_binds_the_approval_to_it(tmp_path):
    async def resolver(tool, args):
        return {"status": "found", "resolved": True, "labels": ["Send"], "role": "AXButton", "app": "Mail", "sensitive": False}

    gate, cards = make_gate(tmp_path, resolver)
    ok, _reason, args = await gate.verify_action("click_element", {"query": "Open", CLICK_GATE_ARG: 2})
    assert ok and len(cards) == 1
    assert cards[0].severity == "DANGEROUS" and cards[0].reason.startswith("Click \u201cSend\u201d in Mail")
    assert cards[0].risk_category == "irreversible_click"
    assert args[CLICK_GATE_ARG] == 1  # the model-supplied value was dropped; the approval covers level 1


@pytest.mark.asyncio
async def test_money_click_asks_even_with_auto_approve_and_turbo(tmp_path):
    async def resolver(tool, args):
        return {"status": "found", "resolved": True, "labels": ["Pay now"], "role": "AXButton", "app": "Safari"}

    gate, cards = make_gate(tmp_path, resolver, turbo_mode=True, auto_approve=True)
    ok, _r, args = await gate.verify_action("click_point", {"x": 3, "y": 4, "label": "Continue"})
    assert ok and len(cards) == 1 and cards[0].severity == "CRITICAL" and args[CLICK_GATE_ARG] == 2


@pytest.mark.asyncio
async def test_irreversible_click_asks_even_with_auto_approve_and_turbo(tmp_path):
    async def resolver(tool, args):
        return {"status": "found", "resolved": True, "labels": ["Send"], "role": "AXButton", "app": "Mail"}

    gate, cards = make_gate(tmp_path, resolver, turbo_mode=True, auto_approve=True)
    ok, _r, _args = await gate.verify_action("click_point", {"x": 3, "y": 4, "label": "Continue"})
    assert ok and len(cards) == 1 and cards[0].risk_category == "irreversible_click"


@pytest.mark.asyncio
async def test_harmless_resolved_click_is_not_prompted(tmp_path):
    async def resolver(tool, args):
        return {"status": "found", "resolved": True, "labels": ["Refresh"], "role": "AXButton", "app": "Safari"}

    gate, cards = make_gate(tmp_path, resolver)
    ok, _r, args = await gate.verify_action("click_point", {"x": 3, "y": 4, "label": "Refresh"})
    assert ok and not cards and args[CLICK_GATE_ARG] == 0


@pytest.mark.asyncio
@pytest.mark.parametrize("failure", ["raises", "hangs", "no_resolver", "garbage"])
async def test_lookup_failure_means_approval(tmp_path, monkeypatch, failure):
    monkeypatch.setattr(gatekeeper_module, "CLICK_RESOLVE_TIMEOUT", 0.05)

    async def boom(tool, args):
        raise RuntimeError("AX hung")

    async def hang(tool, args):
        await asyncio.sleep(5)

    async def garbage(tool, args):
        return "nope"

    resolver = {"raises": boom, "hangs": hang, "no_resolver": None, "garbage": garbage}[failure]
    gate, cards = make_gate(tmp_path, resolver)
    started = time.monotonic()
    ok, _r, args = await gate.verify_action("click_point", {"x": 3, "y": 4, "label": "OK"})
    assert time.monotonic() - started < 1
    assert ok and len(cards) == 1 and cards[0].risk_category == "unresolved_click" and args[CLICK_GATE_ARG] == 0


@pytest.mark.asyncio
async def test_macro_click_steps_are_not_looked_up_again(tmp_path):
    called = []

    async def resolver(tool, args):
        called.append(tool)
        return {}

    gate, cards = make_gate(tmp_path, resolver)
    ok, _r, _a = await gate.verify_action("click_element", {"macro_action": "press", "label": "Next", "bundle_id": "x.y"})
    assert ok and called == [] and len(cards) == 1  # one approval per macro step, as before


# --- the tools re-check right before clicking --------------------------------------

def node(role, title=None, **kw):
    return dict(role=role, title=title, x=300, y=200, width=40, height=20, **kw)


def click_registry(monkeypatch, **kw):
    clicks, order = [], []
    registry = ToolRegistry()
    registry.register("take_screenshot", "", {})(AsyncMock())
    pointer.register_pointer_tools(registry)
    monkeypatch.setattr(pointer, "GLIDE_WAIT", kw.get("glide", 0))
    monkeypatch.setattr(pointer, "_mouse_location", lambda: (10, 10))
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: set())
    monkeypatch.setattr(pointer, "_brobuddy_on_top_at", lambda x, y, skip: False)

    async def fake_click(gx, gy, button, double):
        order.append("click")
        clicks.append((gx, gy))
        return {"status": "success"}

    async def publisher(payload):
        order.append("publish")

    monkeypatch.setattr(pointer, "_click_at", fake_click)
    pointer.set_pointer_publisher(publisher)
    return registry, clicks, order


def found(label, role="AXButton"):
    payload = pointer.build_element_pointer(node(role, label), (1, 0, 0, 1000, 800), label, 1.5)
    return {"status": "pointed", "pointer": payload, "element": {"role": role, "title": label},
            "labels": [label], "app": "Mail"}


@pytest.mark.asyncio
async def test_click_element_refuses_a_control_worse_than_what_was_approved(monkeypatch):
    registry, clicks, _ = click_registry(monkeypatch)
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Send"))
    # approved as harmless (gate 0), or called directly without a gatekeeper: refused
    for args in ({"query": "Open", CLICK_GATE_ARG: 0}, {"query": "Open"}):
        result = await registry.execute("click_element", args)
        assert result["status"] == "error" and "Send" in result["error"], args
    assert clicks == []
    assert (await registry.execute("click_element", {"query": "Open", CLICK_GATE_ARG: 1}))["status"] == "clicked"
    assert len(clicks) == 1
    # the approval for "Send" (1) does not cover a payment (2)
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Pay now"))
    assert (await registry.execute("click_element", {"query": "Open", CLICK_GATE_ARG: 1}))["status"] == "error"
    assert len(clicks) == 1
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_click_point_rechecks_the_control_after_the_glide(monkeypatch):
    registry, clicks, _ = click_registry(monkeypatch)
    geometry = dict(display_id=1, image_width=1280, image_height=832, origin_x=0, origin_y=0, screen_width=1280,
                    screen_height=832, captured_at=time.monotonic())
    monkeypatch.setattr(pointer, "_capture_identified", lambda *a: ({"status": "captured"}, geometry))
    await registry.execute("take_screenshot", {})
    hits = iter([{"role": "AXButton", "labels": ["Send"], "sensitive": False, "app": "Mail", "resolved": True}])
    monkeypatch.setattr(pointer, "_element_at_point", lambda x, y: next(hits, None))
    result = await registry.execute("click_point", {"x": 100, "y": 100, "label": "Open", CLICK_GATE_ARG: 0})
    assert result["status"] == "error" and "Send" in result["error"] and clicks == []
    monkeypatch.setattr(pointer, "_element_at_point",
                        lambda x, y: {"role": "AXButton", "labels": ["Open"], "sensitive": False, "app": "Mail", "resolved": True})
    assert (await registry.execute("click_point", {"x": 100, "y": 100, "label": "Open", CLICK_GATE_ARG: 0}))["status"] == "clicked"
    pointer.set_pointer_publisher(None)


# --- resolver used by the gatekeeper ------------------------------------------------

@pytest.mark.asyncio
async def test_registry_resolver_uses_the_real_element(monkeypatch):
    registry, _, _ = click_registry(monkeypatch)
    resolve = registry.click_resolver
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Send"))
    got = await resolve("click_element", {"query": "Open"})
    assert got["resolved"] and got["labels"] == ["Send"] and got["app"] == "Mail" and got["role"] == "AXButton"
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: None)
    assert (await resolve("click_element", {"query": "Nope"}))["status"] == "not_found"

    def boom(q, l, d):
        raise RuntimeError("no window")

    monkeypatch.setattr(pointer, "_locate_element", boom)
    assert (await resolve("click_element", {"query": "x"}))["status"] == "error"

    def secure(q, l, d):
        raise pointer.SensitiveFieldError(q)

    monkeypatch.setattr(pointer, "_locate_element", secure)
    assert (await resolve("click_element", {"query": "password"}))["sensitive"] is True

    # global-point tools hit-test the point; an empty or failed hit-test is unresolved
    monkeypatch.setattr(pointer, "_element_at_point",
                        lambda x, y: {"role": "AXButton", "labels": ["Delete"], "sensitive": False, "app": "Finder", "resolved": True})
    got = await resolve("mouse_click", {"x": 10, "y": 20})
    assert got["resolved"] and got["labels"] == ["Delete"] and got["app"] == "Finder"
    both = await resolve("mouse_drag", {"start_x": 1, "start_y": 2, "end_x": 3, "end_y": 4})
    assert both["labels"] == ["Delete", "Delete"]
    monkeypatch.setattr(pointer, "_element_at_point", lambda x, y: None)
    assert (await resolve("mouse_click", {"x": 10, "y": 20}))["resolved"] is False
    assert (await resolve("mouse_click", {"x": "a"}))["resolved"] is False
    assert (await resolve("click_point", {"x": 1, "y": 1}))["status"] == "error"  # no fresh screenshot


@pytest.mark.asyncio
async def test_click_point_resolution_unions_the_snapped_and_the_hit_control(monkeypatch):
    registry, _, _ = click_registry(monkeypatch)
    geometry = dict(display_id=1, image_width=1000, image_height=800, origin_x=0, origin_y=0, screen_width=1000,
                    screen_height=800, captured_at=time.monotonic())
    monkeypatch.setattr(pointer, "_capture_identified", lambda *a: ({"status": "captured"}, geometry))
    await registry.execute("take_screenshot", {})
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Archive"))
    monkeypatch.setattr(pointer, "_element_at_point",
                        lambda x, y: {"role": "AXButton", "labels": ["Send"], "sensitive": False, "app": "Mail", "resolved": True})
    got = await registry.click_resolver("click_point", {"x": 320, "y": 210, "label": "Archive"})
    assert set(got["labels"]) == {"Archive", "Send"}  # the worse one is what the policy then sees
    evaluation = POLICY.evaluate("click_point", {"x": 320, "y": 210, "label": "Archive"}, {"click_target": got})
    assert evaluation.severity == ActionSeverity.DANGEROUS and evaluation.click_level == 1


# --- stop everything: the glide-then-click is cancellable ------------------------------

@pytest.mark.asyncio
async def test_stop_during_the_glide_prevents_the_click(monkeypatch):
    registry, clicks, order = click_registry(monkeypatch, glide=0.3)
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Go"))
    task = asyncio.create_task(registry.execute("click_element", {"query": "Go"}))
    await asyncio.sleep(0.1)
    assert pointer.abort_pending_clicks() == 1  # one glide in flight
    result = await asyncio.wait_for(task, 2)
    assert result["status"] == "cancelled" and "stopped by you" in result["error"]
    assert clicks == [] and order == ["publish"]
    assert pointer.abort_pending_clicks() == 0  # idempotent: nothing left in flight
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_stop_during_the_last_lookup_still_prevents_the_click(monkeypatch):
    registry, clicks, _ = click_registry(monkeypatch)
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Go"))

    async def slow_hit(gx, gy, timeout=2.5):
        pointer.abort_pending_clicks()  # the user hits stop while the final control check runs
        return None

    monkeypatch.setattr(pointer, "_hit_test", slow_hit)
    result = await registry.execute("click_element", {"query": "Go", CLICK_GATE_ARG: 0})
    assert result["status"] == "cancelled" and clicks == []
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_a_click_started_after_the_stop_is_not_affected(monkeypatch):
    registry, clicks, _ = click_registry(monkeypatch)
    monkeypatch.setattr(pointer, "_locate_element", lambda q, l, d: found("Go"))
    pointer.abort_pending_clicks()
    assert (await registry.execute("click_element", {"query": "Go"}))["status"] == "clicked" and len(clicks) == 1
    pointer.set_pointer_publisher(None)


# --- pointing, circling and highlighting never enter a private field ------------------------

@pytest.mark.asyncio
async def test_point_at_refuses_a_private_field(monkeypatch):
    registry, _, _ = click_registry(monkeypatch)
    geometry = dict(display_id=1, image_width=1000, image_height=800, origin_x=0, origin_y=0, screen_width=1000,
                    screen_height=800, captured_at=time.monotonic())
    monkeypatch.setattr(pointer, "_capture_identified", lambda *a: ({"status": "captured"}, geometry))
    await registry.execute("take_screenshot", {})
    monkeypatch.setattr(pointer, "_element_at_point",
                        lambda x, y: {"role": "AXSecureTextField", "labels": [], "sensitive": True, "app": "Safari", "resolved": True})
    result = await registry.execute("point_at", {"x": 10, "y": 10, "label": "box"})
    assert result["status"] == "error" and "private field" in result["error"] and "pointer" not in result
    monkeypatch.setattr(pointer, "_element_at_point",
                        lambda x, y: {"role": "AXButton", "labels": ["OK"], "sensitive": False, "app": "Safari", "resolved": True})
    assert (await registry.execute("point_at", {"x": 10, "y": 10, "label": "OK"}))["status"] == "pointed"
    pointer.set_pointer_publisher(None)


@pytest.mark.asyncio
async def test_point_at_element_explains_why_it_will_not_point_at_a_password_field(monkeypatch):
    registry, _, _ = click_registry(monkeypatch)
    secure = node("AXTextField", "Password", subrole="AXSecureTextField", sensitive=True)
    monkeypatch.setattr(pointer, "_collect_frontmost_nodes", lambda: ([secure], None, []))
    monkeypatch.setattr(pointer, "_display_for_point", lambda x, y: (1, 0, 0, 1920, 1080))
    for tool in ("point_at_element", "click_element"):
        result = await registry.execute(tool, {"query": "password"})
        assert result["status"] == "error" and "private field" in result["error"], tool
    # a different query is just "not found", not an accusation
    plain = await registry.execute("point_at_element", {"query": "Refresh"})
    assert "private field" not in plain["error"]


@pytest.mark.asyncio
async def test_draw_refuses_strokes_over_a_private_field_and_highlight_explains(monkeypatch):
    from brobuddy_core.tools import draw

    published = []

    async def publish(event):
        published.append(event)

    bounds = lambda: (0, 0, 2000, 2000)  # noqa: E731
    seen = []

    async def guard(strokes):
        seen.append(strokes)
        return "private"

    service = draw.DrawingService(publish, bounds=bounds, guard=guard)
    out = await service.draw(strokes=[{"type": "circle", "rect": {"x": 10, "y": 10, "width": 50, "height": 20}}])
    assert out == {"status": "error", "error": "private"} and published == [] and seen

    async def lookup_failure(strokes):
        raise RuntimeError("AX")

    service.guard = lookup_failure
    assert (await service.draw(strokes=[{"type": "numbered_pin", "point": {"x": 5, "y": 5}}]))["status"] == "drawn"

    # the real guard looks at a few anchor points of the strokes
    clean = draw.validate_strokes([{"type": "circle", "rect": {"x": 10, "y": 10, "width": 50, "height": 20}}], (0, 0, 2000, 2000))
    assert draw.anchor_points(clean) == [(35.0, 20.0)]
    sensitive_hit = {"sensitive": True, "labels": [], "role": "AXSecureTextField", "app": "", "resolved": True}
    monkeypatch.setattr(pointer, "_element_at_point", lambda x, y: sensitive_hit)
    assert "private field" in await draw.private_field_guard(clean)
    monkeypatch.setattr(pointer, "_element_at_point", lambda x, y: None)
    assert await draw.private_field_guard(clean) is None

    registry = ToolRegistry()
    setattr(registry, "event_bus", EventBus())
    draw.register_draw_tools(registry)

    def secure(q, l, d):
        raise pointer.SensitiveFieldError(q)

    monkeypatch.setattr(pointer, "_locate_element", secure)
    result = await registry.execute("highlight_element", {"query": "password"})
    assert result["status"] == "error" and "private field" in result["error"]
