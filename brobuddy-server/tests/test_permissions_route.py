"""GET /api/permissions: authenticated macOS TCC status for the server process."""

from __future__ import annotations

import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient

from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


class TestPermissionsRoute(unittest.TestCase):
    def setUp(self) -> None:
        config = ServerConfig()
        config.server.auth_token = "secret_test_token"
        self.client = TestClient(create_app(config=config))
        self.headers = {"Authorization": "Bearer secret_test_token"}

    def test_requires_auth(self) -> None:
        self.assertEqual(self.client.get("/api/permissions").status_code, 401)

    def test_reports_status_and_responsible_app(self) -> None:
        with patch("brobuddy_core.macos_permissions.accessibility_trusted", return_value=False), \
             patch("brobuddy_core.macos_permissions.screen_recording_allowed", return_value=True), \
             patch("brobuddy_core.macos_permissions.responsible_process_path",
                   return_value="/Applications/BroBuddy.app/Contents/MacOS/BroBuddyApp"):
            res = self.client.get("/api/permissions", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertIs(data["accessibility"], False)
        self.assertIs(data["screen_recording"], True)
        self.assertEqual(data["process"], "BroBuddy.app")
        self.assertIn("Privacy_Accessibility", data["panes"]["accessibility"])
        self.assertIn("Privacy_ScreenCapture", data["panes"]["screen_recording"])
        self.assertIn("platform", data)


if __name__ == "__main__":
    unittest.main()
