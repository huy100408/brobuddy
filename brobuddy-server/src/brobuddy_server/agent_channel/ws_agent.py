"""
Bidirectional agent control WebSocket channel (/ws/agent).
Handles real-time commands, voice synthesis streaming, agent thought logs,
and Human-in-the-Loop (HITL) Security Gatekeeper approval interactions.
"""

from __future__ import annotations

import asyncio
import json
import logging
from pathlib import Path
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


def _status_mode() -> str:
    from brobuddy_core.guide.modes import STORE
    return STORE.status_mode()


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
            "mode": _status_mode(),
            "approval_mode": self._approval_mode(),
        }
        await websocket.send_text(json.dumps(status_msg))

    def _approval_mode(self) -> str:
        return getattr(getattr(self.agent, "gatekeeper", None), "approval_mode", "auto")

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
        if payload.get("type") == "status" and "mode" not in payload:
            payload = {**payload, "mode": _status_mode()}  # wave 2: every status carries the run mode
        if payload.get("type") == "status" and "approval_mode" not in payload:
            payload = {**payload, "approval_mode": self._approval_mode()}  # wave 5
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
        from brobuddy_server.agent_channel import guide_ws
        if msg_type in guide_ws.GUIDE_MESSAGES:  # wave 2 guide mode and walkthroughs
            await guide_ws.handle(self, websocket, msg_type, data)
            return
        from brobuddy_server.agent_channel import fast_ws
        if msg_type in fast_ws.FAST_MESSAGES:  # wave 5 speed setting and act-while-talking
            await fast_ws.handle(self, websocket, msg_type, data)
            return

        # 1. Text Command from User
        if msg_type == "command":
            command_text = str(data.get("text", "")).strip()
            language = str(data.get("language", "")).strip().lower()[:2] or "en"
            if language not in ("en", "vi"):
                language = "en"
            conversation_id = _conversation_id(data)
            shown = None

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

            # Wave 3: files the user dropped on BroBuddy (paths). Only this Mac's own app may name local
            # paths; a paired phone must never make the Mac read its files.
            if data.get("documents"):
                from brobuddy_server.auth import MASTER
                if getattr(websocket.state, "auth_kind", None) != MASTER:
                    await websocket.send_text(json.dumps({"type": "error", "message": "Only the BroBuddy app on this Mac can share its files."}))
                    return
                blocks = await self.read_documents(data.get("documents"), language)
                if not blocks and not command_text:
                    return
                directive = command_text or ("Tóm tắt tài liệu này, có ghi số trang." if language == "vi"
                                             else "Summarize this document with page citations.")
                if blocks:
                    shown = directive  # the status line shows the question, not pages of document text
                    command_text = "\n\n".join(blocks) + "\n\nUser Directive: " + directive

            if not command_text:
                await websocket.send_text(json.dumps({"type": "error", "message": "Empty command text"}))
                return

            if not self.agent:
                await websocket.send_text(json.dumps({"type": "error", "message": "Agent core not initialized"}))
                return

            if shown is None and not data.get("documents"):
                from brobuddy_server.agent_channel import fast_ws
                command_text, shown = await fast_ws.adjust_command(self, command_text, language)
            async with self._dispatch_lock:
                await self._cancel_current()
                pause = self._pause()
                if pause is not None:
                    pause.reset()  # a new command starts unpaused; only input after it counts
                # No old task may emit idle after the replacement starts.
                self._current_task = asyncio.create_task(
                    self._run_agent_task(command_text, language, conversation_id, data.get("mode"), shown=shown))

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

        # 3a'. Wave 2: the Mac app saw real (non-BroBuddy) user input, answered a "show me first" preview,
        # or asked to resume / reconfigure the pause. Fire-and-forget: no reply.
        elif msg_type == "user_activity":
            pause = self._pause()
            if pause is not None:
                await pause.note_activity(str(data.get("kind", "")), data.get("distance"))
        elif msg_type == "resume":
            pause = self._pause()
            if pause is not None:
                await pause.resume("user")
        elif msg_type == "pause_config":
            pause = self._pause()
            if pause is not None:
                pause.configure(quiet_s=data.get("quiet_s"), enabled=data.get("enabled"))
        elif msg_type == "set_approval_mode":
            # Wave 5: Auto / Safe / Full Control. Only this Mac's own app may change it.
            from brobuddy_server.auth import MASTER
            settings = getattr(self.server_state, "provider_settings", None)
            mode = data.get("mode")
            if getattr(websocket.state, "auth_kind", None) != MASTER:
                await websocket.send_text(json.dumps({"type": "error", "message": "Only the BroBuddy app on this Mac can change the approval mode."}))
            elif settings is None or mode not in ("auto", "safe", "full"):
                await websocket.send_text(json.dumps({"type": "error", "message": "Unknown approval mode."}))
            else:
                try:
                    settings.set_approval_mode(mode)
                except Exception:
                    logger.exception("set_approval_mode failed")
                    await websocket.send_text(json.dumps({"type": "error", "message": "Could not save the approval mode."}))
                else:
                    await self.broadcast_json({"type": "approval_mode", "approval_mode": mode})
        elif msg_type == "preview_response":
            gatekeeper = getattr(self.agent, "gatekeeper", None)
            preview = getattr(gatekeeper, "preview", None)
            if preview is not None:
                preview.resolve(data.get("preview_id"), data.get("decision"))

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

    def _pause(self) -> Optional[Any]:
        """The gatekeeper's PauseController, told whether a task is running (activity only pauses a run)."""
        pause = getattr(getattr(self.agent, "gatekeeper", None), "pause", None)
        if pause is not None and pause.is_running is None:
            def running() -> bool:
                task = self._current_task
                if task is not None and not task.done():
                    return True
                fn = getattr(self.agent, "running_tasks", None)
                return bool(fn and fn())
            pause.is_running = running
        return pause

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

        # 0. A paused task or a preview waiting for an answer must not outlive the stop.
        gatekeeper = getattr(self.agent, "gatekeeper", None)
        for part, method in ((getattr(gatekeeper, "pause", None), "reset"), (getattr(gatekeeper, "preview", None), "cancel_all")):
            if part is not None:
                try:
                    getattr(part, method)()
                except Exception:
                    logger.exception("stop_all: clearing %s failed", method)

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

        # 3b. A walkthrough and the screen watcher (abandoned "stopped"; the capture badge ends).
        guide = getattr(self.agent, "guide", None)
        if guide is not None:
            try:
                await asyncio.wait_for(guide.stop_all(), 0.2)
            except Exception:
                logger.exception("stop_all: stopping the walkthrough failed")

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

    async def read_documents(self, items: Any, language: str) -> list:
        """Extract dropped files locally; broadcast a card per file. Returns prompt blocks."""
        from brobuddy_core import documents
        blocks: list = []
        if not isinstance(items, list):
            return blocks
        for item in items[:3]:
            path = item.get("path") if isinstance(item, dict) else None
            try:
                doc = await asyncio.to_thread(documents.extract, path if isinstance(path, str) else "")
            except documents.DocumentError as error:
                if error.code == "image" and isinstance(path, str):
                    blocks.append(f"--- [ATTACHED IMAGE: {path}] Look at it with read_image. ---")
                    continue
                await self.broadcast_json({"type": "document_reading", "status": "refused", "code": error.code,
                                           "name": Path(str(path or "")).name[:120],
                                           "message": str(error)})
                continue
            from brobuddy_core import knowledge
            knowledge.note_tool_result("read_document", {"path": doc.path}, {"ok": True})
            await self.broadcast_json({"type": "document_reading", "status": "reading", **doc.card()})
            blocks.append(documents.prompt_block(doc))
        return blocks

    async def _cancel_current(self) -> None:
        task = self._current_task
        if task and not task.done():
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        self._current_task = None

    async def _run_agent_task(self, prompt: str, language: str = "en", conversation_id: str = "",
                              mode: Any = None, shown: Optional[str] = None) -> None:
        """Run agent task and broadcast result or error."""
        try:
            label = f"Executing: {shown if shown is not None else prompt}"
            await self.broadcast_json({"type": "status", "status": "thinking", "command": label, "detail": label})
            kwargs: Dict[str, Any] = {"language": language}
            if conversation_id:
                kwargs["conversation_id"] = conversation_id
            from brobuddy_core.guide.modes import normalize
            if normalize(mode):
                kwargs["mode"] = normalize(mode)  # this command only; the chat's mode is unchanged
            final_answer = await self.agent.execute_task(prompt, **kwargs)
            if not final_answer or not str(final_answer).strip():
                raise RuntimeError("The agent returned no result. The task did not complete.")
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
            failure_text = (("Tôi chưa làm được yêu cầu này. " if language == "vi" else "I couldn't finish that request. ")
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
