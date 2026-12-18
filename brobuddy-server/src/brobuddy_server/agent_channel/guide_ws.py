"""/ws/agent messages for wave 2 guide mode and walkthroughs (see docs/SETTINGS_CONTRACT.md)."""
from __future__ import annotations

import asyncio
import json
from typing import Any, Dict

GUIDE_MESSAGES = frozenset({"set_mode", "guide_me", "walkthrough_advance", "walkthrough_back", "walkthrough_stop",
                            "save_walkthrough", "list_walkthroughs", "run_walkthrough", "delete_walkthrough"})


def _language(data: Dict[str, Any]) -> str:
    return "vi" if str(data.get("language", "")).strip().lower()[:2] == "vi" else "en"


async def handle(manager: Any, websocket: Any, msg_type: str, data: Dict[str, Any]) -> None:
    from brobuddy_core.guide import modes
    from brobuddy_server.agent_channel.ws_agent import _conversation_id

    async def reply(payload: Dict[str, Any]) -> None:
        await websocket.send_text(json.dumps(payload))

    if msg_type == "set_mode":
        conversation_id = _conversation_id(data)
        try:
            mode = modes.STORE.set(conversation_id, data.get("mode"))
        except ValueError:
            await reply({"type": "error", "message": "Unknown mode"})
            return
        await manager.broadcast_json({"type": "mode", "mode": mode, "conversation_id": conversation_id})
        return

    guide = getattr(manager.agent, "guide", None)
    if guide is None:
        await reply({"type": "error", "message": "Agent core not initialized"})
        return
    try:
        if msg_type == "guide_me":
            await guide.start(str(data.get("goal") or ""), _language(data))
        elif msg_type == "walkthrough_advance":
            await guide.engine.advance(data.get("walk_id"), data.get("generation"), str(data.get("reason") or "next"),
                                       data.get("x"), data.get("y"))
        elif msg_type == "walkthrough_back":
            await guide.engine.back(data.get("walk_id"), data.get("generation"))
        elif msg_type == "walkthrough_stop":
            await guide.engine.stop(data.get("walk_id"))
        elif msg_type == "save_walkthrough":
            walk_id = data.get("walk_id")
            saved = await asyncio.to_thread(guide.engine.save, walk_id, str(data.get("name") or ""))
            await reply({"type": "walkthrough_saved", "walk_id": walk_id, "id": saved["id"], "name": saved["name"]})
        elif msg_type == "list_walkthroughs":
            await reply({"type": "walkthroughs", "walkthroughs": await asyncio.to_thread(guide.store.list)})
        elif msg_type == "run_walkthrough":
            await guide.run_saved(str(data.get("id") or ""), _language(data))
        elif msg_type == "delete_walkthrough":
            recipe_id = str(data.get("id") or "")
            await asyncio.to_thread(guide.store.delete, recipe_id)
            await reply({"type": "walkthrough_deleted", "id": recipe_id, "deleted": True})
    except FileNotFoundError:
        await reply({"type": "error", "message": "That walkthrough isn't available any more."})
    except (PermissionError, ValueError) as exc:
        await reply({"type": "error", "message": str(exc)})
