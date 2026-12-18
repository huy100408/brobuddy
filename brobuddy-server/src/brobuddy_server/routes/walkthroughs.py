"""Saved walkthroughs: list, replay (point-only), delete. Local master bearer only, like macros."""
from __future__ import annotations

import asyncio

from fastapi import APIRouter, Depends, HTTPException, Request

from brobuddy_server.auth import require_master_token

router = APIRouter(prefix="/api", tags=["walkthroughs"], dependencies=[Depends(require_master_token)])


def _guide(request: Request):
    guide = getattr(getattr(request.app.state.server_state, "agent", None), "guide", None)
    if guide is None:
        raise HTTPException(503, "Agent core not initialized")
    return guide


@router.get("/walkthroughs")
async def list_walkthroughs(request: Request):
    return {"walkthroughs": await asyncio.to_thread(_guide(request).store.list)}


@router.post("/walkthroughs/{recipe_id}/run")
async def run_walkthrough(request: Request, recipe_id: str):
    try:
        return {"walk_id": await _guide(request).run_saved(recipe_id)}
    except FileNotFoundError:
        raise HTTPException(404, "Walkthrough not found") from None
    except (PermissionError, ValueError) as exc:
        raise HTTPException(403 if isinstance(exc, PermissionError) else 400, str(exc)) from None


@router.delete("/walkthroughs/{recipe_id}")
async def delete_walkthrough(request: Request, recipe_id: str):
    try:
        return {"deleted": await asyncio.to_thread(_guide(request).store.delete, recipe_id)}
    except FileNotFoundError:
        raise HTTPException(404, "Walkthrough not found") from None
