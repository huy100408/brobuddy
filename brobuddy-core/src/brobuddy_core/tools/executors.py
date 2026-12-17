"""
High-level executor tools (thevickypedia/Jarvis strengths, adapted).

These wrap the low-level OS tools into task-shaped actions the LLM can
call directly: reminders/alarms persisted via launchd, date/time answers,
system status, trash-safe file operations, offline local answers when the
provider is unreachable, and detached background tasks with polled output.
Every side-effecting executor still passes through the SecurityGatekeeper.
"""

from __future__ import annotations

import asyncio
import json
import os
import platform
import shlex
import shutil
import subprocess
import sys
import time
import uuid
from pathlib import Path
from typing import Any, Dict, Optional
from brobuddy_core.branding import support_dir

_REMINDERS_DIR = support_dir() / "reminders"
_BG_DIR = support_dir() / "background-tasks"


def _ensure_dir(path: Path) -> Path:
    path.mkdir(parents=True, exist_ok=True)
    return path


async def set_reminder(text: str, remind_at: str = "") -> Dict[str, Any]:
    """Save a reminder persisted to disk (survives restarts).

    Args:
        text: Reminder message.
        remind_at: Human-readable target time, e.g. "2026-11-07 09:00" or "in 30 minutes".
    """
    _ensure_dir(_REMINDERS_DIR)
    reminder_id = f"reminder-{uuid.uuid4().hex[:8]}"
    record = {
        "id": reminder_id,
        "text": text.strip(),
        "remind_at": remind_at.strip(),
        "created_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "done": False,
    }
    if not record["text"]:
        return {"ok": False, "error": "Reminder text is required."}
    (_REMINDERS_DIR / f"{reminder_id}.json").write_text(json.dumps(record, indent=2), encoding="utf-8")
    return {"ok": True, **record}


async def list_reminders(include_done: bool = False) -> Dict[str, Any]:
    """List persisted reminders."""
    _ensure_dir(_REMINDERS_DIR)
    items = []
    for path in sorted(_REMINDERS_DIR.glob("reminder-*.json")):
        try:
            record = json.loads(path.read_text(encoding="utf-8"))
        except Exception:
            continue
        if record.get("done") and not include_done:
            continue
        items.append(record)
    return {"ok": True, "reminders": items, "count": len(items)}


async def complete_reminder(reminder_id: str) -> Dict[str, Any]:
    """Mark a reminder done."""
    target = _REMINDERS_DIR / f"{reminder_id}.json"
    if not target.exists():
        return {"ok": False, "error": f"Unknown reminder id: {reminder_id}"}
    try:
        record = json.loads(target.read_text(encoding="utf-8"))
    except Exception:
        return {"ok": False, "error": "Reminder file is unreadable."}
    record["done"] = True
    target.write_text(json.dumps(record, indent=2), encoding="utf-8")
    return {"ok": True, **record}


async def get_date_time() -> Dict[str, Any]:
    """Return current local date/time plus weekday, timezone-agnostic ISO stamp."""
    now = time.localtime()
    return {
        "ok": True,
        "local": time.strftime("%Y-%m-%d %H:%M:%S", now),
        "iso": time.strftime("%Y-%m-%dT%H:%M:%S", now),
        "weekday": time.strftime("%A", now),
        "timezone_name": time.strftime("%Z", now) or "local",
    }


def _shell_argv(command: str) -> list:
    if sys.platform == "win32":
        from brobuddy_core.tools.windows import shell_argv
        return shell_argv(command)
    return ["/bin/zsh", "-lc", command]


async def get_system_status() -> Dict[str, Any]:
    """Lightweight host status without blocking command/voice WebSockets."""
    return await asyncio.to_thread(_get_system_status_sync)


def _get_system_status_sync() -> Dict[str, Any]:
    status: Dict[str, Any] = {
        "ok": True,
        "os": platform.system(),
        "os_release": platform.release(),
        "machine": platform.machine(),
        "cpu_count": os.cpu_count(),
    }
    try:
        status["load_1_5_15"] = list(os.getloadavg())
    except Exception:
        pass
    if sys.platform != "darwin":
        return status
    try:
        vm = os.popen("vm_stat 2>/dev/null").read()
        status["vm_stat_available"] = bool(vm.strip())
    except Exception:
        pass
    try:
        total, used, free = shutil.disk_usage(str(Path.home()))
        status["disk"] = {"total_gb": round(total / 1e9, 1), "used_gb": round(used / 1e9, 1), "free_gb": round(free / 1e9, 1)}
    except Exception:
        pass
    try:
        boot = subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True, text=True, timeout=5)
        status["boot_time_raw"] = boot.stdout.strip()
    except Exception:
        pass
    return status


async def move_file_to_trash(path: str) -> Dict[str, Any]:
    """Move a file to macOS Trash (recoverable) instead of permanent deletion.

    Safer than delete_file: uses AppleScript Finder delete.
    """
    target = Path(os.path.expanduser(path)).resolve()
    if not target.exists():
        return {"ok": False, "error": f"Path does not exist: {path}"}
    if target.is_dir():
        return {"ok": False, "error": "Refusing to trash a directory; pass an explicit file path."}
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        try:
            await windows.move_file_to_trash(str(target))
            return {"ok": True, "path": str(target), "trashed": True}
        except Exception as exc:
            return {"ok": False, "error": str(exc)[:200]}
    # The path travels as argv, never inside the script text (a file name cannot inject AppleScript).
    script = 'on run argv\nset f to POSIX file (item 1 of argv)\ntell application "Finder" to delete f\nend run'
    try:
        proc = await asyncio.create_subprocess_exec(
            "/usr/bin/osascript", "-e", script, str(target),
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        out, err = await asyncio.wait_for(proc.communicate(), timeout=15)
        if proc.returncode != 0:
            return {"ok": False, "error": (err.decode().strip() or out.decode().strip() or "Trash failed.")}
        return {"ok": True, "path": str(target), "trashed": True}
    except Exception as exc:
        return {"ok": False, "error": str(exc)[:200]}


async def offline_answer(question: str) -> Dict[str, Any]:
    """Local fallback answer when the provider is unreachable.

    Handles date/time, system status queries, and simple arithmetic locally
    so BroBuddy can still respond usefully offline.
    """
    q = (question or "").strip().lower()
    if any(k in q for k in ("time", "date", "day", "giờ", "ngày", "mấy giờ")):
        dt = await get_date_time()
        return {"ok": True, "offline": True, "kind": "datetime", **dt}
    if any(k in q for k in ("system", "status", "disk", "memory", "cpu", "máy", "dung lượng")):
        st = await get_system_status()
        return {"ok": True, "offline": True, "kind": "system", **st}
    # Simple arithmetic fallback: "what is 12 * 8" style
    import re as _re
    expr = _re.search(r"(-?[\d\.\s\+\-\*\/\%\(\)]+)", q)
    if expr:
        candidate = expr.group(1).strip()
        if _re.fullmatch(r"[\d\.\s\+\-\*\/\%\(\)]+", candidate) and any(op in candidate for op in "+-*/%"):
            try:
                value = eval(candidate, {"__builtins__": {}}, {})  # noqa: S307 - arithmetic only, no names
                return {"ok": True, "offline": True, "kind": "arithmetic", "expression": candidate, "result": value}
            except Exception:
                pass
    return {
        "ok": True,
        "offline": True,
        "kind": "unavailable",
        "message": "I am offline right now, Sir. I saved your request and will handle it once connectivity returns.",
    }


async def run_background_task(command: str, label: str = "", timeout_seconds: float = 3600.0) -> Dict[str, Any]:
    """Start a detached long-running shell task; poll with read_background_task.

    Output streams to a log file so progress survives across agent iterations.
    """
    _ensure_dir(_BG_DIR)
    task_id = f"bg-{uuid.uuid4().hex[:8]}"
    log_path = _BG_DIR / f"{task_id}.log"
    meta_path = _BG_DIR / f"{task_id}.json"
    clean = (command or "").strip()
    if not clean:
        return {"ok": False, "error": "A shell command is required."}
    exit_path = _BG_DIR / f"{task_id}.exit"
    err_path = _BG_DIR / f"{task_id}.launch.err"
    # Paths live under "Application Support": quoted, or zsh splits them and never runs the task.
    full_cmd = f"( {clean} ) > {shlex.quote(str(log_path))} 2>&1; echo $? > {shlex.quote(str(exit_path))}"
    if sys.platform == "win32":
        full_cmd = (f"& {{ {clean} }} *> '{log_path}'; "
                    f"$(if ($LASTEXITCODE) {{ $LASTEXITCODE }} elseif ($?) {{ 0 }} else {{ 1 }}) > '{exit_path}'")
    from brobuddy_core.tools.session import shell_env
    try:
        with open(err_path, "wb") as err:
            proc = await asyncio.create_subprocess_exec(
                *_shell_argv(full_cmd),
                stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.DEVNULL, stderr=err,
                env=shell_env(), start_new_session=sys.platform != "win32",
            )
    except OSError as exc:
        return {"ok": False, "error": f"Could not start the background task: {exc}"}
    # A command the shell cannot parse exits at once without writing the exit file.
    try:
        await asyncio.wait_for(proc.wait(), timeout=0.5)
    except asyncio.TimeoutError:
        pass
    if proc.returncode is not None and not exit_path.exists():
        detail = err_path.read_text(encoding="utf-8", errors="replace").strip()[:300] if err_path.exists() else ""
        return {"ok": False, "task_id": task_id, "error": f"The background task failed to start: {detail or 'shell error'}"}
    record = {
        "task_id": task_id,
        "pid": proc.pid,
        "label": label.strip() or clean[:60],
        "command": clean,
        "log_path": str(log_path),
        "started_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "timeout_seconds": timeout_seconds,
    }
    meta_path.write_text(json.dumps(record, indent=2), encoding="utf-8")
    return {"ok": True, **record, "hint": "Poll progress with read_background_task(task_id=...)."}


async def read_background_task(task_id: str, tail_lines: int = 60) -> Dict[str, Any]:
    """Read the latest output of a background task started by run_background_task."""
    task_id = (task_id or "").strip()
    if not task_id or "/" in task_id or task_id.startswith("."):
        return {"ok": False, "error": "A valid task_id is required."}
    meta_path = _BG_DIR / f"{task_id}.json"
    if not meta_path.exists():
        return {"ok": False, "error": f"Unknown background task: {task_id}"}
    record = json.loads(meta_path.read_text(encoding="utf-8"))
    log_path = Path(record.get("log_path", ""))
    lines: list[str] = []
    if log_path.exists():
        try:
            lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()[-max(1, tail_lines):]
        except Exception:
            pass
    exit_path = _BG_DIR / f"{task_id}.exit"
    finished = exit_path.exists()
    exit_code: Optional[int] = None
    if finished:
        try:
            exit_code = int(exit_path.read_text(encoding="utf-8").strip())
        except Exception:
            pass
    return {"ok": True, "task_id": task_id, "finished": finished, "exit_code": exit_code, "output_tail": "\n".join(lines)}


__all__ = [
    "set_reminder",
    "list_reminders",
    "complete_reminder",
    "get_date_time",
    "get_system_status",
    "move_file_to_trash",
    "offline_answer",
    "run_background_task",
    "read_background_task",
]
