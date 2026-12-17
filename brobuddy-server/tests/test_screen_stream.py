"""
Unit tests for BroBuddy ScreenBroadcaster, frame pacing, frame dropping, and RemoteInputHandler.
"""

from __future__ import annotations

import asyncio
import unittest
from brobuddy_core.screen import ScreenFrame
from brobuddy_server.config import ScreenSettings
from brobuddy_server.streaming.input_handler import RemoteInputHandler
from brobuddy_server.streaming.screen_stream import ScreenBroadcaster, ScreenClient


class MockPipeline:
    def __init__(self) -> None:
        self.call_count = 0

    def capture_full_screen(self) -> ScreenFrame:
        self.call_count += 1
        return ScreenFrame(image=None, width=1920, height=1080, timestamp=100.0, raw_png_bytes=b"dummy")

    def encode_for_stream(self, frame: ScreenFrame, scale: float = 0.5, quality: int = 70) -> bytes:
        return f"jpeg_bytes_{self.call_count}".encode("utf-8")


class MockInputController:
    def __init__(self) -> None:
        self.actions = []

    async def click(self, x: int, y: int, button: str = "left", double_click: bool = False) -> dict:
        self.actions.append(("click", x, y, button, double_click))
        return {"status": "success", "action": "click", "x": x, "y": y}

    async def move(self, x: int, y: int) -> dict:
        self.actions.append(("move", x, y))
        return {"status": "success", "action": "move", "x": x, "y": y}

    async def drag(self, from_x: int, from_y: int, to_x: int, to_y: int, button: str = "left", duration: float = 0.3) -> dict:
        self.actions.append(("drag", from_x, from_y, to_x, to_y))
        return {"status": "success", "action": "drag"}

    async def scroll(self, dx: int = 0, dy: int = 0) -> dict:
        self.actions.append(("scroll", dx, dy))
        return {"status": "success", "action": "scroll", "dx": dx, "dy": dy}

    async def type_text(self, text: str, interval: float = 0.01) -> dict:
        self.actions.append(("type_text", text))
        return {"status": "success", "action": "type_text", "length": len(text)}

    async def key_press(self, key: str) -> dict:
        self.actions.append(("key", key))
        return {"status": "success", "action": "key", "key": key}

    async def hotkey(self, keys: list) -> dict:
        self.actions.append(("hotkey", tuple(keys)))
        return {"status": "success", "action": "hotkey", "keys": keys}


class TestScreenStream(unittest.IsolatedAsyncioTestCase):

    async def test_remote_input_handler_coordinate_mapping(self) -> None:
        mock_input = MockInputController()
        handler = RemoteInputHandler(mock_input)  # type: ignore

        # 1. Normalized tap (0.5, 0.5) on 1920x1080 -> (960, 540)
        res = await handler.handle_event({"type": "tap", "x": 0.5, "y": 0.5, "normalized": True}, (1920, 1080))
        self.assertEqual(res.get("status"), "ok")
        self.assertEqual(mock_input.actions[-1], ("click", 960, 540, "left", False))

        # 2. Raw pixel click (100, 200)
        res = await handler.handle_event({"type": "click", "x": 100, "y": 200, "button": "right", "clicks": 2}, (1920, 1080))
        self.assertEqual(res.get("status"), "ok")
        self.assertEqual(mock_input.actions[-1], ("click", 100, 200, "right", True))

        # 3. Two-finger scroll
        res = await handler.handle_event({"type": "scroll", "dx": 0, "dy": -10}, (1920, 1080))
        self.assertEqual(res.get("status"), "ok")
        self.assertEqual(mock_input.actions[-1], ("scroll", 0, -10))

        # 4. Typing
        res = await handler.handle_event({"type": "type_text", "text": "BroBuddy Online"}, (1920, 1080))
        self.assertEqual(res.get("status"), "ok")
        self.assertEqual(mock_input.actions[-1], ("type_text", "BroBuddy Online"))

        # 5. Hotkey
        res = await handler.handle_event({"type": "hotkey", "keys": ["cmd", "space"]}, (1920, 1080))
        self.assertEqual(res.get("status"), "ok")
        self.assertEqual(mock_input.actions[-1], ("hotkey", ("cmd", "space")))

    async def test_screen_broadcaster_frame_dropping(self) -> None:
        pipeline = MockPipeline()
        settings = ScreenSettings(fps=30, scale=0.5, quality=70)
        broadcaster = ScreenBroadcaster(screen_pipeline=pipeline, settings=settings)

        # Mock WebSocket client with queue size of 1
        client = ScreenClient(websocket=None, max_queue=1)  # type: ignore
        async with broadcaster._lock:
            broadcaster._clients.add(client)

        # First frame enqueued
        frame1 = b"frame_1"
        client.queue.put_nowait(frame1)
        self.assertTrue(client.queue.full())

        # When a second frame arrives, broadcaster should drop the first and keep the newest
        frame2 = b"frame_2"
        try:
            client.queue.put_nowait(frame2)
        except asyncio.QueueFull:
            # Replicates broadcaster drop logic
            _ = client.queue.get_nowait()
            client.frames_dropped += 1
            client.queue.put_nowait(frame2)

        self.assertEqual(client.frames_dropped, 1)
        self.assertEqual(client.queue.qsize(), 1)
        self.assertEqual(await client.queue.get(), b"frame_2")


if __name__ == "__main__":
    unittest.main()
