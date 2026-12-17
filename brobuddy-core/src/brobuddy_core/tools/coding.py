"""Claude Code / OmniRoute launch, subagent dispatch, and fast Mac window tools."""
from __future__ import annotations

import asyncio
import json
import os
import re
import shlex
import shutil
import sys
import time
import uuid
from pathlib import Path
from typing import Any

from brobuddy_core.branding import support_dir
from brobuddy_core.tools.applications import _run_applescript
from brobuddy_core.tools.claude_env import STREAM_LINE_LIMIT, child_env

_BG_DIR = support_dir() / "background-tasks"
_TOKEN_IN_CMD = re.compile(r"(--(?:token|api-key|api_key)\s+)\S+", re.I)
_ENV_IN_CMD = re.compile(r"(ANTHROPIC_[A-Z_]+=)\S+")
def _redact_cmd(cmd: str) -> str:
    cmd = _TOKEN_IN_CMD.sub(r"\1***", cmd)
    cmd = _ENV_IN_CMD.sub(r"\1***", cmd)
    return cmd[:220]


def _resolve_path(path: str) -> Path:
    raw = (path or "").strip() or str(Path.home())
    p = Path(raw).expanduser()
    if not p.is_absolute():
        p = Path.home() / p
    return p.resolve()


def _omniroute_bin() -> str:
    found = shutil.which("omniroute") or "/opt/homebrew/bin/omniroute"
    if not Path(found).exists():
        raise RuntimeError("omniroute is not installed on PATH.")
    return found


async def launch_omniroute(cwd: str = "") -> dict[str, Any]:
    """Open Terminal and run `omniroute launch` so Claude Code points at OmniRoute."""
    work = _resolve_path(cwd) if cwd.strip() else Path.home()
    if not work.exists():
        return {"ok": False, "error": f"Directory does not exist: {work}"}
    await _terminal_do_script(f"cd {shlex.quote(str(work))} && omniroute launch")
    return {"ok": True, "status": "launched", "cwd": str(work), "command": "omniroute launch"}


async def dispatch_subagent(prompt: str, cwd: str = "") -> dict[str, Any]:
    """Spawn a non-interactive Claude Code run through OmniRoute (`omniroute launch -p`)."""
    text = (prompt or "").strip()
    if not text or len(text) > 8000:
        return {"ok": False, "error": "Subagent prompt must be 1–8000 characters."}
    work = _resolve_path(cwd) if cwd.strip() else Path.home()
    if not work.is_dir():
        return {"ok": False, "error": f"Working directory does not exist: {work}"}
    _BG_DIR.mkdir(parents=True, exist_ok=True)
    task_id = f"sub-{uuid.uuid4().hex[:8]}"
    log_path = _BG_DIR / f"{task_id}.log"
    meta_path = _BG_DIR / f"{task_id}.json"
    exit_path = _BG_DIR / f"{task_id}.exit"
    bin_path = _omniroute_bin()
    env = child_env()
    env["PATH"] = os.environ.get("PATH", "/usr/bin:/bin:/opt/homebrew/bin")

    async def _run() -> None:
        log_path.write_bytes(b"")
        proc = await asyncio.create_subprocess_exec(
            bin_path,
            "launch",
            "-p",
            "--output-format",
            "json",
            text,
            cwd=str(work),
            env=env,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            limit=STREAM_LINE_LIMIT,
        )
        try:
            out, _ = await proc.communicate()
        except asyncio.CancelledError:
            if proc.returncode is None:
                proc.kill()
                await proc.communicate()
            raise
        log_path.write_bytes(out or b"")
        exit_path.write_text(str(proc.returncode or 0), encoding="utf-8")

    asyncio.create_task(_run())
    record = {
        "task_id": task_id,
        "label": text[:60],
        "cwd": str(work),
        "log_path": str(log_path),
        "started_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "command": "omniroute launch -p",
    }
    meta_path.write_text(json.dumps(record, indent=2), encoding="utf-8")
    return {"ok": True, **record, "hint": "Poll with read_background_task(task_id=...)."}


async def list_coding_sessions() -> dict[str, Any]:
    """List running Claude Code / OmniRoute processes without credential flags."""
    if sys.platform == "win32":
        return {"ok": True, "count": 0, "sessions": []}
    proc = await asyncio.create_subprocess_exec(
        "/bin/ps", "-axo", "pid=,command=",
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    stdout, _ = await asyncio.wait_for(proc.communicate(), 5)
    sessions = []
    for line in stdout.decode("utf-8", errors="replace").splitlines():
        raw = line.strip()
        if not raw:
            continue
        lower = raw.lower()
        if "claude" not in lower and "omniroute" not in lower:
            continue
        if "ps -axo" in lower:
            continue
        parts = raw.split(None, 1)
        sessions.append({"pid": parts[0], "command": _redact_cmd(parts[1] if len(parts) > 1 else "")})
    return {"ok": True, "count": len(sessions), "sessions": sessions[:40]}


async def list_windows() -> dict[str, Any]:
    """List visible windows with bounds in one AppleScript round-trip."""
    script = """
    set out to ""
    tell application "System Events"
        repeat with p in (every application process whose visible is true)
            set pname to name of p
            repeat with w in windows of p
                try
                    set winPos to position of w
                    set winSize to size of w
                    set out to out & pname & tab & (name of w) & tab & (item 1 of winPos as text) & tab & (item 2 of winPos as text) & tab & (item 1 of winSize as text) & tab & (item 2 of winSize as text) & linefeed
                end try
            end repeat
        end repeat
    end tell
    return out
    """
    raw = await _run_applescript(script, timeout=8.0)
    windows = []
    for line in raw.splitlines():
        parts = line.split("\t")
        if len(parts) < 6:
            continue
        try:
            windows.append({
                "app": parts[0],
                "title": parts[1],
                "x": int(parts[2]),
                "y": int(parts[3]),
                "width": int(parts[4]),
                "height": int(parts[5]),
            })
        except ValueError:
            continue
    return {"ok": True, "count": len(windows), "windows": windows}


async def open_in_terminal(path: str = "") -> dict[str, Any]:
    """Open a folder (or a file's folder) in Terminal."""
    target = _resolve_path(path)
    folder = target if target.is_dir() else target.parent
    if not folder.exists():
        return {"ok": False, "error": f"Path does not exist: {folder}"}
    await _terminal_do_script(f"cd {shlex.quote(str(folder))}")
    return {"ok": True, "cwd": str(folder)}


_TERMINAL_SCRIPT = 'on run argv\ntell application "Terminal"\ndo script (item 1 of argv)\nactivate\nend tell\nend run'


async def _terminal_do_script(shell_line: str) -> None:
    """Run one shell line in a new Terminal window. The line is passed as argv data and every path in
    it is shlex-quoted, so file names cannot inject AppleScript or shell ($(...), backticks, quotes)."""
    await _run_applescript(_TERMINAL_SCRIPT, argv=(shell_line,))


async def open_in_editor(path: str) -> dict[str, Any]:
    """Open a file or folder in Visual Studio Code, falling back to the default editor."""
    target = _resolve_path(path)
    if not target.exists():
        return {"ok": False, "error": f"Path does not exist: {target}"}
    if sys.platform == "win32":
        code = shutil.which("code")
        if code:  # code.cmd needs cmd.exe to run
            proc = await asyncio.create_subprocess_exec("cmd.exe", "/c", code, str(target))
            await asyncio.wait_for(proc.communicate(), 15)
            return {"ok": True, "path": str(target), "app": "Visual Studio Code"}
        os.startfile(str(target))
        return {"ok": True, "path": str(target), "app": "default"}
    proc = await asyncio.create_subprocess_exec(
        "/usr/bin/open", "-a", "Visual Studio Code", str(target),
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
    )
    _, stderr = await asyncio.wait_for(proc.communicate(), 10)
    if proc.returncode != 0:
        proc = await asyncio.create_subprocess_exec("/usr/bin/open", str(target))
        await proc.communicate()
        return {"ok": True, "path": str(target), "app": "default"}
    return {"ok": True, "path": str(target), "app": "Visual Studio Code"}


def register_coding_tools(registry) -> None:
    registry.register(
        "launch_omniroute",
        "Open Terminal and run `omniroute launch` so Claude Code is pointed at OmniRoute. Use when the user says omniroute launch or wants the Claude Code terminal.",
        {"type": "object", "properties": {"cwd": {"type": "string"}}},
    )(launch_omniroute)
    registry.register(
        "dispatch_subagent",
        "Send a background subagent task to Claude Code via OmniRoute (`omniroute launch -p`). Poll with read_background_task.",
        {"type": "object", "properties": {"prompt": {"type": "string"}, "cwd": {"type": "string"}}, "required": ["prompt"]},
    )(dispatch_subagent)
    registry.register(
        "list_coding_sessions",
        "List running Claude Code and OmniRoute processes (credentials redacted).",
        {"type": "object", "properties": {}},
    )(list_coding_sessions)
    registry.register(
        "list_windows",
        "List visible Mac windows with app, title, and pixel bounds. Faster than calling get_window_bounds per app.",
        {"type": "object", "properties": {}},
    )(list_windows)
    registry.register(
        "open_in_terminal",
        "Open a folder in Terminal (cd into it). Use for 'open this in terminal'.",
        {"type": "object", "properties": {"path": {"type": "string"}}},
    )(open_in_terminal)
    registry.register(
        "open_in_editor",
        "Open a file or folder in Visual Studio Code.",
        {"type": "object", "properties": {"path": {"type": "string"}}, "required": ["path"]},
    )(open_in_editor)
