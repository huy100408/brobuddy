"""
Automated unit tests for ApprovalManager lifecycle and timeouts.
"""

import asyncio
import unittest
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager


class TestApprovalManager(unittest.IsolatedAsyncioTestCase):

    async def test_create_and_resolve_request(self) -> None:
        mgr = ApprovalManager(default_timeout=2)
        req = await mgr.create_request(
            tool_name="write_file",
            tool_args={"path": "/tmp/a.txt"},
            severity="DANGEROUS",
            reason="Writing file",
        )
        self.assertEqual(len(mgr.list_pending()), 1)
        self.assertEqual(mgr.list_pending()[0].request_id, req.request_id)

        # Resolve
        resolved = await mgr.resolve_request(req.request_id, decision=ApprovalDecisionType.APPROVE)
        self.assertTrue(resolved)

        decision = await mgr.wait_for_decision(req.request_id)
        self.assertEqual(decision.decision, ApprovalDecisionType.APPROVE)
        self.assertEqual(len(mgr.list_pending()), 0)

    async def test_approval_timeout_triggers_auto_deny(self) -> None:
        mgr = ApprovalManager(default_timeout=1)
        req = await mgr.create_request(
            tool_name="shell",
            tool_args={"command": "reboot"},
            severity="CRITICAL",
            reason="System reboot",
        )
        decision = await mgr.wait_for_decision(req.request_id, timeout=1)
        self.assertEqual(decision.decision, ApprovalDecisionType.DENY)
        self.assertIn("timed out", str(decision.user_note))
        self.assertEqual(len(mgr.list_pending()), 0)


if __name__ == "__main__":
    unittest.main()
