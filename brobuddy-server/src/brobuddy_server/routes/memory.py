"""Authenticated management of BroBuddy's local long-term memory (never synced)."""
from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException

from brobuddy_core import memory
from brobuddy_server.auth import verify_http_token

router = APIRouter(tags=["memory"])


def _public(fact: dict) -> dict:
    return {k: fact.get(k) for k in ("id", "text", "category", "created_at", "updated_at", "source")}


@router.get("/api/memory")
async def list_memory(_token: str = Depends(verify_http_token)):
    facts = memory.MemoryStore().list()
    return {"memories": [_public(f) for f in facts], "count": len(facts)}


@router.delete("/api/memory/{memory_id}")
async def delete_memory(memory_id: str, _token: str = Depends(verify_http_token)):
    store = memory.MemoryStore()
    if not any(f["id"] == memory_id for f in store.list()):
        raise HTTPException(status_code=404, detail="Memory not found.")
    store.forget(memory_id)
    return {"ok": True, "deleted": memory_id}


@router.delete("/api/memory")
async def clear_memory(_token: str = Depends(verify_http_token)):
    return {"ok": True, "deleted": memory.MemoryStore().clear()}
