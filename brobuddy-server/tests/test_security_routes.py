"""
Unit tests for BroBuddy Server Security Gatekeeper approval REST endpoints.
"""

from __future__ import annotations

import asyncio
import unittest
from fastapi.testclient import TestClient
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


class TestSecurityRoutes(unittest.TestCase):

    def setUp(self) -> None:
        self.config = ServerConfig()
        self.config.server.auth_token = "sec_test_token"
        self.app = create_app(config=self.config)
        self.client = TestClient(self.app)
        self.headers = {"Authorization": "Bearer sec_test_token"}
        self.state = self.app.state.server_state

    def test_pending_approvals_lifecycle(self) -> None:
        # Initially empty
        res = self.client.get("/api/security/pending", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json().get("pending_count"), 0)

        # Create a pending approval request directly in ApprovalManager
        loop = asyncio.new_event_loop()
        req = loop.run_until_complete(
            self.state.approvals.create_request(
                tool_name="execute_shell",
                tool_args={"command": "sudo systemctl restart"},
                severity="CRITICAL",
                reason="Elevated command requires approval",
                requires_masked_input=False,
            )
        )

        # Verify listed in pending
        res = self.client.get("/api/security/pending", headers=self.headers)
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertEqual(data.get("pending_count"), 1)
        item = data.get("requests")[0]
        self.assertEqual(item.get("request_id"), req.request_id)
        self.assertEqual(item.get("tool_name"), "execute_shell")
        self.assertEqual(item.get("severity"), "CRITICAL")

        # Resolve via REST API with APPROVE
        approve_res = self.client.post(
            "/api/security/approve",
            json={
                "request_id": req.request_id,
                "decision": "APPROVE",
                "user_note": "Approved by admin",
            },
            headers=self.headers,
        )
        self.assertEqual(approve_res.status_code, 200)
        self.assertEqual(approve_res.json().get("status"), "ok")

        # Verify future was resolved
        self.assertTrue(req.future.done())
        decision = req.future.result()
        self.assertEqual(decision.decision, "APPROVE")
        self.assertEqual(decision.user_note, "Approved by admin")

        loop.close()

    def test_resolve_nonexistent_approval_returns_404(self) -> None:
        res = self.client.post(
            "/api/security/approve",
            json={"request_id": "non_existent_req_id", "decision": "DENY"},
            headers=self.headers,
        )
        self.assertEqual(res.status_code, 404)


if __name__ == "__main__":
    unittest.main()
