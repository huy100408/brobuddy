"""Streaming provider replies, sentence-by-sentence speech and barge-in."""

import asyncio
import json
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import AsyncMock

from brobuddy_core.agent import BroBuddyAgent
from brobuddy_core.config import BroBuddyCoreConfig
from brobuddy_core.events import EventBus
from brobuddy_core.provider import ProviderClient, _StreamAccumulator
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_core.tools import create_default_registry
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
from brobuddy_core.voice.streaming import SentenceSegmenter


class TestSentenceSegmenter(unittest.TestCase):
    def test_emits_each_sentence_once_it_ends(self) -> None:
        seg = SentenceSegmenter()
        self.assertEqual(seg.feed("It is sunny in Hanoi"), [])
        self.assertEqual(seg.feed(" today. Expect rain"), ["It is sunny in Hanoi today."])
        self.assertEqual(seg.feed(" later."), [])  # no whitespace yet: may still continue
        self.assertEqual(seg.flush(), ["Expect rain later."])

    def test_short_pieces_numbers_and_markup_stay_together(self) -> None:
        seg = SentenceSegmenter()
        out = seg.feed("Sure. Version 3.5 is **out** now. 1. Open the app\n")
        self.assertEqual(out, ["Sure. Version 3.5 is out now.", "1. Open the app"])

    def test_sentence_ending_in_a_number_is_a_boundary(self) -> None:
        seg = SentenceSegmenter()
        self.assertEqual(seg.feed("Your battery is at 82. It should last"), ["Your battery is at 82."])

    def test_long_text_without_punctuation_is_capped(self) -> None:
        seg = SentenceSegmenter()
        out = seg.feed("word " * 100)
        self.assertTrue(out and all(len(piece) <= 280 for piece in out))


class TestStreamAccumulator(unittest.TestCase):
    def test_openai_text_and_tool_call_deltas(self) -> None:
        acc = _StreamAccumulator("openai")
        self.assertEqual(acc.feed({"choices": [{"delta": {"content": "Checking"}}]}), ("Checking", False))
        _, started = acc.feed({"choices": [{"delta": {"tool_calls": [
            {"index": 0, "id": "c1", "function": {"name": "get_weather", "arguments": '{"ci'}}]}}]})
        self.assertTrue(started)
        acc.feed({"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": 'ty": "Hanoi"}'}}]},
                               "finish_reason": "tool_calls"}]})
        msg = acc.result()["choices"][0]["message"]
        self.assertEqual(msg["content"], "Checking")
        self.assertEqual(msg["tool_calls"][0]["id"], "c1")
        self.assertEqual(json.loads(msg["tool_calls"][0]["function"]["arguments"]), {"city": "Hanoi"})

    def test_anthropic_blocks(self) -> None:
        acc = _StreamAccumulator("anthropic")
        for chunk in [
            {"type": "message_start", "message": {"id": "m1", "role": "assistant", "content": []}},
            {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
            {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "On it."}},
            {"type": "content_block_start", "index": 1, "content_block": {"type": "tool_use", "id": "t1", "name": "x", "input": {}}},
            {"type": "content_block_delta", "index": 1, "delta": {"type": "input_json_delta", "partial_json": '{"a": 1}'}},
            {"type": "message_delta", "delta": {"stop_reason": "tool_use"}},
        ]:
            acc.feed(chunk)
        data = acc.result()
        self.assertEqual(data["stop_reason"], "tool_use")
        self.assertEqual(data["content"][0], {"type": "text", "text": "On it."})
        self.assertEqual(data["content"][1]["input"], {"a": 1})


class _SSEHandler(BaseHTTPRequestHandler):
    body = b""
    content_type = "text/event-stream"
    seen: list = []

    def do_POST(self) -> None:  # noqa: N802
        self.seen.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        self.send_response(200)
        self.send_header("Content-Type", self.content_type)
        self.end_headers()
        self.wfile.write(self.body)

    def log_message(self, *args) -> None:
        pass


class TestProviderStream(unittest.IsolatedAsyncioTestCase):
    async def _serve(self, body: bytes, content_type: str = "text/event-stream"):
        handler = type("H", (_SSEHandler,), {"body": body, "content_type": content_type, "seen": []})
        server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return ProviderClient(f"http://127.0.0.1:{server.server_port}/v1", "openai", "m", "k", timeout=5), handler

    async def test_openai_sse_reports_deltas_and_returns_generate_shape(self) -> None:
        events = [{"choices": [{"delta": {"content": part}}]} for part in ("Hello ", "there.")]
        body = "".join(f"data: {json.dumps(e)}\n\n" for e in events) + "data: [DONE]\n\n"
        client, handler = await self._serve(body.encode())
        deltas = []
        data = await client.generate_stream([{"role": "user", "content": "hi"}], "sys", on_text=deltas.append)
        self.assertEqual(deltas, ["Hello ", "there."])
        self.assertEqual(data["choices"][0]["message"]["content"], "Hello there.")
        self.assertIs(handler.seen[0]["stream"], True)

    async def test_plain_json_answer_still_works(self) -> None:
        reply = {"choices": [{"message": {"role": "assistant", "content": "OK"}}]}
        client, _ = await self._serve(json.dumps(reply).encode(), "application/json")
        deltas = []
        self.assertEqual(await client.generate_stream([], "s", on_text=deltas.append), reply)
        self.assertEqual(deltas, [])


class _StreamingClient(ProviderClient):
    """A provider that streams scripted deltas, pausing so speech can start mid-reply."""

    def __init__(self, deltas, final, tool_at=None, pause_at=None):
        super().__init__("http://127.0.0.1:9/v1", "openai", "m")
        self.deltas, self.final, self.tool_at, self.pause_at = deltas, final, tool_at, pause_at
        self.voice_before_end = 0
        self.events = None

    async def generate_stream(self, messages, system, tools=None, max_tokens=4096, on_text=None, on_tool=None):
        for index, delta in enumerate(self.deltas):
            if index == self.tool_at and on_tool:
                on_tool()
            on_text(delta)
            await asyncio.sleep(0.6 if index == self.pause_at else 0.01)
        await asyncio.sleep(0.05)
        self.voice_before_end = sum(1 for e in self.events if e.event_type == "voice_synthesis")
        return self.final


class TestAgentStreamingSpeech(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.config = BroBuddyCoreConfig()
        self.bus = EventBus()
        self.events = []
        self.bus.subscribe_all(lambda e: self.events.append(e))
        gatekeeper = SecurityGatekeeper(policy=SecurityPolicy(strict_mode=False, auto_approve_reads=True),
                                        approvals=ApprovalManager(), audit=AuditLogger(log_path=Path(temp.name) / "audit.jsonl"), event_bus=self.bus)
        self.speech = GoogleSpeechSynthesizer()
        self.speech.synthesize_to_bytes = AsyncMock(return_value=b"wav")
        self.agent = BroBuddyAgent(config=self.config, tools=create_default_registry(), gatekeeper=gatekeeper,
                                 screen=None, speech=self.speech, event_bus=self.bus)

    def _voices(self):
        return [e.text for e in self.events if e.event_type == "voice_synthesis"]

    async def test_speaks_while_streaming_in_order_without_repeating(self) -> None:
        text = "The weather in Hanoi is warm today. Expect light rain this evening. Bring an umbrella."
        client = _StreamingClient([w + " " for w in text.split()],
                                  {"choices": [{"message": {"role": "assistant", "content": text}}]})
        client.events = self.events
        self.agent.provider_factory = lambda: client
        self.assertEqual(await self.agent.execute_task("weather"), text)
        self.assertEqual(self._voices(), ["The weather in Hanoi is warm today.",
                                          "Expect light rain this evening.", "Bring an umbrella."])
        self.assertGreaterEqual(client.voice_before_end, 1)  # speech began before the reply ended

    async def test_two_sentence_reply_starts_speaking_before_it_ends(self) -> None:
        # The last sentence never "completes" mid-stream, so the first must not wait for it.
        text = "It is 31 degrees and sunny in Hanoi. Expect rain after five."
        deltas = ["It is 31 degrees and sunny in Hanoi. ", "Expect rain ", "after five."]
        client = _StreamingClient(deltas, {"choices": [{"message": {"role": "assistant", "content": text}}]}, pause_at=1)
        client.events = self.events
        self.agent.provider_factory = lambda: client
        await self.agent.execute_task("weather")
        self.assertEqual(client.voice_before_end, 1)
        self.assertEqual(self._voices(), ["It is 31 degrees and sunny in Hanoi.", "Expect rain after five."])

    async def test_tool_preamble_is_not_spoken(self) -> None:
        first = {"choices": [{"message": {"role": "assistant", "content": "Let me check the time for you.",
                                          "tool_calls": [{"id": "c1", "type": "function", "function": {
                                              "name": "get_date_time", "arguments": "{}"}}]}}]}
        client = _StreamingClient(["Let me check the time ", "for you. "], first, tool_at=2)
        client.events = self.events
        final_client = _StreamingClient(["It is noon. "], {"choices": [{"message": {"role": "assistant", "content": "It is noon."}}]})
        final_client.events = self.events
        clients = iter([client, final_client])
        self.agent.provider_factory = lambda: next(clients)
        await self.agent.execute_task("what time is it in the lab right now")
        self.assertNotIn("Let me check the time for you.", self._voices())
        self.assertEqual(self._voices()[-1], "It is noon.")

    async def test_streaming_off_keeps_full_reply_speech(self) -> None:
        self.config.voice.streaming_tts = False
        reply = {"choices": [{"message": {"role": "assistant", "content": "One sentence here. Two sentences here."}}]}
        self.agent._call_bridge = AsyncMock(return_value=reply)
        await self.agent.execute_task("hello")
        self.assertEqual(self._voices(), ["One sentence here. Two sentences here."])

    async def test_interrupt_while_speaking_silences_the_rest_of_the_run(self) -> None:
        started = asyncio.Event()
        gate = asyncio.Event()

        async def slow_tts(text, language=None):
            started.set()
            await gate.wait()
            return b"wav"

        self.speech.synthesize_to_bytes = slow_tts
        self.agent._call_bridge = AsyncMock(return_value={
            "choices": [{"message": {"role": "assistant", "content": "A long answer. With more."}}]})
        task = asyncio.create_task(self.agent.execute_task("hello"))
        await started.wait()
        await self.agent.interrupt_speech()
        gate.set()
        self.assertEqual(await task, "A long answer. With more.")  # the task itself still finishes
        self.assertEqual(self._voices(), [])
        self.assertIn("voice_interrupted", [e.event_type for e in self.events])
        await self.agent._say("Next run speaks again.", "en")
        self.assertEqual(self._voices(), ["Next run speaks again."])

    async def test_interrupt_with_nothing_speaking_keeps_the_answer(self) -> None:
        # A push-to-talk press during tool work that ends without a command must not mute the answer.
        started = asyncio.Event()

        async def slow_bridge(messages, system_prompt=None):
            started.set()
            await asyncio.sleep(0.05)
            return {"choices": [{"message": {"role": "assistant", "content": "A long answer. With more."}}]}

        self.agent._call_bridge = slow_bridge
        task = asyncio.create_task(self.agent.execute_task("hello"))
        await started.wait()
        await self.agent.interrupt_speech()
        await task
        self.assertEqual(self._voices(), ["A long answer. With more."])

    async def test_interrupt_stops_speech_outside_a_run(self) -> None:
        # Briefings and alerts are spoken by _say() with no run id.
        gate = asyncio.Event()

        async def slow_tts(text, language=None):
            await gate.wait()
            return b"wav"

        self.speech.synthesize_to_bytes = slow_tts
        task = asyncio.create_task(self.agent._say("Good morning. Three events today. Battery is fine.", "en"))
        await asyncio.sleep(0)
        await self.agent.interrupt_speech()
        gate.set()
        await task
        self.assertEqual(self._voices(), [])


if __name__ == "__main__":
    unittest.main()
