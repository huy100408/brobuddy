#!/usr/bin/env python3
"""Old loop vs fast loop on scripted desktop tasks: model calls, screenshots and (simulated) time.

No network, no real clicks: a fake desktop (accessibility controls that change as steps run), fake
tools, an approving fake gate (every action is still checked once), and a scripted, equally competent
model for both loops:

* old loop (the real BroBuddyAgent tool loop): one tool call per model call, a take_screenshot before
  the first click on every new screen (as its system prompt asks), then a final answer call;
* fast loop (the real FastLoop through the same agent hook): reads the numbered-controls text and
  plans every step whose control is visible now (up to the speed's batch size).

Time is simulated with a latency model (printed with the table) so the numbers don't depend on the
network: model call 1.2 s (+1.5 s when a screenshot is attached), screenshot capture 0.3 s, AX read
0.05 s (--ax-read 1.1 for the slowest live read measured: a ~2,800-node Electron window), each action
0.15 s; the old loop's click_element pays two AX walks (gatekeeper lookup + the tool's own), the fast
loop's mouse_click only a point hit-test (not charged). Usage:
scripts/bench_fastloop.py [--speed default|careful|fastest|all] [--ax-read SECONDS]
"""
from __future__ import annotations

import argparse
import asyncio
import json
import re
import sys
import tempfile
import time
from pathlib import Path
from unittest.mock import AsyncMock

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "brobuddy-core" / "src")]

from brobuddy_core import fastloop  # noqa: E402
from brobuddy_core.guide.controls import Control  # noqa: E402

COST = {"model": 1.2, "image": 1.5, "capture": 0.3, "ax": 0.05, "action": 0.15}

# Each step: do (open/click/type/key), its argument, and whether the screen changes to a new page.
TASKS = {
    "search for cats in Safari": ("Safari", [("click", "Search", False), ("type", "cats", False), ("key", "return", True)]),
    "open Safari and search for cats": ("Finder", [("open", "Safari", True), ("click", "Search", False), ("type", "cats", False),
                                          ("key", "return", True)]),
    "turn on dark mode": ("Finder", [("open", "System Settings", True), ("click", "Appearance", True),
                                     ("click", "Dark", True)]),
    "open Notes and write a shopping list": ("Finder", [("open", "Notes", True), ("click", "New Note", True), ("type", "Shopping", False),
                                        ("key", "return", True), ("type", "milk", False)]),
    "click Format, then Font, then Bigger": ("TextEdit", [("click", "Format", True), ("click", "Font", True), ("click", "Bigger", True)]),
    "rename report.txt to final": ("Finder", [("click", "report.txt", False), ("key", "return", True), ("type", "final", False),
                                 ("key", "return", True)]),
}


class Desk:
    """Fake desktop: page N shows the click targets of the steps that belong to page N."""

    def __init__(self, app, steps):
        self.app, self.steps, self.page, self.focus, self.sim = app, steps, 0, "", 0.0
        pages, page = [], 0
        for kind, arg, changes in steps:
            pages.append(page)
            page += 1 if changes else 0
        self.page_of = pages

    def controls(self):
        found = [Control(0, "AXButton", f"Toolbar {i}", 10 + 40 * i, 10, 30, 20) for i in range(8)]
        for (kind, arg, _), page in zip(self.steps, self.page_of):
            if kind == "click" and page == self.page:
                found.append(Control(0, "AXButton", arg, 100, 100 + 30 * len(found), 80, 20))
        for i, c in enumerate(found, 1):
            c.id = i
        return found

    async def perceive(self, with_image):
        self.sim += COST["ax"] + (COST["capture"] if with_image else 0)
        return fastloop.Observation(app=self.app, title=f"{self.app} p{self.page}", controls=self.controls(),
                                    focused={"role": "AXTextField", "label": self.focus} if self.focus else {},
                                    image="aW1n" if with_image else None)

    def run(self, tool, args):
        self.sim += COST["action"]
        name = {"open_application": "open", "click_element": "click", "mouse_click": "click", "type_text": "type",
                "press_key": "key"}.get(tool)
        if tool == "take_screenshot":
            self.sim += COST["capture"]
            return {"status": "ok", "image_base64": "aW1n", "mime_type": "image/jpeg"}
        if tool == "click_element":  # gatekeeper resolve_click + the tool's own lookup: two AX walks by name
            self.sim += 2 * COST["ax"]
        arg = {"open": args.get("name"), "click": args.get("query") or args.get("target_description"),
               "type": args.get("text"), "key": args.get("key")}[name]
        for index, (kind, want, changes) in enumerate(self.steps):
            if kind == name and want == arg and (kind != "click" or self.page_of[index] == self.page):
                if kind == "open":
                    self.app = want
                if kind == "click":
                    self.focus = want
                self.page += 1 if changes else 0
                return {"status": "success"}
        return {"status": "error", "error": f"no {name} {arg} here"}


def old_oracle(desk, stats):
    """One tool per call; screenshot before the first click on each new screen; then the answer."""
    state = {"next": 0, "looked_page": None}

    async def bridge(messages, system_prompt=None):
        stats["calls"] += 1
        last = messages[-1].get("content")
        if isinstance(last, list) and any(b.get("type") in ("image", "image_url") for b in last if isinstance(b, dict)):
            stats["images"] += 1
        desk.sim += COST["model"] + (COST["image"] if stats["images"] and _has_image(messages) else 0)
        if state["next"] >= len(desk.steps):
            return {"choices": [{"message": {"role": "assistant", "content": "Done."}}]}
        kind, arg, _ = desk.steps[state["next"]]
        if kind == "click" and state["looked_page"] != desk.page:
            state["looked_page"] = desk.page
            return _call("take_screenshot", {})
        state["next"] += 1
        tool, args = {"open": ("open_application", {"name": arg}), "click": ("click_element", {"query": arg}),
                      "type": ("type_text", {"text": arg}), "key": ("press_key", {"key": arg})}[kind]
        return _call(tool, args)
    return bridge


def _has_image(messages):
    last = messages[-1].get("content")
    return isinstance(last, list) and any(isinstance(b, dict) and b.get("type") in ("image", "image_url") for b in last)


def _call(name, args):
    return {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [
        {"id": f"c{time.monotonic_ns()}", "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]}}]}


def fast_oracle(desk, stats, batch):
    """Plans every next step whose control is listed now, up to `batch`."""
    async def ask(system, text, image, mime, tier):
        stats["calls"] += 1
        stats["images"] += 1 if image else 0
        desk.sim += COST["model"] + (COST["image"] if image else 0)
        done = len(re.findall(r"^- .*: ok$", text, re.M))
        ids = {label: int(i) for i, label in re.findall(r'^\[(\d+)\] \w+ "(.*)"$', text, re.M)}
        actions = []
        for kind, arg, changes in desk.steps[done:done + batch]:
            if kind == "click":
                if arg not in ids:
                    break
                actions.append({"do": "click", "id": ids[arg]})
            else:
                actions.append({"do": kind, **({"app": arg} if kind == "open" else {"text": arg} if kind == "type" else {"key": arg})})
            if changes:
                ids = {}  # the next screen's ids are unknown until it is read
        finished = done + len(actions) >= len(desk.steps)
        return json.dumps({"actions": actions, "done": finished, "say": "Done." if finished else ""})
    return ask


def make_agent(tmp):
    from brobuddy_core.agent import BroBuddyAgent
    from brobuddy_core.config import BroBuddyCoreConfig
    from brobuddy_core.events import EventBus
    from brobuddy_core.screen import ScreenVisionPipeline
    from brobuddy_core.security.approvals import ApprovalManager
    from brobuddy_core.security.audit import AuditLogger
    from brobuddy_core.security.gatekeeper import SecurityGatekeeper
    from brobuddy_core.security.policy import SecurityPolicy
    from brobuddy_core.tools import create_default_registry
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(strict_mode=False), ApprovalManager(), AuditLogger(log_path=Path(tmp) / "a.jsonl"), bus)
    speech = GoogleSpeechSynthesizer()
    speech.synthesize_to_bytes = AsyncMock(return_value=b"")
    agent = BroBuddyAgent(BroBuddyCoreConfig(), create_default_registry(), gate, ScreenVisionPipeline(), speech, bus)
    agent.config.voice.google_tts_enabled = False
    return agent


async def run_task(name, fast, speed="default"):
    app, steps = TASKS[name]
    desk = Desk(app, steps)
    stats = {"calls": 0, "images": 0, "gated": 0}
    with tempfile.TemporaryDirectory() as tmp:
        agent = make_agent(tmp)

        async def verify(*a, **k):  # the old loop passes keywords, the fast loop positionals
            stats["gated"] += 1
            return True, None, dict(k.get("tool_args", a[1] if len(a) > 1 else {}))

        async def execute(tool, args, language, extra=None):
            return desk.run(tool, args)
        agent.gatekeeper.verify_action = verify
        agent._execute_with_progress = execute
        agent._call_bridge = old_oracle(desk, stats)
        agent.fast.settings = fastloop.FastSettings(speed=speed, enabled=fast)
        agent.fast.perception = desk.perceive
        agent.fast._ask = fast_oracle(desk, stats, fastloop.SPEEDS[speed].batch)
        started = time.perf_counter()
        await agent.execute_task(name)
        wall = time.perf_counter() - started
    ok = desk.page == sum(1 for s in steps if s[2]) and stats["gated"] >= len(steps)
    return {"calls": stats["calls"], "images": stats["images"], "gated": stats["gated"], "sim": desk.sim, "wall": wall, "ok": ok}


def table(speed):
    rows = []
    for name in TASKS:
        old = asyncio.run(run_task(name, fast=False))
        new = asyncio.run(run_task(name, fast=True, speed=speed))
        rows.append((name, old, new))
    print(f"\nspeed={speed}  (simulated: model {COST['model']}s, +{COST['image']}s with image, capture {COST['capture']}s, "
          f"AX read {COST['ax']}s, action {COST['action']}s)")
    print("| task | steps | old calls | old shots | old time | fast calls | fast shots | fast time | speed-up | gate checks old/fast |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    total_old = total_new = 0.0
    for name, old, new in rows:
        assert old["ok"] and new["ok"], (name, old, new)
        total_old, total_new = total_old + old["sim"], total_new + new["sim"]
        print(f"| {name} | {len(TASKS[name][1])} | {old['calls']} | {old['images']} | {old['sim']:.1f}s | {new['calls']} | "
              f"{new['images']} | {new['sim']:.1f}s | {old['sim'] / new['sim']:.1f}x | "
              f"{old['gated'] - old['images']}/{new['gated']} |")
    print(f"| **total** | | {sum(r[1]['calls'] for r in rows)} | {sum(r[1]['images'] for r in rows)} | {total_old:.1f}s | "
          f"{sum(r[2]['calls'] for r in rows)} | {sum(r[2]['images'] for r in rows)} | {total_new:.1f}s | "
          f"{total_old / total_new:.1f}x | |")
    print(f"real wall time (fakes, no sleeps): old {sum(r[1]['wall'] for r in rows) * 1000:.0f} ms, "
          f"fast {sum(r[2]['wall'] for r in rows) * 1000:.0f} ms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--speed", default="all", choices=["all", *fastloop.SPEEDS])
    parser.add_argument("--ax-read", type=float, default=COST["ax"], help="seconds per accessibility read")
    options = parser.parse_args()
    COST["ax"] = options.ax_read
    speeds = list(fastloop.SPEEDS) if options.speed == "all" else [options.speed]
    for speed in speeds:
        table(speed)
