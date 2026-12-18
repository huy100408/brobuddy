"""Check my setup (GET /api/doctor) and the support bundle. Master token only: results describe
this Mac (permissions, logs, settings), so paired phones never see them. Nothing is uploaded."""

from __future__ import annotations

import asyncio
import hashlib
import json
import time

from fastapi import APIRouter, Depends, HTTPException, Request, Response

from brobuddy_core import doctor, support_bundle
from brobuddy_server.auth import require_master_token
from brobuddy_server.version import SERVER_VERSION

router = APIRouter(tags=["doctor"], dependencies=[Depends(require_master_token)])
BODY_LIMIT = 512 * 1024
_CACHE_SECONDS = 120


def probes(request: Request, ai: bool) -> doctor.Probes:
    state = request.app.state.server_state
    rs = state.provider_settings.router

    async def ai_test() -> dict:
        return await rs.run_test(tier="normal")

    return doctor.Probes(server_up=lambda: True, host=lambda: state.config.server.host,
                         ai_test=ai_test if ai else None)


@router.get("/api/doctor")
async def get_doctor(request: Request, ai: int = 1, network: int = 1, app_version: str = ""):
    app_version = app_version.strip()[:64] or None
    return await doctor.run(probes(request, bool(ai)), app_version=app_version, network=bool(network))


async def _body(request: Request) -> dict:
    raw = await request.body()
    if len(raw) > BODY_LIMIT:
        raise HTTPException(413, "Too big.")
    try:
        data = json.loads(raw or b"{}")
    except (ValueError, RecursionError):
        data = None
    if not isinstance(data, dict) or not isinstance(data.get("crash_contents", False), bool) \
            or not isinstance(data.get("doctor") or {}, dict) or not isinstance(data.get("app") or {}, dict):
        raise HTTPException(422, "Expected {crash_contents, doctor?, app?}.")
    return data


async def _files(request: Request, body: dict) -> tuple[dict, str]:
    state = request.app.state.server_state
    key = hashlib.sha256(json.dumps(body, sort_keys=True, default=str).encode()).hexdigest()
    cached = getattr(request.app.state, "support_cache", None)
    if cached and cached[0] == key and time.monotonic() - cached[1] < _CACHE_SECONDS:
        return cached[2], cached[3]
    app = body.get("app") or {}
    report = body.get("doctor") or await doctor.run(probes(request, False), network=False)
    known = [state.config.server.auth_token or ""]
    versions = support_bundle.versions(doctor.RUNNING_VERSION, doctor.installed_version(), SERVER_VERSION,
                                       str(app.get("version") or "")[:64] or None)
    settings = {"server": support_bundle.load_settings_file(), "app": app.get("settings") or {}}
    files = await asyncio.to_thread(support_bundle.build, report, versions, settings,
                                    crash_contents=body.get("crash_contents", False), known=known)
    text = support_bundle.redact_string(
        support_bundle.summary(support_bundle.redact_support(report, known), support_bundle.redact_support(versions, known)), known)
    request.app.state.support_cache = (key, time.monotonic(), files, text)
    return files, text


@router.post("/api/support/preview")
async def support_preview(request: Request):
    files, text = await _files(request, await _body(request))
    return {"files": support_bundle.preview(files), "summary": text}


@router.post("/api/support/bundle")
async def support_bundle_zip(request: Request):
    files, _ = await _files(request, await _body(request))
    return Response(support_bundle.to_zip(files), media_type="application/zip",
                    headers={"Content-Disposition": 'attachment; filename="brobuddy-support.zip"', "Cache-Control": "no-store"})
