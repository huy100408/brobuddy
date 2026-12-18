#!/usr/bin/env python3
"""Token report: run representative fake turns through BroBuddy's real prompt builder, no network.

Every model call is captured by a fake CLI-style client and measured the way the Claude/Codex CLI
adapters would send it (system prompt + text tool list + transcript, images separately).
Estimates: text tokens = chars / 4, image tokens = width * height / 750 (Anthropic's rule).

    PYTHONPATH=brobuddy-core/src python scripts/token_report.py [--json]
"""
from __future__ import annotations

import asyncio
import base64
import io
import json
import os
import sys
import tempfile
from pathlib import Path
from unittest.mock import AsyncMock


def _jpeg(width: int, height: int) -> str:
    from PIL import Image
    buf = io.BytesIO()
    Image.new("RGB", (width, height), (200, 210, 230)).save(buf, "JPEG", quality=60)
    return base64.b64encode(buf.getvalue()).decode()


def _call(name: str, args: dict, n: int) -> dict:
    return {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [
        {"id": f"c{n}", "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]}}]}


def _text(text: str) -> dict:
    return {"choices": [{"message": {"role": "assistant", "content": text}}]}


# (user command, scripted replies). Tool results come from RESULTS below.
SCENARIOS = [
    ("What's the capital of France?", [_text("Paris.")]),
    ("Explain how rainbows form in two sentences.", [_text("Sunlight bends in raindrops. " * 6)]),
    ("Click the Export button in Keynote", [_call("click_element", {"name": "Export"}, 1), _text("Clicked Export.")]),
    ("Where is the refresh button?", [_call("point_at_element", {"name": "Refresh|Reload"}, 2),
                                      _call("take_screenshot", {}, 3),
                                      _call("point_at", {"x": 40, "y": 60, "label": "Refresh"}, 4),
                                      _text("Top left, next to the address bar.")]),
    ("Read the notes file on my desktop and tell me the todo items", [
        _call("read_file", {"path": "~/Desktop/notes.txt"}, 5), _text("You have 3 todos: a, b, c.")]),
    ("Now take a screenshot and tell me what app is open", [_call("take_screenshot", {}, 6), _text("Safari is open.")]),
    ("Thanks! What's a good name for a cat?", [_text("Mochi.")]),
    ("Type hello into the search box", [_call("click_element", {"name": "Search"}, 7),
                                        _call("type_text", {"text": "hello"}, 8), _text("Typed hello.")]),
    ("What's 17 times 23?", [_text("391.")]),
    ("Tell me a fun fact about octopuses.", [_text("They have three hearts.")]),
]


def _results():
    big = "\n".join(f"line {i}: lorem ipsum dolor sit amet, consectetur adipiscing elit" for i in range(260))
    shot = {"status": "captured", "mime_type": "image/jpeg", "image_base64": _jpeg(1280, 800), "width": 2560, "height": 1600}
    return {
        "click_element": {"ok": True, "clicked": "Export", "app": "Keynote"},
        "point_at_element": {"ok": False, "found": False, "candidates": [f"control {i}" for i in range(40)]},
        "take_screenshot": shot,
        "point_at": {"ok": True},
        "read_file": {"ok": True, "content": big},
        "type_text": {"ok": True},
    }


class FakeCli:
    """Looks like a CLI provider: measures exactly what the CLI adapter would put on the wire."""
    protocol = "openai"

    def __init__(self, replies, sink):
        self.replies, self.sink = replies, sink

    async def generate(self, messages, system, tools=None, max_tokens=4096):
        from brobuddy_core.providers.toolproto import render_conversation, tools_prompt
        transcript, images = render_conversation(messages)
        tools_text = tools_prompt(tools) if tools else ""
        user_idx = max((i for i, m in enumerate(messages) if m.get("role") == "user"
                        and isinstance(m.get("content"), str)), default=0)
        history_text, _ = render_conversation(messages[:user_idx]) if user_idx else ("", [])
        img_tokens, img_bytes = 0, 0
        for image in images:
            from PIL import Image
            raw = base64.b64decode(image["data"])
            w, h = Image.open(io.BytesIO(raw)).size
            img_tokens += w * h // 750
            img_bytes += len(raw)
        self.sink.append({
            "system": len(system) // 4, "tools": len(tools_text) // 4, "tool_count": len(tools or []),
            "history": len(history_text) // 4, "this_turn": max(0, len(transcript) - len(history_text)) // 4,
            "images": img_tokens, "image_count": len(images), "image_bytes": img_bytes,
        })
        return self.replies.pop(0)


async def run() -> list[dict]:
    from brobuddy_core.agent import BroBuddyAgent
    from brobuddy_core.config import BroBuddyCoreConfig
    from brobuddy_core.events import EventBus
    from brobuddy_core.screen import ScreenVisionPipeline
    from brobuddy_core.security.gatekeeper import SecurityGatekeeper
    from brobuddy_core.tools import create_default_registry
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer

    config = BroBuddyCoreConfig()
    config.voice.google_tts_enabled = False
    bus = EventBus()
    speech = GoogleSpeechSynthesizer()
    speech.synthesize_to_bytes = AsyncMock(return_value=b"")
    gatekeeper = SecurityGatekeeper.__new__(SecurityGatekeeper)
    agent = BroBuddyAgent(config=config, tools=create_default_registry(), gatekeeper=gatekeeper,
                          screen=ScreenVisionPipeline(), speech=speech, event_bus=bus)
    gatekeeper.verify_action = AsyncMock(side_effect=lambda tool_name, tool_args, **_: (True, None, tool_args))
    results = _results()

    async def execute(name, args, extra=None):
        return results.get(name, {"ok": True})
    agent.tools.execute = execute
    rows = []
    for command, replies in SCENARIOS:
        calls: list[dict] = []
        client = FakeCli(list(replies), calls)
        agent.provider_factory = lambda c=client: c
        await agent.execute_task(command, "en", conversation_id="report")
        total = {k: sum(c[k] for c in calls) for k in calls[0]}
        total["calls"] = len(calls)
        total["input"] = sum(total[k] for k in ("system", "tools", "history", "this_turn", "images"))
        rows.append({"command": command, **total})
    return rows


def main() -> None:
    rows = asyncio.run(run())
    if "--json" in sys.argv:
        print(json.dumps(rows, indent=1))
        return
    cols = ("calls", "system", "tools", "tool_count", "history", "this_turn", "images", "input")
    print(f"{'turn':44} " + " ".join(f"{c:>9}" for c in cols))
    for row in rows:
        print(f"{row['command'][:44]:44} " + " ".join(f"{row[c]:>9}" for c in cols))
    sums = {c: sum(r[c] for r in rows) for c in cols}
    print(f"{'TOTAL (est. input tokens)':44} " + " ".join(f"{sums[c]:>9}" for c in cols))


if __name__ == "__main__":
    os.environ["HOME"] = tempfile.mkdtemp(prefix="bb-token-report-")  # never touch real memory/usage files
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "brobuddy-core" / "src"))
    main()
