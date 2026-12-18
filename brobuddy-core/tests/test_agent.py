"""
Automated unit tests for BroBuddyAgent loop, multimodal prompt assembly, and tool dispatch.
"""

import asyncio
import json
import tempfile
import unittest
from unittest.mock import AsyncMock, Mock
from pathlib import Path
from brobuddy_core.agent import BroBuddyAgent
from brobuddy_core.config import BroBuddyCoreConfig
from brobuddy_core.events import EventBus
from brobuddy_core.screen import ScreenFrame, ScreenVisionPipeline
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_core.tools import create_default_registry
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer


class MockScreenPipeline(ScreenVisionPipeline):
    def capture_full_screen(self) -> ScreenFrame:
        return ScreenFrame(image=None, width=1920, height=1080, timestamp=100.0, raw_png_bytes=b"fake_png")

    def encode_for_vision(self, frame: ScreenFrame, max_dimension: int = 1280, quality: int = 80):
        return "aW1hZ2VfZGF0YQ==", "image/jpeg"


class TestBroBuddyAgent(unittest.IsolatedAsyncioTestCase):

    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.audit_path = Path(self.temp_dir.name) / "audit.jsonl"

        self.config = BroBuddyCoreConfig()
        self.tools = create_default_registry()
        self.policy = SecurityPolicy(strict_mode=False, auto_approve_reads=True)
        self.approvals = ApprovalManager()
        self.audit = AuditLogger(log_path=self.audit_path)
        self.event_bus = EventBus()
        self.gatekeeper = SecurityGatekeeper(
            policy=self.policy,
            approvals=self.approvals,
            audit=self.audit,
            event_bus=self.event_bus,
        )
        self.screen = MockScreenPipeline()
        self.speech = GoogleSpeechSynthesizer()
        async def mock_speak(text: str) -> bytes:
            return b"mock_speech_bytes"
        self.speech.speak = mock_speak  # type: ignore
        self.speech.synthesize_to_bytes = AsyncMock(return_value=b"mock_wav")

        self.agent = BroBuddyAgent(
            config=self.config,
            tools=self.tools,
            gatekeeper=self.gatekeeper,
            screen=self.screen,
            speech=self.speech,
            event_bus=self.event_bus,
        )

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    async def test_agent_executes_tool_and_returns_response(self) -> None:
        call_count = 0

        # Mock the bridge call
        async def mock_call_bridge(messages, system_prompt=None):
            nonlocal call_count
            call_count += 1
            if call_count == 1:
                # First turn: LLM calls read_file tool
                return {
                    "choices": [
                        {
                            "message": {
                                "role": "assistant",
                                "content": "I will read the file.",
                                "tool_calls": [
                                    {
                                        "id": "call_123",
                                        "type": "function",
                                        "function": {
                                            "name": "list_directory",
                                            "arguments": json.dumps({"path": self.temp_dir.name}),
                                        },
                                    }
                                ],
                            }
                        }
                    ]
                }
            else:
                # Second turn: LLM receives tool result and provides final text
                return {
                    "choices": [
                        {
                            "message": {
                                "role": "assistant",
                                "content": "The directory has been verified.",
                            }
                        }
                    ]
                }

        self.agent._call_bridge = mock_call_bridge  # type: ignore

        # Subscribe to thoughts
        thoughts = []
        self.event_bus.subscribe("agent_thought", lambda ev: thoughts.append(ev.thought))

        final_answer = await self.agent.execute_task("List files in the folder")
        self.assertEqual(final_answer, "The directory has been verified.")
        self.assertEqual(call_count, 2)
        self.assertIn("I will read the file.", thoughts)

    async def test_clock_uses_safe_tool_without_provider_or_screenshot(self):
        self.agent._call_bridge = AsyncMock(side_effect=AssertionError("provider used"))
        self.agent.screen.capture_full_screen = Mock(side_effect=AssertionError("screenshot used"))
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        self.agent.tools.execute = AsyncMock(return_value={"ok": True, "local": "2026-11-09 13:45:00"})
        voices = []
        self.event_bus.subscribe("voice_synthesis", lambda e: voices.append(e))
        answer = await self.agent.execute_task("BroBuddy, check the time")
        self.assertIn("13:45:00", answer)
        # No "Checking the time now" narration: the only speech is the answer.
        self.assertEqual(len(voices), 1)
        self.assertIn("13:45:00", voices[0].text)
        self.assertEqual(voices[0].audio_bytes, b"mock_wav")
        self.assertTrue(all(v.audio_bytes == b"mock_wav" for v in voices))
        self.agent.gatekeeper.verify_action.assert_awaited_once()
        self.agent.tools.execute.assert_awaited_once_with("get_date_time", {})
        self.agent._call_bridge.assert_not_awaited()

    async def test_narration_falls_back_only_on_synthesis_failure(self):
        voices = []
        self.event_bus.subscribe("voice_synthesis", lambda e: voices.append(e))
        self.speech.synthesize_to_bytes.side_effect = RuntimeError("TTS unavailable")
        await self.agent._say("Checking now, Sir.", "en")
        self.speech.synthesize_to_bytes.assert_awaited_once_with("Checking now, Sir.", language="en")
        self.assertIsNone(voices[0].audio_bytes)

    async def test_cancelled_narration_emits_no_stale_fallback(self):
        self.speech.synthesize_to_bytes.side_effect = asyncio.CancelledError
        voices = []
        self.event_bus.subscribe("voice_synthesis", lambda e: voices.append(e))
        with self.assertRaises(asyncio.CancelledError):
            await self.agent._say("Checking now, Sir.", "en")
        self.assertEqual(voices, [])

    def test_clock_match_does_not_swallow_other_commands(self):
        for text in ("check the time and open Safari", "what time is it in Tokyo", "set time to 4", "date my files"):
            self.assertFalse(self.agent._is_clock_request(text), text)
        for text in ("what time is it?", "BroBuddy, check the time now Sir.", "mấy giờ rồi?"):
            self.assertTrue(self.agent._is_clock_request(text), text)

    async def test_empty_response_retries_then_errors_and_rolls_back(self):
        self.agent._call_bridge = AsyncMock(return_value={"choices": []})
        with self.assertRaisesRegex(RuntimeError, "no answer"):
            await self.agent.execute_task("hello")
        self.assertEqual(self.agent._call_bridge.await_count, 2)
        self.assertEqual(self.agent.messages, [])

    async def test_cancel_rolls_back_partial_turn(self):
        entered = asyncio.Event()
        async def wait(*args):
            entered.set()
            await asyncio.Future()
        self.agent._call_bridge = wait
        task = asyncio.create_task(self.agent.execute_task("hello"))
        await entered.wait()
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task
        self.assertEqual(self.agent.messages, [])

    async def test_both_protocols_batch_results_and_remove_old_images(self):
        for protocol in ("openai", "anthropic"):
            self.config.bridge.format = protocol
            self.agent.messages = []
            calls = [{"id": "one", "name": "take_screenshot", "args": {}},
                     {"id": "two", "name": "list_directory", "args": {}}]
            if protocol == "anthropic":
                first = {"content": [{"type": "tool_use", "id": c["id"], "name": c["name"], "input": c["args"]} for c in calls]}
                final = {"content": [{"type": "text", "text": "Done, Sir."}]}
            else:
                first = {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [
                    {"id": c["id"], "type": "function", "function": {"name": c["name"], "arguments": "{}"}} for c in calls]}}]}
                final = {"choices": [{"message": {"role": "assistant", "content": "Done, Sir."}}]}
            count = 0
            async def respond(messages, system=None):
                nonlocal count
                count += 1
                if count == 1:
                    return first
                if protocol == "anthropic":
                    self.assertEqual(len(messages[-1]["content"]), 2)
                    self.assertEqual(messages[-1]["content"][0]["content"][1]["type"], "image")
                else:
                    self.assertEqual([m["role"] for m in messages[-3:]], ["tool", "tool", "user"])
                    self.assertEqual(messages[-1]["content"][0]["type"], "image_url")
                return final
            self.agent._call_bridge = respond
            self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
            self.agent.tools.execute = AsyncMock(side_effect=[{"status": "captured", "image_base64": "ZmFrZQ==", "mime_type": "image/jpeg"}, []])
            await self.agent.execute_task("inspect the screen")
            self.assertNotIn("ZmFrZQ==", json.dumps(self.agent.messages))

    async def test_tool_failure_preserves_structured_hud(self):
        first = {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [{
            "id": "fail", "type": "function", "function": {"name": "list_directory", "arguments": "{}"}}]}}]}
        self.agent._call_bridge = AsyncMock(side_effect=[first, {"choices": [{"message": {"role": "assistant", "content": "Failed, Sir."}}]}])
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        result = {"ok": False, "hud": {"content": "x" * 6000}}
        self.agent.tools.execute = AsyncMock(return_value=result)
        events = []
        self.event_bus.subscribe("tool_result", lambda e: events.append(e))
        await self.agent.execute_task("list files")
        self.assertTrue(events[0].is_error)
        self.assertEqual(events[0].result, result)

    async def test_history_keeps_complete_recent_tasks_only(self):
        self.agent._call_bridge = AsyncMock(return_value={"choices": [{"message": {"role": "assistant", "content": "OK"}}]})
        for i in range(10):
            await self.agent.execute_task(f"hello {i}")
        self.assertEqual(len(self.agent.messages), 14)  # six previous tasks plus this one (history.KEEP_TURNS)
        self.assertEqual(self.agent.messages[0]["role"], "user")

    async def test_each_conversation_keeps_its_own_history(self):
        seen = []
        async def reply(messages, system_prompt=None):
            seen.append([m["content"] for m in messages if m["role"] == "user"])
            return {"choices": [{"message": {"role": "assistant", "content": "OK"}}]}
        self.agent._call_bridge = reply
        await self.agent.execute_task("default chat")
        await self.agent.execute_task("first in A", conversation_id="a")
        await self.agent.execute_task("first in B", conversation_id="b")
        await self.agent.execute_task("second in A", conversation_id="a")
        self.assertEqual(seen[2], ["first in B"])
        self.assertEqual(seen[3], ["first in A", "second in A"])
        self.assertEqual([m["content"] for m in self.agent.messages if m["role"] == "user"], ["default chat"])
        self.agent.forget_conversation("a")
        await self.agent.execute_task("after delete", conversation_id="a")
        self.assertEqual(seen[-1], ["after delete"])

    async def test_denied_clock_action_never_reads_clock_or_claims_success(self):
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(False, "Denied", {}))
        self.agent.tools.execute = AsyncMock()
        self.agent._call_bridge = AsyncMock(return_value={"choices": [{"message": {
            "role": "assistant", "content": "The clock action was denied, Sir."}}]})
        with self.assertRaisesRegex(RuntimeError, "denied"):
            await self.agent.execute_task("check the time")
        self.agent.tools.execute.assert_not_awaited()

    async def test_iteration_limit_is_an_error_not_completion(self):
        self.agent._call_bridge = AsyncMock(return_value={"choices": [{"message": {"role": "assistant", "tool_calls": [{
            "id": "repeat", "type": "function", "function": {"name": "list_directory", "arguments": "{}"}}]}}]})
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        self.agent.tools.execute = AsyncMock(return_value=[])
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            await self.agent.execute_task("keep listing")
        self.assertEqual(self.agent.tools.execute.await_count, 15)
        self.assertEqual(self.agent.messages, [])

    async def test_configured_iteration_limit_is_honored(self):
        self.config.harness.max_iterations = 2
        self.agent._call_bridge = AsyncMock(return_value={"choices": [{"message": {"role": "assistant", "tool_calls": [{
            "id": "repeat", "type": "function", "function": {"name": "list_directory", "arguments": "{}"}}]}}]})
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        self.agent.tools.execute = AsyncMock(return_value=[])
        with self.assertRaisesRegex(RuntimeError, "2-step limit"):
            await self.agent.execute_task("keep listing")
        self.assertEqual(self.agent.tools.execute.await_count, 2)

    async def test_tool_timeout_is_after_gatekeeper_approval(self):
        self.config.harness.tool_timeout_seconds = 1
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        async def slow_tool(*args, **kwargs):
            await asyncio.sleep(5)
        self.agent.tools.execute = AsyncMock(side_effect=slow_tool)
        result = await self.agent._execute_with_progress("list_directory", {}, "en")
        self.assertEqual(result["status"], "timeout")

    async def test_full_tool_path_gates_before_timeout_and_reports_failure(self):
        self.config.harness.tool_timeout_seconds = 1
        first = {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [{
            "id": "slow", "type": "function", "function": {"name": "list_directory", "arguments": "{}"}}]}}]}
        final = {"choices": [{"message": {"role": "assistant", "content": "Timed out"}}]}
        self.agent._call_bridge = AsyncMock(side_effect=[first, final])
        order = []

        async def approve(*args, **kwargs):
            order.append("gatekeeper")
            return True, None, {}

        async def slow_tool(*args, **kwargs):
            order.append("execute")
            await asyncio.sleep(5)

        self.agent.gatekeeper.verify_action = AsyncMock(side_effect=approve)
        self.agent.tools.execute = AsyncMock(side_effect=slow_tool)
        results = []
        self.event_bus.subscribe("tool_result", lambda event: results.append(event))

        answer = await self.agent.execute_task("list files")
        self.assertEqual(answer, "Timed out")
        self.assertEqual(order, ["gatekeeper", "execute"])
        self.assertTrue(results[0].is_error)
        self.assertEqual(results[0].result["status"], "timeout")
        self.agent.gatekeeper.verify_action.assert_awaited_once()
        self.agent.tools.execute.assert_awaited_once()

    async def test_configured_tool_output_bound_is_used(self):
        self.config.harness.max_tool_output_bytes = 7
        first = {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [{
            "id": "output", "type": "function", "function": {"name": "list_directory", "arguments": "{}"}}]}}]}
        final = {"choices": [{"message": {"role": "assistant", "content": "Done"}}]}
        self.agent._call_bridge = AsyncMock(side_effect=[first, final])
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        self.agent.tools.execute = AsyncMock(return_value={"ok": True, "output": "0123456789"})
        await self.agent.execute_task("list files")
        tool_messages = [message for message in self.agent.messages if message.get("role") == "tool"]
        self.assertEqual(tool_messages[-1]["content"], '{"ok": '[:7])

    async def test_run_finished_has_correlation_and_single_terminal_event(self):
        events = []
        self.event_bus.subscribe("run_finished", lambda event: events.append(event))
        self.agent._call_bridge = AsyncMock(return_value={"choices": [{"message": {"role": "assistant", "content": "Done"}}]})
        answer = await self.agent.execute_task("hello", conversation_id="test-run")
        self.assertEqual(answer, "Done")
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].reason, "completed")
        self.assertTrue(events[0].run_id)
        self.assertEqual(events[0].conversation_id, "test-run")
        self.assertGreater(events[0].sequence, 0)

    async def test_malformed_tool_args_do_not_execute(self):
        self.agent._call_bridge = AsyncMock(return_value={"choices": [{"message": {"role": "assistant", "tool_calls": [{
            "id": "bad", "function": {"name": "delete_file", "arguments": "[]"}}]}}]})
        self.agent.tools.execute = AsyncMock()
        with self.assertRaisesRegex(RuntimeError, "arguments"):
            await self.agent.execute_task("delete file")
        self.agent.tools.execute.assert_not_awaited()
        self.assertEqual(self.agent.messages, [])


class TestProviderPath(TestBroBuddyAgent):
    """Local server-owned provider selection and wire format."""

    def _client(self, replies):
        calls = []

        class Client:
            protocol = "openai"

            async def generate(client_self, messages, system, tools=None, max_tokens=4096):
                calls.append({"messages": messages, "system": system, "tools": tools})
                return replies[len(calls) - 1]
        return Client(), calls

    async def test_provider_tool_loop_uses_openai_shapes_and_drops_reasoning(self) -> None:
        self.config.bridge.format = "openai"
        first = {"choices": [{"message": {
            "role": "assistant", "content": None, "reasoning_content": "secret chain of thought",
            "tool_calls": [{"id": "c1", "type": "function",
                            "function": {"name": "take_screenshot", "arguments": "{}"}}]}}]}
        final = {"choices": [{"message": {"role": "assistant", "content": "Done, Sir.",
                                          "reasoning_content": "more thoughts"}}]}
        client, calls = self._client([first, final])
        self.agent.gatekeeper.verify_action = AsyncMock(return_value=(True, None, {}))
        self.agent.tools.execute = AsyncMock(return_value={
            "status": "captured", "image_base64": "ZmFrZQ==", "mime_type": "image/jpeg"})
        self.agent.provider_factory = lambda: client
        answer = await self.agent.execute_task("inspect the screen")
        self.assertIn("Done", answer)
        self.assertEqual(len(calls), 2)
        self.assertTrue(all(t["type"] == "function" for t in calls[0]["tools"]))
        second = calls[1]["messages"]
        self.assertEqual([m["role"] for m in second[-4:]], ["user", "assistant", "tool", "user"])
        self.assertEqual(second[-3]["tool_calls"][0]["id"], "c1")
        self.assertEqual(second[-2]["tool_call_id"], "c1")
        self.assertEqual(second[-1]["content"][0]["type"], "image_url")
        self.assertNotIn("reasoning_content", json.dumps(self.agent.messages))
        self.assertNotIn("ZmFrZQ==", json.dumps(self.agent.messages))

    async def test_prompt_threads_vietnamese_prefix_and_pronouns(self) -> None:
        self.config.voice.language = "vi"
        self.config.voice.user_name = "Huy"
        self.config.voice.vi_address_prefix = "Anh"
        self.config.voice.honorific = "Commander"
        self.config.voice.pronouns = "they/them"
        captured = {}

        async def mock_call_bridge(messages, system_prompt=None):
            captured["system_prompt"] = system_prompt
            return {"choices": [{"message": {"role": "assistant", "content": "Chào Anh Huy."}}]}

        self.agent._call_bridge = AsyncMock(side_effect=mock_call_bridge)
        await self.agent.execute_task("xin chào", "vi")
        prompt = captured["system_prompt"]
        self.assertIn("Anh Huy", prompt)
        self.assertIn("they/them", prompt)
        self.assertNotIn("Commander", prompt)

    async def test_prompt_threads_english_address_and_pronouns(self) -> None:
        self.config.voice.language = "en"
        self.config.voice.honorific = "Commander"
        self.config.voice.pronouns = "she/her"
        captured = {}

        async def mock_call_bridge(messages, system_prompt=None):
            captured["system_prompt"] = system_prompt
            return {"choices": [{"message": {"role": "assistant", "content": "Ready."}}]}

        self.agent._call_bridge = AsyncMock(side_effect=mock_call_bridge)
        await self.agent.execute_task("hello", "en")
        prompt = captured["system_prompt"]
        self.assertIn("Commander", prompt)
        self.assertIn("she/her", prompt)


if __name__ == "__main__":
    unittest.main()


class TestSafeMode(TestBroBuddyAgent):
    def test_safe_mode_offers_only_simple_tools(self) -> None:
        from brobuddy_core.agent import SAFE_MODE_TOOLS
        self.config.safe_mode = True
        offered = {t["function"]["name"] for t in self.agent._tool_schemas("openai")}
        self.assertTrue(offered)
        self.assertTrue(offered <= SAFE_MODE_TOOLS)
        for risky in ("execute_shell", "read_file", "take_screenshot", "type_text", "list_reminders"):
            self.assertNotIn(risky, offered)

    async def test_safe_mode_blocks_local_commands_that_touch_files(self) -> None:
        self.config.safe_mode = True
        with self.assertRaisesRegex(RuntimeError, "Safe Mode"):
            await self.agent.execute_task("list my downloads")
