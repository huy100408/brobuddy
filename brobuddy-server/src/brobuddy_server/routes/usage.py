"""GET /api/usage: estimated AI token use (sizes only, no message text). This computer only."""
from __future__ import annotations

import asyncio

from fastapi import APIRouter, Depends

from brobuddy_server.auth import require_master_token

router = APIRouter(prefix="/api", tags=["usage"], dependencies=[Depends(require_master_token)])


@router.get("/usage")
async def usage_summary():
    from brobuddy_core import usage
    return await asyncio.to_thread(usage.summary)
