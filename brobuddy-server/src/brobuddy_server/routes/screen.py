"""
Screen streaming WebSocket channel (/ws/screen) and snapshot HTTP endpoint.
"""

from __future__ import annotations

import logging
from fastapi import APIRouter, Depends, Request, Response, WebSocket
from brobuddy_server.auth import verify_http_token, verify_ws_token

logger = logging.getLogger("brobuddy.server.routes.screen")
router = APIRouter(tags=["screen"])


@router.websocket("/ws/screen")
async def websocket_screen_stream(websocket: WebSocket):
    """Real-time screen streaming WebSocket.

    Streams compressed JPEG frames to mobile clients and receives touch/keyboard input.
    """
    # 1. Authenticate WebSocket handshake
    is_valid = await verify_ws_token(websocket)
    if not is_valid:
        return

    # 2. Delegate to broadcaster lifecycle
    server_state = websocket.app.state.server_state
    await server_state.screen_broadcaster.handle_connection(websocket)


@router.get("/api/screen/snapshot")
async def get_screen_snapshot(
    request: Request,
    scale: float = 0.5,
    quality: int = 80,
    _token: str = Depends(verify_http_token),
):
    """Capture a single fresh screen frame and return it as a JPEG image."""
    server_state = request.app.state.server_state
    pipeline = server_state.screen_pipeline

    from brobuddy_core.screen_events import announce_capture

    async with announce_capture("screen_snapshot"):  # "looking at your screen" indicator
        frame = pipeline.capture_full_screen()
        jpeg_bytes = pipeline.encode_for_stream(frame=frame, scale=scale, quality=quality)

    return Response(
        content=jpeg_bytes,
        media_type="image/jpeg",
        headers={
            "Cache-Control": "no-cache, no-store, must-revalidate",
            "X-Display-Width": str(frame.width),
            "X-Display-Height": str(frame.height),
        },
    )
