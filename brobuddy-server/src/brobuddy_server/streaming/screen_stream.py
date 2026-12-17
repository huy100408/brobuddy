"""
Real-time screen capture loop and low-latency WebSocket broadcaster (/ws/screen).
Includes FPS pacing, frame dropping on network lag, and remote touch/input handling.
"""

from __future__ import annotations

import asyncio
import json
import logging
import time
from typing import Any, Dict, Optional, Set, Tuple
from fastapi import WebSocket, WebSocketDisconnect

from brobuddy_server.config import ScreenSettings
from brobuddy_server.streaming.input_handler import RemoteInputHandler
from brobuddy_server.auth import ws_subprotocol

logger = logging.getLogger("brobuddy.server.screen")


def _frame_sample(frame: Any) -> Optional[bytes]:
    """Cheap ~1KB fingerprint of a frame for static-screen detection.

    Samples a 32x32 grid of pixels straight from the PIL image — no JPEG
    encode, no hash of megabytes. Returns None when the frame has no
    readable pixels (falls back to always-encode).
    """
    try:
        img = getattr(frame, "image", None)
        if img is None or not hasattr(img, "load"):
            return None
        w, h = img.size
        px = img.load()
        step_x = max(1, w // 32)
        step_y = max(1, h // 32)
        buf = bytearray()
        for gy in range(0, h, step_y):
            for gx in range(0, w, step_x):
                p = px[gx, gy]
                if isinstance(p, (tuple, list)):
                    buf.extend((p[0] & 0xF8, p[1] & 0xF8, p[2] & 0xF8))
                else:
                    buf.append(p & 0xF8)
                if len(buf) >= 3072:
                    return bytes(buf)
        return bytes(buf)
    except Exception:
        return None


class ScreenClient:
    """Represents a single connected iOS screen streaming client."""

    def __init__(self, websocket: WebSocket, max_queue: int = 1) -> None:
        self.websocket = websocket
        self.queue: asyncio.Queue[bytes] = asyncio.Queue(maxsize=max_queue)
        self.connected_at = time.time()
        self.frames_sent = 0
        self.frames_dropped = 0
        self.bytes_sent = 0
        self.is_alive = True


class ScreenBroadcaster:
    """Manages high-frequency screen capture and frame distribution to WebSocket clients."""

    def __init__(
        self,
        screen_pipeline: Any,
        settings: ScreenSettings,
        input_handler: Optional[RemoteInputHandler] = None,
    ) -> None:
        self.pipeline = screen_pipeline
        self.settings = settings
        self.input_handler = input_handler or RemoteInputHandler()

        self._clients: Set[ScreenClient] = set()
        self._lock = asyncio.Lock()
        self._capture_task: Optional[asyncio.Task] = None
        self._running = False
        self._capture_announced = False  # "looking at your screen" indicator state for the stream

        # Metrics
        self.current_fps = 0.0
        self.total_frames_captured = 0
        self.total_frames_dropped = 0
        self.last_frame_bytes: Optional[bytes] = None
        self.screen_size: Tuple[int, int] = (1920, 1080)
        self._last_sent_at: float = 0.0
        self._keepalive_interval = 1.5

    async def start(self) -> None:
        """Start the background screen capture and broadcast loop."""
        if self._running:
            return
        self._running = True
        self._capture_task = asyncio.create_task(self._capture_loop())
        logger.info(f"Screen broadcaster started at {self.settings.fps} FPS target.")

    async def stop(self) -> None:
        """Stop screen broadcasting and disconnect all clients."""
        self._running = False
        if self._capture_task:
            self._capture_task.cancel()
            try:
                await self._capture_task
            except asyncio.CancelledError:
                pass
            self._capture_task = None

        async with self._lock:
            for client in list(self._clients):
                client.is_alive = False
            self._clients.clear()
        logger.info("Screen broadcaster stopped.")

    async def register_client(self, websocket: WebSocket) -> ScreenClient:
        """Register a new screen client and return its client container."""
        client = ScreenClient(websocket=websocket, max_queue=1)
        async with self._lock:
            self._clients.add(client)
        logger.info(f"Screen client connected. Total active clients: {len(self._clients)}")
        return client

    async def unregister_client(self, client: ScreenClient) -> None:
        """Remove a disconnected screen client."""
        client.is_alive = False
        async with self._lock:
            self._clients.discard(client)
        logger.info(f"Screen client disconnected. Total active clients: {len(self._clients)}")

    @property
    def client_count(self) -> int:
        return len(self._clients)

    async def _announce_capture(self, on: bool) -> None:
        """One start/end pair per streaming session (not per frame); "end" is guaranteed on exit."""
        if on == self._capture_announced:
            return
        self._capture_announced = on
        from brobuddy_core.screen_events import emit_capture

        await asyncio.shield(emit_capture("start" if on else "end", "screen_stream"))

    async def _capture_loop(self) -> None:
        try:
            await self._capture_loop_inner()
        finally:
            await self._announce_capture(False)

    async def _capture_loop_inner(self) -> None:
        """Core loop capturing display frames and pushing them to client queues.

        Performance design: capture at reduced rate when screen is static
        (cheap pixel-sample change check BEFORE expensive JPEG encode),
        drop the blake2b hash of every frame, and adapt quality down when
        the client's queue keeps overflowing.
        """
        target_interval = 1.0 / max(1, self.settings.fps)
        frame_times = []
        last_sample: Optional[bytes] = None
        last_sample_at = 0.0
        static_interval = 0.5  # re-check a static screen only twice per second
        quality = self.settings.quality

        while self._running:
            start_time = time.monotonic()

            # If no clients are connected, idle quietly with low CPU usage
            if not self._clients:
                await self._announce_capture(False)
                await asyncio.sleep(0.2)
                continue
            await self._announce_capture(True)

            try:
                # Capture frame off the event loop so encoding/pacing stays smooth.
                loop = asyncio.get_running_loop()
                frame = await loop.run_in_executor(
                    None, self.pipeline.capture_full_screen
                )
                self.screen_size = (frame.width, frame.height)

                # Cheap change detection: sample ~1k pixels before encoding.
                # Static screen (IDE, reading) skips the JPEG encode entirely.
                sample = _frame_sample(frame)
                now_sample = time.monotonic()
                if (
                    sample is not None
                    and last_sample is not None
                    and sample == last_sample
                    and (now_sample - self._last_sent_at) < self._keepalive_interval
                    and (now_sample - last_sample_at) < static_interval
                ):
                    last_sample_at = now_sample
                    frame_times.append(now_sample)
                    frame_times = [t for t in frame_times if now_sample - t <= 1.0]
                    self.current_fps = float(len(frame_times))
                    elapsed = time.monotonic() - start_time
                    await asyncio.sleep(max(0.001, target_interval - elapsed))
                    continue
                last_sample = sample
                last_sample_at = now_sample

                # Compress for low-latency streaming
                jpeg_bytes = self.pipeline.encode_for_stream(
                    frame=frame,
                    scale=self.settings.scale,
                    quality=quality,
                )
                self.last_frame_bytes = jpeg_bytes
                self.total_frames_captured += 1
                self._last_sent_at = now_sample

                # Broadcast to all connected clients
                async with self._lock:
                    active_clients = list(self._clients)

                overloaded = False
                for client in active_clients:
                    if not client.is_alive:
                        continue
                    # Non-blocking enqueue with immediate frame drop on backlog
                    try:
                        client.queue.put_nowait(jpeg_bytes)
                    except asyncio.QueueFull:
                        overloaded = True
                        try:
                            # Drop the older frame
                            _ = client.queue.get_nowait()
                            client.frames_dropped += 1
                            self.total_frames_dropped += 1
                            # Insert newest frame
                            client.queue.put_nowait(jpeg_bytes)
                        except Exception:
                            pass

                # Adaptive quality: sustained queue overflow means the network
                # can't keep up — step quality down (floor 60) so fps recovers
                # without dropping back to a blurry picture.
                if overloaded:
                    quality = max(60, quality - 5)
                elif quality < self.settings.quality:
                    quality = min(self.settings.quality, quality + 1)

                # Calculate real FPS
                now = time.monotonic()
                frame_times.append(now)
                frame_times = [t for t in frame_times if now - t <= 1.0]
                self.current_fps = float(len(frame_times))

            except asyncio.CancelledError:
                break
            except Exception as e:
                logger.warning(f"Error in screen capture loop: {e}")
                await asyncio.sleep(0.1)

            # Frame pacing
            elapsed = time.monotonic() - start_time
            sleep_time = max(0.001, target_interval - elapsed)
            await asyncio.sleep(sleep_time)

    async def handle_connection(self, websocket: WebSocket) -> None:
        """Handle full lifecycle of a /ws/screen WebSocket connection."""
        await websocket.accept(subprotocol=ws_subprotocol(websocket))
        client = await self.register_client(websocket)

        # Send initial screen metadata packet
        init_meta = {
            "type": "init",
            "width": self.screen_size[0],
            "height": self.screen_size[1],
            "fps": self.settings.fps,
            "scale": self.settings.scale,
        }
        await websocket.send_text(json.dumps(init_meta))

        # Sender worker: pops frames from queue and pushes binary JPEG to iPhone
        async def sender_worker():
            try:
                while client.is_alive and self._running:
                    frame_bytes = await client.queue.get()
                    await websocket.send_bytes(frame_bytes)
                    client.frames_sent += 1
                    client.bytes_sent += len(frame_bytes)
            except (WebSocketDisconnect, asyncio.CancelledError):
                pass
            except Exception as e:
                logger.debug(f"Screen sender worker stopped: {e}")
            finally:
                client.is_alive = False

        # Receiver worker: receives touch, click, scroll, and key events from iPhone
        async def receiver_worker():
            try:
                while client.is_alive and self._running:
                    raw_msg = await websocket.receive_text()
                    try:
                        data = json.loads(raw_msg)
                        reply = await self.input_handler.handle_event(data, self.screen_size)
                        if data.get("type") == "ping":
                            await websocket.send_text(json.dumps(reply))
                    except json.JSONDecodeError:
                        pass
                    except Exception as e:
                        logger.debug(f"Error handling screen input event: {e}")
            except (WebSocketDisconnect, asyncio.CancelledError):
                pass
            except Exception as e:
                logger.debug(f"Screen receiver worker stopped: {e}")
            finally:
                client.is_alive = False

        sender_task = asyncio.create_task(sender_worker())
        receiver_task = asyncio.create_task(receiver_worker())

        try:
            # Wait until either sender or receiver finishes
            done, pending = await asyncio.wait(
                [sender_task, receiver_task],
                return_when=asyncio.FIRST_COMPLETED,
            )
            for t in pending:
                t.cancel()
        finally:
            await self.unregister_client(client)
