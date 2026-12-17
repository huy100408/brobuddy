"""
Screenshot tool for BroBuddy Core (vision perception).

Wraps ScreenVisionPipeline so the agent can capture the current Mac
screen and inspect it as base64 JPEG before clicking unknown UI.
"""

from __future__ import annotations

import asyncio
from typing import Any, Dict


async def take_screenshot(max_dimension: int = 1280, quality: int = 70) -> Dict[str, Any]:
    """Capture the current screen and return base64 JPEG for vision inspection."""
    from brobuddy_core.screen_events import announce_capture

    async with announce_capture("take_screenshot"):
        return await asyncio.to_thread(_capture, max_dimension, quality)


def _capture(max_dimension: int, quality: int) -> Dict[str, Any]:
    # Construct MSS on its capture thread; its handle is thread-local.
    from brobuddy_core.macos_permissions import screen_recording_error
    from brobuddy_core.screen import ScreenVisionPipeline

    pipeline = ScreenVisionPipeline()
    try:
        if not pipeline.check_permissions():
            return _permission_error()
        frame = pipeline.capture_full_screen()
        if not frame.available:
            return {"ok": False, "status": "error", "error": "Screen capture failed. " + screen_recording_error()}
        b64, mime = pipeline.encode_for_vision(frame, max_dimension=max_dimension, quality=quality)
        return {
            "status": "captured",
            "mime_type": mime,
            "image_base64": b64,
            "width": frame.width,
            "height": frame.height,
        }
    finally:
        if pipeline._sct is not None:
            pipeline._sct.close()


def _permission_error() -> Dict[str, Any]:
    from brobuddy_core.macos_permissions import SCREEN_RECORDING_PANE, screen_recording_error

    return {"ok": False, "status": "error", "error": screen_recording_error(), "settings_url": SCREEN_RECORDING_PANE}
