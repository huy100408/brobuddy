"""
macOS privacy permission status for the server process (Accessibility, Screen Recording).

TCC charges permissions to the *responsible* process: BroBuddy.app when the app spawned
the server, the python binary when launchd did. `process` names the one to grant.
"""

from __future__ import annotations

import asyncio

from fastapi import APIRouter, Depends

from brobuddy_server.auth import verify_http_token

router = APIRouter(tags=["permissions"])


@router.get("/api/permissions")
async def permissions_status(_token: str = Depends(verify_http_token)) -> dict:
    from brobuddy_core.macos_permissions import status

    return await asyncio.to_thread(status)
