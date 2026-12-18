"""BroBuddy's own windows never block its own actions (wave 5).

The Mac app listens for ``self_aside`` {"hidden", "focus_behind", "ttl_ms"}: ``hidden`` makes its windows
transparent and click-through (restored on ``hidden: false`` or after ``ttl_ms``); ``focus_behind`` hands
keyboard focus to the app behind BroBuddy (the active app can always yield focus; a background server
cannot reliably take it on macOS 14+). Without the app (or an older one) nothing changes and the callers
refuse as before: fail closed.
"""
from __future__ import annotations

import asyncio
import time
from typing import Any, Awaitable, Callable, Optional

STEP_ASIDE_TTL_MS = 4000
_WAIT_S = 0.6
_POLL_S = 0.05

_publish: Optional[Callable[[dict], Awaitable[Any]]] = None
_hidden = False


def set_publisher(fn: Optional[Callable[[dict], Awaitable[Any]]]) -> None:
    global _publish
    _publish = fn


async def _send(payload: dict) -> bool:
    if _publish is None:
        return False
    try:
        await _publish(payload)
        return True
    except Exception:
        return False


async def _until(check: Callable[[], bool]) -> bool:
    deadline = time.monotonic() + _WAIT_S
    while True:
        if await asyncio.to_thread(check):
            return True
        if time.monotonic() >= deadline:
            return False
        await asyncio.sleep(_POLL_S)


async def clear_point(gx: float, gy: float) -> bool:
    """True when a real click at global (gx, gy) lands outside BroBuddy, asking BroBuddy's windows to
    step aside first when one covers it. Raises when the window list cannot be read."""
    from brobuddy_core.tools import pointer
    skip = await asyncio.to_thread(pointer._brobuddy_pids)
    if not await asyncio.to_thread(pointer._brobuddy_on_top_at, gx, gy, skip):
        return True
    global _hidden
    if not await _send({"hidden": True, "focus_behind": False, "ttl_ms": STEP_ASIDE_TTL_MS}):
        return False
    _hidden = True
    return await _until(lambda: not pointer._brobuddy_on_top_at(gx, gy, skip))


async def restore() -> None:
    """Bring BroBuddy's windows back after an action that made them step aside."""
    global _hidden
    if _hidden:
        _hidden = False
        await _send({"hidden": False, "focus_behind": False, "ttl_ms": 0})


async def focus_behind() -> Optional[str]:
    """BroBuddy has keyboard focus: hand it to the app behind BroBuddy. Its bundle id, or None."""
    from brobuddy_core.security import frontmost
    if _publish is None:  # no running app to yield focus (tests, CLI): keep refusing as before
        return None
    await _send({"hidden": False, "focus_behind": True, "ttl_ms": 0})
    found: list = []

    def moved() -> bool:
        bundle = frontmost.frontmost_bundle_id()
        if bundle and not frontmost.is_own_app(bundle):
            found.append(bundle)
            return True
        return False
    return found[-1] if await _until(moved) else None
