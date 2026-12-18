"""Glue between BroBuddyAgent and the guide features: tools, walkthrough engine, model calls, decider."""
from __future__ import annotations

import asyncio
import time
from typing import Any, Dict, Optional

from brobuddy_core.guide import modes
from brobuddy_core.router import NORMAL, RoutedTurn
from brobuddy_core.guide.controls import MacControls
from brobuddy_core.guide.decision import Decider, default_decider
from brobuddy_core.guide.recipes import RecipeStore
from brobuddy_core.guide.walkthrough import WalkthroughEngine, model_picker

GUIDE_PROMPT = (
    "\nGUIDE MODE is on: you only look, point, draw and explain. You cannot click, type, press keys, run commands, "
    "change files or open apps; those tools are refused. For a how-do-I task with several steps, call guide_me "
    "with the user's goal; it shows one step at a time on screen and the user does each step. "
)
CLICK_NO_CHANGE = "Your click didn't change anything on screen. Look again (take_screenshot) before trying another action."
CLICK_TOOLS = ("click_element", "click_point", "mouse_click")
NO_CHANGE_WAIT = 1.2  # seconds a click has to visibly change the screen


class GuideRuntime:
    def __init__(self, agent: Any, store: Optional[RecipeStore] = None) -> None:
        self.agent = agent
        self.store = store or RecipeStore()
        self._engine: Optional[WalkthroughEngine] = None
        self._decider: Optional[Decider] = None
        self.backend: Any = MacControls()
        self._register(agent.tools)

    # --- engine -------------------------------------------------------------------------------

    @property
    def decider(self) -> Decider:
        if self._decider is None:
            self._decider = default_decider(self._ask_text)
        return self._decider

    @property
    def engine(self) -> WalkthroughEngine:
        if self._engine is None:
            self._engine = WalkthroughEngine(self.agent.event_bus, self.backend, model_picker(self.generate),
                                             watcher=getattr(self.agent, "screen_watcher", None),
                                             decider=self.decider, store=self.store)
        return self._engine

    def _check_allowed(self) -> None:
        config = self.agent.config
        if getattr(config, "safe_mode", False):
            raise PermissionError("Safe Mode blocks looking at your screen. Turn it off in Settings to use guides.")
        if not getattr(config, "computer_use_enabled", True):
            raise PermissionError("Computer access is off in Settings, so I can't look at your screen to guide you.")

    async def start(self, goal: str, language: str = "en") -> str:
        self._check_allowed()
        return await self.engine.start(goal, language)

    async def run_saved(self, recipe_id: str, language: str = "en") -> str:
        self._check_allowed()
        return await self.engine.run_saved(recipe_id, language)

    async def stop_all(self) -> None:
        if self._engine is not None:
            await self._engine.stop(reason="stopped")
        watcher = getattr(self.agent, "screen_watcher", None)
        if watcher is not None:
            await watcher.stop_all()

    # --- model calls (no tools, no history) ----------------------------------------------------

    async def generate(self, system: str, text: str, image: Optional[str], mime: str = "image/jpeg",
                       kind: str = "walkthrough") -> str:
        async def invoke(client: Any) -> Dict[str, Any]:
            if getattr(client, "protocol", "openai") == "anthropic":
                content = [{"type": "text", "text": text}] + ([{"type": "image", "source": {
                    "type": "base64", "media_type": mime, "data": image}}] if image else [])
            else:
                content = [{"type": "text", "text": text}] + ([{"type": "image_url", "image_url": {
                    "url": f"data:{mime};base64,{image}"}}] if image else [])
            messages = [{"role": "user", "content": content}]
            data = await client.generate(messages=messages, system=system, tools=None)
            from brobuddy_core.usage import record_call
            record_call(client, messages, system, None, data, kind=kind)
            return data

        # Same AI the user picked in Settings (router tiers), not the legacy bridge endpoint.
        router = getattr(self.agent, "model_router", None)
        if router is not None and getattr(router, "enabled", False):
            async def quiet(_event: Any) -> None:
                return None
            turn = RoutedTurn(router, NORMAL, "guide", time.monotonic())
            data = await asyncio.wait_for(turn.generate(invoke, self.agent._configured_provider, quiet), 90)
        else:
            client = await asyncio.to_thread(self.agent._configured_provider)
            data = await asyncio.wait_for(invoke(client), 60)
        return reply_text(data)

    async def _ask_text(self, prompt: str) -> str:
        return await self.generate("Answer with JSON only.", prompt, None, kind="decision")

    # --- the agent loop's click check ----------------------------------------------------------

    async def before_click(self, run_id: str) -> Optional[int]:
        watcher = getattr(self.agent, "screen_watcher", None)
        if watcher is None:
            return None
        await watcher.acquire(f"run:{run_id}")
        return watcher.mark()

    async def click_changed(self, mark: Optional[int]) -> bool:
        watcher = getattr(self.agent, "screen_watcher", None)
        if watcher is None or mark is None:
            return True
        return await watcher.wait_change(mark, NO_CHANGE_WAIT) is not None

    async def end_run(self, run_id: str) -> None:
        watcher = getattr(self.agent, "screen_watcher", None)
        if watcher is not None:
            await watcher.release(f"run:{run_id}")

    # --- tools --------------------------------------------------------------------------------

    def _register(self, registry: Any) -> None:
        async def guide_me(goal: str = "", **_unknown):
            try:
                walk_id = await self.start(str(goal), getattr(self.agent.speech, "language", "en"))
            except (PermissionError, ValueError) as exc:
                return {"status": "error", "error": str(exc)}
            return {"status": "started", "walk_id": walk_id,
                    "message": "The walkthrough is on screen; the user does each step. Tell them briefly to follow the pointer."}

        registry.register("guide_me", "Start an on-screen walkthrough for a how-do-I task: BroBuddy points at one control "
                          "at a time and the user does each step (BroBuddy never clicks). Use for multi-step how-to questions.", {
            "type": "object", "properties": {"goal": {"type": "string", "maxLength": 300}}, "required": ["goal"]})(guide_me)

        async def list_walkthroughs(**_unknown):
            return {"status": "ok", "walkthroughs": await asyncio.to_thread(self.store.list)}

        registry.register("list_walkthroughs", "List the user's saved walkthroughs (kept step-by-step guides).",
                          {"type": "object", "properties": {}})(list_walkthroughs)

        async def delete_walkthrough(id: str = "", **_unknown):
            try:
                await asyncio.to_thread(self.store.delete, str(id))
            except FileNotFoundError:
                return {"status": "error", "error": "No saved walkthrough with that id."}
            return {"status": "deleted", "id": str(id)}

        registry.register("delete_walkthrough", "Delete one saved walkthrough by id (from list_walkthroughs).", {
            "type": "object", "properties": {"id": {"type": "string", "maxLength": 80}}, "required": ["id"]})(delete_walkthrough)


def reply_text(data: Dict[str, Any]) -> str:
    """Plain text of an OpenAI- or Anthropic-shaped reply."""
    if isinstance(data.get("content"), list):
        return "".join(b.get("text", "") for b in data["content"] if isinstance(b, dict) and b.get("type") == "text")
    choices = data.get("choices") or []
    content = (choices[0].get("message") or {}).get("content") if choices else ""
    if isinstance(content, list):
        return "".join(b.get("text", "") for b in content if isinstance(b, dict))
    return content or ""


def tool_allowed_in_schema(name: str) -> bool:
    """Guide mode hides acting tools from the model too (the gatekeeper still enforces it)."""
    return modes.allowed(modes.current_mode(), name) or modes.current_mode() == modes.PREVIEW
