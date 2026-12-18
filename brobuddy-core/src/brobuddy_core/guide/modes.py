"""Run modes: act (default), guide (look and point only), preview (show acting tools first).

The mode is a hard allowlist enforced by the Security Gatekeeper, not just a prompt rule: in guide
mode a prompt injection still cannot click. A mode can only make BroBuddy stricter; every allowed
tool still goes through normal policy and HITL.
"""
from __future__ import annotations

from contextlib import contextmanager
from contextvars import ContextVar
from typing import Dict, Optional

ACT, GUIDE, PREVIEW = "act", "guide", "preview"
MODES = (ACT, GUIDE, PREVIEW)

# Read / look / point / draw / speak. Nothing here changes the user's computer.
GUIDE_TOOLS = frozenset({
    "take_screenshot", "point_at", "point_at_element", "highlight_element", "draw_on_screen", "clear_drawing",
    "get_frontmost_application", "list_windows", "get_window_bounds", "list_applications",
    "web_search", "get_date_time", "get_weather", "offline_answer",
    "guide_me", "list_walkthroughs",
})

GUIDE_REFUSAL = ("I'm in guide mode, so I'll only point and explain \u2014 I won't click, type or change anything. "
                 "Switch to Act mode if you want me to do it.")
PREVIEW_REFUSAL = ("I'm in preview mode and can't show this step first, so I didn't do it. "
                   "Switch to Act mode if you want me to do it.")

_run_mode: ContextVar[Optional[str]] = ContextVar("brobuddy_run_mode", default=None)


def normalize(mode: object) -> Optional[str]:
    """A valid mode name, or None."""
    value = str(mode).strip().lower() if isinstance(mode, str) else ""
    return value if value in MODES else None


def current_mode() -> str:
    """Mode of the run this code executes in (a ContextVar, so child tasks inherit it)."""
    return _run_mode.get() or ACT


@contextmanager
def run_mode(mode: Optional[str]):
    token = _run_mode.set(normalize(mode) or ACT)
    try:
        yield
    finally:
        _run_mode.reset(token)


def allowed(mode: str, tool_name: str) -> bool:
    """Whether a tool may run at all in this mode (before normal policy)."""
    return mode == ACT or tool_name in GUIDE_TOOLS


def refusal(mode: str) -> str:
    return PREVIEW_REFUSAL if mode == PREVIEW else GUIDE_REFUSAL


class ModeStore:
    """Per-chat mode for the server's lifetime ("" = the default chat)."""

    MAX_CHATS = 200

    def __init__(self) -> None:
        self._modes: Dict[str, str] = {}
        self.active: Optional[str] = None  # mode of the running task, if any

    def get(self, conversation_id: str = "") -> str:
        return self._modes.get(conversation_id or "", ACT)

    def set(self, conversation_id: str, mode: object) -> str:
        value = normalize(mode)
        if value is None:
            raise ValueError("Unknown mode")
        key = conversation_id or ""
        self._modes.pop(key, None)
        self._modes[key] = value
        while len(self._modes) > self.MAX_CHATS:  # oldest chats go first
            self._modes.pop(next(iter(self._modes)))
        return value

    def status_mode(self) -> str:
        return self.active or self.get("")


# ponytail: one agent per process, so one store; persisted in memory only (lost on server restart).
STORE = ModeStore()
