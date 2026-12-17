"""The Terms of Service and Privacy Policy shown by every app must be the same text."""

from __future__ import annotations

import unittest
from pathlib import Path

from fastapi.testclient import TestClient
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig

REPO = Path(__file__).resolve().parents[2]
CANONICAL = REPO / "legal/terms.md"
COPIES = [
    REPO / "brobuddy-ios/BroBuddyApp/Resources/terms.md",
    REPO / "brobuddy-server/src/brobuddy_server/static/hud/terms.md",
]


class TestTerms(unittest.TestCase):

    def test_copies_match_canonical(self) -> None:
        text = CANONICAL.read_text(encoding="utf-8")
        self.assertRegex(text.splitlines()[0], r"^Version: \d{4}-\d{2}-\d{2}(\.\d+)?$")
        for copy in COPIES:
            self.assertEqual(copy.read_text(encoding="utf-8"), text, f"{copy} is out of date: cp legal/terms.md {copy}")

    def test_hud_serves_terms(self) -> None:
        config = ServerConfig()
        config.server.auth_token = "secret_test_token"
        res = TestClient(create_app(config=config)).get("/hud/assets/terms.md")
        self.assertEqual(res.status_code, 200)
        self.assertTrue(res.headers["content-type"].startswith("text/plain"))
        self.assertTrue(res.text.startswith("Version: "))
