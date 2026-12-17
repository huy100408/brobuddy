"""Read-only access to the user's Claude Code conversation transcripts.

Lets BroBuddy answer "what was I working on" or "what did we discuss" by reading
local Claude session logs under ~/.claude/projects/. No network, no writes.
"""

from __future__ import annotations

import asyncio
import glob
import json
import os
from pathlib import Path
from typing import Any, Dict, List


def _projects_root() -> Path:
    return Path(os.path.expanduser("~/.claude/projects"))


async def list_claude_sessions(project: str = "", max_results: int = 20) -> Dict[str, Any]:
    """List recent Claude Code session transcripts, newest first (file I/O in a worker thread)."""
    return await asyncio.to_thread(_list_sessions, project, max_results)


async def read_claude_conversation(path: str = "", project: str = "", max_messages: int = 40) -> Dict[str, Any]:
    """Read recent messages from a Claude session transcript (file I/O in a worker thread)."""
    return await asyncio.to_thread(_read_conversation, path, project, max_messages)


def _inside_projects(target: str) -> bool:
    root = os.path.realpath(_projects_root())
    real = os.path.realpath(os.path.expanduser(target))
    return real.startswith(root.rstrip(os.sep) + os.sep) and real.endswith(".jsonl")


def _list_sessions(project: str = "", max_results: int = 20) -> Dict[str, Any]:
    root = _projects_root()
    if not root.exists():
        return {"ok": False, "summary": "No Claude sessions found on this Mac.", "sessions": []}
    project = glob.escape(str(project or "").replace(os.sep, "").replace("..", ""))
    pattern = str(root / "*" / "*.jsonl") if not project else str(root / f"*{project}*" / "*.jsonl")
    files = sorted(glob.glob(pattern), key=lambda p: os.path.getmtime(p), reverse=True)[:max_results]
    sessions = []
    for f in files:
        try:
            st = os.stat(f)
            sessions.append({
                "path": f,
                "project": Path(f).parent.name,
                "size_bytes": st.st_size,
                "modified": st.st_mtime,
            })
        except OSError:
            continue
    summary = f"{len(sessions)} Claude session(s) found." if sessions else "No Claude sessions found."
    return {"ok": True, "summary": summary, "sessions": sessions}


def _read_conversation(path: str = "", project: str = "", max_messages: int = 40) -> Dict[str, Any]:
    """Read recent messages from a Claude session transcript.

    Pass an explicit session path, or a project substring to pick the newest
    session for that project. Returns the tail of the conversation as
    {role, text} turns (system/tool payloads trimmed to readable text).
    """
    target = (path or "").strip()
    if not target and project:
        sessions = _list_sessions(project=project, max_results=1).get("sessions", [])
        if sessions:
            target = sessions[0]["path"]
    if not target:
        # Default: newest session overall.
        sessions = _list_sessions(max_results=1).get("sessions", [])
        if sessions:
            target = sessions[0]["path"]
    if not target or not os.path.exists(os.path.expanduser(target)):
        return {"ok": False, "summary": "Claude session not found.", "messages": []}
    if not _inside_projects(target):
        return {"ok": False, "summary": "Only Claude session transcripts under ~/.claude/projects can be read.",
                "messages": []}
    target = os.path.realpath(os.path.expanduser(target))

    turns: List[Dict[str, str]] = []
    try:
        with open(target, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue
                role, text = _extract_turn(entry)
                if text:
                    turns.append({"role": role, "text": text[:2000]})
    except OSError as e:
        return {"ok": False, "summary": f"Could not read session: {e}", "messages": []}

    tail = turns[-max_messages:]
    return {
        "ok": True,
        "summary": f"Last {len(tail)} message(s) from {os.path.basename(target)}.",
        "session": target,
        "messages": tail,
    }


def _extract_turn(entry: Any) -> tuple[str, str]:
    """Best-effort {role, text} extraction from a Claude jsonl entry."""
    if not isinstance(entry, dict):
        return ("system", str(entry)[:500] if entry else "")
    # Common shapes: {"role": ..., "content": ...} or {"type": "human"|"ai", ...}
    role = str(entry.get("role") or entry.get("type") or entry.get("speaker") or "system")
    content = entry.get("content", entry.get("text", entry.get("message", "")))
    text = _flatten_content(content)
    if not text:
        # Fall back to a compact rendering of small scalar fields.
        bits = [f"{k}={v}" for k, v in entry.items()
                if isinstance(v, (str, int, float)) and len(str(v)) < 300]
        text = "; ".join(bits[:6])
    return (role, text)


def _flatten_content(content: Any) -> str:
    if content is None:
        return ""
    if isinstance(content, str):
        return content.strip()
    if isinstance(content, list):
        parts = [_flatten_content(c) for c in content]
        return "\n".join(p for p in parts if p).strip()
    if isinstance(content, dict):
        if isinstance(content.get("text"), str):
            return content["text"].strip()
        # Tool-use / tool-result blocks: keep name + brief input/output.
        for key in ("input", "output", "result"):
            if isinstance(content.get(key), str) and content[key].strip():
                label = content.get("name") or content.get("type") or key
                return f"[{label}] {content[key].strip()[:800]}"
        return ""
    return ""
