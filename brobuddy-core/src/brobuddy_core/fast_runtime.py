"""Glue between BroBuddyAgent and the fast loop / act-while-talking (wave 5).

``FastRuntime.maybe_run`` is the agent's one hook: a do-this-on-screen command in Act mode runs on
the fast loop; anything else (or a handoff) returns None and the normal loop continues.
"""
from __future__ import annotations

import asyncio
import logging
import time
from typing import Any, Dict, Optional

from brobuddy_core import early_start as _early
from brobuddy_core import fastloop as _fast
from brobuddy_core.events import PointerEvent, ToolCallEvent, ToolResultEvent
from brobuddy_core.guide import modes as _modes
from brobuddy_core.ticker import StepTicker

logger = logging.getLogger(__name__)


def _is_error(result: Any) -> bool:
    return isinstance(result, dict) and (
        result.get("ok") is False or result.get("status") in ("error", "timeout", "failed", "cancelled")
        or (isinstance(result.get("exit_code"), int) and result["exit_code"] != 0))


class MacPerception:
    """AX text every step (numbered controls, window title, focused element); a small screenshot on request."""

    def __init__(self, backend: Any) -> None:
        self.backend = backend  # guide.controls.MacControls

    async def __call__(self, with_image: bool) -> _fast.Observation:
        snap = await self.backend.snapshot(with_image=with_image)
        title, focused = await asyncio.wait_for(asyncio.to_thread(_title_and_focus), 2)
        return _fast.Observation(app=snap.app, title=title, focused=focused, controls=snap.controls,
                                 image=snap.image_base64, mime=snap.mime_type)


def _title_and_focus():
    """(front window title, focused element role + label). Labels only; nothing for sensitive fields."""
    try:
        from brobuddy_core import macos_symbols
        macos_symbols.warm()
        from ApplicationServices import AXUIElementCreateApplication, AXUIElementSetMessagingTimeout
        from brobuddy_core.security import sensitive
        from brobuddy_core.tools import pointer
        title = ""
        pid = pointer._target_pid(pointer._brobuddy_pids())
        if pid:
            app = AXUIElementCreateApplication(int(pid))
            AXUIElementSetMessagingTimeout(app, 0.25)
            window = pointer._ax_value(app, "AXFocusedWindow")
            raw = pointer._ax_value(window, "AXTitle") if window is not None else ""
            title = pointer._clean(raw, 80) if isinstance(raw, str) else ""
            if sensitive.is_sensitive_text(title) or sensitive.looks_like_secret_value(title):
                title = ""
        probe = pointer._focused_field_probe()
        if probe.get("sensitive"):
            return title, {"role": str(probe.get("role") or ""), "label": "(private field)"}
        label = next((probe.get(k) for k in ("title", "description", "placeholder") if probe.get(k)), "")
        return title, ({"role": str(probe.get("role") or ""), "label": pointer._clean(label, 60)} if probe.get("role") else {})
    except Exception:
        return "", {}


class _Watch:
    """The screen watcher seen as (mark, seq) for the fast loop; acquired for the run by GuideRuntime."""

    def __init__(self, watcher: Any) -> None:
        self.watcher = watcher

    def mark(self) -> int:
        return self.watcher.mark()

    @property
    def seq(self) -> int:
        return self.watcher.seq


class FastRuntime:
    def __init__(self, agent: Any) -> None:
        self.agent = agent
        self.settings = _fast.SETTINGS
        self.ticker = StepTicker(agent.event_bus)
        self.perception: Any = None  # MacPerception on a Mac server; a fake in tests
        self.last_stats: Optional[_fast.FastStats] = None
        self.early = _early.EarlyStarter(self._early_act, self._frontmost,
                                         enabled=lambda: self.settings.act_while_talking)

    # --- the agent hook -------------------------------------------------------------------------

    def eligible(self, command: str) -> bool:
        config = self.agent.config
        return (self.settings.enabled and _modes.current_mode() == _modes.ACT
                and getattr(config, "computer_use_enabled", True) and not getattr(config, "safe_mode", False)
                and _fast.looks_like_ui_task(command))

    async def maybe_run(self, command: str, language: str) -> Optional[str]:
        """The answer when the fast loop finished the task; None to continue on the normal loop.
        Raises RuntimeError when the user denied or cancelled a step (nothing may retry it)."""
        if not self.eligible(command):
            return None
        perceive = self.perception  # set by the server on macOS; None (tests, Windows): normal loop
        if perceive is None:
            return None
        watcher = None
        if getattr(self.agent, "screen_watcher", None) is not None:
            await self.agent.guide.before_click(self.agent._run_id)  # acquired for the run, released at end_run
            watcher = _Watch(self.agent.screen_watcher)
        loop = _fast.FastLoop(perceive, self._ask, lambda tool, args, info: self._act(tool, args, info, language),
                              watcher=watcher, settings=self.settings)
        try:
            return await loop.run(command, language)
        except _fast.Stopped as stop:
            raise RuntimeError(str(stop)) from None
        except _fast.Handoff as handoff:
            if loop.history:  # some steps already happened: the normal loop must not redo them
                note = "\n\n(Already done on screen: " + "; ".join(h.lstrip("- ") for h in loop.history[-8:]) + ".)"
                last = self.agent.messages[-1] if self.agent.messages else None
                if last and last.get("role") == "user" and isinstance(last.get("content"), str):
                    last["content"] += note
            logger.info("fast loop handed off: %s", handoff)
            return None
        except (asyncio.TimeoutError, OSError, PermissionError) as exc:
            logger.info("fast loop unavailable (%s); using the normal loop", type(exc).__name__)
            return None
        finally:
            self.last_stats = loop.stats

    async def _ask(self, system: str, text: str, image: Optional[str], mime: str, tier: str) -> str:
        from brobuddy_core.guide.runtime import reply_text
        from brobuddy_core.router import RoutedTurn

        async def invoke(client: Any) -> Dict[str, Any]:
            if getattr(client, "protocol", "openai") == "anthropic":
                content = [{"type": "text", "text": text}] + ([{"type": "image", "source": {
                    "type": "base64", "media_type": mime, "data": image}}] if image else [])
            else:
                content = [{"type": "text", "text": text}] + ([{"type": "image_url", "image_url": {
                    "url": f"data:{mime};base64,{image}"}}] if image else [])
            return await client.generate(messages=[{"role": "user", "content": content}], system=system, tools=None)

        router = getattr(self.agent, "model_router", None)
        if router is not None and getattr(router, "enabled", False):
            async def quiet(_event: Any) -> None:
                return None
            turn = RoutedTurn(router, tier, "fast_loop", time.monotonic())
            data = await asyncio.wait_for(turn.generate(invoke, self.agent._configured_provider, quiet), 90)
        else:
            client = await asyncio.to_thread(self.agent._configured_provider)
            data = await asyncio.wait_for(invoke(client), 60)
        return reply_text(data)

    async def _act(self, tool: str, args: Dict[str, Any], info: Dict[str, Any], language: str) -> _fast.ActResult:
        """One gated tool call, published exactly like the normal loop's (tool_call / tool_result)."""
        agent = self.agent
        call_id = f"fast_{time.monotonic_ns():x}"
        await agent._publish(ToolCallEvent(call_id=call_id, tool_name=tool, args=args))
        approved, reason, final_args = await agent.gatekeeper.verify_action(tool, args)
        if not approved:
            await agent._publish(ToolResultEvent(call_id=call_id, tool_name=tool,
                                                 result=f"Denied: {reason}", is_error=True))
            return _fast.ActResult(False, reason or "denied", stop=True)
        rect = info.get("control")
        if rect and tool == "mouse_click":
            await self._glide(rect, str(args.get("target_description") or ""))
        try:
            result = await agent._execute_with_progress(tool, final_args, language)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            result = {"ok": False, "status": "error", "error": str(exc)[:300]}
        failed = _is_error(result)
        await agent._publish(ToolResultEvent(call_id=call_id, tool_name=tool, result=result, is_error=failed))
        cancelled = isinstance(result, dict) and result.get("status") == "cancelled"
        note = (str(result.get("error") or result.get("status") or "") if isinstance(result, dict)
                else str(result))[:300] if failed else ""
        return _fast.ActResult(not failed, note, stop=cancelled)

    async def _glide(self, rect: Dict[str, float], label: str) -> None:
        """The on-screen cursor glides to the control (cosmetic; the click doesn't wait for it)."""
        backend = getattr(getattr(self.agent, "guide", None), "backend", None)
        pointer_for = getattr(backend, "pointer_for", None)
        if pointer_for is None:
            return
        try:
            payload = pointer_for({"rect": rect, "label": label, "point": {
                "x": rect["x"] + rect["width"] / 2, "y": rect["y"] + rect["height"] / 2}}, 1.2)
            if payload:
                await self.agent._publish(PointerEvent.from_payload({**payload, "click": True}))
        except Exception:
            pass

    # --- act while talking ------------------------------------------------------------------------

    async def _early_act(self, tool: str, args: Dict[str, Any]) -> bool:
        """Outside a run: Act mode, gated, cancellable by stop-all (it is listed as a running task)."""
        me = asyncio.current_task()
        running = getattr(self.agent, "_running_tasks", None)
        if me is not None and running is not None:
            running.add(me)
        try:
            with _modes.run_mode(_modes.ACT):
                result = await self._act(tool, args, {}, "en")
            return result.ok
        finally:
            if me is not None and running is not None:
                running.discard(me)

    async def _frontmost(self) -> str:
        try:
            from brobuddy_core.tools import pointer
            return await asyncio.wait_for(asyncio.to_thread(
                lambda: pointer._app_name(pointer._target_pid(pointer._brobuddy_pids()) or 0)), 2)
        except Exception:
            return ""

    def can_start_early(self, conversation_id: str = "") -> bool:
        config = self.agent.config
        busy = bool(self.agent.running_tasks())
        return (not busy and _modes.STORE.get(conversation_id) == _modes.ACT
                and getattr(config, "computer_use_enabled", True) and not getattr(config, "safe_mode", False))
