"""
Authentication verification endpoints for BroBuddy Server.
"""

from __future__ import annotations

from fastapi import APIRouter, Depends
from brobuddy_server.auth import verify_http_token

router = APIRouter(prefix="/api/auth", tags=["auth"])


@router.post("/verify")
async def verify_auth_token(token: str = Depends(verify_http_token)):
    """Verifies that the provided pre-shared bearer token is valid."""
    return {
        "status": "ok",
        "authenticated": True,
        "message": "Token verified successfully",
        "server_version": "0.1.0",
    }
