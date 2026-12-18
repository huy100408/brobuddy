"""Show an acting step before it happens ("show me first").

``PreviewController.preview`` emits ``action_preview`` for an acting tool and, when ``hold_ms`` > 0,
waits for ``{"type": "preview_response", "preview_id", "decision": "now" | "cancel"}`` or the hold
timeout. The gatekeeper applies the outcome: ``cancel`` aborts the action (the agent is told the user
cancelled); ``timeout`` proceeds only for actions rated SAFE; anything that needs approval still
gets the normal approval card ("no answer means no"). ``hold_ms`` is the preview-mode hold
(default 1200); in other modes the event is informational (hold 0, nothing waits).
"""
from __future__ import annotations

import asyncio
import uuid
from typing import Any, Dict, Optional

from brobuddy_core.events import ActionPreviewEvent
from brobuddy_core.security import keys as _keys

DEFAULT_HOLD_MS = 1200
MAX_HOLD_MS = 30_000

# Tools that only look, point, draw, read or talk: nothing to preview.
_NON_ACTING = frozenset({
    "take_screenshot", "point_at", "point_at_element", "highlight_element", "draw_on_screen", "clear_drawing",
    "list_browser_tabs", "list_applications", "get_frontmost_application", "get_window_bounds", "get_date_time",
    "get_system_status", "get_weather", "get_battery_status", "get_calendar_events", "list_windows", "list_reminders",
    "list_mcp_tools", "recall_memory", "list_memories", "list_skills", "load_skill", "offline_answer",
    "read_file", "read_image", "list_directory", "search_files", "grep_files", "find_files", "find_pictures",
    "web_fetch", "web_search", "public_api", "show_camera", "show_chart", "preview_website", "preview_youtube",
    "read_background_task", "list_coding_sessions", "list_macros", "stop_macro_recording", "earth_route",
    "composio_search_tools", "composio_list_connections", "guide_me", "list_walkthroughs",
})
_NON_ACTING_PREFIXES = ("get_", "list_", "read_")

_GLYPH = {"cmd": "\u2318", "ctrl": "\u2303", "alt": "\u2325", "shift": "\u21e7"}
_KEY_GLYPH = {"return": "Return", "esc": "Esc", "delete": "Delete", "up": "\u2191", "down": "\u2193",
              "left": "\u2190", "right": "\u2192", "tab": "Tab", "space": "Space"}


def is_acting(tool_name: str) -> bool:
    return tool_name not in _NON_ACTING and not tool_name.startswith(_NON_ACTING_PREFIXES)


def _num(value: Any) -> Optional[float]:
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) and value == value else None


def target_for(tool: str, args: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """Where it will happen, when the arguments say so. ``space`` is "screen" (global points) or
    "screenshot" (pixels of the last screenshot). Never raises."""
    x, y = _num(args.get("x")), _num(args.get("y"))
    space = "screenshot" if tool == "click_point" else "screen"
    if x is not None and y is not None:
        target: Dict[str, Any] = {"point": {"x": x, "y": y}, "space": space}
        w, h = _num(args.get("width")), _num(args.get("height"))
        if w and h:
            target["rect"] = {"x": x, "y": y, "width": w, "height": h}
        return target
    if tool in ("drag", "mouse_drag"):
        sx, sy = _num(args.get("start_x", args.get("from_x"))), _num(args.get("start_y", args.get("from_y")))
        ex, ey = _num(args.get("end_x", args.get("to_x"))), _num(args.get("end_y", args.get("to_y")))
        if None not in (sx, sy, ex, ey):
            return {"points": [{"x": sx, "y": sy}, {"x": ex, "y": ey}], "space": "screen"}
    if tool == "click_element":
        label = str(args.get("label") or args.get("query") or "").split("|")[0].strip()
        if label:
            return {"label": label[:80]}
    return None


def _chord_text(args: Dict[str, Any]) -> str:
    mods, key = _keys.parse_chord(args)
    parts = [_GLYPH[m] for m in ("ctrl", "alt", "shift", "cmd") if m in mods]
    shown = _KEY_GLYPH.get(key, key.upper() if len(key) == 1 else key)
    return "".join(parts) + (shown if parts else shown)


def friendly_label(tool: str, args: Dict[str, Any], app: str = "") -> str:
    where = f" in {app}" if app else ""
    if tool in ("press_key", "hotkey", "key_chord"):
        return f"Press {_chord_text(args)}{where}"
    if tool in ("type_text", "keyboard_input", "type"):
        text = " ".join(str(args.get("text", "")).split())
        return f"Type \u201c{text[:30]}{chr(8230) if len(text) > 30 else ''}\u201d{where}" if text else f"Type{where}"
    if tool == "mouse_scroll":
        return "Scroll up" if (_num(args.get("clicks")) or 0) > 0 else "Scroll down"
    if tool in ("mouse_click", "click", "click_point", "click_element"):
        what = str(args.get("label") or args.get("query") or args.get("target_description") or "").split("|")[0].strip()
        verb = "Double-click" if args.get("double") else "Right-click" if args.get("button") == "right" else "Click"
        return f"{verb} \u201c{what[:40]}\u201d{where}" if what else f"{verb}{where}"
    if tool in ("drag", "mouse_drag"):
        return f"Drag{where}"
    if tool in ("open_application", "activate_application"):
        return f"Open {args.get('name') or 'an app'}"
    if tool == "open_folder":
        return f"Open {args.get('name') or 'a folder'}"
    if tool in ("open_url", "open_browser_tab", "open_browser_tab_in"):
        return "Open a web page"
    if tool == "control_volume":
        return f"Volume {args.get('action', 'change')}"
    return tool.replace("_", " ").capitalize()


class PreviewController:
    def __init__(self, event_bus: Any = None) -> None:
        self.event_bus = event_bus
        self.hold_ms = DEFAULT_HOLD_MS
        self.emit_info = True  # outside preview mode: informational event with hold_ms 0
        self._pending: Dict[str, asyncio.Future] = {}

    def configure(self, *, hold_ms: Any = None, emit_info: Any = None) -> None:
        if isinstance(hold_ms, (int, float)) and not isinstance(hold_ms, bool) and hold_ms == hold_ms:
            self.hold_ms = int(max(0, min(MAX_HOLD_MS, hold_ms)))
        if isinstance(emit_info, bool):
            self.emit_info = emit_info

    def resolve(self, preview_id: Any, decision: Any) -> bool:
        """The user's answer. Unknown id, repeated answer or unknown decision: ignored (False)."""
        if not isinstance(preview_id, str) or decision not in ("now", "cancel"):
            return False
        future = self._pending.get(preview_id)
        if future is None or future.done():
            return False
        future.set_result(decision)
        return True

    def cancel_all(self) -> int:
        n = 0
        for future in list(self._pending.values()):
            if not future.done():
                future.set_result("cancel")
                n += 1
        return n

    @property
    def pending(self) -> int:
        return len(self._pending)

    async def preview(self, tool: str, args: Dict[str, Any], *, hold: bool, app: str = "",
                      hold_ms: Optional[int] = None, loud: bool = False) -> str:
        """Emit ``action_preview``. Returns "skipped" (nothing to wait for), "now", "cancel" or "timeout".
        ``hold_ms`` overrides the preview-mode hold (Full Control: 3000); ``loud`` = can't be undone."""
        if not is_acting(tool):
            return "skipped"
        hold_ms = (self.hold_ms if hold_ms is None else hold_ms) if hold else 0
        if hold_ms <= 0 and not self.emit_info:
            return "skipped"
        preview_id = uuid.uuid4().hex[:12]
        future: Optional[asyncio.Future] = None
        if hold_ms > 0:
            future = asyncio.get_running_loop().create_future()
            self._pending[preview_id] = future
        try:
            await self._publish(ActionPreviewEvent(
                preview_id=preview_id, tool=tool, friendly_label=friendly_label(tool, args, app),
                target=target_for(tool, args), hold_ms=hold_ms, app=app, loud=bool(loud)))
            if future is None:
                return "skipped"
            try:
                return await asyncio.wait_for(asyncio.shield(future), hold_ms / 1000)
            except asyncio.TimeoutError:
                return "timeout"
        finally:
            self._pending.pop(preview_id, None)

    async def _publish(self, event: Any) -> None:
        if self.event_bus is None:
            return
        try:
            await self.event_bus.publish(event)
        except Exception:
            pass
