"""
Unit tests for BroBuddy Server REST endpoints: /health, /api/system/info, /api/screen/snapshot, and /api/agent/*.
"""

from __future__ import annotations

import unittest
from unittest.mock import patch
from fastapi.testclient import TestClient
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


class TestRoutes(unittest.TestCase):

    def setUp(self) -> None:
        self.config = ServerConfig()
        self.config.server.auth_token = "secret_test_token"
        self.app = create_app(config=self.config)
        self.client = TestClient(self.app)
        self.headers = {"Authorization": "Bearer secret_test_token"}

    def test_health_check(self) -> None:
        res = self.client.get("/health")
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertEqual(data.get("status"), "online")
        self.assertIn("uptime_seconds", data)
        self.assertIn("screen", data)
        self.assertIn("clients", data)
        self.assertIn("security", data)

    def test_system_info_endpoint(self) -> None:
        # Unauthorized without token
        res = self.client.get("/api/system/info")
        self.assertEqual(res.status_code, 401)

        # Authorized with token
        res = self.client.get("/api/system/info", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertIn("hostname", data)
        self.assertIn("platform", data)
        self.assertIn("disk", data)
        self.assertIn("battery", data)

    def test_screen_snapshot_endpoint(self) -> None:
        # Unauthorized
        res = self.client.get("/api/screen/snapshot")
        self.assertEqual(res.status_code, 401)

        # Authorized
        res = self.client.get("/api/screen/snapshot?scale=0.25&quality=60", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.headers.get("content-type"), "image/jpeg")
        self.assertGreater(len(res.content), 0)
        self.assertIn("x-display-width", res.headers)
        self.assertIn("x-display-height", res.headers)

    def test_agent_command_dispatch(self) -> None:
        # Unauthorized
        res = self.client.post("/api/agent/command", json={"command": "Check system"})
        self.assertEqual(res.status_code, 401)

        # Empty command rejected
        res = self.client.post("/api/agent/command", json={"command": "   "}, headers=self.headers)
        self.assertEqual(res.status_code, 400)

        # No login or external service: the authenticated request is sufficient.
        manager = self.app.state.server_state.agent_ws_manager
        with patch.object(manager, "_run_agent_task") as run:
            res = self.client.post("/api/agent/command", json={"command": "Check disk space"}, headers=self.headers)
            run.assert_awaited_once_with("Check disk space")
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertEqual(data.get("status"), "dispatched")
        self.assertEqual(data.get("command"), "Check disk space")

    def test_desktop_has_no_account_or_sync_routes(self) -> None:
        paths = self.app.openapi()["paths"]
        for prefix in ("/api/auth/google", "/api/auth/paired_session", "/api/auth/logout", "/api/me",
                       "/api/billing", "/api/admin", "/api/chat/sync", "/api/family", "/api/referral",
                       "/api/integrations/fish/account"):
            self.assertFalse(any(p == prefix or p.startswith(prefix + "/") for p in paths), prefix)

    def test_desktop_startup_probe_requires_auth(self) -> None:
        self.assertEqual(self.client.get("/api/settings/bridge").status_code, 401)
        res = self.client.get("/api/settings/bridge", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json()["provider"], "own")

    def test_agent_cancel_endpoint(self) -> None:
        res = self.client.post("/api/agent/cancel", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertEqual(data.get("status"), "ok")


if __name__ == "__main__":
    unittest.main()
