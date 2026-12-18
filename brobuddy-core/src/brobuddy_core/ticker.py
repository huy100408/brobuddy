"""Live step ticker: every on-screen action of a run becomes an ``action_step`` event with a friendly
EN + VI label ("Opening Safari" / "Mở Safari"), so the island can show "Opening Safari → Typing “cats”
→ Pressing Return" while BroBuddy works. Built from the normal tool_call / tool_result events, so the
old loop, instant commands, the fast loop and act-while-talking all tick the same way.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Dict, Optional, Tuple

from brobuddy_core.events import BaseEvent
from brobuddy_core.security import keys as _keys
from brobuddy_core.security import secrets as _secrets
from brobuddy_core.security import sensitive as _sensitive

UI_TOOLS = frozenset({"click_element", "click_point", "mouse_click", "type_text", "press_key", "open_application",
                      "activate_application", "mouse_scroll", "open_url", "open_browser_tab"})
FIELDS = ("step", "state", "label_en", "label_vi", "tool", "point")


@dataclass
class ActionStepEvent(BaseEvent):
    event_type: str = "action_step"
    step: int = 0
    state: str = "doing"  # doing | done | failed
    label_en: str = ""
    label_vi: str = ""
    tool: str = ""
    point: Optional[Dict[str, float]] = None  # global screen points, clicks only (cursor trail)


def _quote(text: Any, limit: int = 28) -> str:
    text = " ".join(str(text or "").split())
    if not text:
        return ""
    if (_sensitive.is_sensitive_text(text) or _sensitive.looks_like_secret_value(text)
            or _secrets.redact_text(text) != text):
        return "\u201c\u2022\u2022\u2022\u2022\u201d"  # never show what might be a secret
    return f"\u201c{text[:limit]}{chr(8230) if len(text) > limit else ''}\u201d"


def labels(tool: str, args: Dict[str, Any]) -> Optional[Tuple[str, str]]:
    """(English, Vietnamese) present-tense label, or None for tools that are not on-screen steps."""
    if tool not in UI_TOOLS:
        return None
    if tool in ("click_element", "click_point", "mouse_click"):
        what = str(args.get("query") or args.get("label") or args.get("target_description") or "").split("|")[0]
        q = _quote(what, 30)
        verb_en, verb_vi = (("Double-clicking", "Bấm đúp") if args.get("double")
                            else ("Right-clicking", "Bấm chuột phải") if args.get("button") == "right"
                            else ("Clicking", "Bấm"))
        return (f"{verb_en} {q}" if q else verb_en, f"{verb_vi} {q}" if q else verb_vi)
    if tool == "type_text":
        q = _quote(args.get("text"))
        return (f"Typing {q}" if q else "Typing", f"Gõ {q}" if q else "Gõ chữ")
    if tool == "press_key":
        try:
            mods, key = _keys.parse_chord(args)
        except Exception:
            mods, key = [], str(args.get("key") or "")
        chord = "+".join([m for m in ("ctrl", "alt", "shift", "cmd") if m in mods] + [key.capitalize() if len(key) > 1 else key.upper()])
        return f"Pressing {chord}", f"Nhấn {chord}"
    if tool in ("open_application", "activate_application"):
        name = " ".join(str(args.get("name") or "").split())[:30]
        return (f"Opening {name}", f"Mở {name}") if name else ("Opening an app", "Mở ứng dụng")
    if tool == "mouse_scroll":
        up = isinstance(args.get("clicks"), (int, float)) and args["clicks"] > 0
        return ("Scrolling up", "Cuộn lên") if up else ("Scrolling down", "Cuộn xuống")
    return "Opening a web page", "Mở trang web"


def _point(tool: str, args: Dict[str, Any]) -> Optional[Dict[str, float]]:
    if tool != "mouse_click":
        return None
    x, y = args.get("x"), args.get("y")
    if all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in (x, y)):
        return {"x": float(x), "y": float(y)}
    return None


class StepTicker:
    """Subscribes to an EventBus; publishes ``action_step`` for UI tool calls of a run."""

    def __init__(self, bus: Any) -> None:
        self.bus = bus
        self._steps: Dict[str, Tuple[str, int, Tuple[str, str], str]] = {}  # call_id -> (run, step, labels, tool)
        self._counts: Dict[str, int] = {}
        bus.subscribe("tool_call", self._on_call)
        bus.subscribe("tool_result", self._on_result)
        bus.subscribe("run_finished", self._on_finished)

    async def _on_call(self, event: Any) -> None:
        args = getattr(event, "args", None) or {}
        found = labels(getattr(event, "tool_name", ""), args if isinstance(args, dict) else {})
        if found is None:
            return
        run = getattr(event, "run_id", "") or ""
        step = self._counts.get(run, 0) + 1
        self._counts[run] = step
        tool = event.tool_name
        self._steps[getattr(event, "call_id", "")] = (run, step, found, tool)
        while len(self._steps) > 200:
            self._steps.pop(next(iter(self._steps)))
        await self._emit(run, step, "doing", found, tool, _point(tool, args))

    async def _on_result(self, event: Any) -> None:
        known = self._steps.pop(getattr(event, "call_id", ""), None)
        if known is None:
            return
        run, step, found, tool = known
        await self._emit(run, step, "failed" if getattr(event, "is_error", False) else "done", found, tool, None)

    async def _on_finished(self, event: Any) -> None:
        self._counts.pop(getattr(event, "run_id", "") or "", None)

    async def _emit(self, run: str, step: int, state: str, found: Tuple[str, str], tool: str,
                    point: Optional[Dict[str, float]]) -> None:
        await self.bus.publish(ActionStepEvent(run_id=run, step=step, state=state, label_en=found[0],
                                               label_vi=found[1], tool=tool, point=point))
