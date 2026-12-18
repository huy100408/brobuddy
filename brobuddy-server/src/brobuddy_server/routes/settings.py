"""
Provider and AI Module Settings API routes for BroBuddy Server.
"""

from __future__ import annotations

import logging
from typing import Any, Dict
from fastapi import APIRouter, Depends, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from brobuddy_server.auth import require_master_token, verify_http_token
from brobuddy_server.config import effective_bind_host
from brobuddy_server.guard import local_addresses
from brobuddy_server.routes.integrations import _secure_ingress, _sync_lock
from brobuddy_server.settings import SettingsError

logger = logging.getLogger("brobuddy.server.routes.settings")
router = APIRouter(prefix="/api/settings", tags=["settings"])


@router.get("")
async def get_settings(request: Request, _token: str = Depends(verify_http_token)) -> Dict[str, Any]:
    """Retrieve non-sensitive provider configuration metadata and security flags."""
    server_state = request.app.state.server_state
    try:
        return server_state.provider_settings.public()
    except SettingsError as err:
        raise HTTPException(status_code=err.status, detail=str(err))
    except Exception:
        raise HTTPException(status_code=500, detail="Failed to load provider settings.")


async def _provider_payload(request: Request) -> dict:
    # Don't include a submitted credential in a validation error, even for malformed JSON.
    try:
        data = await request.json()
    except ValueError:
        data = None
    if not isinstance(data, dict):
        raise HTTPException(422, "Expected a JSON object.")
    if any(data.get(k) for k in ("api_key", "fish_api_key", "mac_admin_password")) and not _secure_ingress(request):
        raise HTTPException(403, "Submit API keys over HTTPS or from this computer.")
    return data


@router.put("")
async def update_settings(
    request: Request,
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    """Save updated provider settings with write-only credentials and atomic rollback."""
    payload = await _provider_payload(request)
    server_state = request.app.state.server_state
    try:
        async with _sync_lock(request):
            return server_state.provider_settings.save(payload)
    except SettingsError as err:
        raise HTTPException(status_code=err.status, detail=str(err))
    except Exception:
        logger.warning("Settings update failed")
        raise HTTPException(status_code=500, detail="Failed to apply provider settings.")


def _remote_access_view(request: Request) -> Dict[str, Any]:
    state = request.app.state.server_state
    enabled = state.provider_settings.remote_access_enabled
    bound = state.config.server.host
    return {
        "enabled": enabled,
        "requires_restart": effective_bind_host(bound, enabled) != bound,
        "addresses": local_addresses(),
    }


@router.get("/remote-access")
async def get_remote_access(request: Request, _token: str = Depends(require_master_token)) -> Dict[str, Any]:
    """Whether paired devices may reach this computer over LAN/Tailscale."""
    return _remote_access_view(request)


@router.put("/remote-access")
async def put_remote_access(payload: Dict[str, Any], request: Request,
                            _token: str = Depends(require_master_token)) -> Dict[str, Any]:
    """Turn remote access on or off. Binding changes after the server restarts;
    turning it off blocks other devices immediately."""
    if set(payload) != {"enabled"} or type(payload.get("enabled")) is not bool:
        raise HTTPException(status_code=422, detail='Send {"enabled": true} or {"enabled": false}.')
    try:
        request.app.state.server_state.provider_settings.set_remote_access(payload["enabled"])
    except SettingsError as err:
        raise HTTPException(status_code=err.status, detail=str(err))
    logger.info("Remote access %s", "enabled" if payload["enabled"] else "disabled")
    return _remote_access_view(request)


@router.put("/approval-mode")
async def put_approval_mode(payload: Dict[str, Any], request: Request,
                            _token: str = Depends(require_master_token)) -> Dict[str, Any]:
    """Auto / Safe / Full Control. Only the app on this Mac may change it (a paired phone gets 403)."""
    if set(payload) != {"mode"}:
        raise HTTPException(status_code=422, detail='Send {"mode": "auto" | "safe" | "full"}.')
    state = request.app.state.server_state
    try:
        state.provider_settings.set_approval_mode(payload["mode"])
    except SettingsError as err:
        raise HTTPException(status_code=err.status, detail=str(err))
    logger.info("Approval mode set to %s", payload["mode"])
    await state.agent_ws_manager.broadcast_json({"type": "approval_mode", "approval_mode": payload["mode"]})
    return {"approval_mode": payload["mode"]}


def _discord_view(request: Request) -> Dict[str, Any]:
    """Non-secret Discord settings. The bot token is never returned, only whether one exists."""
    from brobuddy_server import discord_bot
    cfg = discord_bot.load_config()
    owners = [str(i) for i in cfg["owner_user_ids"]]
    token_configured = bool(discord_bot.load_token())
    disabled = (discord_bot.env("DISCORD") or "1").strip().lower() in ("0", "false", "off", "no")
    return {
        "enabled": not disabled and getattr(request.app.state.server_state, "discord_bot", None) is not None,
        "owner_user_ids": owners,
        "token_configured": token_configured,
        "bot_configured": token_configured and bool(owners),
        "guild_id": str(cfg["guild_id"]),
        "text_channel_id": str(cfg["text_channel_id"]),
        "voice_channel_id": str(cfg["voice_channel_id"]),
    }


@router.get("/discord")
async def get_discord(request: Request, _token: str = Depends(require_master_token)) -> Dict[str, Any]:
    """Who may command the Discord bot (master token only)."""
    return await run_in_threadpool(_discord_view, request)


@router.put("/discord")
async def put_discord(payload: Dict[str, Any], request: Request,
                      _token: str = Depends(require_master_token)) -> Dict[str, Any]:
    """Replace the Discord owner list. The running bot uses it at once; other keys stay untouched."""
    from brobuddy_server import discord_bot
    if set(payload) != {"owner_user_ids"}:
        raise HTTPException(status_code=422, detail='Send {"owner_user_ids": ["<discord user id>", ...]}.')
    try:
        owners = discord_bot.parse_owner_ids(payload["owner_user_ids"])
    except ValueError as err:
        raise HTTPException(status_code=422, detail=str(err))
    try:
        await run_in_threadpool(discord_bot.save_config, {"owner_user_ids": owners})
    except OSError:
        logger.warning("Discord settings could not be saved")
        raise HTTPException(status_code=500, detail="Could not save Discord settings.")
    bot = getattr(request.app.state.server_state, "discord_bot", None)
    if bot is not None:
        bot.set_owner_ids([int(i) for i in owners])
    logger.info("Discord owners updated (%d)", len(owners))
    return await run_in_threadpool(_discord_view, request)


@router.post("/models")
async def discover_models(
    request: Request,
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    """Query model catalog using draft credentials or the currently saved provider configuration."""
    payload = await _provider_payload(request)
    server_state = request.app.state.server_state
    try:
        client = _draft_or_saved_client(server_state, payload)
        models = await client.models()
        normalized = []
        for entry in models:
            if isinstance(entry, dict) and isinstance(entry.get("id"), str):
                normalized.append({
                    "id": entry["id"],
                    "name": entry.get("name") or entry["id"],
                    "context_window": entry.get("context_window"),
                })
        return {"models": normalized}
    except SettingsError as err:
        raise HTTPException(status_code=err.status, detail=str(err))
    except Exception:
        raise HTTPException(
            status_code=502,
            detail="Model discovery is unavailable for this provider. You can enter a model ID manually.",
        )


@router.post("/test")
async def test_provider(
    request: Request,
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    """Send a lightweight test generation prompt to verify provider connectivity."""
    import time as _time
    payload = await _provider_payload(request)
    server_state = request.app.state.server_state
    started = _time.monotonic()
    try:
        client = _draft_or_saved_client(server_state, payload)
        ok = await client.test()
        latency_ms = round((_time.monotonic() - started) * 1000, 1)
        if not ok:
            return {
                "success": False,
                "response": None,
                "latency_ms": latency_ms,
                "error": "Provider test generation returned an empty or invalid response.",
            }
        return {
            "success": True,
            "response": f"Successfully verified connectivity to model '{client.model}'.",
            "latency_ms": latency_ms,
            "error": None,
        }
    except SettingsError as err:
        raise HTTPException(status_code=err.status, detail=str(err))
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(
            status_code=502,
            detail="Provider request failed. Verify your server URL, API key, model ID, and network connection.",
        )


def _draft_or_saved_client(server_state: Any, payload: Dict[str, Any]) -> Any:
    """Build a ProviderClient from draft body fields when present, else the saved config.

    Draft credentials are used for probing only and are never persisted here.
    """
    from brobuddy_core.provider import ProviderClient, is_loopback, provider_origin
    from brobuddy_server.settings import SettingsError as _SettingsError

    if not isinstance(payload, dict):
        payload = {}
    draft_keys = {"base_url", "protocol", "model", "api_key"}
    if any(k in payload for k in draft_keys):
        saved = server_state.provider_settings.public()
        base_url = str(payload.get("base_url") or saved["base_url"])
        protocol = str(payload.get("protocol") or saved["protocol"])
        model = str(payload.get("model") or saved["model"])
        api_key = payload.get("api_key")
        if api_key is None:
            # The saved key only ever goes back to the saved provider (scheme, host and port).
            try:
                origin = provider_origin(base_url)
                same_origin = origin == provider_origin(saved["base_url"])
            except ValueError:
                raise _SettingsError("Invalid provider URL.", 422) from None
            if not saved["api_key_configured"] and is_loopback(origin[1]):
                return ProviderClient(base_url, protocol, model, "")
            if not same_origin:
                raise _SettingsError("Enter the API key for this provider URL to test it.", 422)
            try:
                saved_client = server_state.provider_settings.client()
                api_key = saved_client.api_key
            except _SettingsError:
                api_key = ""
        if not isinstance(api_key, str) or not api_key.strip():
            raise _SettingsError("Provide an API key to test or discover models with these settings.", 422)
        return ProviderClient(base_url, protocol, model, api_key)
    return server_state.provider_settings.client()


@router.get("/bridge")
async def bridge_status(request: Request, _token: str = Depends(verify_http_token)) -> Dict[str, Any]:
    """Compatibility startup probe for the desktop app, not a model availability test."""
    return {"ready": True, "step": "ready", "message": "Local server is ready.", "provider": "own"}


@router.get("/briefings")
async def get_briefings(request: Request, _token: str = Depends(verify_http_token)) -> Dict[str, Any]:
    """Morning briefing and alert toggles."""
    return request.app.state.server_state.briefings.config.public()


@router.put("/briefings")
async def update_briefings(
    payload: Dict[str, Any],
    request: Request,
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    try:
        return request.app.state.server_state.briefings.update(payload)
    except ValueError as err:
        raise HTTPException(status_code=422, detail=str(err))


briefing_router = APIRouter(prefix="/api/briefing", tags=["briefing"])


@briefing_router.post("/run")
async def run_briefing(
    request: Request,
    deliver: bool = True,
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    """Build the morning briefing now (ignores the schedule and the enabled toggle)."""
    return await request.app.state.server_state.briefings.run_briefing(deliver=deliver)
