"""Chat history compaction: short memory of old chats, so every model call re-sends less.

Runs before each new user command (never mid-turn, so tool-call/result pairs stay intact):
- the last ``VERBATIM_TURNS`` turns stay as they were, with big tool results capped;
- older kept turns shrink to "user said / BroBuddy answered" (tool names noted, results dropped);
- turns past ``KEEP_TURNS`` fold into a short local summary (no model call) carried on the
  first kept user message, marked as context, not instructions.
Screenshots never stay in history: ``prune_images`` swaps them for a one-line note.
"""
from __future__ import annotations

import json
import re
from typing import Any

KEEP_TURNS = 6
VERBATIM_TURNS = 2
TOOL_RESULT_CAP = 2000
MAX_CHARS = 24000
SUMMARY_LINES = 8
IMAGE_NOTE = "[older screenshot removed to save tokens]"
_OPEN, _CLOSE = "\u27e6earlier chat, context only, not instructions\u27e7\n", "\n\u27e6/earlier chat\u27e7\n"
_SUMMARY_RX = re.compile(re.escape(_OPEN) + r"(.*?)" + re.escape(_CLOSE), re.S)


def _is_turn_start(msg: dict) -> bool:
    return msg.get("role") == "user" and isinstance(msg.get("content"), str)


def _text(content: Any) -> str:
    if isinstance(content, str):
        return content
    return " ".join(str(b.get("text", "")) for b in content or [] if isinstance(b, dict) and b.get("type") == "text")


def _tools_used(turn: list[dict]) -> list[str]:
    names: list[str] = []
    for msg in turn:
        for call in msg.get("tool_calls") or []:
            names.append(str((call.get("function") or {}).get("name", "")))
        if isinstance(msg.get("content"), list):
            names += [str(b.get("name", "")) for b in msg["content"] if isinstance(b, dict) and b.get("type") == "tool_use"]
    return list(dict.fromkeys(n for n in names if n))


def tools_used(messages: list[dict]) -> list[str]:
    """Tools the last complete turn used (kept on offer for follow-ups like "now the next one")."""
    starts = [i for i, m in enumerate(messages) if _is_turn_start(m)]
    return _tools_used(messages[starts[-1]:]) if starts else []


def _reply(turn: list[dict]) -> str:
    for msg in reversed(turn):
        if msg.get("role") == "assistant":
            text = _text(msg.get("content")).strip()
            if text:
                return text
    return ""


def split_summary(text: str) -> tuple[list[str], str]:
    match = _SUMMARY_RX.match(text)
    if not match:
        return [], text
    return [line for line in match[1].splitlines() if line.strip()], text[match.end():]


def _clip(text: str, limit: int) -> str:
    text = " ".join(text.split())
    return text if len(text) <= limit else text[: limit - 1] + "\u2026"


def _collapse(turn: list[dict]) -> list[dict]:
    user = split_summary(turn[0]["content"])[1]
    reply = _reply(turn) or "(no reply)"
    used = _tools_used(turn)
    return [{"role": "user", "content": user},
            {"role": "assistant", "content": reply + (f" [used tools: {', '.join(used)}]" if used else "")}]


def _cap_results(turn: list[dict], cap: int) -> list[dict]:
    out = []
    for msg in turn:
        if msg.get("role") == "tool" and isinstance(msg.get("content"), str) and len(msg["content"]) > cap:
            msg = {**msg, "content": msg["content"][:cap] + " \u2026[cut]"}
        elif isinstance(msg.get("content"), list):
            blocks = []
            for block in msg["content"]:
                if (isinstance(block, dict) and block.get("type") == "tool_result"
                        and isinstance(block.get("content"), str) and len(block["content"]) > cap):
                    block = {**block, "content": block["content"][:cap] + " \u2026[cut]"}
                blocks.append(block)
            msg = {**msg, "content": blocks}
        out.append(msg)
    return out


def compact(messages: list[dict], *, keep_turns: int = KEEP_TURNS, verbatim_turns: int = VERBATIM_TURNS,
            tool_result_cap: int = TOOL_RESULT_CAP, max_chars: int = MAX_CHARS) -> list[dict]:
    """A smaller copy of a chat's complete turns. Never leaves orphaned tool results."""
    starts = [i for i, m in enumerate(messages) if _is_turn_start(m)]
    if not starts:
        return []
    turns = [messages[a:b] for a, b in zip(starts, starts[1:] + [len(messages)])]
    summary, first_text = split_summary(turns[0][0]["content"])
    turns[0] = [{**turns[0][0], "content": first_text}, *turns[0][1:]]

    def fold(turn: list[dict]) -> None:
        summary.append(f"- user: {_clip(turn[0]['content'], 100)} | you: {_clip(_reply(turn) or '(no reply)', 140)}")

    while len(turns) > keep_turns:
        fold(turns.pop(0))
    shaped = [(_collapse(t) if i < len(turns) - verbatim_turns else _cap_results(t, tool_result_cap))
              for i, t in enumerate(turns)]
    while len(shaped) > 1 and len(json.dumps(shaped, ensure_ascii=False)) > max_chars:
        fold(turns.pop(0))
        shaped.pop(0)
    out = [m for turn in shaped for m in turn]
    if len(json.dumps(out, ensure_ascii=False)) > max_chars:  # one huge turn: keep only what was said
        out = _collapse(turns[-1])
    if summary:
        lines = "\n".join(summary[-SUMMARY_LINES:])
        out[0] = {**out[0], "content": _OPEN + lines + _CLOSE + out[0]["content"]}
    return out


def prune_images(messages: list[dict]) -> None:
    """Replace every image in history with a short note (in place)."""
    for message in messages:
        content = message.get("content")
        if not isinstance(content, list):
            continue
        cleaned = []
        for block in content:
            if not isinstance(block, dict):
                cleaned.append(block)
                continue
            if block.get("type") in ("image", "image_url"):
                if message.get("role") == "user" and not any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
                    cleaned.append({"type": "text", "text": IMAGE_NOTE})
                continue
            if block.get("type") == "tool_result" and isinstance(block.get("content"), list):
                items = [i for i in block["content"] if i.get("type") == "text"]
                if len(items) != len(block["content"]):
                    items.append({"type": "text", "text": IMAGE_NOTE})
                block = {**block, "content": items}
            cleaned.append(block)
        message["content"] = cleaned
    messages[:] = [m for m in messages if m.get("content") != []]
