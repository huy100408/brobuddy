"""The sandboxed Cesium globe page used by the Windows HUD earth card."""

from __future__ import annotations

import unittest
from fastapi.testclient import TestClient
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


class TestHudGlobe(unittest.TestCase):

    def setUp(self) -> None:
        config = ServerConfig()
        config.server.auth_token = "secret_test_token"
        self.client = TestClient(create_app(config=config))

    def test_globe_page_and_headers(self) -> None:
        res = self.client.get("/hud/globe?olat=1&olon=2&dlat=3&dlon=4")
        self.assertEqual(res.status_code, 200)
        self.assertTrue(res.headers["content-type"].startswith("text/html"))
        csp = res.headers["content-security-policy"]
        self.assertIn("frame-ancestors 'self'", csp)
        self.assertIn("https://cdnjs.cloudflare.com", csp)
        self.assertIn("default-src 'none'", csp)
        self.assertEqual(res.headers["x-content-type-options"], "nosniff")
        self.assertEqual(res.headers["referrer-policy"], "no-referrer")
        self.assertIn("cesium/1.124.0/Cesium.js", res.text)


if __name__ == "__main__":
    unittest.main()
