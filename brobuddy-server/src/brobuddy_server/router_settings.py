"""Router settings for the local desktop: per-tier provider choice, provider detection, write-only keys.

Metadata shares ProviderSettings' atomic file; API keys live only in the OS keychain (one per provider kind,
shared by all tiers, bound to the endpoint origin). Nothing here ever returns, logs or echoes a key or raw
upstream error text.
"""
from __future__ import annotations

import asyncio
import hashlib
import re
import time
import urllib.parse
import uuid
from dataclasses import replace
from typing import Any

from brobuddy_core.provider import ProviderClient, ProviderError, is_loopback, provider_origin, validate_base_url
from brobuddy_core.providers import detect, kinds as K
from brobuddy_core.providers.factory import make_client
from brobuddy_core.router import ModelRouter, TierConfig, default_tiers
from brobuddy_core.router_discovery import ProviderDiscovery
from brobuddy_server.settings import SettingsError

SECRET_KINDS = K.API_KINDS
TEST_TIMEOUT = 30.0
_TEST_SYSTEM = "You are a helpful assistant."
_TEST_PROMPT = "Reply with the single word OK."
# Onboarding's "say hi": a real generation the user can read.
_HI_PROMPT = "Say hi to your new friend in at most eight friendly words. No emoji."
_NO_AI = ("No AI is ready yet. Sign in to Claude Code or Codex, start Ollama or LM Studio, or add an API key.",
          "Open BroBuddy settings and pick an AI.")


def _binding(base_url: str) -> str:
    # Binding is part of the Keychain account name, not editable origin metadata.
    return hashlib.sha256(repr(provider_origin(base_url)).encode()).hexdigest()


def _clean_model(model: Any) -> str:
    if not isinstance(model, str) or len(model) > 256 or (model and not model.isprintable()):
        raise ValueError("Invalid model")
    return model.strip()


def _clean_url(kind: str, value: Any) -> str | None:
    """Validated endpoint override for an editable kind, or None to use the default."""
    if value is None or value == "":
        return None
    url = validate_base_url(value)
    if kind in K.LOCAL_KINDS and not is_loopback(urllib.parse.urlsplit(url).hostname):
        raise ValueError("Local servers must be on this computer")
    return url


class RouterSettings:
    def __init__(self, provider):
        self.provider = provider
        self.enabled = False
        self.classifier_enabled = False
        self.tiers: dict[str, TierConfig] = default_tiers()
        self._providers: dict[str, dict] = {}     # kind -> {"base_url": str|None, "secret_account": str|None}
        self.discovery = ProviderDiscovery(self._key_flags, self._url_overrides)
        try:
            saved = provider._data["router"]
            if saved is not None:
                self._load(saved)
            else:
                self.enabled = not provider._blocked   # fresh install: use whatever AI is detected ("auto")
        except (TypeError, ValueError, KeyError, AttributeError):
            provider._blocked = True
        self._apply()

    # ---- state ---------------------------------------------------------------------------------------------
    def _key_flags(self) -> dict[str, bool]:
        return {kind: bool(cfg.get("secret_account")) for kind, cfg in self._providers.items()}

    def _url_overrides(self) -> dict[str, str]:
        return {kind: cfg["base_url"] for kind, cfg in self._providers.items() if cfg.get("base_url")}

    def base_url(self, kind: str) -> str | None:
        return self._providers.get(kind, {}).get("base_url") or K.KINDS[kind].base_url

    def _load(self, saved: dict) -> None:
        if not isinstance(saved, dict) or type(saved.get("enabled")) is not bool or set(saved["tiers"]) != set(self.tiers):
            raise ValueError
        providers: dict[str, dict] = {}
        tiers: dict[str, TierConfig] = {}
        if "providers" in saved:
            for kind, cfg in saved["providers"].items():
                if kind not in SECRET_KINDS + K.LOCAL_KINDS or set(cfg) - {"base_url", "secret_account"}:
                    raise ValueError
                url = _clean_url(kind, cfg.get("base_url")) if K.KINDS[kind].base_url_editable else None
                account = cfg.get("secret_account")
                effective = url or K.KINDS[kind].base_url
                if account is not None and (kind not in SECRET_KINDS or not effective or not re.fullmatch(
                        r"router-[0-9a-f]{32}-" + _binding(effective), account)):
                    raise ValueError("Credential origin mismatch")
                providers[kind] = {"base_url": url, "secret_account": account}
            for name, values in saved["tiers"].items():
                tiers[name] = self._tier(name, values.get("provider"), values.get("model", ""), values.get("enabled", True))
        else:
            tiers, providers = self._migrate_legacy(saved["tiers"])
        self._providers, self.tiers = providers, tiers
        self.enabled = saved["enabled"] and not self.provider._blocked
        self.classifier_enabled = saved.get("classifier_enabled") is True

    def _migrate_legacy(self, old: dict) -> tuple[dict[str, TierConfig], dict[str, dict]]:
        """Old per-tier {base_url, model, protocol, secret_account} -> provider kinds. The retired gateway
        (port 20128) becomes `auto`; one custom endpoint becomes `openai_compatible` and keeps its key."""
        tiers: dict[str, TierConfig] = {}
        providers: dict[str, dict] = {}
        for name, values in old.items():
            try:
                url = validate_base_url(values["base_url"])
                parts = urllib.parse.urlsplit(url)
                model, enabled = str(values.get("model", "")), values.get("enabled", True) is True
                loopback = is_loopback(parts.hostname)
                if loopback and parts.port == 11434:
                    kind = K.OLLAMA
                elif loopback and parts.port == 1234:
                    kind = K.LMSTUDIO
                elif loopback and parts.port == 20128:
                    tiers[name] = self._tier(name, K.AUTO, "", enabled)
                    continue
                elif values.get("protocol") == "anthropic" and parts.hostname == "api.anthropic.com":
                    kind = K.ANTHROPIC_API
                elif "openai_compatible" not in providers or providers["openai_compatible"]["base_url"] == url:
                    kind = K.OPENAI_COMPATIBLE
                    providers[kind] = {"base_url": url, "secret_account": providers.get(kind, {}).get("secret_account")
                                       or values.get("secret_account")}
                else:
                    tiers[name] = self._tier(name, K.AUTO, "", enabled)
                    continue
                if kind in K.LOCAL_KINDS and url != K.KINDS[kind].base_url:
                    providers[kind] = {"base_url": url, "secret_account": None}
                tiers[name] = self._tier(name, kind, model, enabled)
            except (KeyError, ValueError, TypeError):
                tiers[name] = self._tier(name, K.AUTO, "", True)
        return tiers, providers

    def _tier(self, name: str, kind: Any, model: Any, enabled: Any) -> TierConfig:
        if (kind != K.AUTO and kind not in K.KINDS) or type(enabled) is not bool:
            raise ValueError("Invalid tier")
        model = _clean_model(model)
        if kind in K.API_KINDS and not model and K.KINDS[kind].needs_model:
            raise ValueError("A model is required for this provider")
        return TierConfig(model=model, enabled=enabled, provider=kind, tier=name)

    def _apply(self) -> None:
        tiers = {}
        for name, cfg in self.tiers.items():
            info = K.KINDS.get(cfg.provider)
            tiers[name] = replace(cfg, base_url=(self.base_url(cfg.provider) or "") if info and info.protocol else "",
                                  protocol=(info.protocol if info and info.protocol else "openai"))
        self.provider.agent.model_router = ModelRouter(
            enabled=self.enabled, tiers=tiers, classifier_enabled=self.classifier_enabled, client_factory=self.client)

    # ---- clients -------------------------------------------------------------------------------------------
    def _resolve(self, provider: str, model: str, tier: str) -> tuple[str, str] | None:
        statuses = self.discovery.statuses
        if provider == K.AUTO or (not model and provider in K.LOCAL_KINDS) or not statuses:
            statuses = self.discovery.refresh_sync()
        return detect.resolve(provider, model, tier, statuses)

    def _key_for(self, kind: str) -> str:
        account = self._providers.get(kind, {}).get("secret_account")
        if not account:
            return ""
        try:
            key = self.provider.secrets.get(account)
            if not key:
                raise ValueError
            return key
        except Exception:
            raise SettingsError("Saved API key unavailable. Save this provider's key again.") from None

    def _build(self, kind: str, model: str) -> ProviderClient:
        key = ""
        if kind in SECRET_KINDS:
            key = self._key_for(kind)
            if not key and kind != K.OPENAI_COMPATIBLE:
                message, fix = detect.friendly(kind, "needs_key")
                raise ProviderError(message, retryable=True, code="needs_key", friendly=message, fix=fix)
        if kind == K.OPENAI_COMPATIBLE and not self.base_url(kind):
            message, fix = detect.friendly(kind, "needs_url")
            raise ProviderError(message, retryable=True, code="needs_url", friendly=message, fix=fix)
        return make_client(kind, model, base_url=self.base_url(kind), api_key=key,
                           timeout=self.provider.agent.config.bridge.timeout_seconds)

    def client(self, tier: TierConfig) -> ProviderClient:
        self.provider._ensure_available()
        resolved = self._resolve(tier.provider, tier.model, tier.tier or "normal")
        if resolved is None:
            raise ProviderError(_NO_AI[0], retryable=True, code="not_installed", friendly=_NO_AI[0], fix=_NO_AI[1])
        return self._build(*resolved)

    # ---- public shape --------------------------------------------------------------------------------------
    def public(self) -> dict:
        self.provider._ensure_available()
        statuses = self.discovery.statuses
        recommended, reason = detect.recommend(statuses) if statuses else (None, "Checking\u2026")
        tiers = {}
        for name, tier in self.tiers.items():
            resolved = detect.resolve(tier.provider, tier.model, name, statuses) if statuses else None
            kind = resolved[0] if resolved else (tier.provider if tier.provider != K.AUTO else None)
            info = K.KINDS.get(kind) if kind else None
            tiers[name] = {"provider": tier.provider, "model": tier.model, "enabled": tier.enabled,
                           "base_url": (self.base_url(kind) if info and info.protocol else None),
                           "protocol": info.protocol if info else None,
                           "resolved": {"provider": resolved[0], "model": resolved[1]} if resolved else None}
        rows = []
        for status in statuses:
            row = status.public()
            if K.KINDS[status.kind].protocol:
                row["base_url"] = self.base_url(status.kind)
            rows.append(row)
        return {"enabled": self.enabled, "classifier_enabled": self.classifier_enabled, "tiers": tiers,
                "providers": rows, "recommended": {"provider": recommended, "reason": reason}}

    # ---- saving --------------------------------------------------------------------------------------------
    def _prepare(self, payload: dict):
        if payload.keys() - {"enabled", "classifier_enabled", "tiers", "providers"}:
            raise ValueError
        enabled = payload.get("enabled", self.enabled)
        classifier = payload.get("classifier_enabled", self.classifier_enabled)
        if (type(enabled) is not bool or type(classifier) is not bool
                or not isinstance(payload.get("tiers", {}), dict) or not isinstance(payload.get("providers", {}), dict)):
            raise ValueError
        tiers = dict(self.tiers)
        for name, update in payload.get("tiers", {}).items():
            if name not in tiers or not isinstance(update, dict) or update.keys() - {"provider", "model", "enabled"}:
                raise ValueError
            prev = tiers[name]
            tiers[name] = self._tier(name, update.get("provider", prev.provider), update.get("model", prev.model),
                                     update.get("enabled", prev.enabled))
        providers = {kind: dict(cfg) for kind, cfg in self._providers.items()}
        new_keys: dict[str, str] = {}
        retired: list[str] = []
        for kind, update in payload.get("providers", {}).items():
            info = K.KINDS.get(kind)
            if (info is None or kind in K.CLI_KINDS or not isinstance(update, dict)
                    or update.keys() - {"api_key", "clear_api_key", "base_url"}):
                raise ValueError
            fields = dict(update)
            clear = fields.pop("clear_api_key", False)
            if type(clear) is not bool or (clear and "api_key" in fields):
                raise ValueError
            if ("api_key" in fields or clear) and kind not in SECRET_KINDS:
                raise ValueError
            if "base_url" in fields and not info.base_url_editable:
                raise ValueError
            current = providers.get(kind, {"base_url": None, "secret_account": None})
            url = _clean_url(kind, fields["base_url"]) if "base_url" in fields else current["base_url"]
            effective = url or info.base_url
            account = None if clear else current["secret_account"]
            if "api_key" in fields:
                key = fields["api_key"]
                if not isinstance(key, str) or not re.fullmatch(r"[!-~]{1,8192}", key) or not effective:
                    raise ValueError
                account = f"router-{uuid.uuid4().hex}-" + _binding(effective)
                new_keys[account] = key
            elif account and (not effective or not re.fullmatch(r"router-[0-9a-f]{32}-" + _binding(effective), account)):
                raise ValueError("Replace or clear the key when changing origins")
            if current["secret_account"] and current["secret_account"] != account:
                retired.append(current["secret_account"])
            providers[kind] = {"base_url": url, "secret_account": account}
        return enabled, classifier, tiers, providers, new_keys, retired

    def _busy(self) -> bool:
        p = self.provider
        task = p.manager._current_task
        return (task is not None and not task.done()) or bool(getattr(p.agent, "_run_id", ""))

    def save(self, payload: dict) -> dict:
        p = self.provider
        p._ensure_available()
        if self._busy():
            raise SettingsError("Wait for the active task to finish before changing routing.", 409)
        try:
            enabled, classifier, tiers, providers, new_keys, retired = self._prepare(payload)
        except (ValueError, TypeError, KeyError):
            raise SettingsError("Invalid router settings. Replace or clear the key when changing origins.", 422) from None
        kept = {k: v for k, v in providers.items() if v["base_url"] or v["secret_account"]}
        metadata = {"enabled": enabled, "classifier_enabled": classifier, "schema": 2,
                    "tiers": {name: {"provider": t.provider, "model": t.model, "enabled": t.enabled}
                              for name, t in tiers.items()},
                    "providers": kept}
        updated = {**p._data, "router": metadata, "revision": p._data["revision"] + 1}
        written = []
        try:
            for account, key in new_keys.items():
                written.append(account)
                p.secrets.set(account, key)
            p._persist(updated)
        except Exception:
            for account in written:
                try:
                    p.secrets.delete(account)
                except Exception:
                    pass
            raise SettingsError("Router settings could not be saved securely.") from None
        p._data = updated
        self.enabled, self.classifier_enabled, self.tiers, self._providers = enabled, classifier, tiers, kept
        self.discovery._expiry = 0.0     # keys/URLs may have changed what is "ready"
        self._apply()
        # Never send previous chat history to newly selected providers.
        p.agent.messages.clear()
        p.agent._histories.clear()
        p.agent._previous_tiers.clear()
        cleanup_failed = False
        for account in retired:
            try:
                p.secrets.delete(account)
            except Exception:
                cleanup_failed = True
        if cleanup_failed:
            raise SettingsError("Settings saved, but an unused Keychain entry could not be removed.")
        return self.public()

    def auto(self) -> dict:
        """Every tier -> auto (best detected provider), routing on. Keys and endpoints are untouched."""
        return self.save({"enabled": True, "tiers": {name: {"provider": K.AUTO, "model": "", "enabled": True}
                                                     for name in self.tiers}})

    # ---- actions -------------------------------------------------------------------------------------------
    async def models(self, kind: str) -> list[dict[str, str]]:
        self.provider._ensure_available()
        if kind not in K.KINDS:
            raise ValueError
        if kind == K.CLAUDE_CLI:
            return list(K.CLAUDE_MODELS)
        if kind in K.CLI_KINDS or kind in K.LOCAL_KINDS:
            await self.discovery.refresh(force=True)
            status = self.discovery.status(kind)
            return list(status.models) if status else []
        client = self._build(kind, "unused")
        return await client.models()

    async def run_test(self, *, tier: str | None = None, provider: str | None = None, model: str | None = None,
                       say_hi: bool = False) -> dict:
        """One harmless prompt, no tools/history. Provider-level problems come back as success:false + a code."""
        self.provider._ensure_available()
        started = time.monotonic()
        name = tier or "normal"
        if tier is not None:
            cfg = self.tiers[tier]
            provider, model = cfg.provider, cfg.model
        if provider != K.AUTO and provider not in K.KINDS:
            raise ValueError
        model = _clean_model(model or "")

        def result(kind: str | None, used: str, code: str | None, reply: str | None = None) -> dict:
            error = fix = None
            if code == "no_ai":
                error, fix = _NO_AI
            elif code is not None:
                error, fix = detect.friendly(kind or K.CLAUDE_CLI, code)
            return {"success": code is None, "latency_ms": round((time.monotonic() - started) * 1000, 1),
                    "provider": kind, "model": used, "error_code": "not_installed" if code == "no_ai" else code,
                    "error": error, "fix": fix, "reply": reply}

        await self.discovery.refresh(force=True)
        resolved = detect.resolve(provider, model, name, self.discovery.statuses)
        if resolved is None:
            if provider == K.AUTO:
                return result(None, "", "no_ai")
            return result(provider, "", "no_model" if K.KINDS[provider].needs_model else "not_installed")
        kind, used = resolved
        status = self.discovery.status(kind)
        if status is not None and kind not in K.API_KINDS and status.status in (
                "not_installed", "not_signed_in", "not_running", "no_models"):
            return result(kind, used, "no_model" if status.status == "no_models" else status.status)
        if status is not None and kind in K.API_KINDS and status.status in ("needs_key", "needs_url"):
            return result(kind, used, status.status)
        try:
            client = await asyncio.to_thread(self._build, kind, used)
            data = await asyncio.wait_for(client.generate(
                [{"role": "user", "content": _HI_PROMPT if say_hi else _TEST_PROMPT}], _TEST_SYSTEM, max_tokens=32), TEST_TIMEOUT)
        except asyncio.TimeoutError:
            return result(kind, used, "timeout")
        except SettingsError:
            return result(kind, used, "needs_key")
        except ProviderError as exc:
            return result(kind, used, self._error_code(exc))
        except Exception:
            return result(kind, used, "failed")
        text = self._reply_text(data, getattr(client, "protocol", "openai"))
        return result(kind, used, None if text else "empty_reply", (text[:80] if say_hi else text[:40]) if text else None)

    @staticmethod
    def _error_code(exc: ProviderError) -> str:
        if exc.code:
            return exc.code
        match = re.search(r"HTTP (\d{3})", str(exc))
        status = int(match.group(1)) if match else 0
        return {401: "bad_key", 403: "bad_key", 404: "no_model", 429: "rate_limited", 402: "rate_limited"}.get(status, "failed")

    @staticmethod
    def _reply_text(data: dict, protocol: str) -> str:
        try:
            if protocol == "anthropic":
                return "".join(b.get("text", "") for b in data["content"] if b.get("type") == "text").strip()
            return (data["choices"][0]["message"]["content"] or "").strip()
        except (KeyError, TypeError, IndexError, AttributeError):
            return ""
