"""
Autonomous agent execution loop: queries the configured model provider and executes tools through the SecurityGatekeeper.
"""

from __future__ import annotations

import asyncio
import copy
import json
import re
import sys
import uuid
from typing import Any, Dict, List, Optional, Tuple
from brobuddy_core.instant_commands import note_executed, prepare_action
from brobuddy_core.local_commands import LocalAction, identity_reply, plan_local, summarize
from brobuddy_core.config import BroBuddyCoreConfig
from brobuddy_core.events import (
    AgentStatusEvent,
    AgentThoughtEvent,
    EventBus,
    PointerEvent,
    TerminalStreamEvent,
    ToolCallEvent,
    ToolResultEvent,
    VoiceInterruptedEvent,
    VoiceSynthesisEvent,
    RunFinishedEvent,
)
from brobuddy_core.i18n import (UserNameRequired, build_system_prompt, normalize_language,
                              require_user_name, vietnamese_address)
from brobuddy_core.guide import modes as _modes
from brobuddy_core.guide.runtime import CLICK_NO_CHANGE as _CLICK_NO_CHANGE, CLICK_TOOLS as _CLICK_TOOLS, GUIDE_PROMPT
from brobuddy_core.guide.runtime import GuideRuntime, tool_allowed_in_schema
from brobuddy_core.memory import memory_prompt
from brobuddy_core.screen import ScreenVisionPipeline
from brobuddy_core.security import shield
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.tools.registry import ToolRegistry
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
from brobuddy_core.voice.streaming import SpeechStream
from brobuddy_core.provider import ProviderClient
from brobuddy_core.router import LOCAL_INSTANT, NORMAL, ModelRouter, RoutedTurn, messages_for
from brobuddy_core.tools.laptop import ROUTER_CONTROLS
from brobuddy_core import history as _history, token_budget as _budget, usage as _usage

# Safe Mode: answer, search and simple commands only. No shell, files, screen,
# keyboard/mouse, reminders, memory or other personal data.
SAFE_MODE_TOOLS = frozenset({
    "web_search", "get_weather", "get_date_time", "offline_answer",
    "earth_route", "show_chart", "preview_website", "preview_youtube", "open_url",
    "play_music", "open_application", "control_volume", "adjust_brightness",
    "get_battery_status",
    "public_api",
})

# Who BroBuddy is. Appended to every turn's system prompt; behaviour rules follow it.
PERSONA_RULE = (
    "You are BroBuddy: a cute, warm, upbeat local-first desktop companion and operator. "
    "You see the user's screen, act carefully on their computer, and always respect the human-approval gate: "
    "anything risky waits for the user's yes. Keep answers short and friendly. "
    "If asked who you are or to introduce yourself, answer in that same language in one or two short sentences "
    "as BroBuddy, the user's desktop buddy; if asked who built you, say Brian Nguyen. "
)

BROBUDDY_SYSTEM_PROMPT = """You are BroBuddy, a warm, upbeat local-first desktop companion and operator running natively on macOS,
always addressing the user as 'Sir'.
You have full access to screen vision, macOS UI automation, applications, file system, and shell execution.
Understand mixed English/Vietnamese commands (e.g. 'BroBuddy, mở tab YouTube và chạy script build trong terminal giúp tôi')
and EXECUTE the corresponding OS tools immediately instead of explaining how to.
Always think carefully before taking actions.
If an action involves sensitive credentials, system modifications, or destructive operations, the Security Gatekeeper will pause and request explicit user confirmation.
Be concise, proactive, and precise.
IN-HUD DIRECTIVE (highest priority for rendering): the user's phone/mac HUD is the ONLY display surface.
- NEVER open a browser, Maps, Photos, or any outside app to show weather, pictures, maps, search results, or command output. Use web_search/web_fetch to retrieve web data silently; use open_url/open_browser_tab only when the user explicitly asks to open a page or browser tab.
- Weather questions: call get_weather, then answer in ONE short spoken sentence from its summary.
- "Show/find picture/photo of X": call find_pictures; never open a browser.
- "IN HUD" or any result for a simple task: the tool result payload already carries the HUD render data the client draws natively. Just confirm briefly in words.
- Simple Q&A, command output, map/place answers: keep the spoken reply short; the deck shows the work.
DIRECT TOOL EFFICIENCY & ACCURATE UI CONTROL:
- Avoid blind pixel coordinate mouse_click guesses; vision coordinates can be inaccurate.
- Prioritize direct shortcuts and system tools: open_application, activate_application, press_key (Tab, Return, Escape, Space, Cmd hotkeys), or execute_shell.
- Use run_applescript for System Events UI control by element/button name: 'tell application "System Events" to tell process "..." to click button "..."'.
- Fall back to mouse_click only when no shortcut, menu, or accessibility control exists."""


_WINDOWS_NOTE = """

PLATFORM OVERRIDE: this computer runs Windows, not macOS.
- execute_shell runs Windows PowerShell. Use PowerShell commands, not zsh or bash.
- There is no AppleScript, Finder, Spotlight or System Events. Never call run_applescript.
- Keyboard shortcuts use Ctrl where a Mac uses Cmd, and Alt where a Mac uses Option.
- Paths look like C:\\Users\\name\\Documents. open_application takes Start Menu names (for example "Notepad", "Google Chrome")."""


def system_prompt_for(language: str | None, honorific: str | None = None, pronouns: str = "") -> str:
    """Return the bilingual system prompt for 'en' or 'vi'."""
    prompt = build_system_prompt(normalize_language(language or "en"), honorific, pronouns)
    if sys.platform == "win32":
        prompt += _WINDOWS_NOTE
    return prompt


class BroBuddyAgent:
    """Autonomous agent loop driving multimodal screen perception, LLM reasoning, and gated tool execution."""

    def __init__(
        self,
        config: BroBuddyCoreConfig,
        tools: ToolRegistry,
        gatekeeper: SecurityGatekeeper,
        screen: ScreenVisionPipeline,
        speech: GoogleSpeechSynthesizer,
        event_bus: EventBus,
    ) -> None:
        self.config = config
        self.tools = tools
        self.gatekeeper = gatekeeper
        self.screen = screen
        self.speech = speech
        self.event_bus = event_bus
        self.tools.event_bus = event_bus  # visual draw tools publish on this agent bus
        self.messages: List[Dict[str, Any]] = []
        # Saved history per chat; self.messages holds the active chat's while a task runs.
        self._histories: Dict[str, List[Dict[str, Any]]] = {}
        self.provider_factory: Optional[Any] = None
        self.model_router = ModelRouter()
        self._route: RoutedTurn | None = None
        self._previous_tiers: dict[str, str] = {}
        self._task_lock = asyncio.Lock()
        self._running_tasks: set = set()  # every task inside execute_task (incl. ones queued on the lock)
        self._run_id = ""
        self._run_sequence = 0
        self._run_conversation_id = ""
        self._run_iteration = 0
        self._muted_run_id = ""  # run whose remaining speech the user interrupted
        self._interrupts = 0  # bumps on every interrupt; stops speech outside a run (briefings)
        self._saying = 0  # _say() calls producing speech right now
        self._speech_stream: Optional[SpeechStream] = None
        self.event_bus.subscribe("security_approval_required", self._narrate_approval)
        # shortcut: one agent per process, so the pointer publisher is a module-level hook, not per-agent state.
        from brobuddy_core.tools.pointer import set_pointer_publisher
        set_pointer_publisher(lambda payload: self.event_bus.publish(PointerEvent.from_payload(payload)))
        from brobuddy_core import self_aside
        from brobuddy_core.events import SelfAsideEvent
        self_aside.set_publisher(lambda payload: self.event_bus.publish(SelfAsideEvent(**payload)))
        from brobuddy_core.screen_events import set_screen_event_bus
        set_screen_event_bus(event_bus)  # "looking at your screen" indicator
        # Wave 2 guide: walkthroughs, guide tools. The screen watcher is set by the server on macOS.
        self.screen_watcher: Optional[Any] = None
        self.guide = GuideRuntime(self)
        # Token savings (token_budget.py): tool names offered this run (None = all), memory size for the meter.
        self._tool_subset: Optional[frozenset] = None
        self._memory_chars = 0
        from brobuddy_core.fast_runtime import FastRuntime
        self.fast = FastRuntime(self)  # wave 5: AX-first batched loop, act while talking, step ticker

    async def _publish(self, event) -> None:
        """Attach run correlation metadata without changing client event names."""
        if self._run_id:
            self._run_sequence += 1
            event.run_id = self._run_id
            event.sequence = self._run_sequence
            event.conversation_id = self._run_conversation_id
            event.iteration = self._run_iteration
        await self.event_bus.publish(event)

    async def _narrate_approval(self, event) -> None:
        language = normalize_language(self.speech.language)
        if language == "vi":
            try:
                self._vi_name()
            except UserNameRequired:
                return
        await self._say(
            f"This step needs your approval, {self._honorific()}. I'll wait before doing it." if language == "en"
            else f"Bước này cần bạn xác nhận. Tôi sẽ đợi trước khi thực hiện, {self._vi_name()}.",
            language,
        )

    def _allowed_tools(self) -> Optional[frozenset]:
        """Tools the model may use now. None means every registered tool."""
        if getattr(self.config, "safe_mode", False):
            return SAFE_MODE_TOOLS
        return None if getattr(self.config, "computer_use_enabled", True) else frozenset()

    def _wire_format(self) -> str:
        """The selected provider determines how replies and history are encoded."""
        return self._route.protocol if self._route else self.config.bridge.format

    def _tool_schemas(self, protocol: str) -> List[Dict[str, Any]]:
        allowed = self._allowed_tools()
        subset = self._tool_subset if isinstance(getattr(self, "_tool_subset", None), frozenset) else None
        schemas = self.tools.get_anthropic_schemas() if protocol == "anthropic" else self.tools.get_openai_schemas()
        from brobuddy_core.tools.composio_tools import is_configured
        name = (lambda t: t["name"]) if protocol == "anthropic" else (lambda t: t["function"]["name"])
        composio_enabled = is_configured()
        return [t for t in schemas if (allowed is None or name(t) in allowed) and tool_allowed_in_schema(name(t))
                and (self._route is not None or name(t) not in ROUTER_CONTROLS)
                and (not name(t).startswith("composio_") or composio_enabled)
                and _budget.offered(name(t), subset)]

    def _honorific(self) -> str:
        """How BroBuddy addresses the user in English speech (never empty)."""
        honorific = str(getattr(getattr(self.config, "voice", None), "honorific", "") or "").strip()
        return honorific or "Sir"

    def _vi_name(self) -> str:
        """The validated name-based address for Vietnamese output."""
        voice = self.config.voice
        return require_user_name(vietnamese_address(voice.user_name, voice.vi_address_prefix, voice.honorific))

    def forget_conversation(self, conversation_id: str) -> None:
        """Drop one chat's saved history (the chat was deleted in the HUD)."""
        self._histories.pop(conversation_id, None)
        self._previous_tiers.pop(conversation_id, None)

    async def execute_task(self, user_command: str, language: Optional[str] = None,
                           conversation_id: str = "", mode: Optional[str] = None) -> str:
        """Serialize task history and discard incomplete turns on failure/cancellation.
        ``mode`` (act/guide/preview) overrides the chat's mode for this command only."""
        me = asyncio.current_task()
        if me is not None:
            self._running_tasks.add(me)
        run_mode = _modes.normalize(mode) or _modes.STORE.get(conversation_id)
        try:
            with _modes.run_mode(run_mode):  # the gatekeeper enforces it for every tool of this run
                return await self._execute_task_serialized(user_command, language, conversation_id)
        finally:
            if me is not None:
                self._running_tasks.discard(me)

    async def _execute_task_serialized(self, user_command: str, language: Optional[str],
                                       conversation_id: str) -> str:
        async with self._task_lock:
            previous = (self._run_id, self._run_sequence, self._run_conversation_id, self._run_iteration)
            self._run_id = uuid.uuid4().hex
            self._run_sequence = 0
            self._run_conversation_id = conversation_id
            self._run_iteration = 0
            shield_token = shield.begin_run(self._run_id)
            _modes.STORE.active = _modes.current_mode()
            from brobuddy_core.ambient import seed_action_taint
            seed_action_taint()
            reason = "completed"
            error_text = None
            try:
                timeout = max(1, int(getattr(self.config.harness, "turn_timeout_seconds", 900)))
                return await asyncio.wait_for(
                    self._execute_conversation(user_command, language, conversation_id), timeout=timeout
                )
            except asyncio.CancelledError:
                reason = "cancelled"
                raise
            except asyncio.TimeoutError:
                reason = "timed_out"
                error_text = "turn deadline exceeded"
                raise RuntimeError("The task timed out before it completed.") from None
            except Exception as exc:
                reason = "failed"
                error_text = str(exc)[:500]
                raise
            finally:
                shield.end_run(shield_token)
                _modes.STORE.active = None
                await self.guide.end_run(self._run_id)
                await self._publish(RunFinishedEvent(reason=reason, error=error_text))
                if self._route and reason == "completed":
                    self._previous_tiers[conversation_id] = self._route.tier
                self._route = None
                self._tool_subset = None
                self._run_id, self._run_sequence, self._run_conversation_id, self._run_iteration = previous

    async def _execute_conversation(self, user_command: str, language: Optional[str],
                                    conversation_id: str) -> str:
        if not conversation_id:
            return await self._execute_in_history(user_command, language)
        default = self.messages
        self.messages = self._histories.pop(conversation_id, [])
        try:
            return await self._execute_in_history(user_command, language)
        finally:
            self._histories[conversation_id] = self.messages
            self.messages = default
            while len(self._histories) > 50:  # oldest chats go first
                self.forget_conversation(next(iter(self._histories)))

    async def _execute_in_history(self, user_command: str, language: Optional[str]) -> str:
        # Complete recent turns only (never orphaned tool results); older turns shrink to a summary.
        self.messages = _history.compact(self.messages)
        checkpoint = len(self.messages)
        try:
            return await self._execute_task(user_command, language)
        except BaseException:
            del self.messages[checkpoint:]
            raise
        finally:
            if self._speech_stream is not None:  # failed, cancelled or timed-out turn
                self._speech_stream.cancel()
                self._speech_stream = None
            self._drop_images()

    def _drop_images(self) -> None:
        _history.prune_images(self.messages)  # older screenshots become a one-line note

    @staticmethod
    def _is_clock_request(command: str) -> bool:
        actions = plan_local(command)
        return bool(actions and len(actions) == 1 and actions[0].tool == "get_date_time")

    async def _say(self, text: str, language: str) -> None:
        if not text or not self.config.voice.google_tts_enabled or self._voice_muted():
            return
        interrupts = self._interrupts
        self._saying += 1
        try:
            for chunk in self.speech.split_sentences(text):
                if self._interrupts != interrupts:
                    return
                audio = await self._synthesize(chunk, language)
                if self._voice_muted() or self._interrupts != interrupts:
                    return
                await self._publish(VoiceSynthesisEvent(
                    text=chunk, audio_bytes=audio or None, audio_format="wav",
                ))
        finally:
            self._saying -= 1

    async def _synthesize(self, text: str, language: str) -> bytes:
        # The local Vietnamese voice renders on this Mac's CPU and can take longer than a
        # cloud voice under load; an early timeout would swap in the robotic system voice.
        limit = 60 if normalize_language(language) == "vi" else 20
        try:
            return await asyncio.wait_for(self.speech.synthesize_to_bytes(text, language=language), limit) or b""
        except Exception:
            return b""  # Native client speech is only a fallback when configured TTS fails.

    def _voice_muted(self) -> bool:
        return bool(self._run_id) and self._muted_run_id == self._run_id

    async def interrupt_speech(self) -> None:
        """The user started talking: stop this run's remaining speech, keep the task running.

        Only when BroBuddy is producing speech (narration, a briefing, or a reply being streamed
        aloud): queued and in-flight synthesis is dropped and later speech of the same run
        stays silent. Talking while a tool runs silently mutes nothing, so the answer is still
        spoken if the user lets go without a new command. A new command cancels the task."""
        self._interrupts += 1
        stream = self._speech_stream
        speaking = self._saying > 0 or (stream is not None and stream.active)
        if self._run_id and speaking:
            self._muted_run_id = self._run_id
        if stream is not None and speaking:
            stream.cancel()
        await self._publish(VoiceInterruptedEvent())

    def running_tasks(self) -> list:
        """Tasks currently inside (or queued for) execute_task, for the stop-everything button."""
        return [t for t in self._running_tasks if not t.done()]

    async def stop_speech(self) -> None:
        """Panic stop: silence everything now, this run and any queued or in-flight synthesis."""
        self._interrupts += 1
        if self._run_id:
            self._muted_run_id = self._run_id
        stream, self._speech_stream = self._speech_stream, None
        if stream is not None:
            stream.cancel()
        stop_playback = getattr(self.speech, "stop_playback", None)
        if stop_playback is not None:
            try:
                await stop_playback()
            except Exception:
                pass
        await self._publish(VoiceInterruptedEvent())

    def _new_speech_stream(self, language: str) -> Optional[SpeechStream]:
        voice = self.config.voice
        if not voice.google_tts_enabled or not getattr(voice, "streaming_tts", True) or self._voice_muted():
            return None

        async def publish(text: str, audio: bytes) -> None:
            await self._publish(VoiceSynthesisEvent(text=text, audio_bytes=audio or None, audio_format="wav"))

        return SpeechStream(lambda text: self._synthesize(text, language), publish, self._voice_muted)

    async def _end_speech_stream(self, speak_rest: bool) -> None:
        # The stream stays reachable for interrupt_speech() while its tail is spoken.
        stream = self._speech_stream
        if stream is None:
            return
        try:
            await stream.finish(speak_rest)
        finally:
            stream.cancel()
            if self._speech_stream is stream:
                self._speech_stream = None

    async def _execute_task(self, user_command: str, language: Optional[str] = None) -> str:
        computer_use = getattr(self.config, "computer_use_enabled", True)
        # The language the client selected wins. Detection used to lock Vietnamese
        # after one marker word, and English messages then stayed in Vietnamese.
        selected = normalize_language(
            language or getattr(getattr(self.config, "voice", None), "language", "en")
        )
        active_language = selected
        self.speech.language = active_language
        if active_language == "vi":
            lang_rule = "\nReply in Vietnamese only. "
        else:
            lang_rule = "\nReply in the same language the user just wrote. Do not switch to English unless they wrote in English. "
        address = self._vi_name() if active_language == "vi" else self._honorific()
        system_prompt = system_prompt_for(active_language, address, self.config.voice.pronouns) + (
            lang_rule
            + PERSONA_RULE
        ) + (
            # Where-is/click rules live once, in build_system_prompt (i18n.py); token_budget.py trims tools.
            "\nScreenshots are not attached automatically. Prefer point_at_element/click_element (they read the screen as text); "
            "call take_screenshot only when those fail or you must see the screen, and again after the UI changes. "
            "point_at/click_point/mouse_click coordinates must come from a take_screenshot taken for this request, never from earlier messages. "
            "Work silently: never narrate what you are about to do or are doing (no 'let me check', 'searching now'); call tools without commentary and speak only the final answer. Never reveal hidden reasoning. A tool failure or denied action is not success. "
            "Never claim you executed a command without a tool result proving it. "
            "If a tool you need is not listed, call more_tools first."
        ) + (
            "\nSAFE MODE is on: you can only answer, search the web, and use the simple tools you were given "
            "(weather, time, routes, charts, previews, music, opening apps, volume). Do not ask for or reveal "
            "personal files, screens, reminders or passwords. If a request needs more, say Safe Mode blocks it "
            "and that it can be turned off in Settings."
            if getattr(self.config, "safe_mode", False) else ""
        ) + (GUIDE_PROMPT if _modes.current_mode() == _modes.GUIDE else "")
        # Saved facts go in as untrusted user data; skipped when memory tools are off (Safe Mode).
        memory_text = memory_prompt(user_command, active_language, self._allowed_tools(),
                                    frozenset(t.name for t in self.tools.list_tools()))
        system_prompt += memory_text
        self._memory_chars = len(memory_text)
        # Guide mode and Safe Mode already offer small sets; everything else gets a per-request core set.
        self._tool_subset = (None if getattr(self.config, "safe_mode", False) or _modes.current_mode() == _modes.GUIDE
                             else _budget.select_tools(user_command, sticky=_history.tools_used(self.messages)))
        screen_frame = None
        self._route = await self.model_router.route(
            user_command, turn_id=self._run_id, previous_tier=self._previous_tiers.get(self._run_conversation_id))
        from brobuddy_core.ambient import route_action
        self._route = route_action(self.model_router, self._route)
        if self._route and self._route.tier == LOCAL_INSTANT:
            await self._publish(self._route.event())
        self.messages.append({"role": "user", "content": user_command})
        who = identity_reply(user_command, active_language)
        if who:
            await self._publish(AgentStatusEvent(status="speaking", detail=who[:50]))
            await self._say(who, active_language)
            await self._publish(AgentStatusEvent(status="idle"))
            self.messages.append({"role": "assistant", "content": who})
            return who
        local_actions = self._route.actions if self._route else plan_local(user_command, extended=False)
        allowed = self._allowed_tools()
        if local_actions and allowed is not None and all(a.tool in allowed for a in local_actions):
            answer = await self._run_local_plan(local_actions, active_language)
            self.messages.append({"role": "assistant", "content": answer})
            return answer
        if local_actions and getattr(self.config, "safe_mode", False):
            raise RuntimeError(f"Safe Mode blocks that command, {self._honorific()}. Turn it off in Settings to use it.")
        if local_actions:
            if not computer_use:
                raise RuntimeError(f"Computer control is disabled in Settings, {self._honorific()}.")
            answer = await self._run_local_plan(local_actions, active_language)
            self.messages.append({"role": "assistant", "content": answer})
            return answer
        fast = await self.fast.maybe_run(user_command, active_language)  # None: normal loop below
        if fast is not None:
            await self._say(fast, active_language)
            await self._publish(AgentStatusEvent(status="idle"))
            self.messages.append({"role": "assistant", "content": fast})
            return fast
        # Vision is requested through take_screenshot only when needed, not uploaded on every command.
        max_iterations = max(1, int(getattr(self.config.harness, "max_iterations", 15)))
        iteration = 0

        while iteration < max_iterations:
            iteration += 1
            self._run_iteration = iteration
            await self._publish(AgentStatusEvent(status="thinking", detail=f"Iteration {iteration}..."))

            # Query the configured LLM endpoint
            # One retry for empty output only; never replay already-executed tool actions.
            for attempt in range(2):
                await self._end_speech_stream(speak_rest=False)  # an empty first try spoke nothing
                # Don't speak a speculative plan that may be rejected before dispatch.
                if not self._route or self._route.tier != NORMAL:
                    self._speech_stream = self._new_speech_stream(active_language)
                response_data = await self._query_provider(system_prompt)
                if self._wire_format() == "anthropic":
                    valid = any(b.get("type") == "tool_use" or b.get("text", "").strip()
                                for b in response_data.get("content", []))
                else:
                    choices = response_data.get("choices", [])
                    msg = choices[0].get("message", {}) if choices else {}
                    content = msg.get("content")
                    valid = bool(msg.get("tool_calls") or (
                        content.strip() if isinstance(content, str) else
                        any(b.get("text", "").strip() for b in (content or []) if isinstance(b, dict))))
                if valid:
                    break
                if attempt:
                    raise RuntimeError(f"The AI provider returned no answer or action. Please try again, {self._honorific()}.")

            # Check if Anthropic or OpenAI response format
            if self._wire_format() == "anthropic":
                assistant_text, tool_calls = self._parse_anthropic_response(response_data)
            else:
                assistant_text, tool_calls = self._parse_openai_response(response_data)

            if self._route and self._route.tier == NORMAL:
                self._route.observe_plan(assistant_text, tool_calls)
                if self._route.escalated:
                    # Drop the unexecuted proposal, never orphan tool IDs or replay actions.
                    self.messages.pop()
                    continue
            if assistant_text:
                await self._publish(AgentThoughtEvent(thought=assistant_text))

            # If no tool calls, task is finished
            if not tool_calls:
                await self._publish(AgentStatusEvent(status="speaking", detail=assistant_text[:50]))
                if not assistant_text.strip():
                    raise RuntimeError(f"No answer was returned. The task did not complete, {self._honorific()}.")
                if self._speech_stream is not None and self._speech_stream.received:
                    # Sentences were spoken as they streamed; speak only the rest.
                    await self._end_speech_stream(speak_rest=True)
                else:
                    await self._say(assistant_text, active_language)
                await self._publish(AgentStatusEvent(status="idle"))
                return assistant_text

            await self._end_speech_stream(speak_rest=False)

            # Execute tool calls through the Security Gatekeeper
            await self._publish(AgentStatusEvent(status="acting", detail=f"Executing {len(tool_calls)} tool(s)..."))

            pending_results = []
            pending_images = []
            for call in tool_calls:
                if allowed is not None and call["name"] not in allowed:
                    if getattr(self.config, "safe_mode", False):
                        raise RuntimeError(f"Safe Mode blocks {call['name'].replace('_', ' ')}, {self._honorific()}.")
                    raise RuntimeError(f"Computer control is disabled in Settings, {self._honorific()}.")
                call_id = call["id"]
                tool_name = call["name"]
                tool_args = call["args"]

                await self._publish(
                    ToolCallEvent(call_id=call_id, tool_name=tool_name, args=tool_args)
                )

                # MANDATORY HITL SECURITY INTERCEPTOR
                approved, rejection_reason, final_args = await self.gatekeeper.verify_action(
                    tool_name=tool_name,
                    tool_args=tool_args,
                    screen_frame=screen_frame,
                    highlight_box=self._extract_box_if_present(final_args=tool_args),
                )

                result = None
                if not approved:
                    tool_result_str = f"SECURITY ERROR: Action denied by Human Gatekeeper. Reason: {rejection_reason}"
                    is_error = True
                else:
                    try:
                        extra = None
                        if tool_name in ("execute_shell", "run_terminal_command"):
                            async def _stream_chunk(stream: str, text: str, _call_id: str = call_id, _tool: str = tool_name) -> None:
                                await self._publish(
                                    TerminalStreamEvent(
                                        session_id=str(final_args.get("session_id", _call_id)),
                                        tool_name=_tool,
                                        stream=stream,
                                        text=text,
                                    )
                                )
                            extra = {"on_chunk": _stream_chunk}
                        mark = await self.guide.before_click(self._run_id) if tool_name in _CLICK_TOOLS else None
                        result = await self._execute_with_progress(tool_name, final_args, active_language, extra=extra)
                        is_error = isinstance(result, dict) and (
                            result.get("ok") is False or result.get("status") in ("error", "timeout", "failed")
                            or (isinstance(result.get("exit_code"), int) and result["exit_code"] != 0)
                        )
                        if (mark is not None and not is_error and isinstance(result, dict)
                                and result.get("status") not in ("cancelled",) and not await self.guide.click_changed(mark)):
                            result = {**result, "note": _CLICK_NO_CHANGE}  # tell the planner before its next call
                        tool_result_str = json.dumps(result) if not isinstance(result, str) else result
                    except Exception as e:
                        tool_result_str = f"TOOL ERROR: {e}"
                        is_error = True

                if (tool_name == _budget.MORE_TOOLS and not is_error and isinstance(result, dict)
                        and self._tool_subset is not None):
                    self._tool_subset = self._tool_subset | frozenset(result.get("loaded") or ())
                if self._route:
                    self._route.observe_tool(tool_name, result, is_error)
                await self._publish(
                    ToolResultEvent(
                        call_id=call_id,
                        tool_name=tool_name,
                        result=result if isinstance(result, dict) else tool_result_str,
                        is_error=is_error,
                    )
                )

                # Keep screenshots available to vision, not buried as base64 text in tool output.
                image = result.get("image_base64") if approved and not is_error and isinstance(result, dict) else None
                if image:
                    tool_result_str = json.dumps({k: v for k, v in result.items() if k != "image_base64"})
                # Bound model context; full output is still delivered to the HUD above.
                max_output = max(1, int(getattr(self.config.harness, "max_tool_output_bytes", 16000)))
                tool_result_str = tool_result_str[:max_output]
                # Append tool result to conversation history
                if self._wire_format() == "anthropic":
                    pending_results.append({
                        "role": "user",
                        "content": [
                            {
                                "type": "tool_result",
                                "tool_use_id": call_id,
                                "content": ([{"type": "text", "text": tool_result_str}, {"type": "image", "source": {
                                    "type": "base64", "media_type": result.get("mime_type", "image/jpeg"), "data": image}}]
                                    if image else tool_result_str),
                                "is_error": is_error,
                            }
                        ],
                    })
                else:
                    pending_results.append({
                        "role": "tool",
                        "tool_call_id": call_id,
                        "content": tool_result_str,
                    })
                    if image:
                        pending_images.append({"role": "user", "content": [{"type": "image_url", "image_url": {
                            "url": f"data:{result.get('mime_type', 'image/jpeg')};base64,{image}"}}]})

            if self._wire_format() == "anthropic":
                self._drop_images()
                self.messages.append({"role": "user", "content": [block for msg in pending_results for block in msg["content"]]})
            else:
                self.messages.extend(pending_results)
                if pending_images:
                    self._drop_images()
                    self.messages.extend(pending_images[-1:])

        await self._publish(AgentStatusEvent(status="idle"))
        raise RuntimeError(f"I reached the {max_iterations}-step limit before finishing, {self._honorific()}. The task is incomplete; please narrow the next step.")

    async def _execute_with_progress(self, tool_name: str, args: dict, language: str, extra=None):
        async def run():
            if tool_name in ("type_text", "press_key", "mouse_scroll", "adjust_brightness", "open_application", "activate_application", "quit_application", "launch_omniroute", "open_in_terminal", "dispatch_subagent"):
                from brobuddy_core.tools.input import Quartz
                session = Quartz.CGSessionCopyCurrentDictionary() if Quartz is not None else None
                if session and session.get("CGSSessionScreenIsLocked", False):
                    raise PermissionError(f"The Mac is locked. Unlock it before running desktop actions, {self._honorific()}.")
            if tool_name in ("type_text", "press_key", "mouse_scroll", "adjust_brightness"):
                from brobuddy_core.tools.input import check_accessibility_permissions
                if not check_accessibility_permissions():
                    from brobuddy_core.macos_permissions import accessibility_error
                    raise PermissionError(accessibility_error())
            return await self.tools.execute(tool_name, args, extra=extra) if extra else await self.tools.execute(tool_name, args)
        task = asyncio.create_task(run())
        timeout = max(1, int(getattr(self.config.harness, "tool_timeout_seconds", 300)))
        try:
            return await asyncio.wait_for(task, timeout=timeout)
        except asyncio.TimeoutError:
            return {"ok": False, "status": "timeout", "error": f"Tool timed out after {timeout} seconds."}
        finally:
            if not task.done():
                task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    async def _run_local_plan(self, actions: list[LocalAction], language: str) -> str:
        # Silent while working: only each step's result is spoken.
        address = self._vi_name() if language == "vi" else self._honorific()
        summaries = []
        for index, action in enumerate(actions, 1):
            call_id = f"local_{index}"
            await self._publish(AgentStatusEvent(status="acting", detail=f"Local step {index}/{len(actions)}: {action.intent}"))
            try:
                action_args = await prepare_action(action)  # instant "click": the pointer's position right now
            except Exception as error:
                await self._publish(ToolResultEvent(call_id=call_id, tool_name=action.tool, result=str(error), is_error=True))
                raise RuntimeError(str(error)) from None
            await self._publish(ToolCallEvent(call_id=call_id, tool_name=action.tool, args=action_args))
            approved, reason, args = await self.gatekeeper.verify_action(action.tool, action_args)
            if not approved:
                error = (reason if _modes.current_mode() != _modes.ACT and reason
                         else f"The local action was denied. No further steps were run, {address}.")
                await self._publish(ToolResultEvent(call_id=call_id, tool_name=action.tool, result=error, is_error=True))
                raise RuntimeError(error)
            try:
                result = await self._execute_with_progress(action.tool, args, language)
                failed = isinstance(result, dict) and (result.get("ok") is False
                    or result.get("status") in ("error", "timeout", "failed")
                    or (isinstance(result.get("exit_code"), int) and result["exit_code"] != 0))
                if failed:
                    raise RuntimeError(str(result.get("error") or result.get("message") or "The local action failed."))
                summary = summarize(action, result, address, language)
                await self._publish(ToolResultEvent(call_id=call_id, tool_name=action.tool, result=result, is_error=False))
            except asyncio.CancelledError:
                raise
            except Exception as error:
                await self._publish(ToolResultEvent(call_id=call_id, tool_name=action.tool, result=str(error), is_error=True))
                raise RuntimeError(f"Local step {index} did not finish. No further steps were run. {error}") from None
            summaries.append(summary)
            note_executed(action)  # "again" / "a little more" repeat the last repeatable instant action
            if not action.silent:
                await self._say(summary, language)
        answer = " ".join(summaries)
        _usage.record("instant", provider="local")  # a request that needed no AI at all
        await self._publish(AgentStatusEvent(status="idle"))
        return answer

    async def _query_provider(self, system_prompt: str) -> Dict[str, Any]:
        request = asyncio.create_task(self._call_bridge(copy.deepcopy(self.messages), system_prompt))
        try:
            elapsed = 0
            while True:
                done, _ = await asyncio.wait({request}, timeout=12)
                if done:
                    return request.result()
                elapsed += 12
                if self._speech_stream is not None and self._speech_stream.received:
                    continue  # the reply is already streaming and being spoken
                await self._publish(AgentThoughtEvent(
                    thought=f"Waiting for the AI provider ({elapsed}s). No new action has run yet, {self._honorific()}."
                ))
        finally:
            if not request.done():
                request.cancel()
            await asyncio.gather(request, return_exceptions=True)

    def _extract_box_if_present(self, final_args: Dict[str, Any]) -> Optional[Dict[str, int]]:
        if "x" in final_args and "y" in final_args:
            return {"x": int(final_args["x"]), "y": int(final_args["y"]), "width": 80, "height": 80}
        return None

    def _parse_openai_response(self, data: Dict[str, Any]) -> Tuple[str, List[Dict[str, Any]]]:
        choices = data.get("choices", [])
        if not choices:
            raise RuntimeError("The AI provider returned no choices.")
        msg = choices[0].get("message", {})
        if choices[0].get("finish_reason") == "length" and not msg.get("tool_calls"):
            raise RuntimeError(f"The AI reply was cut off before finishing. Please request a smaller step, {self._honorific()}.")
        content = msg.get("content") or ""
        if not isinstance(content, str):
            content = "".join(block.get("text", "") for block in content if isinstance(block, dict))
        tool_calls: List[Dict[str, Any]] = []

        # Record assistant turn in history; reasoning traces are never replayed to the model.
        self.messages.append({k: v for k, v in msg.items() if k not in ("reasoning_content", "reasoning")})

        raw_calls = msg.get("tool_calls", [])
        for rc in raw_calls:
            fn = rc.get("function", {})
            try:
                parsed_args = json.loads(fn.get("arguments", "{}"))
            except (TypeError, ValueError):
                raise RuntimeError("The AI provider returned invalid tool arguments; no action was executed.") from None
            if not isinstance(parsed_args, dict):
                raise RuntimeError("Tool arguments must be an object; no action was executed.")
            tool_calls.append({
                "id": rc.get("id", ""),
                "name": fn.get("name", ""),
                "args": parsed_args,
            })
        if any(not c["id"] or not c["name"] for c in tool_calls):
            raise RuntimeError("The AI provider returned an incomplete tool call.")
        return content.replace("*", ""), tool_calls

    def _parse_anthropic_response(self, data: Dict[str, Any]) -> Tuple[str, List[Dict[str, Any]]]:
        blocks = data.get("content", [])
        if data.get("stop_reason") == "max_tokens" and not any(b.get("type") == "tool_use" for b in blocks):
            raise RuntimeError(f"The AI reply was cut off before finishing. Please request a smaller step, {self._honorific()}.")
        text_parts = []
        tool_calls: List[Dict[str, Any]] = []

        # Record assistant turn
        self.messages.append({"role": "assistant", "content": blocks})

        for block in blocks:
            btype = block.get("type")
            if btype == "text":
                text_parts.append(block.get("text", ""))
            elif btype == "tool_use":
                if not isinstance(block.get("input", {}), dict):
                    raise RuntimeError("Tool arguments must be an object; no action was executed.")
                tool_calls.append({
                    "id": block.get("id", ""),
                    "name": block.get("name", ""),
                    "args": block.get("input", {}),
                })
        if any(not c["id"] or not c["name"] for c in tool_calls):
            raise RuntimeError("The AI provider returned an incomplete tool call.")
        return "".join(text_parts).replace("*", ""), tool_calls

    async def _generate(self, client: Any, messages: List[Dict[str, Any]], prompt: str,
                        tools: Optional[List[Dict[str, Any]]]) -> Dict[str, Any]:
        stream = self._speech_stream
        if stream is None or not isinstance(client, ProviderClient):
            response = await client.generate(messages=messages, system=prompt, tools=tools)
        else:
            response = await client.generate_stream(messages=messages, system=prompt, tools=tools,
                                                    on_text=stream.feed, on_tool=stream.tool_started)
        _usage.record_call(client, messages, prompt, tools, response, tier=self._route.tier if self._route else "",
                           memory_chars=self._memory_chars)
        return response

    def _configured_provider(self):
        if self.provider_factory is not None:
            return self.provider_factory()
        cfg = self.config.bridge
        return ProviderClient(cfg.base_url, cfg.format, cfg.model, timeout=cfg.timeout_seconds)

    async def _call_bridge(self, messages: List[Dict[str, Any]], system_prompt: Optional[str] = None) -> Dict[str, Any]:
        """Send chat/messages request to the provider client or the configured endpoint."""
        prompt = system_prompt or BROBUDDY_SYSTEM_PROMPT
        configured_provider = self._configured_provider

        if self._route:
            async def invoke(client):
                tools = self._tool_schemas(client.protocol) or None
                return await self._generate(client, messages_for(messages, client.protocol), prompt, tools)

            return await self._route.generate(invoke, configured_provider, self._publish)
        if self._run_conversation_id in self._previous_tiers:
            # Existing chats can contain both protocols after the user switches routing off.
            messages = messages_for(messages, self._wire_format())

        client = await asyncio.to_thread(configured_provider)
        tools = self._tool_schemas(client.protocol) or None
        return await self._generate(client, messages, prompt, tools)
