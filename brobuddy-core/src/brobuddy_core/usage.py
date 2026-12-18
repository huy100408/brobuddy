"""Token/size meter: what each model call cost, by part. Sizes only, never message text.

One JSON line per call in ``~/.brobuddy/usage.jsonl`` (0600, last ``KEEP`` lines). Text parts
are estimated at chars/4, images at width*height/750; when the provider reports real usage
(HTTP ``usage``, Claude CLI ``result.usage``, Codex ``turn.completed.usage``) that is stored too.
``summary()`` feeds GET /api/usage and the Settings "Usage" card.
"""
from __future__ import annotations

import base64
import json
import os
import threading
import time
from datetime import datetime
from pathlib import Path
from typing import Any, Iterable, Optional

from brobuddy_core.token_budget import estimate_tokens, image_tokens

KEEP = 2000
PARTS = ("system", "memory", "tools", "history", "this_turn", "tool_results", "images")
_lock = threading.Lock()


def usage_path() -> Path:
    from brobuddy_core.branding import data_dir
    return data_dir() / "usage.jsonl"


def _image_size(data: str) -> tuple[int, int, int]:
    """(bytes, width, height) of a base64 image; 0s if unreadable."""
    try:
        raw = base64.b64decode(data[:4_000_000], validate=False)
        from PIL import Image
        import io
        with Image.open(io.BytesIO(raw)) as img:
            return len(raw), img.width, img.height
    except Exception:
        return len(data) * 3 // 4, 0, 0


def _iter_images(messages: Iterable[dict]):
    for msg in messages:
        content = msg.get("content")
        if not isinstance(content, list):
            continue
        for block in content:
            if not isinstance(block, dict):
                continue
            inner = block.get("content") if block.get("type") == "tool_result" and isinstance(block.get("content"), list) else [block]
            for b in inner:
                if not isinstance(b, dict):
                    continue
                if b.get("type") == "image":
                    yield (b.get("source") or {}).get("data", "")
                elif b.get("type") == "image_url":
                    url = str((b.get("image_url") or {}).get("url", ""))
                    yield url.partition(";base64,")[2]


def _strip_images(value: Any) -> Any:
    if isinstance(value, list):
        return [_strip_images(v) for v in value if not (isinstance(v, dict) and v.get("type") in ("image", "image_url"))]
    if isinstance(value, dict):
        return {k: _strip_images(v) for k, v in value.items()}
    return value


def measure(messages: list[dict], system: str, tools_text: str, memory_chars: int = 0) -> dict:
    """Estimated input tokens per part for one call."""
    starts = [i for i, m in enumerate(messages) if m.get("role") == "user" and isinstance(m.get("content"), str)]
    cut = starts[-1] if starts else 0
    tool_chars = this_chars = 0
    for msg in messages[cut:]:
        size = len(json.dumps(_strip_images(msg.get("content")), ensure_ascii=False)) + len(json.dumps(msg.get("tool_calls") or ""))
        is_result = msg.get("role") == "tool" or (isinstance(msg.get("content"), list) and any(
            isinstance(b, dict) and b.get("type") == "tool_result" for b in msg["content"]))
        if is_result:
            tool_chars += size
        else:
            this_chars += size
    history_chars = len(json.dumps(_strip_images(messages[:cut]), ensure_ascii=False)) if cut else 0
    imgs = [_image_size(d) for d in _iter_images(messages) if d]
    memory_chars = min(memory_chars, len(system))
    parts = {
        "system": (len(system) - memory_chars) // 4, "memory": memory_chars // 4,
        "tools": estimate_tokens(tools_text), "history": history_chars // 4, "this_turn": this_chars // 4,
        "tool_results": tool_chars // 4,
        "images": sum(image_tokens(w, h) if w else b // 750 for b, w, h in imgs),
    }
    return {"parts": parts, "input_est": sum(parts.values()),
            "images": {"count": len(imgs), "bytes": sum(b for b, _, _ in imgs),
                       "pixels": [[w, h] for _, w, h in imgs][-4:]}}


def reported(response: Any) -> dict:
    """Provider-reported usage, normalised; {} when absent."""
    usage = response.get("usage") if isinstance(response, dict) else None
    if not isinstance(usage, dict):
        return {}
    out: dict = {}
    inp = usage.get("input_tokens", usage.get("prompt_tokens"))
    if isinstance(inp, int):
        out["input"] = inp + sum(v for k in ("cache_creation_input_tokens", "cache_read_input_tokens")
                                 if isinstance(v := usage.get(k), int))
    cached = usage.get("cache_read_input_tokens", usage.get("cached_input_tokens"))
    if isinstance(cached, int):
        out["cached"] = cached
    output = usage.get("output_tokens", usage.get("completion_tokens"))
    if isinstance(output, int):
        out["output"] = output
    return out


def _reply_chars(response: Any) -> int:
    if not isinstance(response, dict):
        return 0
    if response.get("choices"):
        msg = response["choices"][0].get("message") or {}
        return len(str(msg.get("content") or "")) + len(json.dumps(msg.get("tool_calls") or ""))
    return len(json.dumps(response.get("content") or ""))


def record(kind: str, *, provider: str = "", tier: str = "", measured: Optional[dict] = None,
           response: Any = None, path: Optional[Path] = None) -> dict:
    """Append one call. Never raises (the meter must not break a turn)."""
    measured = measured or {"parts": {}, "input_est": 0, "images": {"count": 0, "bytes": 0, "pixels": []}}
    entry = {"ts": round(time.time(), 1), "kind": kind, "provider": provider[:40], "tier": tier[:20],
             **measured, "output_est": _reply_chars(response) // 4, "reported": reported(response)}
    try:
        _append(path or usage_path(), entry)
    except Exception:
        pass
    return entry


def record_call(client: Any, messages: list, system: str, tools: Optional[list], response: Any, *,
                kind: str = "agent", tier: str = "", memory_chars: int = 0) -> None:
    """Agent hook: measure one model call the way this client puts it on the wire."""
    try:
        from brobuddy_core.providers.cli_base import CliClient
        from brobuddy_core.providers.toolproto import tools_prompt
        tools_text = (tools_prompt(tools) if isinstance(client, CliClient) else json.dumps(tools or [])) if tools else ""
        provider = str(getattr(client, "kind", "") or getattr(client, "protocol", "") or type(client).__name__)
        record(kind, provider=provider, tier=tier, measured=measure(messages, system, tools_text, memory_chars),
               response=response)
    except Exception:
        pass


def _append(path: Path, entry: dict) -> None:
    with _lock:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(entry, separators=(",", ":")) + "\n")
        if path.stat().st_size > KEEP * 700:
            lines = path.read_text(encoding="utf-8").splitlines()[-KEEP:]
            tmp = path.with_suffix(".tmp")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                handle.write("\n".join(lines) + "\n")
            os.replace(tmp, path)


def load(path: Optional[Path] = None) -> list[dict]:
    try:
        lines = (path or usage_path()).read_text(encoding="utf-8").splitlines()[-KEEP:]
    except OSError:
        return []
    out = []
    for line in lines:
        try:
            item = json.loads(line)
        except ValueError:
            continue
        if isinstance(item, dict):
            out.append(item)
    return out


def tokens_of(entry: dict) -> tuple[int, int]:
    """(input, output) for one call: provider numbers when known, else estimates."""
    rep = entry.get("reported") or {}
    return int(rep.get("input", entry.get("input_est", 0)) or 0), int(rep.get("output", entry.get("output_est", 0)) or 0)


TIPS = {
    "images": "Screenshots cost the most. BroBuddy now reads the screen as text first and sends at most one small picture.",
    "tools": "Tool lists cost the most. Simple questions now get a short tool list.",
    "history": "Long chats cost the most. Start a new chat for a new topic.",
    "tool_results": "Big tool results cost the most. Ask for smaller steps (one file or one page at a time).",
    "system": "BroBuddy's own instructions cost the most. They are already trimmed.",
    "memory": "Saved memories cost the most. Remove ones you no longer need in Memory.",
    "this_turn": "Long messages cost the most. Short requests are cheaper.",
    "none": "Instant commands like \u201copen Safari\u201d or \u201cvolume 30\u201d use no AI at all.",
}


def summary(now: Optional[float] = None, path: Optional[Path] = None) -> dict:
    now = time.time() if now is None else now
    today = datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    week = now - 7 * 86400
    entries = [e for e in load(path) if isinstance(e.get("ts"), (int, float)) and e["ts"] >= min(today, week)]
    out: dict = {}
    for label, since in (("today", today), ("week", week)):
        rows = [e for e in entries if e["ts"] >= since]
        calls = [e for e in rows if e.get("kind") != "instant"]
        io = [tokens_of(e) for e in calls]
        out[label] = {"calls": len(calls), "instant": len(rows) - len(calls),
                      "input_tokens": sum(i for i, _ in io), "output_tokens": sum(o for _, o in io),
                      "tokens": sum(i + o for i, o in io),
                      "images": sum(int((e.get("images") or {}).get("count", 0)) for e in calls)}
    totals = {p: 0 for p in PARTS}
    for e in entries:
        if e["ts"] >= week:
            for p, v in (e.get("parts") or {}).items():
                if p in totals and isinstance(v, int):
                    totals[p] += v
    ranked = sorted(((p, v) for p, v in totals.items() if v > 0), key=lambda kv: -kv[1])
    top = ranked[0][0] if ranked else "none"
    week_total = sum(totals.values()) or 1
    out["parts"] = [{"part": p, "tokens": v, "share": round(v / week_total, 3)} for p, v in ranked]
    out["tip"] = top
    out["tip_text"] = TIPS[top]
    out["estimated"] = not any(e.get("reported") for e in entries)
    return out
