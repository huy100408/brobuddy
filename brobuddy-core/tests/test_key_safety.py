"""Return / quit / delete shortcuts and multi-line typing ask a person, even in Turbo and auto-approve."""
from __future__ import annotations

import pytest

from brobuddy_core.events import EventBus
from brobuddy_core.macros.compiler import compile_macro
from brobuddy_core.security import gatekeeper as gatekeeper_module
from brobuddy_core.security import keys
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy

LOOSE = SecurityPolicy(strict_mode=False)  # strict mode already asks for every key; prove the new rules alone
MESSAGES, MAIL, SLACK, SAFARI = "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.apple.Safari"
TERMINAL = "com.apple.Terminal"
TEXTEDIT = "com.apple.TextEdit"


def ev(tool, args, bundle, policy=LOOSE):
    return policy.evaluate(tool, args, {"frontmost": bundle})


# (spelling, severity, requires_human)
SHORTCUTS = [
    ("cmd+q", "DANGEROUS", True), ("command q", "DANGEROUS", True), ("Cmd-Q", "DANGEROUS", True),
    ("cmd+alt+q", "DANGEROUS", True),
    ("cmd+w", "DANGEROUS", True), ("cmd+option+w", "DANGEROUS", True), ("cmd+shift+w", "DANGEROUS", True),
    ("cmd+delete", "DANGEROUS", True), ("cmd+backspace", "DANGEROUS", True), ("\u2318\u232b", "DANGEROUS", True),
    ("cmd+option+delete", "DANGEROUS", True),
    ("cmd+shift+delete", "CRITICAL", True), ("cmd+shift+backspace", "CRITICAL", True),
    ("cmd+shift+option+delete", "CRITICAL", True),
    ("cmd+option+esc", "DANGEROUS", True), ("cmd+option+shift+escape", "CRITICAL", True),
    ("cmd+shift+q", "CRITICAL", True), ("cmd+shift+option+q", "CRITICAL", True),
    ("ctrl+power", "CRITICAL", True), ("ctrl+cmd+power", "CRITICAL", True), ("ctrl+cmd+eject", "CRITICAL", True),
    ("cmd+option+power", "CRITICAL", True), ("ctrl+cmd+option+power", "CRITICAL", True), ("cmd+option+eject", "CRITICAL", True),
    ("ctrl+cmd+option+eject", "CRITICAL", True), ("power", "CRITICAL", True),
    # lock screen: loses the session but destroys nothing -> DANGEROUS, no person required
    ("ctrl+cmd+q", "DANGEROUS", False),
]


@pytest.mark.parametrize("spelling,severity,human", SHORTCUTS)
@pytest.mark.parametrize("bundle", [TEXTEDIT, MESSAGES, TERMINAL, None])
def test_destructive_shortcuts(spelling, severity, human, bundle):
    for tool, args in (("press_key", {"key": spelling}), ("hotkey", {"keys": spelling.replace("-", "+").split("+")}
                                                          if spelling.islower() and " " not in spelling and len(spelling) > 1 else {"key": spelling})):
        got = ev(tool, args, bundle)
        assert got.severity.value == severity, (spelling, tool, got.reason)
        assert got.requires_human is human
        assert got.reason.startswith("This shortcut would")


def test_every_rule_in_the_table_is_covered_by_a_case():
    covered = set()
    for spelling, _s, _h in SHORTCUTS:
        covered.add(keys.parse_chord({"key": spelling}))
    assert {(r.mods, r.key) for r in keys.SHORTCUT_RULES} <= covered


def test_input_shapes_are_equivalent():
    shapes = [{"key": "q", "modifiers": ["command"]}, {"key": "cmd+q"}, {"key": "Command Q"}, {"keys": ["cmd", "q"]},
              {"key": "Q", "modifiers": "Cmd"}, {"combo": "\u2318Q".replace("\u2318", "cmd+")}]
    for shape in shapes:
        assert keys.parse_chord(shape) == (frozenset({"cmd"}), "q"), shape
    assert keys.parse_chord({"key": "kp_enter"}) == (frozenset(), "return")
    assert keys.parse_chord({"key": "\n"}) == (frozenset(), "return")
    assert keys.parse_chord({"key": "Enter", "modifiers": ["shift"]}) == (frozenset({"shift"}), "return")


@pytest.mark.parametrize("bundle,name", [(MESSAGES, "Messages"), (MAIL, "Mail"), (SLACK, "Slack"), (SAFARI, "Safari"),
                                         ("com.hnc.Discord", "Discord"), ("com.vng.zalo", "Zalo"), (None, "an unknown app")])
@pytest.mark.parametrize("key", ["Return", "enter", "kp_enter", "return+cmd", "cmd+Return", "ctrl+return"])
def test_return_into_a_non_terminal_app_may_send(bundle, name, key):
    got = ev("press_key", {"key": key}, bundle)
    assert got.severity == ActionSeverity.DANGEROUS and got.requires_human and got.risk_category == "may_send"
    assert got.reason == f"Pressing Return in {name} may send or submit something"


@pytest.mark.parametrize("args", [{"key": "Return", "modifiers": ["shift"]}, {"key": "shift+return"},
                                  {"key": "return", "modifiers": ["option"]}, {"keys": ["alt", "enter"]}])
def test_shift_or_option_return_inserts_a_newline(args):
    got = ev("press_key", args, MESSAGES)
    assert got.severity == ActionSeverity.SAFE and not got.requires_human
    assert ev("press_key", args, MESSAGES, SecurityPolicy()).severity == ActionSeverity.DANGEROUS  # strict mode still asks


def test_ordinary_keys_stay_safe_when_not_strict():
    for key in ("a", "tab", "cmd+c", "cmd+v", "cmd+s", "down", "space", "cmd+h"):
        assert ev("press_key", {"key": key}, MESSAGES).severity == ActionSeverity.SAFE, key


def test_terminal_return_behaviour_is_unchanged():
    got = ev("press_key", {"key": "return"}, TERMINAL)
    assert got.risk_category == "terminal_input" and got.requires_human and got.egress
    got = ev("press_key", {"key": "a"}, TERMINAL)
    assert got.risk_category == "terminal_input" and not got.requires_human


# --- typing -------------------------------------------------------------------------
@pytest.mark.parametrize("text", ["hello\nworld", "line one\r\nline two", "ok\r", "\n"])
def test_multi_line_typing_into_a_chat_app_asks(text):
    got = ev("type_text", {"text": text}, MESSAGES)
    assert got.severity == ActionSeverity.DANGEROUS and got.requires_human and got.risk_category == "may_send"
    assert got.reason == "Typing multiple lines into Messages presses Return and may send it"


def test_single_line_typing_is_still_safe_and_unknown_app_newline_still_a_command():
    assert ev("type_text", {"text": "see you at 5"}, MESSAGES).severity == ActionSeverity.SAFE
    got = ev("type_text", {"text": "a\nb"}, None)
    assert got.risk_category == "terminal_command"  # unchanged handling for an unknown app
    got = ev("type_text", {"text": "ls\n"}, TERMINAL)
    assert got.risk_category == "terminal_command"


# --- gatekeeper: Turbo and auto-approve cannot skip it ----------------------------------
def make_gate(tmp_path, monkeypatch, bundle, **kw):
    monkeypatch.setattr(gatekeeper_module, "frontmost_bundle_id", lambda: bundle)
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(strict_mode=False), ApprovalManager(default_timeout=2),
                              AuditLogger(log_path=tmp_path / "audit.jsonl"), bus, **kw)
    cards = []

    async def decide(event):
        cards.append(event)
        await gate.approvals.resolve_request(event.request_id, ApprovalDecisionType.APPROVE)

    bus.subscribe("security_approval_required", decide)
    return gate, cards


@pytest.mark.asyncio
@pytest.mark.parametrize("tool,args", [
    ("press_key", {"key": "return"}), ("press_key", {"key": "q", "modifiers": ["command"]}),
    ("press_key", {"key": "w", "modifiers": ["cmd"]}), ("press_key", {"key": "cmd+shift+delete"}),
    ("type_text", {"text": "hi\nthere"}),
])
async def test_turbo_and_auto_approve_still_ask(tmp_path, monkeypatch, tool, args):
    gate, cards = make_gate(tmp_path, monkeypatch, MESSAGES, turbo_mode=True, auto_approve=True)
    ok, _reason, _args = await gate.verify_action(tool, args)
    assert ok and len(cards) == 1, "a human card must appear"


@pytest.mark.asyncio
async def test_plain_typing_does_not_prompt(tmp_path, monkeypatch):
    gate, cards = make_gate(tmp_path, monkeypatch, MESSAGES, turbo_mode=True, auto_approve=True)
    ok, *_ = await gate.verify_action("type_text", {"text": "hi there"})
    assert ok and not cards


# --- macros ---------------------------------------------------------------------------
LOC = {"bundle_id": MESSAGES, "role": "AXTextArea", "window": "Chat", "title": "iMessage"}


def test_recorded_return_and_quit_steps_are_flagged():
    macro = compile_macro("m", [
        {"action": "key_chord", "locator": LOC, "key": "return", "modifiers": []},
        {"action": "key_chord", "locator": LOC, "key": "q", "modifiers": ["command", "shift"]},
        {"action": "key_chord", "locator": LOC, "key": "c", "modifiers": ["command"]},
    ])
    assert [s["risk"] for s in macro["steps"]] == ["DANGEROUS", "CRITICAL", "DANGEROUS"]


def test_macro_step_with_return_is_human_gated_with_the_specific_reason():
    got = SecurityPolicy().evaluate("press_key", {"macro_action": "key_chord", "key": "return", "modifiers": [],
                                                    "bundle_id": MESSAGES}, {"frontmost": MESSAGES})
    assert got.requires_human and got.risk_category == "may_send" and "Messages" in got.reason
    got = SecurityPolicy().evaluate("press_key", {"macro_action": "key_chord", "key": "q", "modifiers": ["command"]},
                                    {"frontmost": MESSAGES})
    assert got.requires_human and got.reason.startswith("This shortcut would quit Messages")
