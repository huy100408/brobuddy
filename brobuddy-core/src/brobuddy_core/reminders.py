"""BroBuddy's own reminders: one JSON file, atomic writes, a pure fire/advance step for the scheduler.

Stored at ``~/Library/Application Support/BroBuddy/reminders/reminders.json`` (0600). Older
versions wrote one ``reminder-*.json`` per reminder in the same folder with a free-text
``remind_at``; those are imported once (left on disk untouched).

Record (also the wire shape, plus the derived ``remind_at`` for the morning briefing)::

    {"id": "rem-1a2b3c4d", "text": "drink water", "due_at": "2026-12-16T14:20:00+09:00" | null,
     "repeat": null | {"kind": "daily"|"weekdays", "time": "07:00"}
                    | {"kind": "weekly", "time": "17:00", "days": [0, 3]}
                    | {"kind": "interval", "minutes": 30},
     "active": true, "done": false, "created_at": "...", "last_fired_at": null,
     "language": "en"|"vi", "source": "chat"|"ai"|"app"|"legacy"}

``due_at`` is the next fire time. A one-shot that has fired becomes ``active: false`` (it still
shows until marked done or deleted); a repeat moves ``due_at`` to its next occurrence.
"""
from __future__ import annotations

import json
import os
import re
import tempfile
import threading
import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Callable, Optional

from brobuddy_core.branding import support_dir
from brobuddy_core.reminder_time import Repeat, elapsed, local_zone, next_occurrence

MAX_REMINDERS = 500
MAX_TEXT = 200
# Later than this after its time (Mac asleep, BroBuddy closed) a reminder fires once, marked missed.
MISSED_GRACE = timedelta(minutes=2)
SNOOZE_MINUTES = (5, 10, 15, 30, 60)
_ID = re.compile(r"^(?:rem|reminder)-[0-9a-f]{8}$")
_HM = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


def default_path() -> Path:
    return support_dir() / "reminders" / "reminders.json"


def repeat_from_dict(data: Any) -> Optional[Repeat]:
    """Validate a wire repeat rule. Raises ValueError for anything unexpected."""
    if data in (None, {}, ""):
        return None
    if not isinstance(data, dict):
        raise ValueError("repeat must be an object or null")
    kind = data.get("kind")
    if kind == "interval":
        minutes = data.get("minutes")
        if type(minutes) is not int or not 1 <= minutes <= 7 * 1440 or set(data) - {"kind", "minutes"}:
            raise ValueError("interval repeat needs minutes 1..10080")
        return Repeat("interval", minutes=minutes)
    if kind not in ("daily", "weekdays", "weekly") or set(data) - {"kind", "time", "days"}:
        raise ValueError("repeat kind must be daily, weekdays, weekly or interval")
    time_ = data.get("time")
    if not isinstance(time_, str) or not _HM.match(time_):
        raise ValueError("repeat time must be HH:MM")
    days = data.get("days") or []
    if kind == "weekly":
        if not isinstance(days, list) or not days or any(type(d) is not int or not 0 <= d <= 6 for d in days):
            raise ValueError("weekly repeat needs days 0..6 (Monday = 0)")
    return Repeat(kind, days=sorted(set(days)) if kind == "weekly" else [], time=time_)


def clean_text(text: Any) -> str:
    if not isinstance(text, str):
        raise ValueError("text must be a string")
    text = " ".join("".join(c for c in text if c.isprintable() or c == " ").split())[:MAX_TEXT]
    if not text:
        raise ValueError("Reminder text is required.")
    return text


def guess_language(text: str) -> str:
    return "vi" if re.search(r"[ăâđêôơưàáạảãèéẹẻẽìíịỉĩòóọỏõùúụủũỳýỵỷỹ]", text.lower()) else "en"


@dataclass
class Firing:
    reminder: dict
    missed: bool
    scheduled_for: datetime


class ReminderStore:
    def __init__(self, path: Optional[Path] = None, *, tz=None,
                 legacy_dir: Optional[Path] = None) -> None:
        self.path = Path(path) if path is not None else default_path()
        self.legacy_dir = legacy_dir if legacy_dir is not None else self.path.parent
        self.tz = tz or local_zone()
        self._lock = threading.RLock()
        self.listeners: list[Callable[[], None]] = []

    # ---------------------------------------------------------------- disk
    def _read(self) -> list[dict]:
        try:
            data = json.loads(self.path.read_text("utf-8"))
            items = data.get("reminders") if isinstance(data, dict) else None
            return [r for r in items if isinstance(r, dict) and _ID.match(str(r.get("id", "")))] if isinstance(items, list) else []
        except FileNotFoundError:
            return self._import_legacy()
        except (OSError, ValueError):
            return []  # unreadable: start empty rather than crash the scheduler; file is not overwritten until a change

    def _write(self, items: list[dict]) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        fd, tmp = tempfile.mkstemp(prefix=".reminders-", dir=self.path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump({"version": 1, "reminders": items}, handle, ensure_ascii=False, indent=1)
                handle.flush()
                os.fsync(handle.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
        for listener in list(self.listeners):
            try:
                listener()
            except Exception:
                pass

    def _import_legacy(self) -> list[dict]:
        items: list[dict] = []
        for path in sorted(self.legacy_dir.glob("reminder-*.json")) if self.legacy_dir.is_dir() else []:
            try:
                old = json.loads(path.read_text("utf-8"))
                text = clean_text(old.get("text"))
            except (OSError, ValueError, AttributeError):
                continue
            rid = str(old.get("id") or path.stem)
            if not _ID.match(rid):
                continue
            due = None
            for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
                try:
                    due = datetime.strptime(str(old.get("remind_at") or "").strip(), fmt).replace(tzinfo=self.tz)
                    break
                except ValueError:
                    continue
            done = bool(old.get("done"))
            # Old reminders never fired; a past one is not replayed as "missed".
            items.append({"id": rid, "text": text, "due_at": due.isoformat() if due else None, "repeat": None,
                          "active": not done and due is not None and due > datetime.now(self.tz), "done": done,
                          "created_at": str(old.get("created_at") or ""), "last_fired_at": None,
                          "language": guess_language(text), "source": "legacy"})
        if items:
            self._write(items)
        return items

    # ---------------------------------------------------------------- views
    def public(self, record: dict) -> dict:
        out = dict(record)
        due = self._due(record)
        out["remind_at"] = due.astimezone(self.tz).strftime("%Y-%m-%d %H:%M") if due else ""
        return out

    @staticmethod
    def _due(record: dict) -> Optional[datetime]:
        try:
            value = datetime.fromisoformat(str(record.get("due_at")))
            return value if value.tzinfo else None
        except ValueError:
            return None

    def list(self, include_done: bool = True) -> list[dict]:
        with self._lock:
            items = [r for r in self._read() if include_done or not r.get("done")]
        far = datetime.max.replace(tzinfo=self.tz)
        items.sort(key=lambda r: (bool(r.get("done")), not r.get("active"), self._due(r) or far, r["id"]))
        return [self.public(r) for r in items]

    def get(self, rid: str) -> Optional[dict]:
        return next((self.public(r) for r in self._read() if r["id"] == rid), None)

    # ---------------------------------------------------------------- changes
    def create(self, text: str, due: Optional[datetime], repeat: Optional[Repeat] = None, *,
               language: str = "", source: str = "chat", now: Optional[datetime] = None) -> dict:
        text = clean_text(text)
        now = now or datetime.now(self.tz)
        if due is not None and due.tzinfo is None:
            raise ValueError("due time must include a timezone")
        if repeat is not None and due is None:
            due = next_occurrence(repeat, now)
        record = {"id": f"rem-{uuid.uuid4().hex[:8]}", "text": text,
                  "due_at": due.astimezone(self.tz).isoformat() if due else None,
                  "repeat": repeat.to_dict() if repeat else None, "active": due is not None, "done": False,
                  "created_at": now.astimezone(self.tz).isoformat(timespec="seconds"), "last_fired_at": None,
                  "language": language if language in ("en", "vi") else guess_language(text),
                  "source": source if source in ("chat", "ai", "app", "legacy") else "chat"}
        with self._lock:
            items = self._read()
            if len(items) >= MAX_REMINDERS:
                raise ValueError(f"You already have {MAX_REMINDERS} reminders; delete some first.")
            items.append(record)
            self._write(items)
        return self.public(record)

    def _mutate(self, rid: str, change: Callable[[dict], None]) -> dict:
        with self._lock:
            items = self._read()
            record = next((r for r in items if r["id"] == rid), None)
            if record is None:
                raise KeyError(rid)
            change(record)
            self._write(items)
            return self.public(record)

    def set_active(self, rid: str, active: bool, now: Optional[datetime] = None) -> dict:
        now = now or datetime.now(self.tz)

        def change(r: dict) -> None:
            r["active"] = bool(active)
            if active:
                r["done"] = False
                rule = repeat_from_dict(r.get("repeat"))
                due = self._due(r)
                if rule is not None and (due is None or due <= now):
                    r["due_at"] = next_occurrence(rule, now).isoformat()
                elif rule is None and (due is None or due <= now):
                    raise ValueError("That time has passed. Snooze it or set a new time.")
        return self._mutate(rid, change)

    def done(self, rid: str) -> dict:
        def change(r: dict) -> None:
            if r.get("repeat"):
                return  # a repeat stays on; "done" just closes today's bubble
            r["done"], r["active"] = True, False
        return self._mutate(rid, change)

    def snooze(self, rid: str, minutes: int, now: Optional[datetime] = None) -> dict:
        if minutes not in SNOOZE_MINUTES:
            raise ValueError(f"snooze minutes must be one of {SNOOZE_MINUTES}")
        now = now or datetime.now(self.tz)

        soon = elapsed(now, timedelta(minutes=minutes))
        with self._lock:
            current = self.get(rid)
            if current is None:
                raise KeyError(rid)
            if current.get("repeat"):
                # The series keeps its own time; the snooze is a one-off copy.
                return self.create(current["text"], soon, language=current["language"], source="chat", now=now)

            def change(r: dict) -> None:
                r["due_at"], r["active"], r["done"] = soon.isoformat(), True, False
            return self._mutate(rid, change)

    def delete(self, rid: str) -> None:
        with self._lock:
            items = self._read()
            kept = [r for r in items if r["id"] != rid]
            if len(kept) == len(items):
                raise KeyError(rid)
            self._write(kept)

    def clear(self) -> int:
        with self._lock:
            count = len(self._read())
            self._write([])
            return count

    # ---------------------------------------------------------------- scheduler step
    def fire_due(self, now: datetime) -> list[Firing]:
        """Every active reminder whose time has come, once, and advance it. Pure apart from the write."""
        firings: list[Firing] = []
        with self._lock:
            items = self._read()
            for r in items:
                due = self._due(r)
                if not r.get("active") or r.get("done") or due is None or due > now:
                    continue
                r["last_fired_at"] = now.astimezone(self.tz).isoformat(timespec="seconds")
                try:
                    rule = repeat_from_dict(r.get("repeat"))
                except ValueError:
                    rule = None
                if rule is None:
                    r["active"] = False
                else:
                    r["due_at"] = next_occurrence(rule, now).astimezone(self.tz).isoformat()
                firings.append(Firing(self.public(r), now - due > MISSED_GRACE, due.astimezone(self.tz)))
            if firings:
                self._write(items)
        return firings

    def next_due(self) -> Optional[datetime]:
        dues = [d for r in self._read() if r.get("active") and not r.get("done") and (d := self._due(r))]
        return min(dues) if dues else None


_default: Optional[ReminderStore] = None


def default_store() -> ReminderStore:
    global _default
    if _default is None:
        _default = ReminderStore()
    return _default


def set_default_store(store: Optional[ReminderStore]) -> None:
    global _default
    _default = store
