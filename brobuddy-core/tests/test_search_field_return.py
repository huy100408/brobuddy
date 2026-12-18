"""Plain Return is SAFE only in a verified search / address / launcher field; everything else keeps asking."""
from __future__ import annotations

import pytest

from brobuddy_core.events import EventBus
from brobuddy_core.security import gatekeeper as gatekeeper_module
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.security.search_field import is_search_focus

SAFARI, CHROME, FINDER, NOTES = "com.apple.Safari", "com.google.Chrome", "com.apple.finder", "com.apple.Notes"
MAIL, MESSAGES, SLACK, DISCORD = "com.apple.mail", "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord"
ZALO, WHATSAPP, MESSENGER, TELEGRAM = "com.vng.zalo", "net.whatsapp.WhatsApp", "com.facebook.archon", "ru.keepcoder.Telegram"
SPOTLIGHT, RAYCAST, ALFRED = "com.apple.Spotlight", "com.raycast.macos", "com.runningwithcrayons.Alfred"
TERMINAL, TEXTEDIT = "com.apple.Terminal", "com.apple.TextEdit"


def field(role="AXTextField", subrole="", **labels):
    return {"role": role, "subrole": subrole, "sensitive": False, **labels}


SEARCH = [
    (SAFARI, field("AXSearchField")), (FINDER, field("AXSearchField", title="Search")), (MAIL, field("AXSearchField")),
    (NOTES, field("AXTextField", "AXSearchField")), (MESSAGES, field("AXSearchField")), (SLACK, field("AXSearchField")),
    (CHROME, field("AXTextField", description="Address and search bar")), (SAFARI, field("AXTextField", description="Smart Search field")),
    (SAFARI, field("AXComboBox", title="Address and Search")), ("org.mozilla.firefox", field("AXTextField", placeholder="Search or enter address")),
    (CHROME, field("AXTextArea", title="Search")), (CHROME, field("AXTextField", description="Tìm kiếm")),
    (CHROME, field("AXTextField", identifier="omnibox")), (CHROME, field("AXTextField", placeholder="Search Google or type a URL")),
    (SPOTLIGHT, field("AXTextField")), (RAYCAST, field("AXTextField", description="Search for apps and commands…")), (ALFRED, field("AXTextArea")),
    (FINDER, field("AXTextField", description="Find")), (NOTES, field("AXTextField", placeholder="Tìm")),
]
NOT_SEARCH = [
    (MESSAGES, field("AXTextArea", description="iMessage")), (MESSAGES, field("AXTextField", description="Message")),
    (SLACK, field("AXTextField", description="Search or message")), (SLACK, field("AXTextArea", title="Message #general")),
    (SLACK, field("AXTextField", description="Search")),  # chat app: only the real AXSearchField counts
    (DISCORD, field("AXTextField", description="Search")), (ZALO, field("AXTextField", description="Tìm kiếm")),
    (WHATSAPP, field("AXTextField", placeholder="Search or start new chat")), (MESSENGER, field("AXTextField", placeholder="Search")),
    (TELEGRAM, field("AXTextArea", description="Write a message…")), (MAIL, field("AXTextField", description="Search messages")),
    (MAIL, field("AXTextArea", description="Message body")), (MAIL, field("AXTextField", title="Subject")),
    (SAFARI, field("AXTextField", description="Reply")), (CHROME, field("AXTextArea", description="Message ChatGPT")),
    (CHROME, field("AXTextField", description="Search or compose a message")), (CHROME, field("AXTextField", description="Add a comment")),
    (TEXTEDIT, field("AXTextArea")), (SAFARI, field("AXTextField")), (SAFARI, field("AXButton", description="Search")),
    (SAFARI, field("AXWebArea", description="Search")), (SAFARI, field("AXStaticText", title="Search")),
    (SAFARI, field("AXTextField", sensitive=True, description="Search")), (SAFARI, field("AXSearchField", sensitive=True)),
    (SPOTLIGHT, field("AXTextField", sensitive=True)), (SPOTLIGHT, field("AXButton")),
    (NOTES, field("AXTextField", description="Note title")),
    # fail closed
    (SAFARI, None), (SAFARI, {}), (SAFARI, {"sensitive": False}), (SAFARI, "AXSearchField"), (SAFARI, []), (None, field("AXSearchField")),
    ("", field("AXSearchField")), (SPOTLIGHT, None), (SAFARI, {"role": "AXSearchField", "sensitive": True}),
]


@pytest.mark.parametrize("bundle,focus", SEARCH)
def test_search_fields_are_recognised(bundle, focus):
    assert is_search_focus(bundle, focus)


@pytest.mark.parametrize("bundle,focus", NOT_SEARCH)
def test_everything_else_is_not(bundle, focus):
    assert not is_search_focus(bundle, focus)


def evaluate(args, bundle, focus, strict=True):
    ctx = {"frontmost": bundle}
    if focus is not None:
        ctx["focused_field"] = focus
    return SecurityPolicy(strict_mode=strict).evaluate("press_key", args, ctx)


@pytest.mark.parametrize("strict", [True, False])
@pytest.mark.parametrize("bundle,focus", SEARCH)
def test_plain_return_is_safe_in_a_search_field(strict, bundle, focus):
    for args in ({"key": "return"}, {"key": "enter"}, {"key": "Return", "modifiers": []}, {"key": "\n"}):
        got = evaluate(args, bundle, focus, strict)
        assert got.severity == ActionSeverity.SAFE and not got.requires_human, (bundle, focus, args, got.reason)


@pytest.mark.parametrize("bundle,focus", NOT_SEARCH)
def test_plain_return_elsewhere_still_asks(bundle, focus):
    got = evaluate({"key": "return"}, bundle, focus)
    assert got.requires_human and got.risk_category == "may_send"


@pytest.mark.parametrize("args", [{"key": "return", "modifiers": ["command"]}, {"key": "cmd+return"}, {"key": "return", "modifiers": ["control"]},
                                  {"key": "return", "modifiers": ["command", "shift"]}])
def test_return_with_cmd_or_ctrl_asks_even_in_search_fields(args):
    assert evaluate(args, SAFARI, field("AXSearchField")).requires_human


@pytest.mark.parametrize("args", [{"key": "return", "modifiers": ["shift"]}, {"key": "return", "modifiers": ["option"]}])
def test_shift_option_return_stay_safe_in_non_strict_mode(args):
    assert evaluate(args, MESSAGES, field("AXTextArea"), strict=False).severity == ActionSeverity.SAFE


@pytest.mark.parametrize("bundle", [TERMINAL, "com.microsoft.VSCode", "com.googlecode.iterm2"])
def test_terminals_never_get_the_search_exemption(bundle):
    got = evaluate({"key": "return"}, bundle, field("AXSearchField"))
    assert got.requires_human and got.risk_category == "terminal_input"


def test_own_app_is_still_refused():
    assert evaluate({"key": "return"}, "com.brobuddy.mac", field("AXSearchField")).blocked


@pytest.mark.parametrize("key,mods", [("w", ["command"]), ("q", ["command"]), ("delete", ["command"])])
def test_destructive_shortcuts_ignore_the_focus(key, mods):
    got = evaluate({"key": key, "modifiers": mods}, SAFARI, field("AXSearchField"))
    assert got.requires_human


def test_typing_newline_into_a_search_field_still_asks():
    got = SecurityPolicy().evaluate("type_text", {"text": "cats\n"}, {"frontmost": SAFARI, "focused_field": field("AXSearchField")})
    assert got.requires_human


# --- the gatekeeper probes the focus only for plain Return and fails closed --------------------------------


def make_gate(tmp_path, monkeypatch, bundle, probe, **kw):
    monkeypatch.setattr(gatekeeper_module, "frontmost_bundle_id", lambda: bundle)
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(), ApprovalManager(default_timeout=2),
                              AuditLogger(log_path=tmp_path / "audit.jsonl"), bus, **kw)
    gate.focus_probe = probe
    cards = []

    async def decide(event):
        cards.append(event)
        await gate.approvals.resolve_request(event.request_id, ApprovalDecisionType.APPROVE)

    bus.subscribe("security_approval_required", decide)
    return gate, cards


async def test_gatekeeper_return_in_search_field_runs_without_a_card(tmp_path, monkeypatch):
    async def probe():
        return field("AXSearchField")
    gate, cards = make_gate(tmp_path, monkeypatch, SAFARI, probe)
    ok, _r, args = await gate.verify_action("press_key", {"key": "return"})
    assert ok and not cards


@pytest.mark.parametrize("probe_kind", ["none", "raises", "slow", "chat", "garbage"])
async def test_gatekeeper_fails_closed_when_focus_is_unknown(tmp_path, monkeypatch, probe_kind):
    import asyncio

    async def probe():
        if probe_kind == "raises":
            raise RuntimeError("AX hung")
        if probe_kind == "slow":
            await asyncio.sleep(5)
        if probe_kind == "chat":
            return field("AXTextArea", description="iMessage")
        if probe_kind == "garbage":
            return "AXSearchField"
        return {}
    monkeypatch.setattr(gatekeeper_module, "FOCUS_PROBE_TIMEOUT", 0.05)
    gate, cards = make_gate(tmp_path, monkeypatch, SAFARI, None if probe_kind == "none" else probe)
    ok, _r, _a = await gate.verify_action("press_key", {"key": "return"})
    assert ok and len(cards) == 1, "a person must be asked"


async def test_gatekeeper_probes_only_for_plain_return(tmp_path, monkeypatch):
    calls = []

    async def probe():
        calls.append(1)
        return field("AXSearchField")
    gate, cards = make_gate(tmp_path, monkeypatch, SAFARI, probe)
    await gate.verify_action("press_key", {"key": "tab"})
    await gate.verify_action("press_key", {"key": "return", "modifiers": ["command"]})
    assert not calls
    await gate.verify_action("press_key", {"key": "return"})
    assert calls


async def test_turbo_and_auto_approve_do_not_widen_the_exemption(tmp_path, monkeypatch):
    async def probe():
        return field("AXTextArea", description="iMessage")
    gate, cards = make_gate(tmp_path, monkeypatch, MESSAGES, probe, turbo_mode=True, auto_approve=True)
    await gate.verify_action("press_key", {"key": "return"})
    assert len(cards) == 1


def test_probe_result_carries_labels_never_the_value(monkeypatch):
    from brobuddy_core.tools import pointer
    src = open(pointer.__file__).read()
    start = src.index("def _focused_field_probe")
    body = src[start: src.index("def _display_under_mouse")]
    assert "AXValue\"" not in body and "AXSelectedText" not in body
