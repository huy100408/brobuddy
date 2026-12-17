"""
Authentication for BroBuddy Communication Server.

Credentials travel in headers only, never in URLs:
- HTTP: ``Authorization: Bearer <t>``, ``X-BroBuddy-Token`` or legacy ``X-Jarvis-Token``.
- WebSocket: the same headers, or ``Sec-WebSocket-Protocol: brobuddy.v1, token.<t>``
  for browsers (the server answers with ``brobuddy.v1``).

The master server token is honoured only from this computer (loopback, no proxy).
Other devices authenticate with their paired device token.
"""

from __future__ import annotations

import hmac
from typing import Mapping, Optional

from fastapi import HTTPException, Request, WebSocket, status
from starlette.requests import HTTPConnection

from brobuddy_server.guard import is_local_peer
from brobuddy_server.headers import header

WS_SUBPROTOCOL = "brobuddy.v1"
_TOKEN_PROTOCOL_PREFIX = "token."

MASTER = "master"
DEVICE = "device"


def compare_tokens(provided: Optional[str], expected: str) -> bool:
    """Constant-time token verification to mitigate timing attacks."""
    if not provided or not expected:
        return False
    return hmac.compare_digest(provided.strip().encode(), expected.strip().encode())


def _offered_protocols(headers: Mapping[str, str]) -> list[str]:
    return [p.strip() for p in headers.get("sec-websocket-protocol", "").split(",") if p.strip()]


def credential_candidates(headers: Mapping[str, str], websocket: bool = False) -> list[str]:
    found: list[str] = []
    auth = headers.get("authorization", "")
    if auth[:7].lower() == "bearer " and auth[7:].strip():
        found.append(auth[7:].strip())
    custom = header(headers, "token")
    if custom and custom.strip():
        found.append(custom.strip())
    if websocket:
        found += [p[len(_TOKEN_PROTOCOL_PREFIX):] for p in _offered_protocols(headers)
                  if p.startswith(_TOKEN_PROTOCOL_PREFIX) and len(p) > len(_TOKEN_PROTOCOL_PREFIX)]
    return found


def authenticate(conn: HTTPConnection, websocket: bool = False) -> tuple[Optional[str], Optional[str]]:
    """Returns (kind, credential): kind is "master", "device" or None."""
    server_state = conn.app.state.server_state
    expected = server_state.config.server.auth_token
    local = is_local_peer(conn.scope.get("client"), conn.headers)
    pairing = getattr(server_state, "pairing", None)
    for candidate in credential_candidates(conn.headers, websocket):
        if local and compare_tokens(candidate, expected):
            return MASTER, candidate
        if pairing is not None and pairing.verify_device_token(candidate):
            return DEVICE, candidate
    return None, None


def _unauthorized() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Unauthorized: Missing or invalid BroBuddy authentication token",
        headers={"WWW-Authenticate": "Bearer"},
    )


async def verify_http_token(request: Request) -> str:
    """FastAPI dependency: the master token (this computer only) or a paired device token."""
    kind, credential = authenticate(request)
    if kind is None:
        raise _unauthorized()
    request.state.auth_kind = kind
    return credential


async def require_master_token(request: Request) -> str:
    """FastAPI dependency for administration: pairing, devices and remote access."""
    kind, credential = authenticate(request)
    if kind is None:
        raise _unauthorized()
    if kind != MASTER:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN,
                            detail="Only the BroBuddy app on this computer can do this.")
    request.state.auth_kind = kind
    return credential


def ws_subprotocol(websocket: WebSocket) -> Optional[str]:
    """The subprotocol to accept with: ``brobuddy.v1`` when offered, never the token."""
    offered = _offered_protocols(getattr(websocket, "headers", None) or {})
    return WS_SUBPROTOCOL if WS_SUBPROTOCOL in offered else None


async def verify_ws_token(websocket: WebSocket) -> bool:
    """Verifies the WebSocket handshake; closes it before accept when invalid."""
    kind, _ = authenticate(websocket, websocket=True)
    if kind is not None:
        websocket.state.auth_kind = kind
        return True
    await websocket.close(code=4401, reason="Unauthorized: Invalid BroBuddy token")
    return False
