"""Reminder tools for the model. Only BroBuddy's own reminder file is touched (no Apple Reminders)."""
from __future__ import annotations

from datetime import datetime
from typing import Any, Dict

from brobuddy_core import reminders
from brobuddy_core.reminder_time import ParsedReminder, confirmation, next_occurrence, parse_reminder


def _now(store: reminders.ReminderStore) -> datetime:
    return datetime.now(store.tz)


def _when(when: str, repeat: Any, store: reminders.ReminderStore):
    """(due, Repeat|None, relative) from an ISO time or a natural EN/VI phrase; raises ValueError.
    ``repeat`` is a phrase ("every weekday") or a wire rule dict (the instant-command path)."""
    now = _now(store)
    if isinstance(repeat, dict):
        rule = reminders.repeat_from_dict(repeat)
        due, _, _ = _when(when, "", store) if str(when or "").strip() else (None, None, False)
        return due or (next_occurrence(rule, now) if rule else None), rule, False
    when, repeat = str(when or "").strip(), str(repeat or "").strip()
    try:
        iso = datetime.fromisoformat(when.replace("Z", "+00:00")) if when and not repeat else None
    except ValueError:
        iso = None
    if iso is not None:
        due = iso if iso.tzinfo else iso.replace(tzinfo=store.tz)
        if due <= now:
            raise ValueError("That time has already passed.")
        return due, None, False
    parsed = parse_reminder(f"{repeat} {when}".strip(), now, require_trigger=False)
    if parsed.error or parsed.due is None:
        raise ValueError({"past": "That time has already passed.",
                          "no_time": "Say when, e.g. 'in 20 minutes', 'tomorrow 7am' or an ISO time."}
                         .get(parsed.error, f"I couldn't understand the time '{when or repeat}'."))
    return parsed.due, parsed.repeat, parsed.relative


async def create_reminder(text: str, when: str = "", repeat: Any = "", language: str = "") -> Dict[str, Any]:
    """Create a BroBuddy reminder that pops up with the companion (and a notification) at its time."""
    store = reminders.default_store()
    try:
        due, rule, relative = _when(when, repeat, store)
        record = store.create(text, due, rule, language=language, source="ai")
    except ValueError as error:
        return {"ok": False, "error": str(error)}
    vi = record["language"] == "vi"
    said = confirmation(ParsedReminder(task=record["text"], due=due, repeat=rule, relative=relative), _now(store), vi)
    return {"ok": True, "reminder": record, "message": said}


async def set_reminder(text: str, remind_at: str = "") -> Dict[str, Any]:
    """Older tool name. A time BroBuddy cannot read is kept as an undated note (never fires)."""
    store = reminders.default_store()
    try:
        due, rule, _ = _when(remind_at, "", store) if remind_at.strip() else (None, None, False)
    except ValueError:
        due, rule = None, None
    try:
        record = store.create(text, due, rule, source="ai")
    except ValueError as error:
        return {"ok": False, "error": str(error)}
    return {"ok": True, **record}


async def list_reminders(include_done: bool = False) -> Dict[str, Any]:
    items = reminders.default_store().list(include_done=include_done)
    return {"ok": True, "reminders": items, "count": len(items)}


async def complete_reminder(reminder_id: str) -> Dict[str, Any]:
    try:
        return {"ok": True, **reminders.default_store().done(str(reminder_id))}
    except KeyError:
        return {"ok": False, "error": f"Unknown reminder id: {reminder_id}"}


async def delete_reminder(reminder_id: str) -> Dict[str, Any]:
    try:
        reminders.default_store().delete(str(reminder_id))
    except KeyError:
        return {"ok": False, "error": f"Unknown reminder id: {reminder_id}"}
    return {"ok": True, "deleted": reminder_id}


async def clear_reminders() -> Dict[str, Any]:
    return {"ok": True, "deleted": reminders.default_store().clear()}


def register_reminder_tools(registry) -> None:
    registry.register(
        "create_reminder",
        "Create a reminder that BroBuddy pops up (speech bubble, voice, notification) at the time, even with the "
        "chat closed. `when`: ISO 8601 time or a natural phrase in English or Vietnamese ('in 20 minutes', "
        "'tomorrow 7am', 'tối nay 8 giờ'). `repeat` (optional): 'every day', 'every weekday', 'every monday and "
        "thursday', 'every 30 minutes', 'mỗi ngày'. Put the time in `when`, not in `text`.",
        {"type": "object", "properties": {
            "text": {"type": "string", "description": "What to remind about, e.g. 'drink water'"},
            "when": {"type": "string"},
            "repeat": {"type": ["string", "object"], "default": ""},
            "language": {"type": "string", "enum": ["en", "vi"], "description": "Language of the reminder line"},
        }, "required": ["text"]},
    )(create_reminder)
    registry.register(
        "set_reminder", "Older name for create_reminder. Prefer create_reminder.",
        {"type": "object", "properties": {"text": {"type": "string"}, "remind_at": {"type": "string"}},
         "required": ["text"]},
    )(set_reminder)
    registry.register(
        "list_reminders", "List BroBuddy's reminders (next time, repeat rule, on/off).",
        {"type": "object", "properties": {"include_done": {"type": "boolean", "default": False}}},
    )(list_reminders)
    registry.register(
        "complete_reminder", "Mark a reminder done by id.",
        {"type": "object", "properties": {"reminder_id": {"type": "string"}}, "required": ["reminder_id"]},
    )(complete_reminder)
    registry.register(
        "delete_reminder", "Delete one reminder by id.",
        {"type": "object", "properties": {"reminder_id": {"type": "string"}}, "required": ["reminder_id"]},
    )(delete_reminder)
    registry.register(
        "clear_reminders", "Delete ALL reminders. Always asks the user first.",
        {"type": "object", "properties": {}},
    )(clear_reminders)
