"""Act while talking: start the SAFE first step of a spoken request before the user finishes.

"open Safari and search for cats" -> Safari opens while the user is still saying "search for cats".
Safe first steps, each named before a clear continuation ("and", "then", a comma, "và", "rồi" …):
* open / switch to an installed app (open_application);
* go to a well-formed site: "go to youtube.com and …", "vào github.com rồi …" (open_url);
* search Google / YouTube: "search youtube for …", "tìm trên google …" opens the SITE only, never the
  query (it may not be final yet) (open_url);
* show Desktop / Documents / Downloads in Finder: "open downloads in Finder and …" (open_folder).
Only in Act mode with no task running. Each is an ordinary gated tool call. When the final transcript
keeps that first step, the agent is told it is already done; when it does not (the user changed their
mind or cancelled), BroBuddy switches back to the app that was in front before (a tab it opened stays).
"""
from __future__ import annotations

import asyncio
import os
import re
import time
import unicodedata
from dataclasses import dataclass
from typing import Any, Awaitable, Callable, Optional, Tuple

_LEAD = r"^(?:(?:hey |ok |ô kê )?bro ?buddy[,!.]?\s+)?(?:please\s+|can you\s+|could you\s+|hãy\s+|giúp tôi\s+|làm ơn\s+|bạn\s+)?"
_VERB = r"(?:open|launch|start|switch to|bring up|mở|bật|khởi động|chuyển sang|mở giúp tôi)\s+(?:the\s+|app\s+|ứng dụng\s+)?"
_APP = r"(?P<app>[^\W\d_][\w.&+\- ]{0,29}?)"
_NEXT = r"\s*(?:,|;|\band\b|\bthen\b|\bvà\b|\brồi\b|\bsau đó\b|\bxong\b)"
_END = r"(?:" + _NEXT + r"|\s*[.!]?\s*$)"
CLEAR = re.compile(_LEAD + _VERB + _APP + _NEXT, re.I)  # partial: the app name is complete
FINAL = re.compile(_LEAD + _VERB + _APP + _END, re.I)  # final transcript
# A site: labels of letters/digits/hyphens, a letter TLD, an optional path. Spoken "dot"/"chấm" count.
_DOMAIN = r"(?P<site>(?:https?://)?(?:www\.)?(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}(?:/[\w\-./%]*)?)"
_GO = r"(?:go to|open|visit|navigate to|vào|mở|truy cập|đi tới|đi đến|vào trang)\s+(?:the\s+)?(?:website\s+|site\s+|trang\s+|web\s+)?"
SITE_CLEAR = re.compile(_LEAD + _GO + _DOMAIN + _NEXT, re.I)
SITE_FINAL = re.compile(_LEAD + _GO + _DOMAIN + _END, re.I)
_ENGINE = r"(google|youtube)"
# "search google for …", "search on youtube for …", "google for …", "tìm trên youtube …", "tìm kiếm google …"
SEARCH = re.compile(_LEAD + r"(?:(?:search|look up)\s+(?:on\s+|in\s+)?" + _ENGINE + r"\s+for\b|" + _ENGINE
                    + r"\s+(?:search\s+)?for\b|(?:tìm|tìm kiếm|tra)\s+(?:trên\s+|bằng\s+)?" + _ENGINE + r"\s+\S)", re.I)
ENGINE_URLS = {"google": "https://www.google.com", "youtube": "https://www.youtube.com"}
_FOLDER = (r"(?P<folder>desktop|documents|downloads|tải về|tài liệu|màn hình nền)"
           r"(?:\s+folder)?(?:\s+(?:in|trong)\s+finder)?")
_FOLDER_VERB = r"(?:open|show|go to|mở|vào|xem)\s+(?:my\s+|the\s+)?(?:thư mục\s+)?"
FOLDER_CLEAR = re.compile(_LEAD + _FOLDER_VERB + _FOLDER + _NEXT, re.I)
FOLDER_FINAL = re.compile(_LEAD + _FOLDER_VERB + _FOLDER + _END, re.I)
FOLDER_NAMES = {"desktop": "Desktop", "màn hình nền": "Desktop", "documents": "Documents", "tài liệu": "Documents",
                "downloads": "Downloads", "tải về": "Downloads"}
HOLD = 15.0  # seconds an early step waits for its final transcript before it is undone
APP_DIRS = ("/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
            os.path.expanduser("~/Applications"))


def _fold(text: str) -> str:
    text = unicodedata.normalize("NFC", " ".join(str(text or "").split())).casefold()
    return re.sub(r"\s+(?:dot|chấm)\s+(?=[a-z0-9])", ".", text)  # "youtube dot com" -> "youtube.com"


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


def first_step(text: str, final: bool = False) -> Optional[Tuple[str, str]]:
    """(kind, what) of a safe non-app first step: ("site", "https://…"), ("folder", "Downloads"), else None.
    Searches open the engine's home page only (the query may still change)."""
    folded = _fold(text)
    match = (FOLDER_FINAL if final else FOLDER_CLEAR).match(folded)
    if match:
        return "folder", FOLDER_NAMES[match.group("folder")]
    match = SEARCH.match(folded)
    if match:
        engine = next(g for g in match.groups() if g)
        return "site", ENGINE_URLS[engine]
    match = (SITE_FINAL if final else SITE_CLEAR).match(folded)
    if match:
        site = match.group("site").rstrip("./")
        return "site", site if "://" in site else "https://" + site
    return None


@dataclass
class EarlyStep:
    app: str  # what was opened: the app name, the URL or the folder
    spoken: str  # the step as heard ("app:safari", "site:https://…", "folder:Downloads")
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
        if app:
            key, label, tool, args = "app:" + _fold(spoken), app, "open_application", {"name": app}
        else:
            step = first_step(text)
            if step is None:
                return None
            key, label = f"{step[0]}:{step[1]}", step[1]
            tool, args = ("open_url", {"url": step[1]}) if step[0] == "site" else ("open_folder", {"name": step[1]})
        previous = await self.frontmost()
        if tool == "open_application" and _fold(previous) == _fold(app):
            return None  # already in front: nothing to start
        self.current = EarlyStep(label, key, previous, asyncio.create_task(self.act(tool, args)), self.clock())
        self.started += 1
        return label

    async def final(self, command: str) -> Optional[str]:
        """The final transcript was sent. Returns the app already opened (the command keeps it), else None."""
        step, self.current = self.current, None
        if step is None:
            return None
        if _final_key(command, step.spoken.startswith("app:")) == step.spoken:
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


def _final_key(command: str, app: bool) -> Optional[str]:
    if app:
        spoken = first_app(command, final=True)
        return "app:" + _fold(spoken) if spoken else None
    step = first_step(command, final=True)
    return f"{step[0]}:{step[1]}" if step else None


def note(app: str, language: str) -> str:
    """Appended to the command for the model: the first step already happened."""
    if language == "vi":
        return f"\n\n(BroBuddy đã mở {app} trong lúc bạn đang nói; đừng mở lại, làm tiếp phần còn lại.)"
    return f"\n\n(BroBuddy already opened {app} while you were talking; don't open it again, continue with the rest.)"
