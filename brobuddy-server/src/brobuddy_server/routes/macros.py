"""Local administration only. Playback and capture use the agent's own gate and registry."""
from __future__ import annotations

import asyncio
from contextlib import contextmanager
import http.client
import secrets
import time
import uuid

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field

from brobuddy_core.macros import packs
from brobuddy_core.security import shield
from brobuddy_server.auth import require_master_token

router = APIRouter(prefix="/api", tags=["macros"], dependencies=[Depends(require_master_token)])


class Stop(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    name: str = ""
    description: str = ""
    discard: bool = False


class Run(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    params: dict[str, str] = Field(default_factory=dict)


@contextmanager
def _errors():
    try:
        yield
    except PermissionError as exc:
        raise HTTPException(403, str(exc) if not exc.filename else "Permission denied") from None
    except (ValueError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from None
    except FileExistsError:
        raise HTTPException(409, "Already exists; silent replacement is disabled") from None
    except FileNotFoundError:
        raise HTTPException(404, "Macro or pack not found") from None
    except (OSError, http.client.HTTPException):
        raise HTTPException(400, "Cannot access macro or pack source") from None


async def _dispatch(request, name, args):
    state = request.app.state.server_state
    with _errors():
        if name in ("start_macro_recording", "run_macro"):
            state.tools.macro_service.check()
        token = shield.begin_run(str(uuid.uuid4()))
        try:
            ok, _, approved = await state.gatekeeper.verify_action(name, args)
            if not ok:
                raise HTTPException(403, "Security Gatekeeper denied the action")
            return await state.tools.execute(name, approved)
        finally:
            shield.end_run(token)


@router.get("/macros")
async def catalog(request: Request):
    return await _dispatch(request, "list_macros", {})


@router.post("/macros/record/start")
async def start(request: Request):
    return await _dispatch(request, "start_macro_recording", {})


@router.post("/macros/record/stop")
async def stop(request: Request, body: Stop):
    return await _dispatch(request, "stop_macro_recording", body.model_dump())


@router.post("/macros/{name}/run")
async def run(request: Request, name: str, body: Run):
    return await _dispatch(request, "run_macro", {"name": name, "params": body.params})


@router.get("/packs")
async def list_packs():
    with _errors():
        return {"packs": await asyncio.to_thread(packs.list_packs)}


@router.post("/packs")
async def change_pack(request: Request, body: dict[str, str]):
    state = request.app.state.server_state
    with _errors():
        if body.keys() == {"action", "id"} and body["action"] in ("enable", "disable"):
            await asyncio.to_thread(packs.manage, body["action"], body["id"])
            return {"ok": True}
        if body.keys() == {"source"}:
            pack = await asyncio.to_thread(packs.fetch, body["source"])
            # Keep only the most recent snapshot. Never fetch mutable source content after review.
            review = secrets.token_urlsafe(32)
            state.pack_review = (review, time.monotonic() + 300, pack)
            return {"confirmation_required": True, "review_id": review, "pack": pack}
        pending = getattr(state, "pack_review", None)
        if not pending or body.keys() != {"review_id", "confirm_sha256"}:
            raise HTTPException(400, "Review this pack and explicitly confirm its SHA-256 first")
        review, expires, pack = pending
        if (time.monotonic() >= expires or body["review_id"] != review
                or body["confirm_sha256"] != pack["sha256"]):
            raise HTTPException(409, "Pack review expired or did not match")
        state.pack_review = None
        args = {"id": pack["id"], "sha256": pack["sha256"], "action": "install reviewed pack"}
        ok, _, approved = await state.gatekeeper.verify_action("install_pack", args)
        if not ok or approved != args or not shield.consume_ticket("install_pack", args):
            raise HTTPException(403, "Installation not approved")
        await asyncio.to_thread(packs.install, pack, body["confirm_sha256"])
        return {"ok": True, "id": pack["id"], "sha256": pack["sha256"]}


@router.delete("/packs")
async def uninstall(id: str):
    with _errors():
        await asyncio.to_thread(packs.manage, "uninstall", id)
        return {"ok": True}
