"""Read-only Calendar.app access: today's events via a fixed AppleScript (no generated scripts)."""
from __future__ import annotations

import sys
from typing import Any

from brobuddy_core.tools.applications import _run_applescript

# Fixed script; only the integer day offset is interpolated. Times come back as
# seconds after midnight so parsing never depends on the user's date locale.
_SCRIPT = """
set d0 to (current date) + ({offset} * days)
set time of d0 to 0
set d1 to d0 + (1 * days)
set out to ""
tell application "Calendar"
    repeat with c in calendars
        set evs to (every event of c whose start date is greater than or equal to d0 and start date is less than d1)
        repeat with e in evs
            set out to out & (time of (start date of e)) & tab & ((allday event of e) as text) & tab & (summary of e) & linefeed
        end repeat
    end repeat
end tell
return out
"""


def parse_calendar_output(raw: str) -> list[dict[str, Any]]:
    events = []
    for line in (raw or "").splitlines():
        parts = line.split("\t", 2)
        if len(parts) != 3 or not parts[0].strip().isdigit():
            continue
        seconds = int(parts[0].strip())
        all_day = parts[1].strip().lower() == "true"
        events.append({
            "start": "" if all_day else f"{seconds // 3600:02d}:{seconds % 3600 // 60:02d}",
            "all_day": all_day,
            "title": " ".join(parts[2].split())[:120] or "(untitled)",
        })
    events.sort(key=lambda e: (not e["all_day"], e["start"]))
    return events


async def get_calendar_events(day_offset: int = 0) -> dict[str, Any]:
    if sys.platform != "darwin":
        return {"ok": False, "error": "Calendar is only available on macOS."}
    if type(day_offset) is not int or not -7 <= day_offset <= 30:
        raise ValueError("day_offset must be an integer from -7 to 30.")
    try:
        raw = await _run_applescript(_SCRIPT.format(offset=day_offset), timeout=20.0)
    except Exception:
        # Usually missing Automation/Calendar permission; callers degrade gracefully.
        return {"ok": False, "error": "Calendar unavailable. Allow BroBuddy to control Calendar in System Settings > Privacy & Security > Automation."}
    events = parse_calendar_output(raw)
    return {"ok": True, "events": events, "count": len(events)}


def register_calendar_tools(registry) -> None:
    if sys.platform != "darwin":
        return
    registry.register(
        "get_calendar_events",
        "Read-only: list Calendar.app events for a day (0 = today, 1 = tomorrow).",
        {"type": "object", "properties": {"day_offset": {"type": "integer", "minimum": -7, "maximum": 30, "default": 0}}},
    )(get_calendar_events)
