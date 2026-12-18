"""Reminder scheduler: fires BroBuddy's reminders even when the chat window is closed.

One asyncio task in the server. Every tick it asks the store for due reminders (which advances
them atomically on disk, so a restart never fires one twice) and delivers each:

* ``{"type": "reminder_due", ...}`` to every /ws/agent client: the Mac app pops the 3D companion
  with a speech bubble (Snooze 5 / Snooze 10 / Done) or a notification when he is hidden;
* the spoken line through the normal TTS path (``agent._say``);
* a macOS notification from the server itself when no app is connected (app quit, still running).

Missed while asleep / off: on the first tick after wake or restart, each overdue reminder fires once
with ``missed: true`` ("You missed this at 8:00 PM"); a repeat then moves to its next time.
"""
from __future__ import annotations

import asyncio
import logging
import sys
from datetime import datetime
from typing import Any, Callable, Optional

from brobuddy_core import reminders
from brobuddy_core.reminder_time import clock_text

logger = logging.getLogger("brobuddy.server.reminders")
TICK_SECONDS = 10.0


def spoken_line(record: dict, missed: bool, scheduled_for: datetime) -> str:
    text = record.get("text", "")
    if record.get("language") == "vi":
        if missed:
            return f"Lúc {clock_text(scheduled_for, True)} có một lời nhắc bị lỡ: {text}."
        return f"Này! Đến giờ {text} rồi."
    if missed:
        return f"You missed this at {clock_text(scheduled_for, False)}: {text}."
    return f"Hey! Reminder: {text}."


def due_payload(firing: reminders.Firing) -> dict:
    r = firing.reminder
    vi = r.get("language") == "vi"
    return {"type": "reminder_due", "id": r["id"], "text": r["text"], "language": r.get("language", "en"),
            "missed": firing.missed, "scheduled_for": firing.scheduled_for.isoformat(),
            "time_label": clock_text(firing.scheduled_for, vi), "repeat": r.get("repeat"),
            "line": spoken_line(r, firing.missed, firing.scheduled_for), "snooze_minutes": [5, 10]}


async def mac_notification(title: str, body: str) -> None:
    """Fallback banner. Text goes in as argv, never into the script source."""
    if sys.platform != "darwin":
        return
    script = ("on run argv", "display notification (item 2 of argv) with title (item 1 of argv) sound name \"Glass\"",
              "end run")
    args = [a for line in script for a in ("-e", line)]
    proc = await asyncio.create_subprocess_exec("/usr/bin/osascript", *args, title[:80], body[:240],
                                                stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL)
    try:
        await asyncio.wait_for(proc.wait(), 10)
    except asyncio.TimeoutError:
        proc.kill()


class ReminderService:
    def __init__(self, state: Any, store: Optional[reminders.ReminderStore] = None,
                 now: Optional[Callable[[], datetime]] = None,
                 notify: Callable[[str, str], Any] = mac_notification) -> None:
        self.state = state
        self.store = store or reminders.default_store()
        self.now = now or (lambda: datetime.now(self.store.tz))
        self.notify = notify
        self._task: Optional[asyncio.Task] = None
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        self._wake = asyncio.Event()

    def _changed(self) -> None:
        """Store write (any thread): refresh clients and re-check the schedule now."""
        loop = self._loop
        if loop is None or loop.is_closed():
            return
        loop.call_soon_threadsafe(self._wake.set)
        loop.call_soon_threadsafe(lambda: asyncio.ensure_future(self._broadcast({"type": "reminders_changed"})))

    async def start(self) -> None:
        self._loop = asyncio.get_running_loop()
        if self._changed not in self.store.listeners:
            self.store.listeners.append(self._changed)
        if self._task is None or self._task.done():
            self._task = asyncio.create_task(self._run(), name="brobuddy-reminders")

    async def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            await asyncio.gather(self._task, return_exceptions=True)
        self._task = None
        self._loop = None
        if self._changed in self.store.listeners:
            self.store.listeners.remove(self._changed)

    async def _run(self) -> None:
        while True:
            try:
                await self.tick()
            except asyncio.CancelledError:
                raise
            except Exception as e:
                logger.warning(f"Reminder tick failed: {type(e).__name__}")
            self._wake.clear()
            try:
                await asyncio.wait_for(self._wake.wait(), TICK_SECONDS)
            except asyncio.TimeoutError:
                pass

    async def tick(self) -> list[dict]:
        firings = await asyncio.to_thread(self.store.fire_due, self.now())
        delivered = []
        for firing in firings:
            delivered.append(await self.deliver(firing))
        return delivered

    async def _broadcast(self, payload: dict) -> int:
        manager = getattr(self.state, "agent_ws_manager", None)
        if manager is None:
            return 0
        await manager.broadcast_json(payload)
        return manager.client_count

    async def deliver(self, firing: reminders.Firing) -> dict:
        payload = due_payload(firing)
        clients = await self._broadcast(payload)
        if clients == 0:
            title = "BroBuddy nhắc bạn" if payload["language"] == "vi" else "BroBuddy reminder"
            try:
                await self.notify(title, payload["line"])
            except Exception as e:
                logger.info(f"Reminder notification skipped: {type(e).__name__}")
        say = getattr(getattr(self.state, "agent", None), "_say", None)
        if say is not None:
            try:
                await say(payload["line"], payload["language"])
            except Exception as e:
                logger.info(f"Reminder speech skipped: {type(e).__name__}")
        return payload
