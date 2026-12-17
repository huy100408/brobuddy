"""
Shell execution tool for BroBuddy Core.
"""

from __future__ import annotations

from typing import Any, Awaitable, Callable, Dict, Optional


async def execute_shell(
    command: str,
    timeout_seconds: float = 60.0,
    cwd: Optional[str] = None,
    on_chunk: Optional[Callable[[str, str], Awaitable[None]]] = None,
) -> Dict[str, Any]:
    """Execute a bash/zsh shell command with timeout, output capture, and live streaming."""
    from brobuddy_core.tools.session import run_shell_streaming

    return await run_shell_streaming(
        command,
        on_chunk=on_chunk,
        timeout_seconds=timeout_seconds,
        cwd=cwd,
    )
