"""One shared sensitive-field / irreversible-control check, driven by one JSON fixture.

The macOS Swift app mirrors tests/fixtures/sensitive_fields.json; every rule change needs a case there.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from brobuddy_core.events import EventBus
from brobuddy_core.macros import compiler
from brobuddy_core.security import sensitive
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.tools import pointer

FIXTURE = json.loads((Path(__file__).parent / "fixtures" / "sensitive_fields.json").read_text(encoding="utf-8"))
LEVELS = {"none": sensitive.NONE, "dangerous": sensitive.DANGEROUS, "critical": sensitive.CRITICAL}


def _element_args(case):
    return {k: v for k, v in case.items() if k != "expected"}


def test_fixture_is_substantial_and_bilingual():
    assert len(FIXTURE["elements"]) >= 60 and len(FIXTURE["texts"]) >= 60 and len(FIXTURE["irreversible"]) >= 90
    blob = json.dumps(FIXTURE, ensure_ascii=False)
    for needle in ("Mật khẩu", "Số thẻ", "Hộ chiếu", "Cụm từ khôi phục", "Gửi", "Thanh toán", "Hủy đăng ký"):
        assert needle in blob
    assert {c["expected"] for c in FIXTURE["irreversible"]} == {"none", "dangerous", "critical"}


@pytest.mark.parametrize("case", FIXTURE["elements"], ids=lambda c: f"{c['expected']}:{c.get('role', '')}:{c.get('title') or c.get('description') or c.get('identifier') or c.get('placeholder') or ''}")
def test_element_fixture(case):
    assert sensitive.is_sensitive_element(**_element_args(case)) is case["expected"]


@pytest.mark.parametrize("case", FIXTURE["texts"], ids=lambda c: f"{c['expected']}:{c['text']}")
def test_text_fixture(case):
    assert sensitive.is_sensitive_text(case["text"]) is case["expected"]


@pytest.mark.parametrize("case", FIXTURE["irreversible"], ids=lambda c: f"{c['expected']}:{c['text']}")
def test_irreversible_fixture(case):
    level, word = sensitive.classify_irreversible([case["text"]])
    assert level == LEVELS[case["expected"]], (case["text"], word)
    assert bool(word) == (level > 0)


def test_diacritics_and_case_do_not_matter_for_most_words():
    assert sensitive.classify_irreversible(["XÓA"])[0] == sensitive.DANGEROUS
    assert sensitive.classify_irreversible(["xoá"])[0] == sensitive.DANGEROUS
    assert sensitive.classify_irreversible(["THANH TOAN"])[0] == sensitive.CRITICAL
    assert sensitive.is_sensitive_text("MAT KHAU") and sensitive.is_sensitive_text("mật khẩu")


def test_ambiguous_vietnamese_words_need_their_tone_marks():
    # "go", "ban" and "dang" are ordinary words once the diacritics are gone.
    for plain in ("Go", "Ban", "Dang", "Đang tải", "Bạn bè"):
        assert sensitive.classify_irreversible([plain])[0] == sensitive.NONE, plain


def test_every_positive_element_is_secure_for_the_macro_recorder():
    # The recorder is stricter than the element check (any role), never looser.
    for case in FIXTURE["elements"]:
        if case["expected"]:
            loc = {k: v for k, v in _element_args(case).items() if k in
                   ("role", "subrole", "title", "description", "help", "identifier", "placeholder", "role_description")}
            if case.get("protected"):
                loc["secure"] = True
            assert compiler.secure(loc), case


def test_pointer_never_ranks_a_sensitive_field():
    for case in FIXTURE["elements"]:
        if not case["expected"]:
            continue
        fields = _element_args(case)
        query = next((fields.get(k) for k in ("title", "description", "help", "identifier") if fields.get(k)), "")
        if not query:
            continue  # no walked label to ask for it by name (secure roles, placeholder-only fields)
        node = {"role": fields.get("role", ""), "subrole": fields.get("subrole", ""), "title": fields.get("title"),
                "description": fields.get("description"), "help": fields.get("help"),
                "identifier": fields.get("identifier"), "x": 10, "y": 10, "width": 100, "height": 20,
                "value": "x" if fields.get("value_present") else None, "role_description": fields.get("role_description"),
                "sensitive": bool(fields.get("protected"))}
        assert pointer.rank_elements(query, [node]) is None, case
        if fields.get("role") not in pointer._CONTAINER_ROLES:  # containers are never pointed at anyway
            assert pointer.sensitive_match(query, [node]), case


def test_secret_values_are_recognised():
    assert sensitive.looks_like_secret_value("4111 1111 1111 1111")
    assert sensitive.looks_like_secret_value("my ssn 123-45-6789")
    assert sensitive.looks_like_secret_value("GB82 WEST 1234 5698 7654 32")
    for ordinary in ("4111111111111112", "call 0912345678", "2024 12 31", "hello"):
        assert not sensitive.looks_like_secret_value(ordinary)


# --- typing tools ------------------------------------------------------------

def test_policy_typing_into_a_sensitive_focused_field_is_critical_and_masked():
    policy = SecurityPolicy()
    plain = policy.evaluate("type_text", {"text": "hello there"}, {"frontmost": "com.apple.Notes"})
    assert plain.severity == ActionSeverity.SAFE
    focused = policy.evaluate("type_text", {"text": "hello there"}, {"frontmost": "com.apple.Notes", "focused_sensitive": True})
    assert focused.severity == ActionSeverity.CRITICAL and focused.requires_masked_input and focused.is_sensitive


@pytest.mark.parametrize("text", ["mật khẩu của tôi là abc", "my account number is 12345", "4111 1111 1111 1111"])
def test_policy_typing_sensitive_text_is_critical(text):
    evaluation = SecurityPolicy().evaluate("type_text", {"text": text}, {"frontmost": "com.apple.Notes"})
    assert evaluation.severity == ActionSeverity.CRITICAL and evaluation.requires_masked_input


@pytest.mark.asyncio
async def test_gatekeeper_asks_before_typing_into_a_sensitive_focused_field(tmp_path):
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(), ApprovalManager(default_timeout=2), AuditLogger(log_path=tmp_path / "a.jsonl"), bus)
    seen = []

    async def deny(event):
        seen.append(event)
        await gate.approvals.resolve_request(event.request_id, ApprovalDecisionType.DENY)

    bus.subscribe("security_approval_required", deny)

    async def probe():
        return {"sensitive": True}

    gate.focus_probe = probe
    ok, _reason, _args = await gate.verify_action("type_text", {"text": "hunter2"})
    assert ok is False and seen and seen[0].severity == "CRITICAL" and seen[0].requires_masked_input

    async def broken():
        raise RuntimeError("AX hung")

    gate.focus_probe = broken
    seen.clear()
    ok, _reason, _args = await gate.verify_action("type_text", {"text": "plain words"})
    assert ok is True and not seen  # a failed probe changes nothing for ordinary typing
