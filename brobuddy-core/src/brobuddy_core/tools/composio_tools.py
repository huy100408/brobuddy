"""
Composio Platform tools: discover, connect and run third-party app actions
(Gmail, Calendar, GitHub, Slack, ...) for the BroBuddy user.

Every call is a normal BroBuddy tool, so it still goes through the
SecurityGatekeeper; severity is decided per tool slug in security/policy.py.
The project key comes only from the system credential store and is
never logged, returned, or written to disk.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import re
import subprocess
import sys
import threading
import uuid
from pathlib import Path
from typing import Any, Dict, Optional
from brobuddy_core.branding import env, support_dir

KEYCHAIN_SERVICE = "com.jarvis.provider-settings"
KEYCHAIN_ACCOUNT = "provider-composio"
STATE_PATH = support_dir() / "core" / "composio.json"
MAX_RESULT_CHARS = 12000
SLUG_RE = re.compile(r"^[A-Z0-9_]{3,120}$")
TOOLKIT_RE = re.compile(r"^[a-z0-9_]{2,60}$")

_lock = threading.Lock()
_session = None  # cached ToolRouterSession for this process
_session_identity = None
_key_loader = None


def set_key_loader(loader) -> None:
    """The server supplies Keychain-only credentials; replacing/clearing drops sessions."""
    global _key_loader, _session, _session_identity
    with _lock:
        _key_loader = loader
        _session = None
        _session_identity = None


def is_configured() -> bool:
    try:
        return bool(_api_key())
    except Exception:
        return False


class ComposioUnavailable(RuntimeError):
    pass


def _api_key() -> str:
    if _key_loader is not None:
        return _key_loader() or ""
    if sys.platform != "darwin":
        return ""
    try:
        out = subprocess.run(
            ["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", KEYCHAIN_ACCOUNT, "-w"],
            capture_output=True, text=True, timeout=5,
        )
        return out.stdout.strip() if out.returncode == 0 else ""
    except Exception:
        return ""


def _load_state() -> Dict[str, Any]:
    try:
        data = json.loads(STATE_PATH.read_text("utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _save_state(data: Dict[str, Any]) -> None:
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(data), "utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(STATE_PATH)


def user_id() -> str:
    """Stable connection identity for this installation of Composio."""
    override = (env("COMPOSIO_USER_ID") or "").strip()
    if override:
        return override
    state = _load_state()
    uid = state.get("user_id")
    if not isinstance(uid, str) or not uid:
        uid = "brobuddy-" + uuid.uuid4().hex
        state["user_id"] = uid
        _save_state(state)
    return uid


def _get_session():
    """Create the user's session once, persist its ID, and resume it later."""
    global _session, _session_identity
    with _lock:
        key = _api_key()
        if not key:
            _session = None
            _session_identity = None
            raise ComposioUnavailable("Composio is not configured. Add the Composio API key in Settings.")
        uid = user_id()
        identity = (uid, hashlib.sha256(key.encode()).hexdigest())
        if _session is not None and _session_identity == identity:
            return _session
        try:
            from composio import Composio  # type: ignore
        except ImportError:
            raise ComposioUnavailable("The Composio SDK is not installed. Install with: pip install 'brobuddy-core[composio]'") from None
        client = Composio(api_key=key)
        state = _load_state()
        # Never resume a session saved under an unknown previous project credential.
        session = client.create(user_id=uid)
        state.update(session_id=session.session_id, session_user=uid)
        _save_state(state)
        _session = session
        _session_identity = identity
        return session


def _dump(model: Any) -> Any:
    return model.model_dump(mode="json") if hasattr(model, "model_dump") else model


def _bounded(payload: Any) -> Any:
    text = json.dumps(payload, default=str)
    if len(text) <= MAX_RESULT_CHARS:
        return payload
    return text[:MAX_RESULT_CHARS] + "…[truncated]"


async def _call(fn, *args, **kwargs) -> Dict[str, Any]:
    try:
        return await asyncio.to_thread(fn, *args, **kwargs)
    except ComposioUnavailable as exc:
        return {"ok": False, "status": "error", "error": str(exc)}
    except Exception:
        # SDK errors may echo credentials and request bodies.
        return {"ok": False, "status": "error", "error": "Composio request failed. Check the integration in Settings."}


async def composio_search_tools(query: str) -> Dict[str, Any]:
    """Find Composio tool slugs for a task ("send an email", "list my repos")."""
    def run():
        result = _dump(_get_session().search(query=query[:300]))
        return {"ok": True, "untrusted_content": True, "results": _bounded(result)}
    return await _call(run)


async def composio_list_connections(only_connected: bool = True) -> Dict[str, Any]:
    """Which apps the user has connected."""
    def run():
        details = _get_session().toolkits(is_connected=True if only_connected else None, limit=50)
        apps = [{
            "toolkit": item.slug,
            "name": item.name,
            "connected": bool(item.connection and item.connection.is_active),
            "no_auth": item.is_no_auth,
        } for item in details.items]
        return {"ok": True, "apps": apps, "summary": f"{sum(a['connected'] for a in apps)} connected app(s)."}
    return await _call(run)


async def composio_connect(toolkit: str) -> Dict[str, Any]:
    """Get a Connect Link the user opens to authorize an app (e.g. 'gmail')."""
    toolkit = (toolkit or "").strip().lower()
    if not TOOLKIT_RE.match(toolkit):
        return {"ok": False, "status": "error", "error": "Give a toolkit slug such as gmail, googlecalendar or github."}

    def run():
        request = _get_session().authorize(toolkit)
        return {
            "ok": True,
            "toolkit": toolkit,
            "connect_url": request.redirect_url,
            "summary": f"Open this link to connect {toolkit}, then ask me again: {request.redirect_url}",
        }
    return await _call(run)


async def composio_execute(tool_slug: str, arguments: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    """Run one Composio app tool by its exact slug (from composio_search_tools)."""
    slug = (tool_slug or "").strip().upper()
    if not SLUG_RE.match(slug):
        return {"ok": False, "status": "error", "error": "Invalid tool slug."}
    if slug.startswith("COMPOSIO_"):
        # Meta tools (multi-execute, workbench, bash) would hide the real action from the gatekeeper.
        return {"ok": False, "status": "error", "error": "Run app tools one at a time by their own slug."}
    if arguments is not None and not isinstance(arguments, dict):
        return {"ok": False, "status": "error", "error": "arguments must be an object."}

    def run():
        result = _get_session().execute(slug, arguments=arguments or {})
        ok = getattr(result, "result_type", "") == "completed"
        return {
            "ok": ok,
            "status": "completed" if ok else (getattr(result, "result_type", "") or "failed"),
            "tool": slug,
            "log_id": getattr(result, "log_id", None),
            "untrusted_content": True,
            "data": _bounded(_dump(getattr(result, "data", None))) if ok else None,
            "error": None if ok else "Composio tool failed. Check the integration in Settings.",
        }
    return await _call(run)
