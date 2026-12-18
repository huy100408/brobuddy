"""Change-gated screen watcher: a tiny grayscale diff of the focused window, ~4 fps, only while needed.

Owners (a walkthrough, a task that clicked) acquire it; it stops when the last one releases. One
``screen_capture`` start/end pair per watch session, so the "looking at your screen" badge never
flickers. Changes are internal ``screen_changed`` events (never forwarded to clients) plus an
awaitable ``wait_change`` for the walkthrough engine and the "your click did nothing" check.
"""
from __future__ import annotations

import asyncio
import time
from typing import Any, Callable, Dict, Optional, Tuple

from brobuddy_core.events import ScreenChangedEvent
from brobuddy_core.screen_events import emit_capture

THUMB = (96, 60)
THRESHOLD = 1.5  # mean absolute gray difference (0-255) that counts as "changed"
PIXEL_DELTA = 24  # per-thumbnail-pixel difference that marks a changed cell
HEARTBEAT = 2.0  # seconds: re-baseline so slow fades still count eventually
SOURCE = "screen_watch"

Region = Tuple[float, float, float, float]  # global points x, y, width, height
# grab() -> (PIL image of the region, region) or None when capture is unavailable. Runs in a thread.
Grab = Callable[[], Optional[Tuple[Any, Region]]]


def thumbnail(image: Any) -> Any:
    return image.convert("L").resize(THUMB)


def frame_diff(prev: Any, cur: Any) -> Tuple[float, Optional[Tuple[int, int, int, int]]]:
    """(mean abs difference, bbox of changed thumbnail pixels or None) of two THUMB grayscale images."""
    from PIL import ImageChops, ImageStat
    diff = ImageChops.difference(prev, cur)
    magnitude = float(ImageStat.Stat(diff).mean[0])
    return magnitude, diff.point(lambda v: 255 if v > PIXEL_DELTA else 0).getbbox()


def _to_global(bbox, region: Region) -> Dict[str, float]:
    x, y, w, h = region
    sx, sy = w / THUMB[0], h / THUMB[1]
    return {"x": x + bbox[0] * sx, "y": y + bbox[1] * sy, "width": (bbox[2] - bbox[0]) * sx,
            "height": (bbox[3] - bbox[1]) * sy}


def intersects(region: Optional[Dict[str, float]], rect: Optional[Dict[str, float]], slack: float = 8.0) -> bool:
    if not region or not rect:
        return False
    return (region["x"] < rect["x"] + rect["width"] + slack and rect["x"] - slack < region["x"] + region["width"]
            and region["y"] < rect["y"] + rect["height"] + slack and rect["y"] - slack < region["y"] + region["height"])


class ScreenWatcher:
    def __init__(self, grab: Grab, bus: Any = None, fps: float = 4.0, clock: Callable[[], float] = time.monotonic):
        self.grab = grab
        self.bus = bus
        self.interval = 1.0 / max(0.5, min(fps, 10.0))
        self.clock = clock
        self.seq = 0
        self.last_change: Optional[Dict[str, Any]] = None
        self._owners: set = set()
        self._task: Optional[asyncio.Task] = None
        self._cond = asyncio.Condition()

    @property
    def running(self) -> bool:
        return self._task is not None and not self._task.done()

    async def acquire(self, owner: str) -> None:
        self._owners.add(owner)
        if not self.running:
            await emit_capture("start", SOURCE)
            self._task = asyncio.create_task(self._loop())

    async def release(self, owner: str) -> None:
        self._owners.discard(owner)
        if self._owners or self._task is None:
            return
        task, self._task = self._task, None
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)
        await asyncio.shield(emit_capture("end", SOURCE))

    async def stop_all(self) -> None:
        self._owners.clear()
        await self.release("")

    def mark(self) -> int:
        return self.seq

    async def wait_change(self, since: int, timeout: float) -> Optional[Dict[str, Any]]:
        """The first change after mark ``since`` within ``timeout`` seconds, else None."""
        async def changed():
            async with self._cond:
                await self._cond.wait_for(lambda: self.seq > since)
                return self.last_change
        try:
            return await asyncio.wait_for(changed(), timeout)
        except asyncio.TimeoutError:
            return None

    async def _loop(self) -> None:
        base = None  # (thumb, region, taken_at)
        while True:
            started = self.clock()
            try:
                grabbed = await asyncio.to_thread(self.grab)
            except Exception:
                grabbed = None  # advisory: a failed frame is just skipped
            if grabbed is not None:
                image, region = grabbed
                thumb = thumbnail(image)
                if base is None:
                    base = (thumb, region, started)
                elif region != base[1]:  # focus moved to another window or it moved/resized
                    base = (thumb, region, started)
                    await self._changed(100.0, {"x": region[0], "y": region[1], "width": region[2], "height": region[3]})
                else:
                    magnitude, bbox = frame_diff(base[0], thumb)
                    if magnitude > THRESHOLD and bbox:
                        base = (thumb, region, started)
                        await self._changed(magnitude, _to_global(bbox, region))
                    elif started - base[2] > HEARTBEAT:
                        base = (thumb, region, started)
            await asyncio.sleep(max(0.0, self.interval - (self.clock() - started)))

    async def _changed(self, magnitude: float, region: Dict[str, float]) -> None:
        seq = self.seq + 1
        if self.bus is not None:
            try:
                await self.bus.publish(ScreenChangedEvent(seq=seq, magnitude=round(magnitude, 2), region=region))
            except Exception:
                pass
        async with self._cond:
            self.seq = seq
            self.last_change = {"seq": seq, "magnitude": round(magnitude, 2), "region": region}
            self._cond.notify_all()


def mac_grab() -> Optional[Tuple[Any, Region]]:
    """The frontmost non-BroBuddy window, without BroBuddy's own windows. None without permission."""
    try:
        from brobuddy_core import macos_symbols
        macos_symbols.warm()
        import Quartz
        from PIL import Image
        from brobuddy_core.tools import pointer
        if not Quartz.CGPreflightScreenCaptureAccess():
            return None
        _pid, bounds, _rects = pointer._scan_windows(pointer._brobuddy_pids())
        if not bounds:
            return None
        rect = Quartz.CGRectMake(*bounds)
        image = pointer._image_without_brobuddy(rect) or Quartz.CGWindowListCreateImage(
            rect, Quartz.kCGWindowListOptionOnScreenOnly, Quartz.kCGNullWindowID, Quartz.kCGWindowImageDefault)
        if image is None:
            return None
        width, height = Quartz.CGImageGetWidth(image), Quartz.CGImageGetHeight(image)
        data = Quartz.CGDataProviderCopyData(Quartz.CGImageGetDataProvider(image))
        pil = Image.frombuffer("RGBA", (width, height), data, "raw", "BGRA", Quartz.CGImageGetBytesPerRow(image), 1)
        return pil, tuple(float(v) for v in bounds)
    except Exception:
        return None
