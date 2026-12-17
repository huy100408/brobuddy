"""Every route needs the computer's token or a paired device token; no route needs an account."""
import re
from unittest.mock import patch

import pytest
from fastapi.routing import APIRoute, APIWebSocketRoute
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from tests.test_auth_hardening import app, device_token, master  # noqa: F401  (fixture)

# Reachable without a token: liveness, the HUD shell (it authenticates its own API calls) and code redemption.
PUBLIC = {"/health", "/api/health", "/api/system/info", "/hud", "/hud/assets/{name}", "/hud/globe",
          "/api/pairing/redeem"}
RETIRED_ACCOUNT_ROUTES = [("GET", "/api/me"), ("GET", "/api/auth/google/start"), ("GET", "/api/auth/google/status"),
                          ("GET", "/api/auth/paired_session"), ("GET", "/api/billing/info"),
                          ("POST", "/api/billing/claim"), ("GET", "/api/family"), ("GET", "/api/admin/overview"),
                          ("GET", "/api/integrations/fish/account"), ("POST", "/api/chat/sync")]
LEGACY_ACCOUNT_HEADERS = {"X-BroBuddy-User": "old-session", "X-Jarvis-User": "old-session"}


def _routes(routes):
    for r in routes:
        inner = getattr(r, "original_router", None)
        yield from _routes(inner.routes) if inner is not None else [r]


def test_every_non_public_route_rejects_missing_token(app):  # noqa: F811
    client = TestClient(app)
    routes = list(_routes(app.routes))
    assert {r.path for r in routes if isinstance(r, APIRoute)} >= PUBLIC
    checked = 0
    for route in routes:
        path = re.sub(r"\{[^}]+\}", "x", route.path)
        if isinstance(route, APIWebSocketRoute):
            with pytest.raises(WebSocketDisconnect):
                with client.websocket_connect(path, headers=LEGACY_ACCOUNT_HEADERS):
                    pytest.fail(f"{route.path} accepted a socket without a token")
            checked += 1
        elif isinstance(route, APIRoute) and route.path not in PUBLIC:
            for method in route.methods - {"HEAD"}:
                res = client.request(method, path, headers=LEGACY_ACCOUNT_HEADERS)
                assert res.status_code == 401, (method, route.path, res.status_code)
                checked += 1
    assert checked > 50


def test_retired_account_routes_are_gone(app):  # noqa: F811
    client = TestClient(app)
    for method, path in RETIRED_ACCOUNT_ROUTES:
        assert client.request(method, path, headers=master()).status_code in (404, 405), path


def test_paired_device_runs_commands_without_any_account(app):  # noqa: F811
    client = TestClient(app, client=("127.0.0.2", 50000))  # another device on this machine's loopback range
    headers = master(device_token(app))
    manager = app.state.server_state.agent_ws_manager
    with patch.object(manager.agent, "execute_task", return_value="done"):
        res = client.post("/api/agent/command", headers=headers, json={"command": "hello"})
    assert res.status_code == 200 and res.json()["status"] == "dispatched"
    # Device tokens cannot administer pairing, devices or remote access.
    for method, path in (("GET", "/api/pairing/code"), ("GET", "/api/pairing/devices"),
                         ("PUT", "/api/settings/remote-access")):
        assert client.request(method, path, headers=headers, json={"enabled": True}).status_code == 403
