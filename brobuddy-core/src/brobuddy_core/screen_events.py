"""``screen_capture`` events for the "looking at your screen" indicator.

Every code path that grabs screen *pixels* for the agent or a client wraps the grab in
``announce_capture(source)``. "end" is always published (try/finally), also when the capture
raises or is cancelled. Accessibility-only reads are not captures and must not use this.

One agent per process, so the bus is a module-level hook set by ``BroBuddyAgent.__init__``
(the same convention as the pointer publisher). Without a bus every call is a no-op.
"""
from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from typing import Any, Optional

from brobuddy_core.events import ScreenCaptureEvent

_bus: Optional[Any] = None


def set_screen_event_bus(bus: Optional[Any]) -> None:
    global _bus
    _bus = bus


async def emit_capture(phase: str, source: str) -> None:
    bus = _bus
    if bus is None:
        return
    try:
        await bus.publish(ScreenCaptureEvent(phase=phase, source=source))
    except Exception:  # the indicator is advisory; never fail a capture because of it
        pass


@asynccontextmanager
async def announce_capture(source: str):
    await emit_capture("start", source)
    try:
        yield
    finally:
        # Even when the surrounding task is being cancelled, clients must see "end".
        await asyncio.shield(emit_capture("end", source))
