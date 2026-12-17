"""BroBuddy HTTP header names, with the pre-rename X-Jarvis-* names still accepted.

Clients built before the rename (including the iPhone build under App Review)
send X-Jarvis-Token. New clients send X-BroBuddy-*. Every route
reads its headers through ``header()`` so both spellings behave the same.
"""

from __future__ import annotations

from typing import Mapping, Optional

PREFIX = "x-brobuddy-"
LEGACY_PREFIX = "x-jarvis-"


def header(headers: Mapping[str, str], name: str) -> Optional[str]:
    """Value of X-BroBuddy-<name>, else X-Jarvis-<name>, else None.

    ``None`` means neither header was sent; an empty string means one was sent
    empty.
    """
    for key in (PREFIX + name.lower(), LEGACY_PREFIX + name.lower()):
        if key in headers:
            return headers[key]
    return None


def response_headers(values: Mapping[str, str]) -> dict[str, str]:
    """Response headers under both spellings, for old and new clients."""
    out: dict[str, str] = {}
    for name, value in values.items():
        out["X-BroBuddy-" + name] = value
        out["X-Jarvis-" + name] = value
    return out
