"""Pause the running task while the user is using the mouse or keyboard.

The Mac app taps real user input (its own synthetic events are filtered out there) and sends
``{"type": "user_activity", "kind": "mouse" | "keyboard"}``. While a task is running that pauses it
before its next acting tool (``checkpoint``) and emits ``paused``. It resumes after ``quiet_s``
seconds without activity (``resumed`` reason "quiet") or on an explicit ``{"type": "resume"}``
(reason "user"; activity is ignored for ``grace_s`` after that so a still-moving mouse does not
re-pause at once). Stop-all / a new command clears the pause.

Activity is also recorded in a module-level log, which a glide-then-click reads (``activity_since``)
so a click is cancelled when the user moved the mouse during the glide.
"""
from __future__ import annotations

import asyncio
import time
from typing import Any, Awaitable, Callable, Dict, Optional

from brobuddy_core.events import PausedEvent, ResumedEvent

KINDS = ("mouse", "keyboard")
REASONS = {"mouse": "you are using the mouse", "keyboard": "you are typing"}
DEFAULT_QUIET_S = 3.0
MIN_QUIET_S, MAX_QUIET_S = 0.5, 60.0
MOUSE_MIN_DISTANCE = 4.0  # points: smaller jitter is not "using the mouse"

_now = time.monotonic
_LAST: Dict[str, float] = {}


def _record(kind: str) -> None:
    _LAST[kind] = _now()


def activity_since(started: float, kinds: tuple = ("mouse",)) -> Optional[str]:
    """The kind of user activity seen after ``started`` (a time.monotonic() value), else None."""
    for kind in kinds:
        if _LAST.get(kind, 0.0) > started:
            return kind
    return None


def reset_activity_log() -> None:
    _LAST.clear()


class PauseController:
    def __init__(self, event_bus: Any = None, *, quiet_s: float = DEFAULT_QUIET_S, grace_s: float = 1.0,
                 is_running: Optional[Callable[[], bool]] = None) -> None:
        self.event_bus = event_bus
        self.enabled = True
        self.quiet_s = quiet_s
        self.grace_s = grace_s
        self.is_running = is_running  # None = always counts as running
        self.paused = False
        self.reason = ""
        self._last = 0.0
        self._grace_until = 0.0
        self._clear = asyncio.Event()
        self._clear.set()
        self._watcher: Optional[asyncio.Task] = None

    # ------------------------------------------------------------------ config
    def configure(self, *, quiet_s: Any = None, enabled: Any = None) -> None:
        if isinstance(quiet_s, (int, float)) and not isinstance(quiet_s, bool) and quiet_s == quiet_s:
            self.quiet_s = max(MIN_QUIET_S, min(MAX_QUIET_S, float(quiet_s)))
        if isinstance(enabled, bool):
            self.enabled = enabled
            if not enabled:
                self.reset()

    # ------------------------------------------------------------------ activity
    async def note_activity(self, kind: str, distance: Any = None) -> bool:
        """A real user input. Returns True when it paused (or kept paused) the task."""
        if kind not in KINDS:
            return False
        if kind == "mouse" and isinstance(distance, (int, float)) and not isinstance(distance, bool) \
                and distance < MOUSE_MIN_DISTANCE:
            return False
        _record(kind)
        now = _now()
        if not self.enabled or now < self._grace_until:
            return False
        if self.is_running is not None and not self.is_running():
            return False
        self._last = now
        if not self.paused:
            self.paused, self.reason = True, REASONS[kind]
            self._clear.clear()
            await self._publish(PausedEvent(reason=self.reason, kind=kind, resume_after_s=self.quiet_s))
        self._arm()
        return True

    def _arm(self) -> None:
        if self._watcher is None or self._watcher.done():
            self._watcher = asyncio.get_running_loop().create_task(self._watch())

    async def _watch(self) -> None:
        try:
            while self.paused:
                wait = self._last + self.quiet_s - _now()
                if wait > 0:
                    await asyncio.sleep(wait)
                    continue
                await self.resume("quiet", _from_watcher=True)
        except asyncio.CancelledError:
            raise

    async def resume(self, reason: str = "user", *, _from_watcher: bool = False) -> bool:
        if not self.paused:
            return False
        self.paused = False
        if reason == "user":
            self._grace_until = _now() + self.grace_s
        self._clear.set()
        if not _from_watcher and self._watcher is not None and self._watcher is not asyncio.current_task():
            self._watcher.cancel()
        self._watcher = None if not _from_watcher else self._watcher
        await self._publish(ResumedEvent(reason=reason))
        return True

    def reset(self) -> None:
        """Stop-all or a new command: forget any pause without announcing."""
        self.paused = False
        self._grace_until = 0.0
        self._clear.set()
        if self._watcher is not None and self._watcher is not asyncio.current_task():
            self._watcher.cancel()
        self._watcher = None

    # ------------------------------------------------------------------ the checkpoint
    async def checkpoint(self) -> bool:
        """Block while paused (call before an acting tool). Returns True if it had to wait."""
        if not self.paused:
            return False
        await self._clear.wait()
        return True

    async def _publish(self, event: Any) -> None:
        if self.event_bus is None:
            return
        try:
            await self.event_bus.publish(event)
        except Exception:
            pass
