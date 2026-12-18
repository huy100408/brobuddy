"""Approval modes: how often BroBuddy asks before it acts (Settings > Safety).

- ``auto`` (default): the risk rules decide. SAFE runs; anything risky shows the approval card.
- ``safe``: every acting tool asks; look/read tools still run on the risk rules.
- ``full`` ("Full Control"): no approval card. Every acting tool shows the "show me first" card for
  3 s (Cancel / Now) and then runs; irreversible ones show it louder. Two guards stay in every mode:
  private fields (passwords, codes) are never typed by the agent, and an action escalated by the
  injection shield (untrusted content or a sensitive read earlier in the run, then sending data out)
  still asks.
"""
from __future__ import annotations

from typing import Any, Mapping

from brobuddy_core.security.policy import ActionSeverity, PolicyEvaluation

AUTO, SAFE, FULL = "auto", "safe", "full"
MODES = (AUTO, SAFE, FULL)
FULL_CONTROL_HOLD_MS = 3000
MASKED_REFUSAL = ("That goes into a password or other private field. BroBuddy never types those, "
                  "in any mode: ask the user to type it themselves.")


def normalize(value: Any) -> str:
    return value if value in MODES else AUTO


def migrate(saved: Mapping[str, Any]) -> str:
    """Mode for a settings file. Old switches: 'strict' -> safe; turbo / auto-approve -> auto."""
    if saved.get("approval_mode") in MODES:
        return saved["approval_mode"]
    return SAFE if saved.get("strict_mode") is True else AUTO


def is_loud(evaluation: PolicyEvaluation) -> bool:
    """Irreversible or human-only: the Full Control preview is coral with a "Can't undo" label."""
    return evaluation.severity == ActionSeverity.CRITICAL or evaluation.requires_human or evaluation.is_sensitive


def decide(mode: str, evaluation: PolicyEvaluation, acting: bool, escalated: bool = False) -> str:
    """"run", "ask" (approval card), "preview" (Full Control 3 s card, then run) or "refuse".
    Blocked evaluations are refused before this. ``auto`` here is the plain rule table; the
    gatekeeper's legacy internal turbo/auto-approve flags only widen it in auto mode."""
    if mode == FULL:
        if evaluation.requires_masked_input:
            return "refuse"
        if escalated:
            return "ask"
        return "preview" if acting else "run"
    if mode == SAFE and acting:
        return "ask"
    if evaluation.severity == ActionSeverity.SAFE and not evaluation.requires_human:
        return "run"
    return "ask"
