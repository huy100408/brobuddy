"""/ws/agent messages for the wave 5 fast loop and act-while-talking (docs/SETTINGS_CONTRACT.md)."""
from __future__ import annotations

from typing import Any, Dict, Optional, Tuple

FAST_MESSAGES = frozenset({"fast_config", "speech_partial", "speech_partial_cancel"})


def _language(data: Dict[str, Any]) -> str:
    return "vi" if str(data.get("language", "")).strip().lower()[:2] == "vi" else "en"


def _fast(manager: Any) -> Optional[Any]:
    return getattr(manager.agent, "fast", None)


async def handle(manager: Any, websocket: Any, msg_type: str, data: Dict[str, Any]) -> None:
    """Fire-and-forget: no reply frames (a bad frame is ignored)."""
    fast = _fast(manager)
    if fast is None:
        return
    if msg_type == "fast_config":
        fast.settings.configure(speed=data.get("speed"), enabled=data.get("enabled"),
                                act_while_talking=data.get("act_while_talking"))
    elif msg_type == "speech_partial":
        text = data.get("text")
        if not isinstance(text, str) or not text.strip() or len(text) > 500:
            return
        from brobuddy_server.agent_channel.ws_agent import _conversation_id
        task = manager._current_task
        busy = (task is not None and not task.done()) or not fast.can_start_early(_conversation_id(data))
        await fast.early.partial(text, busy=busy)
    elif msg_type == "speech_partial_cancel":
        await fast.early.cancel()


async def adjust_command(manager: Any, text: str, language: str) -> Tuple[str, Optional[str]]:
    """(command for the agent, label to show or None). The first step may already be done."""
    fast = _fast(manager)
    if fast is None or fast.early.current is None:
        return text, None
    from brobuddy_core.early_start import note
    app = await fast.early.final(text)
    return (text + note(app, language), text) if app else (text, None)
