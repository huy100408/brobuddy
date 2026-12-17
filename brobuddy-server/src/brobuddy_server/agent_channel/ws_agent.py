"""
Bidirectional agent control WebSocket channel (/ws/agent).
Handles real-time commands, voice synthesis streaming, agent thought logs,
and Human-in-the-Loop (HITL) Security Gatekeeper approval interactions.
"""

from __future__ import annotations

import asyncio
import json
import logging
from typing import Any, Dict, Optional, Set
from fastapi import WebSocket, WebSocketDisconnect
from brobuddy_server.auth import ws_subprotocol

logger = logging.getLogger("brobuddy.server.agent_ws")


def _conversation_id(data: Dict[str, Any]) -> str:
    """Client chat id: short and printable, or "" for the shared default chat."""
    value = data.get("conversation_id")
    if not isinstance(value, str) or len(value) > 64 or not value.isprintable():
        return ""
    return value.strip()


class AgentWebSocketManager:
    """Manages connected mobile companion apps on the /ws/agent channel."""

    def __init__(self, approval_manager: Any, agent: Optional[Any] = None, server_state: Any = None) -> None:
        self.approvals = approval_manager
        self.agent = agent
        self.server_state = server_state

        self._connections: Set[WebSocket] = set()
        self._lock = asyncio.Lock()
        self._dispatch_lock = asyncio.Lock()
        self._current_task: Optional[asyncio.Task] = None

    async def connect(self, websocket: WebSocket) -> None:
        """Register a new /ws/agent client connection."""
        await websocket.accept(subprotocol=ws_subprotocol(websocket))
        async with self._lock:
            self._connections.add(websocket)
        logger.info(f"Agent WS client connected. Total connections: {len(self._connections)}")

        # Send welcome/status packet
        status_msg = {
            "type": "connected",
            "server": "BroBuddy-Server",
            "agent_ready": self.agent is not None,
            "pending_approvals": len(self.approvals.get_pending_requests()),
        }
        await websocket.send_text(json.dumps(status_msg))

    async def disconnect(self, websocket: WebSocket) -> None:
        """Unregister an agent client connection."""
        async with self._lock:
            self._connections.discard(websocket)
        logger.info(f"Agent WS client disconnected. Total connections: {len(self._connections)}")

    @property
    def client_count(self) -> int:
        return len(self._connections)

    async def broadcast_json(self, payload: Dict[str, Any]) -> None:
        """Broadcast a structured JSON payload to all active agent clients."""
        text = json.dumps(payload)
        async with self._lock:
            clients = list(self._connections)

        if not clients:
            return

        async def send(ws: WebSocket) -> None:
            try:
                await asyncio.wait_for(ws.send_text(text), timeout=3)
            except Exception as e:
                logger.debug(f"Failed to send agent payload to client: {e}")
                await self.disconnect(ws)
        await asyncio.gather(*(send(ws) for ws in clients))

    async def handle_message(self, websocket: WebSocket, data: Dict[str, Any]) -> None:
        """Process inbound message from the mobile companion app."""
        msg_type = data.get("type", "")

        # 1. Text Command from User
        if msg_type == "command":
            command_text = str(data.get("text", "")).strip()
            language = str(data.get("language", "")).strip().lower()[:2] or "en"
            if language not in ("en", "vi"):
                language = "en"
            conversation_id = _conversation_id(data)

            # Ingest attached documents, code, images, and data files
            attachments = data.get("attachments") or data.get("files") or []
            if attachments and isinstance(attachments, list):
                file_blocks = []
                for att in attachments:
                    if not isinstance(att, dict):
                        continue
                    raw_fname = str(att.get("name", "attached_file"))
                    # Prevent path traversal
                    import os
                    fname = os.path.basename(raw_fname).strip() or "attached_file"
                    mime = str(att.get("mimeType", "text/plain"))
                    ftext = att.get("contentText") or att.get("text")
                    if ftext:
                        file_blocks.append(f"--- [ATTACHED FILE: {fname} ({mime})] ---\n{ftext}\n--- [END OF {fname}] ---")
                    elif att.get("base64Data") or att.get("base64"):
                        b64_content = att.get("base64Data") or att.get("base64")
                        import tempfile, base64
                        try:
                            # Cap decoded size at 50MB to prevent memory exhaustion
                            if len(b64_content) > 70_000_000:
                                file_blocks.append(f"--- [ATTACHED FILE: {fname} (exceeds max 50MB limit)] ---")
                                continue
                            tmp_dir = os.path.join(tempfile.gettempdir(), "brobuddy_attachments")
                            os.makedirs(tmp_dir, exist_ok=True)
                            fpath = os.path.join(tmp_dir, fname)
                            with open(fpath, "wb") as f:
                                f.write(base64.b64decode(b64_content))
                            file_blocks.append(f"--- [ATTACHED FILE SAVED AT: {fpath} ({mime})] ---")
                        except Exception as e:
                            file_blocks.append(f"--- [ATTACHED FILE: {fname} (binary, {mime})] ---")
                if file_blocks:
                    if command_text:
                        command_text = "\n\n".join(file_blocks) + "\n\nUser Directive: " + command_text
                    else:
                        command_text = "\n\n".join(file_blocks) + "\n\nUser Directive: Please review, analyze, and process the attached file(s)."

            if not command_text:
                await websocket.send_text(json.dumps({"type": "error", "message": "Empty command text"}))
                return

            if not self.agent:
                await websocket.send_text(json.dumps({"type": "error", "message": "Agent core not initialized"}))
                return

            async with self._dispatch_lock:
                await self._cancel_current()
                # No old task may emit idle after the replacement starts.
                self._current_task = asyncio.create_task(
                    self._run_agent_task(command_text, language, conversation_id))

        # 2. Interactive Security Approval Response from Mobile App
        elif msg_type == "approval_response":
            request_id = str(data.get("request_id", ""))
            raw_decision = str(data.get("decision", "DENY")).upper()
            secret_value = data.get("secret_value")
            user_note = data.get("user_note", "Decided via iOS Companion App")

            logger.info(f"Received approval response for {request_id}: {raw_decision}")

            # Import ApprovalDecisionType from brobuddy_core if available
            try:
                from brobuddy_core.security.approvals import ApprovalDecisionType
                if raw_decision == "APPROVE":
                    dec = ApprovalDecisionType.APPROVE
                elif raw_decision == "SECURE_INPUT":
                    dec = ApprovalDecisionType.SECURE_INPUT
                else:
                    dec = ApprovalDecisionType.DENY
            except ImportError:
                dec = raw_decision  # type: ignore

            success = await self.approvals.resolve_request(
                request_id=request_id,
                decision=dec,
                secret_value=secret_value,
                user_note=user_note,
            )

            # Acknowledge resolution back to client
            await websocket.send_text(json.dumps({
                "type": "approval_ack",
                "request_id": request_id,
                "success": success,
                "decision": raw_decision,
            }))

        # 3. Cancel Active Task
        elif msg_type == "cancel":
            async with self._dispatch_lock:
                if self._current_task and not self._current_task.done():
                    await self._cancel_current()
                else:
                    await websocket.send_text(json.dumps({"type": "info", "message": "No active task to cancel"}))

        # 3a. Panic button: stop everything. Always allowed for any authenticated client.
        elif msg_type == "stop_all":
            result = await self.stop_all()
            await websocket.send_text(json.dumps({"type": "stop_all_ack", **result}))

        # 3b. Barge-in: the user started talking. Stop BroBuddy's speech for this run
        # but leave a running tool alone; a new command cancels the task as usual.
        elif msg_type == "interrupt":
            interrupt = getattr(self.agent, "interrupt_speech", None)
            if interrupt is not None:
                await interrupt()  # publishes voice_interrupted through the bridge
            else:
                await self.broadcast_json({"type": "voice_interrupted"})

        # 4. A chat was deleted in the HUD: drop its server-side history.
        elif msg_type == "forget_conversation":
            conversation_id = _conversation_id(data)
            if conversation_id and self.agent is not None and hasattr(self.agent, "forget_conversation"):
                self.agent.forget_conversation(conversation_id)

        # 5. Heartbeat Ping
        elif msg_type == "ping":
            await websocket.send_text(json.dumps({"type": "pong", "timestamp": data.get("timestamp")}))

        else:
            await websocket.send_text(json.dumps({"type": "error", "message": f"Unknown message type: '{msg_type}'"}))

    async def stop_all(self, reason: str = "user") -> Dict[str, Any]:
        """Stop everything, now. Idempotent, never waits on slow work (target < 300 ms).

        Cancels the agent task(s), denies every pending approval ("stopped by you"), stops macro
        playback/recording, aborts a pointer glide that has not clicked yet, stops speech and clears
        drawings, then tells every client so overlays, pointer and audio clear. Stopping is always
        safe, so there is nothing to authorise beyond the caller being authenticated.
        """
        result: Dict[str, Any] = {"stopped_tasks": 0, "denied_approvals": 0, "macro_stopped": False,
                                  "click_aborted": False}
        state = self.server_state
        bus = getattr(state, "event_bus", None)

        # 1. A pending glide must not click: flip the flag before anything else can await.
        try:
            from brobuddy_core.tools import pointer
            result["click_aborted"] = pointer.abort_pending_clicks() > 0
        except Exception:
            logger.exception("stop_all: aborting pointer clicks failed")

        # 2. Deny every pending approval (before the tasks waiting on them are cancelled).
        try:
            denied = await self.approvals.deny_all("stopped by you")
            result["denied_approvals"] = len(denied)
        except Exception:
            logger.exception("stop_all: denying approvals failed")

        # 3. Macro playback and recording.
        macro = getattr(getattr(state, "tools", None), "macro_service", None)
        if macro is not None:
            try:
                result["macro_stopped"] = bool(await macro.stop_all())
            except Exception:
                logger.exception("stop_all: stopping macros failed")

        # 4. The running agent task(s): the one this server started plus any other caller's.
        tasks = set()
        if self._current_task is not None and not self._current_task.done():
            tasks.add(self._current_task)
        running = getattr(self.agent, "running_tasks", None)
        if callable(running):
            tasks.update(running())
        tasks.discard(asyncio.current_task())
        for task in tasks:
            task.cancel()
        self._current_task = None
        result["stopped_tasks"] = len(tasks)

        # 5. Everything above has already taken effect. Tell the world (and silence speech, clear
        # drawings) without letting a slow client delay the caller: wait briefly, never block.
        async def announce() -> None:
            if tasks:
                await asyncio.wait(tasks, timeout=0.15)  # cancellation is prompt; never wait on a stuck thread
            try:
                from brobuddy_core.events import DrawClearEvent, StopAllEvent
                # (The waiting gatekeeper publishes each approval_resolved DENY "stopped by you" itself.)
                stop_speech = getattr(self.agent, "stop_speech", None)
                if callable(stop_speech):
                    await asyncio.wait_for(stop_speech(), 0.5)
                if bus is not None:
                    await bus.publish(DrawClearEvent(id=""))
                    await bus.publish(StopAllEvent(reason=reason))
            except Exception:
                logger.exception("stop_all: announcing failed")
            # Every client clears overlays, pointer, approval cards and audio.
            await self.broadcast_json({"type": "stop_all", "reason": reason})
            await self.broadcast_json({"type": "status", "status": "idle", "detail": "Stopped by you"})

        self._stop_announce = asyncio.create_task(announce())
        await asyncio.wait({self._stop_announce}, timeout=0.2)
        logger.warning("Stop-all (%s): %s", reason, result)
        return result

    async def _cancel_current(self) -> None:
        task = self._current_task
        if task and not task.done():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        self._current_task = None

    async def _run_agent_task(self, prompt: str, language: str = "en", conversation_id: str = "") -> None:
        """Run agent task and broadcast result or error."""
        try:
            await self.broadcast_json({"type": "status", "status": "thinking", "command": f"Executing: {prompt}", "detail": f"Executing: {prompt}"})
            kwargs: Dict[str, Any] = {"language": language}
            if conversation_id:
                kwargs["conversation_id"] = conversation_id
            final_answer = await self.agent.execute_task(prompt, **kwargs)
            if not final_answer or not str(final_answer).strip():
                raise RuntimeError("The agent returned no result. The task did not complete, Sir.")
            summary = str(final_answer)
            await self.broadcast_json({
                "type": "task_completed",
                "prompt": prompt,
                "result": summary,
                "summary": summary,
            })
            await self.broadcast_json({"type": "status", "status": "idle"})
        except asyncio.CancelledError:
            logger.info("Agent task cancelled")
            await self.broadcast_json({"type": "task_cancelled", "prompt": prompt})
            await self.broadcast_json({"type": "status", "status": "idle"})
        except Exception as e:
            logger.error("Agent task failed (%s)", type(e).__name__)
            await self.broadcast_json({
                "type": "task_error",
                "prompt": prompt,
                "error": str(e),
            })
            failure_text = (("Tôi chưa làm được yêu cầu này. " if language == "vi" else "I couldn't finish that request, Sir. ")
                            + str(e))
            narrator = getattr(self.agent, "_say", None)
            if narrator is not None:
                await narrator(failure_text, language)
            else:
                await self.broadcast_json({"type": "voice", "text": failure_text, "audio": None, "format": "wav"})
            await self.broadcast_json({"type": "status", "status": "idle"})

    async def handle_connection(self, websocket: WebSocket) -> None:
        """Full lifecycle loop for an /ws/agent WebSocket connection."""
        await self.connect(websocket)
        try:
            while True:
                msg_text = await websocket.receive_text()
                try:
                    payload = json.loads(msg_text)
                    await self.handle_message(websocket, payload)
                except json.JSONDecodeError:
                    await websocket.send_text(json.dumps({"type": "error", "message": "Invalid JSON format"}))
        except (WebSocketDisconnect, asyncio.CancelledError):
            pass
        finally:
            await self.disconnect(websocket)
