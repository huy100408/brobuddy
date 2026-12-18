"""
Bridges BroBuddy Core EventBus events to the WebSocket agent channel.
Broadcasts thoughts, tool interactions, voice responses, and Security Gatekeeper prompts to iOS.
"""

from __future__ import annotations

import base64
import logging
from typing import Any
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager

logger = logging.getLogger("brobuddy.server.bridge")


WALKTHROUGH_FIELDS = {
    "walkthrough_step": ("walk_id", "step", "total_max", "generation", "instruction", "target", "source", "app"),
    "walkthrough_back": ("walk_id", "step", "generation"),
    "walkthrough_done": ("walk_id", "steps", "can_save", "summary"),
    "walkthrough_abandoned": ("walk_id", "step", "reason"),
}


class AgentEventBridge:
    """Subscribes to EventBus and broadcasts serialized events to connected mobile clients."""

    def __init__(self, event_bus: Any, ws_manager: AgentWebSocketManager) -> None:
        self.event_bus = event_bus
        self.ws_manager = ws_manager
        self._subscribed = False

    def attach(self) -> None:
        """Register event handlers on the event bus."""
        if self._subscribed or self.event_bus is None:
            return

        self.event_bus.subscribe("security_approval_required", self._on_approval_required)
        self.event_bus.subscribe("security_approval_resolved", self._on_approval_resolved)
        self.event_bus.subscribe("agent_thought", self._on_agent_thought)
        self.event_bus.subscribe("router_decision", self._on_router_decision)
        self.event_bus.subscribe("tool_call", self._on_tool_call)
        self.event_bus.subscribe("tool_result", self._on_tool_result)
        self.event_bus.subscribe("pointer", self._on_pointer)
        self.event_bus.subscribe("terminal_stream", self._on_terminal_stream)
        self.event_bus.subscribe("voice_synthesis", self._on_voice_synthesis)
        self.event_bus.subscribe("agent_status", self._on_agent_status)
        self.event_bus.subscribe("voice_interrupted", self._on_voice_interrupted)

        for event_type in ("draw_strokes", "draw_clear", "ambient_suggestion", "mascot_pose", "security_shield",
                           "macro_recording", "macro_step", "screen_capture", "action_preview", "paused", "resumed", "self_aside"):
            self.event_bus.subscribe(event_type, self._on_phase4)
        for event_type in WALKTHROUGH_FIELDS:  # wave 2 walkthroughs (screen_changed stays internal)
            self.event_bus.subscribe(event_type, self._on_walkthrough)
        self.event_bus.subscribe("action_step", self._on_action_step)  # wave 5 live step ticker
        self._subscribed = True
        logger.info("AgentEventBridge attached to EventBus.")

    async def _on_router_decision(self, event: Any) -> None:
        await self.ws_manager.broadcast_json({
            "type": "router_decision", "tier": event.tier, "model_id": event.model_id,
            "provider": event.provider, "latency_ms": event.latency_ms,
            "escalated": event.escalated, "reason": event.reason,
        })

    async def _on_phase4(self, event: Any) -> None:
        # Explicit field lists: no arbitrary dataclass/credential fields cross WS.
        fields = {
            "draw_strokes": ("id", "strokes", "auto_fade_seconds", "mode"),
            "draw_clear": ("id",),
            "macro_recording": ("state", "steps"),
            "macro_step": ("macro", "index", "status"),
            "ambient_suggestion": ("id", "kind", "title", "body", "actions", "source_path"),
            "mascot_pose": ("pose", "reason"),
            "security_shield": ("tool", "reason", "blocked_injections"),
            "screen_capture": ("phase", "source"),
            "action_preview": ("preview_id", "tool", "friendly_label", "target", "hold_ms", "app", "loud"),
            "paused": ("reason", "kind", "resume_after_s"),
            "self_aside": ("hidden", "focus_behind", "ttl_ms"),
            "resumed": ("reason",),
        }[event.event_type]
        payload = {key: getattr(event, key) for key in fields}
        if payload.get("source_path", True) is None:
            payload.pop("source_path", None)
        await self.ws_manager.broadcast_json({"type": event.event_type, **payload})

    async def _on_walkthrough(self, event: Any) -> None:
        payload = {key: getattr(event, key) for key in WALKTHROUGH_FIELDS[event.event_type]}
        await self.ws_manager.broadcast_json({"type": event.event_type, **payload})

    async def _on_action_step(self, event: Any) -> None:
        from brobuddy_core.ticker import FIELDS
        await self.ws_manager.broadcast_json({"type": "action_step", "run_id": getattr(event, "run_id", ""),
                                              **{key: getattr(event, key) for key in FIELDS}})

    async def _on_pointer(self, event: Any) -> None:
        from brobuddy_core.events import PointerEvent
        await self.ws_manager.broadcast_json({"type": "pointer", **PointerEvent.from_payload(event.payload).payload})

    async def _on_approval_required(self, event: Any) -> None:
        logger.warning(f"Broadcasting HITL approval request to mobile: {event.request_id} ({event.tool_name})")
        payload = {
            "type": "approval_required",
            "request_id": getattr(event, "request_id", ""),
            "tool_name": getattr(event, "tool_name", ""),
            "tool_args": getattr(event, "tool_args", {}),
            "severity": getattr(event, "severity", "SAFE"),
            "reason": getattr(event, "reason", ""),
            "highlight_box": getattr(event, "highlight_box", None),
            "screen_snapshot": getattr(event, "screen_snapshot_base64", None),
            "requires_masked_input": bool(getattr(event, "requires_masked_input", False)),
            "matched_rule": getattr(event, "risk_category", ""),
        }
        await self.ws_manager.broadcast_json(payload)

    async def _on_approval_resolved(self, event: Any) -> None:
        payload = {
            "type": "approval_resolved",
            "request_id": getattr(event, "request_id", ""),
            "decision": getattr(event, "decision", "DENY"),
            "reason": getattr(event, "reason", None),
        }
        await self.ws_manager.broadcast_json(payload)

    async def _on_agent_thought(self, event: Any) -> None:
        payload = {
            "type": "thought",
            "thought": getattr(event, "thought", ""),
        }
        await self.ws_manager.broadcast_json(payload)

    async def _on_tool_call(self, event: Any) -> None:
        payload = {
            "type": "tool_call",
            "call_id": getattr(event, "call_id", ""),
            "tool_name": getattr(event, "tool_name", ""),
            "args": getattr(event, "args", {}),
        }
        await self.ws_manager.broadcast_json(payload)

    async def _on_tool_result(self, event: Any) -> None:
        result = getattr(event, "result", None)
        is_error = bool(getattr(event, "is_error", False))
        if (not is_error and getattr(event, "tool_name", "") in ("point_at", "point_at_element")
                and isinstance(result, dict) and isinstance(result.get("pointer"), dict)):
            from brobuddy_core.events import PointerEvent
            await self.event_bus.publish(PointerEvent.from_payload(result["pointer"]))
        # hud payloads must arrive intact for in-HUD rendering — never truncate
        # them to the 4k text cap used for plain-text output.
        hud_json: str | None = None
        if isinstance(result, dict) and isinstance(result.get("hud"), dict):
            import json as _json
            try:
                hud_json = _json.dumps(result["hud"], default=str)
            except Exception:
                hud_json = None
        if isinstance(result, dict):
            output = (
                result.get("error")
                or result.get("stdout")
                or result.get("output")
                or result.get("content")
                or result.get("local")
                or result.get("status")
                or result
            )
            stderr = result.get("stderr", "")
            if stderr:
                output = f"{output}\n[stderr] {stderr}" if output else f"[stderr] {stderr}"
            if not isinstance(output, str):
                import json as _json
                try:
                    output = _json.dumps(result, default=str)[:4000]
                except Exception:
                    output = str(result)[:4000]
        elif result is None:
            output = ""
        else:
            output = str(result)
        payload = {
            "type": "tool_result",
            "call_id": getattr(event, "call_id", ""),
            "tool_name": getattr(event, "tool_name", ""),
            "success": not is_error,
            "output": output[:4000],
        }
        if hud_json:
            payload["hud"] = hud_json
        await self.ws_manager.broadcast_json(payload)

    async def _on_terminal_stream(self, event: Any) -> None:
        payload = {
            "type": "terminal_stream",
            "session_id": getattr(event, "session_id", ""),
            "tool_name": getattr(event, "tool_name", ""),
            "stream": getattr(event, "stream", "stdout"),
            "text": str(getattr(event, "text", ""))[:4000],
        }
        await self.ws_manager.broadcast_json(payload)

    async def _on_voice_synthesis(self, event: Any) -> None:
        audio_bytes = getattr(event, "audio_bytes", None)
        audio_b64 = None
        if audio_bytes:
            audio_b64 = base64.b64encode(audio_bytes).decode("ascii")

        payload = {
            "type": "voice",
            "text": getattr(event, "text", ""),
            "audio": audio_b64,
            "format": getattr(event, "audio_format", "mp3"),
        }
        if not getattr(event, "run_id", ""):
            # Speech outside a task (briefing): clients play it without going busy or saving it to chat.
            payload["passive"] = True
        await self.ws_manager.broadcast_json(payload)

    async def _on_voice_interrupted(self, event: Any) -> None:
        # Every client flushes queued audio, not only the one that heard the user.
        await self.ws_manager.broadcast_json({"type": "voice_interrupted"})

    async def _on_agent_status(self, event: Any) -> None:
        detail = getattr(event, "detail", None)
        payload = {
            "type": "status",
            "status": getattr(event, "status", "idle"),
            "command": detail,
            "detail": detail,
        }
        await self.ws_manager.broadcast_json(payload)
