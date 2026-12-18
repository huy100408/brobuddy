"""Master-only model router settings. Never echo request data or upstream errors."""
from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Request

from brobuddy_core.provider import ProviderError
from brobuddy_core.providers import kinds as K
from brobuddy_server.auth import require_master_token
from brobuddy_server.routes.integrations import _secure_ingress, _sync_lock
from brobuddy_server.settings import SettingsError

router = APIRouter(prefix="/api/settings/router", tags=["settings"], dependencies=[Depends(require_master_token)])


def _settings(request: Request):
    return request.app.state.server_state.provider_settings.router


async def _payload(request: Request, allow_empty: bool = False) -> dict:
    # Framework type-validation errors can reflect the offending value, including a key.
    try:
        raw = await request.body()
        if allow_empty and not raw.strip():
            return {}
        data = await request.json()
        if isinstance(data, dict):
            return data
    except (ValueError, RecursionError):
        pass
    raise HTTPException(422, "Expected a JSON object.")


async def _public(request: Request, force: bool = False) -> dict:
    settings = _settings(request)
    try:
        await settings.discovery.refresh(force=force)
        return settings.public()
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None


@router.get("")
async def get_router(request: Request):
    return await _public(request)


@router.post("/refresh")
async def refresh_router(request: Request):
    await _payload(request, allow_empty=True)
    return await _public(request, force=True)


@router.put("")
async def update_router(request: Request):
    if not _secure_ingress(request):
        raise HTTPException(403, "Update credentials over HTTPS or from this computer.")
    payload = await _payload(request)
    try:
        async with _sync_lock(request):
            _settings(request).save(payload)
        return await _public(request, force=True)
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None


@router.post("/auto")
async def auto_router(request: Request):
    """Every tier -> best detected provider, routing on."""
    await _payload(request, allow_empty=True)
    settings = _settings(request)
    try:
        await settings.discovery.refresh(force=True)
        async with _sync_lock(request):
            settings.auto()
        return settings.public()
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None


@router.post("/models")
async def list_models(request: Request):
    payload = await _payload(request)
    kind = payload.get("provider")
    if set(payload) != {"provider"} or not isinstance(kind, str) or kind not in K.KINDS:
        raise HTTPException(422, "Select one provider.")
    try:
        models = await _settings(request).models(kind)
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None
    except ProviderError as exc:
        raise HTTPException(502, exc.friendly or "Model discovery is unavailable. Enter a model ID manually.") from None
    except Exception:
        raise HTTPException(502, "Model discovery is unavailable. Enter a model ID manually.") from None
    return {"models": models, "verified": False,
            "message": "Model listing does not verify generation or tool support."}


@router.post("/test")
async def test_router(request: Request):
    settings = _settings(request)
    payload = await _payload(request)
    tier, provider, model = payload.get("tier"), payload.get("provider"), payload.get("model")
    say_hi = payload.pop("say_hi", False)
    by_tier = set(payload) == {"tier"} and isinstance(tier, str) and tier in settings.tiers
    by_provider = (set(payload) <= {"provider", "model"} and "provider" in payload and isinstance(provider, str)
                   and (provider in K.KINDS or provider == K.AUTO) and (model is None or isinstance(model, str)))
    if not isinstance(say_hi, bool):
        raise HTTPException(422, "say_hi must be true or false.")
    if not (by_tier or by_provider):
        raise HTTPException(422, "Select one saved model tier, or one provider.")
    try:
        if by_tier:
            return await settings.run_test(tier=tier, say_hi=say_hi)
        return await settings.run_test(provider=provider, model=model, say_hi=say_hi)
    except SettingsError as exc:
        raise HTTPException(exc.status, str(exc)) from None
    except ValueError:
        raise HTTPException(422, "Invalid provider or model.") from None
    except Exception:
        raise HTTPException(502, "Provider test failed. Check the provider and try again.") from None
