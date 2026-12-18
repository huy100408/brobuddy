"""Act while talking: start the SAFE first step of a spoken request before the user finishes.

"open Safari and search for cats" -> Safari opens while the user is still saying "search for cats".
Only one kind of first step qualifies: opening / switching to an installed app, named before a
clear continuation ("and", "then", a comma, "và", "rồi" …), in Act mode, with no task running. It is
an ordinary gated tool call (open_application through the gatekeeper). When the final transcript
keeps that first step, the agent is told it is already done; when it does not (the user changed
their mind or cancelled), BroBuddy switches back to the app that was in front before.
"""
from __future__ import annotations

import asyncio
import os
import re
import time
import unicodedata
from dataclasses import dataclass
from typing import Any, Awaitable, Callable, Optional

_LEAD = r"^(?:(?:hey |ok |ô kê )?bro ?buddy[,!.]?\s+)?(?:please\s+|can you\s+|could you\s+|hãy\s+|giúp tôi\s+|làm ơn\s+|bạn\s+)?"
_VERB = r"(?:open|launch|start|switch to|bring up|mở|bật|khởi động|chuyển sang|mở giúp tôi)\s+(?:the\s+|app\s+|ứng dụng\s+)?"
_APP = r"(?P<app>[^\W\d_][\w.&+\- ]{0,29}?)"
_NEXT = r"\s*(?:,|;|\band\b|\bthen\b|\bvà\b|\brồi\b|\bsau đó\b|\bxong\b)"
CLEAR = re.compile(_LEAD + _VERB + _APP + _NEXT, re.I)  # partial: the app name is complete
FINAL = re.compile(_LEAD + _VERB + _APP + r"(?:" + _NEXT + r"|\s*[.!]?\s*$)", re.I)  # final transcript
HOLD = 15.0  # seconds an early step waits for its final transcript before it is undone
APP_DIRS = ("/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
            os.path.expanduser("~/Applications"))


def _fold(text: str) -> str:
    return unicodedata.normalize("NFC", " ".join(str(text or "").split())).casefold()


def installed_app(name: str, dirs=APP_DIRS) -> Optional[str]:
    """The real app name for ``name`` (case-insensitive) when it is installed, else None."""
    wanted = _fold(name) + ".app"
    for folder in dirs:
        try:
            for entry in os.listdir(folder):
                if entry.casefold() == wanted:
                    return entry[:-4]
        except OSError:
            continue
    return None


def first_app(text: str, final: bool = False) -> Optional[str]:
    match = (FINAL if final else CLEAR).match(_fold(text))
    return match.group("app").strip() if match else None


@dataclass
class EarlyStep:
    app: str
    spoken: str  # the name as heard (folded)
    previous: str  # app that was in front before (to switch back on undo)
    task: asyncio.Task
    started: float


class EarlyStarter:
    """``act(tool, args) -> bool`` runs one gated tool call; ``frontmost() -> str`` names the front app."""

    def __init__(self, act: Callable[[str, dict], Awaitable[bool]], frontmost: Callable[[], Awaitable[str]],
                 resolve: Callable[[str], Optional[str]] = installed_app, clock: Callable[[], float] = time.monotonic,
                 enabled: Callable[[], bool] = lambda: True) -> None:
        self.act = act
        self.frontmost = frontmost
        self.resolve = resolve
        self.clock = clock
        self.enabled = enabled
        self.current: Optional[EarlyStep] = None
        self.started = 0  # counters for tests and the benchmark
        self.kept = 0
        self.undone = 0

    async def partial(self, text: str, busy: bool = False) -> Optional[str]:
        """A partial transcript. Returns the app being opened when this partial started a step."""
        if self.current is not None and self.clock() - self.current.started > HOLD:
            await self.cancel()  # its final never came
        if self.current is not None or busy or not self.enabled():
            return None
        spoken = first_app(text)
        app = self.resolve(spoken) if spoken else None
        if not app:
            return None
        previous = await self.frontmost()
        if _fold(previous) == _fold(app):
            return None  # already in front: nothing to start
        self.current = EarlyStep(app, _fold(spoken), previous, asyncio.create_task(self.act("open_application", {"name": app})),
                                 self.clock())
        self.started += 1
        return app

    async def final(self, command: str) -> Optional[str]:
        """The final transcript was sent. Returns the app already opened (the command keeps it), else None."""
        step, self.current = self.current, None
        if step is None:
            return None
        spoken = first_app(command, final=True)
        if spoken and _fold(spoken) == step.spoken:
            await asyncio.wait({step.task}, timeout=10)  # never raises; a stop may have cancelled it
            ok = step.task.done() and not step.task.cancelled() and step.task.exception() is None and step.task.result()
            if ok:
                self.kept += 1
                return step.app
            return None
        await self._undo(step)
        return None

    async def cancel(self) -> None:
        """Push-to-talk ended without sending, or stop everything."""
        step, self.current = self.current, None
        if step is not None:
            await self._undo(step)

    async def _undo(self, step: EarlyStep) -> None:
        self.undone += 1
        if not step.task.done():
            step.task.cancel()
            await asyncio.gather(step.task, return_exceptions=True)
            return
        if step.task.cancelled() or step.task.exception() is not None or not step.task.result():
            return
        if step.previous and _fold(step.previous) != _fold(step.app):
            await self.act("activate_application", {"name": step.previous})


def note(app: str, language: str) -> str:
    """Appended to the command for the model: the first step already happened."""
    if language == "vi":
        return f"\n\n(BroBuddy đã mở {app} trong lúc bạn đang nói; đừng mở lại, làm tiếp phần còn lại.)"
    return f"\n\n(BroBuddy already opened {app} while you were talking; don't open it again, continue with the rest.)"
