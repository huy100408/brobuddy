"""
Typed event models and async event bus for BroBuddy Core.
Uses standard library dataclasses for zero-dependency portability.
"""

from __future__ import annotations

import asyncio
import time
import uuid
from dataclasses import asdict, dataclass, field
from typing import Any, Callable, Coroutine, Dict, List, Optional


@dataclass
class BaseEvent:
    event_type: str = "base"
    event_id: str = field(default_factory=lambda: str(uuid.uuid4()))
    timestamp: float = field(default_factory=time.time)
    schema_version: int = 1
    run_id: str = ""
    sequence: int = 0
    conversation_id: str = ""
    iteration: int = 0

    def to_dict(self) -> Dict[str, Any]:
        return asdict(self)


@dataclass
class RunFinishedEvent(BaseEvent):
    event_type: str = "run_finished"
    reason: str = "completed"
    error: Optional[str] = None
@dataclass
class ScreenUpdateEvent(BaseEvent):
    event_type: str = "screen_update"
    width: int = 0
    height: int = 0
    jpeg_bytes: bytes = b""


@dataclass
class RouterDecisionEvent(BaseEvent):
    event_type: str = "router_decision"
    tier: str = ""
    model_id: str = ""
    provider: str = ""
    latency_ms: float = 0.0
    escalated: bool = False
    reason: str = ""


@dataclass
class AgentThoughtEvent(BaseEvent):
    event_type: str = "agent_thought"
    thought: str = ""


@dataclass
class ToolCallEvent(BaseEvent):
    event_type: str = "tool_call"
    call_id: str = ""
    tool_name: str = ""
    args: Dict[str, Any] = field(default_factory=dict)


@dataclass
class ToolResultEvent(BaseEvent):
    event_type: str = "tool_result"
    call_id: str = ""
    tool_name: str = ""
    result: Any = None
    is_error: bool = False


@dataclass
class TerminalStreamEvent(BaseEvent):
    event_type: str = "terminal_stream"
    session_id: str = ""
    tool_name: str = ""
    stream: str = "stdout"  # "stdout" | "stderr"
    text: str = ""


@dataclass
class SecurityApprovalRequiredEvent(BaseEvent):
    event_type: str = "security_approval_required"
    request_id: str = ""
    tool_name: str = ""
    tool_args: Dict[str, Any] = field(default_factory=dict)
    severity: str = "SAFE"  # "SAFE", "DANGEROUS", "CRITICAL"
    reason: str = ""
    highlight_box: Optional[Dict[str, int]] = None
    screen_snapshot_base64: Optional[str] = None
    requires_masked_input: bool = False
    risk_category: str = ""


@dataclass
class SecurityApprovalResolvedEvent(BaseEvent):
    event_type: str = "security_approval_resolved"
    request_id: str = ""
    decision: str = "DENY"  # "APPROVE", "DENY", "SECURE_INPUT"
    reason: Optional[str] = None


@dataclass
class SecurityShieldEvent(BaseEvent):
    """The prompt-injection shield escalated or blocked a call (no tool args, ever)."""
    event_type: str = "security_shield"
    tool: str = ""
    reason: str = ""
    blocked_injections: int = 0


@dataclass
class VoiceSynthesisEvent(BaseEvent):
    event_type: str = "voice_synthesis"
    text: str = ""
    audio_bytes: Optional[bytes] = None
    audio_format: str = "mp3"


@dataclass
class VoiceInterruptedEvent(BaseEvent):
    """The user started talking: clients drop queued BroBuddy audio for this run."""
    event_type: str = "voice_interrupted"


@dataclass
class AgentStatusEvent(BaseEvent):
    event_type: str = "agent_status"
    status: str = "idle"  # "idle", "perceiving", "thinking", "acting", "paused_waiting_approval", "speaking"
    detail: Optional[str] = None


@dataclass
class PointerEvent(BaseEvent):
    event_type: str = "pointer"
    payload: Dict[str, Any] = field(default_factory=dict)

    @classmethod
    def from_payload(cls, payload: Dict[str, Any]) -> "PointerEvent":
        # Explicit allowlist: tool events must never grow credential fields.
        fields = ("x", "y", "label", "duration", "display_id", "image_width", "image_height",
                  "origin_x", "origin_y", "screen_width", "screen_height")
        clean = {key: payload[key] for key in fields if key in payload}
        if "click" in payload:
            clean["click"] = bool(payload["click"])
        return cls(payload=clean)


@dataclass
class DrawStrokesEvent(BaseEvent):
    event_type: str = "draw_strokes"
    id: str = ""
    strokes: List[Dict[str, Any]] = field(default_factory=list)
    auto_fade_seconds: float = 3
    mode: str = "coach"


@dataclass
class DrawClearEvent(BaseEvent):
    event_type: str = "draw_clear"
    id: str = ""


@dataclass
class StopAllEvent(BaseEvent):
    """Panic button: every client clears overlays, drawings, approval cards and audio."""
    event_type: str = "stop_all"
    reason: str = "user"


@dataclass
class ScreenCaptureEvent(BaseEvent):
    """BroBuddy is (phase "start") or has stopped (phase "end") capturing screen pixels."""
    event_type: str = "screen_capture"
    phase: str = "start"  # "start" | "end"
    source: str = ""  # tool or route that grabs the pixels


@dataclass
class MascotPoseEvent(BaseEvent):
    event_type: str = "mascot_pose"
    pose: str = "normal"
    reason: str = "idle"


@dataclass
class MacroRecordingEvent(BaseEvent):
    event_type: str = "macro_recording"
    state: str = "stopped"
    steps: int = 0


@dataclass
class MacroStepEvent(BaseEvent):
    event_type: str = "macro_step"
    macro: str = ""
    index: int = 0
    status: str = "pending"


@dataclass
class AmbientSuggestionEvent(BaseEvent):
    event_type: str = "ambient_suggestion"
    id: str = ""
    kind: str = "screenshot"
    title: str = ""
    body: str = ""
    actions: List[Dict[str, Any]] = field(default_factory=list)
    source_path: Optional[str] = None


@dataclass
class ScreenChangedEvent(BaseEvent):
    """Internal (not sent to clients): the watched screen region changed. region = global points."""
    event_type: str = "screen_changed"
    seq: int = 0
    magnitude: float = 0.0
    region: Optional[Dict[str, float]] = None


@dataclass
class WalkthroughStepEvent(BaseEvent):
    event_type: str = "walkthrough_step"
    walk_id: str = ""
    step: int = 1
    total_max: int = 12
    generation: int = 0
    instruction: str = ""
    target: Optional[Dict[str, Any]] = None
    source: str = "live"
    app: str = ""


@dataclass
class WalkthroughBackEvent(BaseEvent):
    event_type: str = "walkthrough_back"
    walk_id: str = ""
    step: int = 1
    generation: int = 0


@dataclass
class WalkthroughDoneEvent(BaseEvent):
    event_type: str = "walkthrough_done"
    walk_id: str = ""
    steps: int = 0
    can_save: bool = False
    summary: str = ""


@dataclass
class WalkthroughAbandonedEvent(BaseEvent):
    event_type: str = "walkthrough_abandoned"
    walk_id: str = ""
    step: int = 0
    reason: str = "stopped"


@dataclass
class ActionPreviewEvent(BaseEvent):
    """About to act: show the user what, where. ``hold_ms`` > 0 waits for preview_response."""
    event_type: str = "action_preview"
    preview_id: str = ""
    tool: str = ""
    friendly_label: str = ""
    target: Optional[Dict[str, Any]] = None
    hold_ms: int = 0
    app: str = ""
    loud: bool = False  # Full Control, can't be undone: coral card


@dataclass
class SelfAsideEvent(BaseEvent):
    """Wave 5: BroBuddy's windows step aside (transparent + click-through for ``ttl_ms``) or come back;
    ``focus_behind`` hands keyboard focus to the app behind BroBuddy."""
    event_type: str = "self_aside"
    hidden: bool = False
    focus_behind: bool = False
    ttl_ms: int = 0


@dataclass
class PausedEvent(BaseEvent):
    """The user took over (mouse/keyboard): the task waits before its next acting tool."""
    event_type: str = "paused"
    reason: str = ""
    kind: str = ""
    resume_after_s: float = 0.0


@dataclass
class ResumedEvent(BaseEvent):
    event_type: str = "resumed"
    reason: str = "quiet"


Handler = Callable[[BaseEvent], Any]


class EventBus:
    """Thread-safe and async event bus for broadcasting events between modules."""

    def __init__(self) -> None:
        self._subscribers: Dict[str, List[Handler]] = {}
        self._all_subscribers: List[Handler] = []
        self._lock = asyncio.Lock()

    def subscribe(self, event_type: str, handler: Handler) -> None:
        """Subscribe a handler (sync or async) to a specific event type."""
        if event_type not in self._subscribers:
            self._subscribers[event_type] = []
        self._subscribers[event_type].append(handler)

    def subscribe_all(self, handler: Handler) -> None:
        """Subscribe a handler (sync or async) to all event types."""
        self._all_subscribers.append(handler)

    async def publish(self, event: BaseEvent) -> None:
        """Publish an event to all registered subscribers asynchronously."""
        handlers: List[Handler] = []
        handlers.extend(self._all_subscribers)
        if event.event_type in self._subscribers:
            handlers.extend(self._subscribers[event.event_type])

        if not handlers:
            return

        tasks = [asyncio.create_task(self._safe_call(h, event)) for h in handlers]
        await asyncio.gather(*tasks, return_exceptions=True)

    async def _safe_call(self, handler: Handler, event: BaseEvent) -> None:
        try:
            res = handler(event)
            if asyncio.iscoroutine(res):
                await res
        except Exception as e:
            import sys
            sys.stderr.write(f"Error in event handler {handler}: {e}\n")
