"""Optional local integrations. Keys are write-only and validated only at their vendor."""
from __future__ import annotations

import asyncio
from ipaddress import ip_address

import aiohttp
from fastapi import APIRouter, Depends, HTTPException, Request

from brobuddy_server.auth import verify_http_token
from brobuddy_server.settings import SettingsError

router = APIRouter(prefix="/api/integrations", tags=["integrations"])


def _sync_lock(request: Request) -> asyncio.Lock:
    """Serialize local settings, router and integration writes, including validation."""
    state = request.app.state.server_state
    if not hasattr(state, "settings_write_lock"):
        state.settings_write_lock = asyncio.Lock()
    return state.settings_write_lock


def _name(name: str) -> str:
    if name not in {"fish", "composio"}:
        raise HTTPException(404, "Unknown integration.")
    return name


async def validate_key(name: str, key: str) -> None:
    if name == "fish":
        url = "https://api.fish.audio/wallet/self/api-credit"
        headers = {"Authorization": f"Bearer {key}"}
    else:
        url = "https://backend.composio.dev/api/v3.1/connected_accounts"
        headers = {"x-api-key": key}
    try:
        async with aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=8, connect=3), trust_env=False,
        ) as session:
            async with session.get(url, headers=headers, allow_redirects=False) as response:
                # Never read vendor error bodies or include request/SDK errors.
                if response.status in {401, 403}:
                    raise HTTPException(422, "The integration rejected this API key.")
                if response.status != 200:
                    raise HTTPException(502, "Integration validation is unavailable. Try again later.")
    except (aiohttp.ClientError, asyncio.TimeoutError):
        raise HTTPException(502, "Integration validation is unavailable. Try again later.") from None


@router.get("")
async def status(request: Request, _token: str = Depends(verify_http_token)) -> dict:
    try:
        return request.app.state.server_state.provider_settings.integrations()
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None


def _secure_ingress(request: Request) -> bool:
    # The shipped server is direct. Uvicorn can rewrite both scheme and peer from these headers.
    if any(header in request.headers for header in ("forwarded", "x-forwarded-for", "x-forwarded-proto", "x-real-ip")):
        return False
    scheme = request.scope["scheme"]
    if scheme == "https":
        return True
    if scheme != "http" or request.client is None:
        return False
    try:
        return ip_address(request.client.host).is_loopback
    except ValueError:
        return False


@router.put("/{name}")
async def configure(name: str, request: Request,
                    _token: str = Depends(verify_http_token)) -> dict:
    _name(name)
    if not _secure_ingress(request):
        raise HTTPException(403, "Submit API keys over HTTPS or from this computer.")
    # Parse after the transport check and never echo a submitted key in validation errors.
    try:
        payload = await request.json()
    except ValueError:
        payload = None
    key = payload.get("api_key") if isinstance(payload, dict) else None
    if (not isinstance(key, str) or set(payload) != {"api_key"} or not key
            or len(key) > 8192 or any(ord(c) < 33 or ord(c) > 126 for c in key)):
        raise HTTPException(422, "Supply one nonempty API key without whitespace.")
    try:
        async with _sync_lock(request):
            await validate_key(name, key)
            return request.app.state.server_state.provider_settings.set_integration(name, key)
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None


@router.delete("/{name}")
async def disable(name: str, request: Request, _token: str = Depends(verify_http_token)) -> dict:
    _name(name)
    try:
        async with _sync_lock(request):
            return request.app.state.server_state.provider_settings.set_integration(name, None)
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None
