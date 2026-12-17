"""Resolve, authorize, re-resolve and execute one declarative step at a time."""
from __future__ import annotations

import asyncio
from difflib import SequenceMatcher
import time
import uuid

from brobuddy_core.events import MacroStepEvent
from brobuddy_core.security import shield
from brobuddy_core.security.gatekeeper import FRONTMOST_ARG
from brobuddy_core.security.secrets import redact_text
from .compiler import secure
from .packs import require, validate_macro

TOOLS = {"press": "click_element", "menu_pick": "click_element", "scroll": "mouse_scroll",
         "key_chord": "press_key", "set_value": "type_text", "activate": "activate_application",
         "open_file": "open_file", "open_url": "open_url"}


def match(loc, nodes):
    """Require role, app, security class and any stable ID; refuse tied or weak matches."""
    best, score = None, 0
    for node in nodes:
        if any(loc.get(k) and loc[k] != node.get(k) for k in ("role", "bundle_id", "subrole", "identifier")):
            continue
        if secure(loc) != secure(node):
            continue
        path = bool(loc.get("path") and node.get("path") == loc["path"])
        labels = [SequenceMatcher(None, loc[k].casefold(), node.get(k, "").casefold()).ratio()
                  for k in ("title", "description") if loc.get(k)]
        if labels and max(labels) < 0.80:
            continue
        rank = (3 if loc.get("identifier") else 0) + max(labels, default=0) + (0.15 if path else 0)
        if rank > score:
            best, score = node, rank
        elif rank == score:
            best = None
    return best


def _arguments(step, params, node):
    args = {"macro_action": step["action"]}
    if node is not None:
        args["bundle_id"] = node["bundle_id"]
        args["target_description"] = " ".join(str(node.get(k, "")) for k in
                                               ("window", "role", "identifier", "title", "description")).strip()
    if node is not None and step["action"] in ("press", "menu_pick"):
        # The control's own label, as resolved through accessibility: the policy rates the click by it.
        label = str(node.get("title") or node.get("description") or "")[:160]
        if label and not secure(node):
            args["label"] = label
        if step["action"] == "menu_pick" and str(node.get("role")) == "AXMenuBarItem":
            args["role"] = "AXMenuBarItem"
    if "target" in step:
        args[{"open_url":"url", "open_file":"path", "activate":"bundle_id"}[step["action"]]] = step["target"]
    if "key" in step:
        args.update(key=step["key"], modifiers=step["modifiers"])
    if "text" in step:
        token = step["text"]
        args["text"] = token if token.startswith("{{secret:") else params[token[2:-2]]
    return args


class Player:
    def __init__(self, gatekeeper, ax=None, timeout=5, allowed=lambda: True):
        self.gate = gatekeeper
        if ax is None:
            from .ax import MacAX
            ax = MacAX()
        self.ax, self.timeout, self.allowed = ax, timeout, allowed

    async def _resolve(self, step, index, wait=True):
        if "locator" not in step:
            return None
        loc = step["locator"]
        title = step["expect"].get("window_contains", "").casefold()
        deadline = time.monotonic() + self.timeout
        while True:
            nodes = await asyncio.to_thread(self.ax.candidates, loc)
            node = match(loc, [n for n in nodes if title in n.get("window", "").casefold()])
            if node:
                return node
            if not wait or time.monotonic() >= deadline:
                raise RuntimeError(f"Step {index}: window or element assertion failed (missing, changed or ambiguous)")
            await asyncio.sleep(0.1)

    async def _step(self, step, index, params):
        tool = TOOLS[step["action"]]
        before = await self._resolve(step, index)
        args = _arguments(step, params, before)
        approved, _, resolved = await self.gate.verify_action(tool_name=tool, tool_args=args)
        if not approved:
            raise PermissionError(f"Step {index}: {tool} denied by Security Gatekeeper")
        if tool in ("type_text", "press_key") and resolved.get(FRONTMOST_ARG) != before["bundle_id"]:
            raise PermissionError(f"Step {index}: frontmost application changed")
        if tool == "type_text":
            secret = step["text"].startswith("{{secret:")
            if secret and (not resolved.get("text") or resolved["text"] == args["text"]):
                raise PermissionError(f"Step {index}: Secure Input required")
            if not secret and resolved.get("text") != args["text"]:
                raise PermissionError(f"Step {index}: cannot inject secrets into a regular field")
        after = await self._resolve(step, index, wait=False)
        if after != before or not self.allowed():
            raise PermissionError(f"Step {index}: target or permissions changed after approval")
        try:
            await asyncio.to_thread(self.ax.perform, step, after, resolved)
        except Exception:
            # AX errors can contain the value: never echo an underlying exception.
            raise RuntimeError(f"Step {index}: {tool} failed; check focus, Accessibility and app support") from None

    async def play(self, macro, params, *, pack_id=None):
        validate_macro(macro)
        require(type(params) is dict and set(params) == {p["name"] for p in macro["parameters"]},
                "Supply exactly the requested non-secret parameters")
        require(all(type(v) is str and 0 < len(v) <= 4096 and v.isprintable() and redact_text(v) == v
                    and "{{" not in v for v in params.values()), "Invalid or sensitive parameter")
        name = (pack_id + ":" if pack_id else "") + macro["name"]
        bus = getattr(self.gate, "event_bus", None)
        token = None if shield.current_run() else shield.begin_run(str(uuid.uuid4()))
        try:
            if pack_id:
                run = shield.current_run()
                run.tainted = True
                if "buddy_pack" not in run.taint_sources:
                    run.taint_sources.append("buddy_pack")
            for index, step in enumerate(macro["steps"], 1):
                if bus:
                    await bus.publish(MacroStepEvent(macro=name, index=index, status="pending"))
                try:
                    if not self.allowed():
                        raise PermissionError("Computer control is disabled")
                    await self._step(step, index, params)
                except (Exception, asyncio.CancelledError):
                    if bus:
                        await bus.publish(MacroStepEvent(macro=name, index=index, status="failed"))
                    raise
                if bus:
                    await bus.publish(MacroStepEvent(macro=name, index=index, status="done"))
            return {"ok": True, "macro": name, "steps": len(macro["steps"])}
        finally:
            if token is not None:
                shield.end_run(token)
