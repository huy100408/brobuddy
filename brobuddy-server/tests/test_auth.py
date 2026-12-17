"""
Unit tests for BroBuddy Server token authentication and authorization checks.
"""

from __future__ import annotations

import unittest
from fastapi.testclient import TestClient
from brobuddy_server.app import create_app
from brobuddy_server.auth import compare_tokens
from brobuddy_server.config import ServerConfig


class TestAuth(unittest.TestCase):

    def setUp(self) -> None:
        self.config = ServerConfig()
        self.config.server.auth_token = "test_secret_token_12345"
        self.app = create_app(config=self.config)
        self.client = TestClient(self.app)

    def test_compare_tokens(self) -> None:
        self.assertTrue(compare_tokens("test_token", "test_token"))
        self.assertTrue(compare_tokens("  test_token  ", "test_token"))
        self.assertFalse(compare_tokens("wrong_token", "test_token"))
        self.assertFalse(compare_tokens(None, "test_token"))
        self.assertFalse(compare_tokens("", "test_token"))

    def test_verify_endpoint_unauthorized(self) -> None:
        # No auth header
        res = self.client.post("/api/auth/verify")
        self.assertEqual(res.status_code, 401)

        # Wrong token
        res = self.client.post("/api/auth/verify", headers={"Authorization": "Bearer wrong_token"})
        self.assertEqual(res.status_code, 401)

    def test_verify_endpoint_authorized_bearer(self) -> None:
        res = self.client.post(
            "/api/auth/verify",
            headers={"Authorization": "Bearer test_secret_token_12345"},
        )
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertTrue(data.get("authenticated"))
        self.assertEqual(data.get("status"), "ok")

    def test_verify_endpoint_authorized_custom_header(self) -> None:
        for name in ("X-BroBuddy-Token", "X-Jarvis-Token"):  # legacy name for pre-rename apps
            res = self.client.post("/api/auth/verify", headers={name: "test_secret_token_12345"})
            self.assertEqual(res.status_code, 200)

    def test_query_param_token_is_rejected(self) -> None:
        # Tokens never travel in URLs (logs, history, Referer).
        res = self.client.post("/api/auth/verify?token=test_secret_token_12345")
        self.assertEqual(res.status_code, 401)


if __name__ == "__main__":
    unittest.main()
