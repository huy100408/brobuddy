"""Provider detection for Settings: what is installed, signed in, running. Loopback + local CLIs only."""
from __future__ import annotations

import asyncio
import time

from brobuddy_core.providers import detect

_TTL = 30.0


class ProviderDiscovery:
    """Cached detection results. `refresh()` is cheap to call often; `refresh(force=True)` re-checks now."""

    def __init__(self, key_configured=None, base_urls=None):
        # Callables so Settings can feed current saved state without this class knowing about storage.
        self._keys = key_configured or (lambda: {})
        self._urls = base_urls or (lambda: {})
        self.statuses: list[detect.ProviderStatus] = []
        self._expiry = 0.0
        self._lock = asyncio.Lock()

    async def refresh(self, force: bool = False) -> None:
        async with self._lock:
            if not force and self.statuses and time.monotonic() < self._expiry:
                return
            self.statuses = await asyncio.to_thread(detect.cached_detect, self._keys(), self._urls(), 0.0, True)
            self._expiry = time.monotonic() + _TTL

    def refresh_sync(self, force: bool = False) -> list[detect.ProviderStatus]:
        """For worker threads (client construction): fresh enough statuses without an event loop."""
        if force or not self.statuses or time.monotonic() >= self._expiry:
            self.statuses = detect.cached_detect(self._keys(), self._urls(), 0.0, True)
            self._expiry = time.monotonic() + _TTL
        return self.statuses

    def status(self, kind: str) -> detect.ProviderStatus | None:
        return next((s for s in self.statuses if s.kind == kind), None)

    def recommended(self) -> tuple[str | None, str]:
        return detect.recommend(self.statuses)
