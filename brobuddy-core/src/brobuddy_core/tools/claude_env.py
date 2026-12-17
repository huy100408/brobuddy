"""Environment for Claude Code / OmniRoute children.

Scrub ANTHROPIC_* and CLAUDE_CODE_* so a parent API key cannot silently
re-bill a spawned run. OmniRoute launch injects its own loopback auth.
"""
from __future__ import annotations

import os

SCRUBBED_ENV_PREFIXES = ("CLAUDE_CODE_", "ANTHROPIC_")
SCRUBBED_ENV_KEYS = {"CLAUDECODE"}
STREAM_LINE_LIMIT = 64 * 1024 * 1024


def child_env(base: dict[str, str] | None = None) -> dict[str, str]:
    source = os.environ if base is None else base
    return {
        k: v
        for k, v in source.items()
        if not k.startswith(SCRUBBED_ENV_PREFIXES) and k not in SCRUBBED_ENV_KEYS
    }
