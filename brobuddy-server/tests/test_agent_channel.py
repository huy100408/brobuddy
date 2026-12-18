"""
Unit tests for AgentWebSocketManager and AgentEventBridge.
"""

from __future__ import annotations

import asyncio
import json
import unittest
from unittest.mock import AsyncMock
from brobuddy_core.events import (
    AgentThoughtEvent,
    EventBus,
    SecurityApprovalRequiredEvent,
    VoiceSynthesisEvent,
)
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_server.agent_channel.bridge import AgentEventBridge
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager


class MockWebSocket:
    def __init__(self, host: str = "127.0.0.1") -> None:
        self.sent_texts: list[str] = []
        self.closed = False
        self.client = type("Client", (), {"host": host})()

    async def accept(self, subprotocol=None) -> None:
        pass

    async def send_text(self, text: str) -> None:
        self.sent_texts.append(text)

    async def close(self, code: int = 1000, reason: str = "") -> None:
        self.closed = True


class TestAgentChannel(unittest.IsolatedAsyncioTestCase):

    async def asyncSetUp(self) -> None:
        self.approvals = ApprovalManager()
        self.ws_manager = AgentWebSocketManager(approval_manager=self.approvals)
        self.event_bus = EventBus()
        self.bridge = AgentEventBridge(event_bus=self.event_bus, ws_manager=self.ws_manager)
        self.bridge.attach()

    async def test_empty_result_is_error_not_success(self):
        self.ws_manager.agent = type("Agent", (), {"execute_task": AsyncMock(return_value="")})()
        ws = MockWebSocket()
        await self.ws_manager.connect(ws)
        await self.ws_manager._run_agent_task("hello")
        packets = [json.loads(t) for t in ws.sent_texts]
        self.assertTrue(any(p["type"] == "task_error" for p in packets))
        self.assertFalse(any(p["type"] == "task_completed" for p in packets))

    async def test_task_failure_uses_configured_agent_voice(self):
        narrator = AsyncMock()
        self.ws_manager.agent = type("Agent", (), {
            "execute_task": AsyncMock(side_effect=RuntimeError("Tool failed")),
            "_say": narrator,
        })()
        ws = MockWebSocket()
        await self.ws_manager.connect(ws)
        await self.ws_manager._run_agent_task("check battery")
        # The error already ends with the user's chosen name; never a leftover JARVIS "Sir".
        narrator.assert_awaited_once_with("I couldn't finish that request. Tool failed", "en")
        self.assertFalse(any(json.loads(t)["type"] == "voice" for t in ws.sent_texts))

    async def test_replacement_waits_for_old_cancellation_before_start(self):
        started = asyncio.Event()
        cleaned = asyncio.Event()
        async def run(prompt, language="en"):
            if prompt == "old":
                started.set()
                try:
                    await asyncio.Future()
                finally:
                    await asyncio.sleep(0)
                    cleaned.set()
            self.assertTrue(cleaned.is_set())
            return "new result"
        self.ws_manager.agent = type("Agent", (), {"execute_task": staticmethod(run)})()
        ws = MockWebSocket()
        await self.ws_manager.connect(ws)
        await self.ws_manager.handle_message(ws, {"type": "command", "text": "old"})
        await started.wait()
        await self.ws_manager.handle_message(ws, {"type": "command", "text": "new"})
        await self.ws_manager._current_task
        packets = [json.loads(t) for t in ws.sent_texts]
        cancelled = next(i for i,p in enumerate(packets) if p["type"] == "task_cancelled")
        new_start = next(i for i,p in enumerate(packets) if p.get("command") == "Executing: new")
        self.assertLess(cancelled, new_start)
        self.assertEqual(packets[-2]["summary"], "new result")

    async def test_local_command_and_forget_use_same_history(self):
        calls, forgotten = [], []
        async def run(prompt, language="en", conversation_id=""):
            calls.append(conversation_id)
            return "done"
        self.ws_manager.agent = type("Agent", (), {"execute_task": staticmethod(run),
                                                  "forget_conversation": staticmethod(forgotten.append)})()
        ws = MockWebSocket()
        await self.ws_manager.connect(ws)
        await self.ws_manager.handle_message(ws, {"type": "command", "text": "hi", "conversation_id": "chat-1"})
        await self.ws_manager._current_task
        await self.ws_manager.handle_message(ws, {"type": "forget_conversation", "conversation_id": "chat-1"})
        self.assertEqual(calls, ["chat-1"])
        self.assertEqual(forgotten, calls)

    async def test_command_runs_without_a_session(self):
        ran = []
        async def run(prompt, language="en"):
            ran.append(prompt)
            return "done"
        self.ws_manager.agent = type("Agent", (), {"execute_task": staticmethod(run)})()
        ws = MockWebSocket()
        await self.ws_manager.connect(ws)
        await self.ws_manager.handle_message(ws, {"type": "command", "text": "hi"})
        await self.ws_manager._current_task
        packets = [json.loads(t) for t in ws.sent_texts]
        self.assertFalse(any(p["type"] == "task_error" for p in packets))
        self.assertEqual(ran, ["hi"])

    async def test_agent_ws_manager_handles_approval_response(self) -> None:
        # Create pending approval request
        req = await self.approvals.create_request(
            tool_name="type_text",
            tool_args={"text": "mypassword"},
            severity="CRITICAL",
            reason="Sensitive password entry",
            requires_masked_input=True,
        )

        mock_ws = MockWebSocket()
        await self.ws_manager.connect(mock_ws)  # type: ignore

        # Mobile client sends approval decision
        await self.ws_manager.handle_message(
            mock_ws,  # type: ignore
            {
                "type": "approval_response",
                "request_id": req.request_id,
                "decision": "SECURE_INPUT",
                "secret_value": "super_secret_123",
                "user_note": "Injected securely from iPhone",
            },
        )

        # Check response ack was sent to mobile client
        self.assertTrue(any("approval_ack" in msg for msg in mock_ws.sent_texts))

        # Check request future was resolved
        self.assertTrue(req.future.done())
        decision = req.future.result()
        self.assertEqual(decision.decision, "SECURE_INPUT")
        self.assertEqual(decision.secret, "super_secret_123")

    async def test_bridge_broadcasts_security_approval_event(self) -> None:
        mock_ws = MockWebSocket()
        await self.ws_manager.connect(mock_ws)  # type: ignore

        # Publish SecurityApprovalRequiredEvent on EventBus
        event = SecurityApprovalRequiredEvent(
            request_id="req_test_abc",
            tool_name="execute_shell",
            tool_args={"command": "rm -rf /"},
            severity="CRITICAL",
            reason="Destructive command detected",
        )
        await self.event_bus.publish(event)

        # Find the broadcast packet
        found = False
        for msg in mock_ws.sent_texts:
            data = json.loads(msg)
            if data.get("type") == "approval_required":
                self.assertEqual(data.get("request_id"), "req_test_abc")
                self.assertEqual(data.get("tool_name"), "execute_shell")
                self.assertEqual(data.get("severity"), "CRITICAL")
                found = True
                break
        self.assertTrue(found, "Security approval packet was not broadcast to WebSocket clients")

    async def test_bridge_broadcasts_thought_and_voice_events(self) -> None:
        mock_ws = MockWebSocket()
        await self.ws_manager.connect(mock_ws)  # type: ignore

        # 1. Thought event
        await self.event_bus.publish(AgentThoughtEvent(thought="Analyzing user request..."))

        # 2. Voice event
        await self.event_bus.publish(VoiceSynthesisEvent(text="Hello sir", audio_bytes=b"fake_mp3_bytes"))

        thought_found = False
        voice_found = False
        for msg in mock_ws.sent_texts:
            data = json.loads(msg)
            if data.get("type") == "thought":
                self.assertEqual(data.get("thought"), "Analyzing user request...")
                thought_found = True
            elif data.get("type") == "voice":
                self.assertEqual(data.get("text"), "Hello sir")
                self.assertIsNotNone(data.get("audio"))
                voice_found = True

        self.assertTrue(thought_found)
        self.assertTrue(voice_found)

    async def test_voice_outside_a_run_is_marked_passive(self) -> None:
        # Briefing speech has no run; clients must not go busy or save it to the chat.
        mock_ws = MockWebSocket()
        await self.ws_manager.connect(mock_ws)  # type: ignore
        await self.event_bus.publish(VoiceSynthesisEvent(text="Good morning", audio_bytes=b"x"))
        await self.event_bus.publish(VoiceSynthesisEvent(text="Answer", audio_bytes=b"x", run_id="run-1"))
        voices = [json.loads(t) for t in mock_ws.sent_texts if json.loads(t).get("type") == "voice"]
        self.assertEqual([v.get("passive", False) for v in voices], [True, False])

    async def test_interrupt_stops_speech_without_cancelling_the_task(self) -> None:
        from brobuddy_core.events import VoiceInterruptedEvent
        bus = self.event_bus

        async def publish_interrupt():
            await bus.publish(VoiceInterruptedEvent())

        class Agent:
            interrupt_speech = AsyncMock(side_effect=publish_interrupt)

        self.ws_manager.agent = Agent()
        running = asyncio.create_task(asyncio.sleep(10))
        self.ws_manager._current_task = running
        ws = MockWebSocket()
        await self.ws_manager.connect(ws)
        await self.ws_manager.handle_message(ws, {"type": "interrupt"})
        Agent.interrupt_speech.assert_awaited_once()
        self.assertFalse(running.cancelled())
        self.assertIn("voice_interrupted", [json.loads(t)["type"] for t in ws.sent_texts])
        running.cancel()

    async def test_point_at_element_result_publishes_pointer(self):
        from brobuddy_core.events import ToolResultEvent
        seen = []
        self.event_bus.subscribe("pointer", lambda e: seen.append(e.payload))
        pointer = {"x": 10, "y": 20, "label": "Refresh", "duration": 4, "display_id": 1,
                   "image_width": 100, "image_height": 100, "origin_x": 0, "origin_y": 0,
                   "screen_width": 100, "screen_height": 100}
        await self.event_bus.publish(ToolResultEvent(tool_name="point_at_element", result={
            "status": "pointed", "pointer": pointer, "element": {"role": "AXButton", "title": "Refresh"}}))
        self.assertEqual(seen, [pointer])

    async def test_click_tool_results_do_not_replay_a_pointer(self):
        from brobuddy_core.events import ToolResultEvent
        seen = []
        self.event_bus.subscribe("pointer", lambda e: seen.append(e.payload))
        for tool in ("click_element", "click_point"):
            await self.event_bus.publish(ToolResultEvent(tool_name=tool, result={
                "status": "clicked", "x": 1, "y": 2,
                "pointer": {"x": 1, "y": 2, "click": True}}))
        self.assertEqual(seen, [])


if __name__ == "__main__":
    unittest.main()
