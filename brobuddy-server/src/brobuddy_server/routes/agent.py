"""
Agent control WebSocket channel (/ws/agent) and REST command endpoints.
"""

from __future__ import annotations

import asyncio
from fastapi import APIRouter, Depends, HTTPException, Request, WebSocket
from pydantic import BaseModel
from brobuddy_server.auth import verify_http_token, verify_ws_token

router = APIRouter(tags=["agent"])


class AgentCommandRequest(BaseModel):
    command: str


@router.websocket("/ws/agent")
async def websocket_agent_channel(websocket: WebSocket):
    """Bidirectional agent communication WebSocket channel.

    Streams agent thoughts, tool calls, voice synthesis, and Security Gatekeeper prompts.
    Receives user commands, voice audio, and interactive approval decisions.
    """
    is_valid = await verify_ws_token(websocket)
    if not is_valid:
        return

    server_state = websocket.app.state.server_state
    await server_state.agent_ws_manager.handle_connection(websocket)


@router.post("/api/agent/command")
async def post_agent_command(
    req: AgentCommandRequest,
    request: Request,
    _token: str = Depends(verify_http_token),
):
    """Trigger an autonomous agent task on the Mac via REST API."""
    cmd = req.command.strip()
    if not cmd:
        raise HTTPException(status_code=400, detail="Command cannot be empty")

    server_state = request.app.state.server_state
    agent_manager = server_state.agent_ws_manager

    # Share the same serialization and cancellation barrier as WebSocket commands.
    async with agent_manager._dispatch_lock:
        await agent_manager._cancel_current()
        agent_manager._current_task = asyncio.create_task(agent_manager._run_agent_task(cmd))

    return {
        "status": "dispatched",
        "command": cmd,
        "message": "Task queued for execution",
    }


@router.post("/api/agent/stop_all")
async def post_agent_stop_all(
    request: Request,
    _token: str = Depends(verify_http_token),
):
    """Panic button: stop the task, deny pending approvals, stop macros, clicks, speech and overlays.

    Any authenticated caller (the Mac app, a paired phone) may call it: stopping is always safe.
    """
    server_state = request.app.state.server_state
    return await server_state.agent_ws_manager.stop_all()


@router.post("/api/agent/cancel")
async def post_agent_cancel(
    request: Request,
    _token: str = Depends(verify_http_token),
):
    """Cancel the currently executing autonomous agent task."""
    server_state = request.app.state.server_state
    agent_manager = server_state.agent_ws_manager

    if agent_manager._current_task and not agent_manager._current_task.done():
        agent_manager._current_task.cancel()
        agent_manager._current_task = None
        await agent_manager.broadcast_json({"type": "status", "status": "idle", "detail": "Task cancelled by API"})
        return {"status": "ok", "message": "Active task successfully cancelled"}

    return {"status": "ok", "message": "No active task was running"}
