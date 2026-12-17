"""Master-token-only ambient controls. Request bodies are bounded before JSON decoding."""
from __future__ import annotations

import json
from fastapi import APIRouter, Depends, HTTPException, Request
from brobuddy_server.auth import require_master_token

router = APIRouter(tags=["ambient"], dependencies=[Depends(require_master_token)])


async def bounded_json(request, *, optional=False):
    raw = bytearray()
    async for chunk in request.stream():
        if len(raw)+len(chunk) > 4096:
            raise HTTPException(413, 'Body exceeds 4 KB')
        raw.extend(chunk)
    if not raw and optional:
        return {}
    try:
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError
        return data
    except (ValueError, UnicodeDecodeError):
        raise HTTPException(422, 'Expected a JSON object') from None


@router.get('/api/settings/ambient')
async def settings(request: Request):
    return request.app.state.server_state.ambient.settings()


@router.put('/api/settings/ambient')
async def configure(request: Request):
    data = await bounded_json(request)
    try:
        return await request.app.state.server_state.ambient.configure(data)
    except ValueError:
        raise HTTPException(422, 'Use enabled/screenshot/downloads/terminal booleans only') from None
    except OSError:
        raise HTTPException(503, 'Ambient settings could not be saved') from None


@router.post('/api/ambient/terminal')
async def terminal(request: Request):
    data = await bounded_json(request)
    if set(data) != {'exit_code', 'command', 'cwd'}:
        raise HTTPException(422, 'Expected exit_code, command and cwd only')
    try:
        event = await request.app.state.server_state.ambient.terminal(**data)
    except ValueError:
        raise HTTPException(422, 'Invalid terminal failure') from None
    return {'status': 'suggested' if event else 'ignored', 'id': event.id if event else None}


@router.post('/api/ambient/{id}/action/{action_id}', status_code=202)
async def action(id: str, action_id: str, request: Request):
    if await bounded_json(request, optional=True):
        raise HTTPException(422, 'Action arguments are not accepted')
    if len(id) > 64 or len(action_id) > 64:
        raise HTTPException(404, 'Suggestion not found')
    try:
        return await request.app.state.server_state.ambient.action(id, action_id)
    except KeyError:
        raise HTTPException(404, 'Suggestion/action expired, consumed or not found') from None
    except PermissionError:
        raise HTTPException(403, 'Ambient is disabled') from None
    except RuntimeError:
        raise HTTPException(503, 'Ambient action runner unavailable') from None
