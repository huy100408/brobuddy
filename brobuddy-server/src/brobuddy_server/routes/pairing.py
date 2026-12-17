"""
Pairing routes: redeem a single-use 6-digit code for a device token, show/rotate the
code, list/revoke paired devices, and LAN connection info for QR pairing
(jarvis://pair?host=...&port=...&code=...).
"""

from __future__ import annotations

import logging
from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, Field
from brobuddy_server.auth import require_master_token
from brobuddy_server.guard import local_addresses
from brobuddy_server.pairing import LOCKED, OK

logger = logging.getLogger("brobuddy.server.routes.pairing")
router = APIRouter(prefix="/api/pairing", tags=["pairing"])


class RedeemRequest(BaseModel):
    code: str = Field(min_length=1, max_length=16)
    device_name: str = Field(default="iPhone", max_length=120)


def _pairing_uri(request: Request, code: str) -> str:
    port = request.app.state.server_state.config.server.port
    hosts = local_addresses()
    return f"jarvis://pair?host={hosts[0] if hosts else '127.0.0.1'}&port={port}&code={code}"


def _remote_enabled(request: Request) -> bool:
    settings = getattr(request.app.state.server_state, "provider_settings", None)
    return bool(getattr(settings, "remote_access_enabled", False))


@router.post("/redeem")
async def redeem_code(body: RedeemRequest, request: Request):
    """Exchange a 6-digit pairing code for a 30-day device token. No auth required."""
    state = request.app.state.server_state
    client_ip = request.client.host if request.client else "unknown"
    outcome, result = state.pairing.redeem_status(body.code, body.device_name, ip=client_ip)
    if outcome == LOCKED:
        raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                            detail="Too many wrong codes. Try again in 10 minutes.")
    if outcome != OK or result is None:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED,
                            detail="Invalid or expired pairing code")
    token, expires_at = result
    return {
        "token": token,
        "expires_at": expires_at,
        "message": "Paired. This device stays paired for 30 days.",
    }


@router.get("/code")
async def get_code(request: Request, _t: str = Depends(require_master_token)):
    """The current single-use code (created now if none is active) + QR-ready URI."""
    state = request.app.state.server_state
    code = state.pairing.code
    return {
        "code": code,
        "expires_at": state.pairing.code_expires_at,
        "pairing_uri": _pairing_uri(request, code),
        "remote_access_enabled": _remote_enabled(request),
    }


@router.post("/rotate")
async def rotate_code(request: Request, _t: str = Depends(require_master_token)):
    """Invalidate the current code and issue a fresh one."""
    state = request.app.state.server_state
    code, expires_at = state.pairing.rotate_code()
    return {
        "code": code,
        "expires_at": expires_at,
        "pairing_uri": _pairing_uri(request, code),
        "remote_access_enabled": _remote_enabled(request),
    }


@router.get("/connection-info")
async def connection_info(request: Request, _t: str = Depends(require_master_token)):
    """LAN connection info for the desktop app / QR display."""
    state = request.app.state.server_state
    code = state.pairing.code
    return {
        "host_ips": local_addresses(),
        "port": state.config.server.port,
        "use_tls": False,
        "pairing_uri": _pairing_uri(request, code),
        "remote_access_enabled": _remote_enabled(request),
    }


@router.get("/devices")
async def list_devices(request: Request, _t: str = Depends(require_master_token)):
    """Paired devices (never their tokens)."""
    return {"devices": request.app.state.server_state.pairing.devices()}


@router.delete("/devices/{device_id}")
async def revoke_device(device_id: str, request: Request, _t: str = Depends(require_master_token)):
    """Revoke one paired device; its token stops working immediately."""
    if not request.app.state.server_state.pairing.revoke(device_id):
        raise HTTPException(status_code=404, detail="No paired device with that id.")
    return {"status": "revoked", "id": device_id}
