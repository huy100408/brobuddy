"""Text-only tool-call protocol for providers without native tool calling (the CLI backends).

The model is told about the tools in plain text and asks for one with

    <tool_call>{"name": "tool_name", "arguments": {...}}</tool_call>

We parse that strictly and hand the agent loop an ordinary OpenAI-shaped tool call, so the
registry, the gatekeeper and human approval run exactly as for any other provider. Only the
model's *reply* is ever parsed, never tool results or user text, and names that were not
offered are rejected.
"""
from __future__ import annotations

import json
import re
import uuid
from typing import Any, Iterable

MAX_CALLS = 8
OPEN, CLOSE = "<tool_call>", "</tool_call>"
_BLOCK = re.compile(r"<tool_call>(.*?)</tool_call>", re.S)
_FENCE = re.compile(r"^```[A-Za-z]*\s*|\s*```$")
_TAGS = re.compile(r"<(/?)(tool_call|tool_result|user|assistant|conversation|system|instructions)\b", re.I)


class ToolCallSyntaxError(ValueError):
    """The reply contained a tool request that could not be read safely."""


def defang(text: str) -> str:
    """Stop untrusted text (user input, tool output) from forging protocol tags."""
    return _TAGS.sub(lambda m: "\uff1c" + m.group(1) + m.group(2), text)


def _tool_name_and_doc(tool: dict) -> tuple[str, str, Any]:
    fn: dict = tool["function"] if isinstance(tool.get("function"), dict) else tool
    schema = fn.get("parameters") or fn.get("input_schema") or {}
    return str(fn.get("name", "")), str(fn.get("description", "")), schema


def tool_names(tools: Iterable[dict] | None) -> set[str]:
    return {name for name, _, _ in map(_tool_name_and_doc, tools or []) if name}


def tools_prompt(tools: list[dict] | None) -> str:
    if not tools:
        return ""
    lines = [
        "## Using tools",
        "You can ask the app to run tools. To call a tool, write one block per call, exactly like this:",
        f'{OPEN}{{"name": "tool_name", "arguments": {{"arg": "value"}}}}{CLOSE}',
        "Arguments are shown as name:type (name? = optional, a|b = one of, =x default). "
        "Rules: the block must be valid JSON; use only the tools listed below; you may write a short "
        "sentence before the block(s) but nothing after the last block; after a tool call STOP and wait: "
        "the result comes back next as <tool_result id=\"...\">. Never invent a result and never claim "
        "an action happened before you see its result. You cannot run commands or edit files yourself — "
        "only these tools exist, and the user approves risky ones.",
        "",
        "Tools:",
    ]
    for tool in tools:
        name, description, schema = _tool_name_and_doc(tool)
        if not name:
            continue
        description = " ".join(description.split())[:400]
        lines.append(f"- {name}({_signature(schema)}): {description}")
    return "\n".join(lines)


def _signature(schema: Any) -> str:
    """Compact argument list, e.g. ``x:int, button?:left|right=left (Mouse button)``. A third of the JSON size;
    the full JSON is kept for nested shapes the short form can't show."""
    if not isinstance(schema, dict) or not isinstance(schema.get("properties"), dict):
        return ""
    required = set(schema.get("required") or ())
    out = []
    for key, prop in schema["properties"].items():
        prop = prop if isinstance(prop, dict) else {}
        kind = prop.get("type", "any")
        items = prop.get("items")
        simple_items = isinstance(items, dict) and set(items) <= {"type"} and isinstance(items.get("type"), str)
        if isinstance(prop.get("enum"), list):
            kind = "|".join(map(str, prop["enum"]))
        elif set(prop) - {"type", "description", "default", "items"} or (kind == "array" and not simple_items):
            kind = json.dumps({k: v for k, v in prop.items() if k not in ("description", "default")},
                              separators=(",", ":"), ensure_ascii=False)[:1800]
        elif kind == "array":
            kind = f"{items['type']}[]"
        elif isinstance(kind, list):
            kind = "|".join(map(str, kind))
        part = f"{key}{'' if key in required else '?'}:{kind}"
        if "default" in prop:
            part += f"={json.dumps(prop['default'], ensure_ascii=False)}"
        if prop.get("description"):
            part += f" ({' '.join(str(prop['description']).split())[:120]})"
        out.append(part)
    return ", ".join(out)


def render_conversation(messages: list[dict]) -> tuple[str, list[dict]]:
    """OpenAI-shaped messages -> (transcript text, images[{media_type,data}])."""
    images: list[dict] = []
    out: list[str] = []

    def text_of(content: Any) -> str:
        if isinstance(content, str):
            return defang(content)
        parts: list[str] = []
        for block in content or []:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "text":
                parts.append(defang(str(block.get("text", ""))))
            elif block.get("type") == "image_url":
                url = (block.get("image_url") or {}).get("url", "")
                header, _, data = str(url).partition(";base64,")
                if data and header.startswith("data:image/"):
                    images.append({"media_type": header[5:], "data": data})
                    parts.append(f"[image {len(images)} attached]")
                else:
                    parts.append("[image omitted]")
        return "\n".join(p for p in parts if p)

    for msg in messages:
        role = msg.get("role")
        if role == "user":
            out.append(f"<user>{text_of(msg.get('content'))}</user>")
        elif role == "assistant":
            body = text_of(msg.get("content"))
            for call in msg.get("tool_calls") or []:
                fn = call.get("function", {})
                try:
                    args = json.loads(fn.get("arguments") or "{}")
                except ValueError:
                    args = {}
                encoded = defang(json.dumps({"name": fn.get("name", ""), "arguments": args}, ensure_ascii=False))
                body += f"\n{OPEN}{encoded}{CLOSE}"
            out.append(f"<assistant>{body.strip()}</assistant>")
        elif role == "tool":
            out.append(f'<tool_result id="{defang(str(msg.get("tool_call_id", "")))}">{text_of(msg.get("content"))}</tool_result>')
        elif role == "system":
            out.append(f"<instructions>{text_of(msg.get('content'))}</instructions>")
    return "<conversation>\n" + "\n".join(out) + "\n</conversation>\nWrite the next assistant message now.", images


def parse_reply(text: str, allowed: set[str]) -> tuple[str, list[dict]]:
    """Split a model reply into (plain text, tool calls). Raises ToolCallSyntaxError if unsafe/unreadable."""
    if OPEN not in text and CLOSE not in text:
        return text.strip(), []
    if not allowed:
        # No tools were offered: any tag is just text. Never turn it into an action.
        return text.strip(), []
    calls: list[dict] = []
    for match in _BLOCK.finditer(text):
        raw = _FENCE.sub("", match.group(1).strip()).strip()
        try:
            data = json.loads(raw)
        except ValueError:
            raise ToolCallSyntaxError("tool_call is not valid JSON") from None
        if not isinstance(data, dict) or set(data) - {"name", "arguments"} or not isinstance(data.get("name"), str):
            raise ToolCallSyntaxError("tool_call needs exactly name and arguments")
        name, args = data["name"], data.get("arguments", {})
        if isinstance(args, str):
            try:
                args = json.loads(args)
            except ValueError:
                raise ToolCallSyntaxError("arguments is not valid JSON") from None
        if args is None:
            args = {}
        if not isinstance(args, dict):
            raise ToolCallSyntaxError("arguments must be an object")
        if name not in allowed:
            raise ToolCallSyntaxError(f"unknown tool {name[:60]!r}")
        calls.append({"id": "call_" + uuid.uuid4().hex[:16], "type": "function",
                      "function": {"name": name, "arguments": json.dumps(args, ensure_ascii=False)}})
        if len(calls) > MAX_CALLS:
            raise ToolCallSyntaxError("too many tool calls in one message")
    remainder = _BLOCK.sub("", text)
    if OPEN in remainder or CLOSE in remainder:
        raise ToolCallSyntaxError("unterminated tool_call")
    return remainder.strip(), calls


def reply_message(text: str, calls: list[dict], finish: str = "stop") -> dict:
    """OpenAI chat-completions response dict, as the agent loop expects."""
    message: dict[str, Any] = {"role": "assistant", "content": text or None}
    if calls:
        message["tool_calls"] = calls
        finish = "tool_calls"
    return {"choices": [{"index": 0, "message": message, "finish_reason": finish}]}


class TagFilter:
    """Streams reply text but withholds everything from the first `<tool_call>` on (and any
    trailing partial tag), so speech/UI never hears protocol markup."""

    def __init__(self) -> None:
        self._held = ""
        self.in_tool = False

    def feed(self, delta: str) -> tuple[str, bool]:
        """Return (safe text to show now, whether a tool call just began)."""
        if self.in_tool or not delta:
            return "", False
        buf = self._held + delta
        at = buf.find(OPEN)
        if at >= 0:
            self._held, self.in_tool = "", True
            return buf[:at], True
        # Hold back a suffix that could still become "<tool_call>".
        keep = 0
        for n in range(min(len(OPEN) - 1, len(buf)), 0, -1):
            if OPEN.startswith(buf[-n:]):
                keep = n
                break
        self._held = buf[len(buf) - keep:] if keep else ""
        return buf[:len(buf) - keep], False

    def flush(self) -> str:
        if self.in_tool:
            return ""
        out, self._held = self._held, ""
        return out
