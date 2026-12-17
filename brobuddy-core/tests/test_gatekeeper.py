"""
Automated unit tests for Security Gatekeeper, Policy, and Audit.
"""

import asyncio
import tempfile
import unittest
from pathlib import Path
from brobuddy_core.events import EventBus
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.security.secrets import redact_data, redact_text


class TestSecurityGatekeeper(unittest.IsolatedAsyncioTestCase):

    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.audit_path = Path(self.temp_dir.name) / "test_audit.jsonl"
        self.audit = AuditLogger(log_path=self.audit_path)
        self.policy = SecurityPolicy(strict_mode=True, auto_approve_reads=True)
        self.approvals = ApprovalManager(default_timeout=5)
        self.event_bus = EventBus()
        self.gatekeeper = SecurityGatekeeper(
            policy=self.policy,
            approvals=self.approvals,
            audit=self.audit,
            event_bus=self.event_bus,
        )

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    async def test_cancelled_task_removes_pending_approval(self):
        requested = asyncio.Event()
        resolved = []
        self.event_bus.subscribe("security_approval_required", lambda e: requested.set())
        self.event_bus.subscribe("security_approval_resolved", lambda e: resolved.append(e))
        task = asyncio.create_task(self.gatekeeper.verify_action("execute_shell", {"command": "echo hello"}))
        await requested.wait()
        # Allow publication to finish and the approval wait to start.
        await asyncio.sleep(0)
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task
        self.assertEqual(self.approvals.list_pending(), [])
        self.assertEqual(resolved[-1].decision, "DENY")

    def test_policy_detects_destructive_commands(self) -> None:
        # Destructive rm -rf
        self.assertEqual(self.policy.evaluate("point_at_element", {"query": "Refresh"}).severity, ActionSeverity.SAFE)
        eval1 = self.policy.evaluate("execute_shell", {"command": "rm -rf /var/log/test"})
        self.assertEqual(eval1.severity, ActionSeverity.CRITICAL)
        self.assertTrue(eval1.is_sensitive)
        self.assertIn("Destructive", eval1.reason)

        # Sudo execution
        eval2 = self.policy.evaluate("execute_shell", {"command": "sudo chown root file"})
        self.assertEqual(eval2.severity, ActionSeverity.CRITICAL)
        self.assertTrue(eval2.is_sensitive)

        # Harmless command in strict mode is DANGEROUS (requires approval)
        eval3 = self.policy.evaluate("execute_shell", {"command": "echo 'hello'"})
        self.assertEqual(eval3.severity, ActionSeverity.DANGEROUS)

    def test_policy_detects_sensitive_files(self) -> None:
        # Modifying .env
        eval_env = self.policy.evaluate("write_file", {"path": "/app/.env", "content": "SECRET=123"})
        self.assertEqual(eval_env.severity, ActionSeverity.CRITICAL)
        self.assertTrue(eval_env.is_sensitive)

        # Reading id_rsa private key
        eval_key = self.policy.evaluate("read_file", {"path": "~/.ssh/id_rsa"})
        self.assertEqual(eval_key.severity, ActionSeverity.CRITICAL)
        self.assertTrue(eval_key.is_sensitive)

        # Reading standard file is SAFE with auto_approve_reads
        eval_safe = self.policy.evaluate("read_file", {"path": "/app/README.md"})
        self.assertEqual(eval_safe.severity, ActionSeverity.SAFE)
        self.assertFalse(eval_safe.is_sensitive)

    def test_policy_detects_credentials_and_requires_masked_input(self) -> None:
        # Typing password
        eval_pwd = self.policy.evaluate("type_text", {"text": "my_master_password_123"})
        self.assertEqual(eval_pwd.severity, ActionSeverity.CRITICAL)
        self.assertTrue(eval_pwd.requires_masked_input)

        # Typing normal text
        eval_text = self.policy.evaluate("type_text", {"text": "search query for documentation"})
        self.assertEqual(eval_text.severity, ActionSeverity.SAFE)

    def test_policy_click_tools_check_query_and_label(self) -> None:
        for tool, args in (("click_element", {"query": "Login|Sign in"}), ("click_element", {"query": "password"}),
                           ("click_point", {"x": 1, "y": 1, "label": "Bank"}),
                           ("mouse_click", {"target_description": "login"})):
            self.assertEqual(self.policy.evaluate(tool, args).severity, ActionSeverity.CRITICAL, (tool, args))
        self.assertEqual(self.policy.evaluate("click_element", {"query": "Refresh|Reload"}).severity, ActionSeverity.SAFE)
        # A coordinate click is only SAFE once the real control under it was resolved and is harmless;
        # the model's own label ("OK") says nothing about what sits at the point.
        ctx = {"click_target": {"status": "found", "resolved": True, "labels": ["OK"], "role": "AXButton", "app": "Notes"}}
        self.assertEqual(self.policy.evaluate("click_point", {"x": 1, "y": 1, "label": "OK"}, ctx).severity, ActionSeverity.SAFE)
        self.assertEqual(self.policy.evaluate("click_point", {"x": 1, "y": 1, "label": "OK"}).severity, ActionSeverity.DANGEROUS)

    def test_secrets_redaction(self) -> None:
        raw_text = "Bearer eyJhbGciOiJIUzI1NiIsIn... and OpenAI sk-ant-api03-abcdef1234567890abcdef1234567890"
        redacted = redact_text(raw_text)
        self.assertNotIn("sk-ant-api03", redacted)
        self.assertIn("[REDACTED_ANTHROPIC_KEY]", redacted)

        data = {"password": "top_secret_123", "normal": "safe_value"}
        redacted_dict = redact_data(data)
        self.assertEqual(redacted_dict["password"], "[REDACTED_SENSITIVE_FIELD]")
        self.assertEqual(redacted_dict["normal"], "safe_value")

    async def test_gatekeeper_auto_approves_safe_actions(self) -> None:
        ok, reason, args = await self.gatekeeper.verify_action(
            tool_name="read_file",
            tool_args={"path": "/tmp/readme.txt"},
        )
        self.assertTrue(ok)
        self.assertIsNone(reason)
        self.assertEqual(args["path"], "/tmp/readme.txt")

    async def test_gatekeeper_pauses_and_resolves_approval(self) -> None:
        action_coro = self.gatekeeper.verify_action(
            tool_name="execute_shell",
            tool_args={"command": "rm -rf /tmp/test_dir"},
        )

        # Background task simulates human user clicking [Approve]
        async def _approve_after_delay() -> None:
            await asyncio.sleep(0.05)
            pending = self.approvals.list_pending()
            self.assertEqual(len(pending), 1)
            await self.approvals.resolve_request(pending[0].request_id, decision=ApprovalDecisionType.APPROVE)

        asyncio.create_task(_approve_after_delay())
        ok, reason, _ = await action_coro
        self.assertTrue(ok)
        self.assertIsNone(reason)

    async def test_gatekeeper_pauses_and_handles_denial(self) -> None:
        action_coro = self.gatekeeper.verify_action(
            tool_name="execute_shell",
            tool_args={"command": "sudo rm -rf /"},
        )

        async def _deny_after_delay() -> None:
            await asyncio.sleep(0.05)
            pending = self.approvals.list_pending()
            self.assertEqual(len(pending), 1)
            await self.approvals.resolve_request(
                pending[0].request_id,
                decision=ApprovalDecisionType.DENY,
                user_note="Unauthorized root operation",
            )

        asyncio.create_task(_deny_after_delay())
        ok, reason, _ = await action_coro
        self.assertFalse(ok)
        self.assertIn("Unauthorized root operation", str(reason))

    async def test_gatekeeper_handles_secure_input_injection(self) -> None:
        action_coro = self.gatekeeper.verify_action(
            tool_name="type_text",
            tool_args={"text": "[PLACEHOLDER_USER_CREDENTIAL]"},
        )

        async def _inject_secret_after_delay() -> None:
            await asyncio.sleep(0.05)
            pending = self.approvals.list_pending()
            self.assertEqual(len(pending), 1)
            self.assertTrue(pending[0].requires_masked_input)
            await self.approvals.resolve_request(
                pending[0].request_id,
                decision=ApprovalDecisionType.SECURE_INPUT,
                secret="mypassword_secret_999",
            )

        asyncio.create_task(_inject_secret_after_delay())
        ok, reason, final_args = await action_coro
        self.assertTrue(ok)
        self.assertIsNone(reason)
        # Secret is injected into final tool args without being stored in logs or LLM context
        self.assertEqual(final_args["text"], "mypassword_secret_999")

    async def test_auto_approve_and_turbo_never_bypass_critical(self) -> None:
        self.gatekeeper.set_auto_approve(True)
        self.gatekeeper.set_turbo_mode(True)
        for tool, args in (("execute_shell", {"command": "sudo rm -rf /tmp/some_dir"}),
                           ("composio_execute", {"tool_slug": "GMAIL_SEND_EMAIL"})):
            task = asyncio.create_task(self.gatekeeper.verify_action(tool, args))
            await asyncio.sleep(0.01)
            pending = self.approvals.list_pending()
            self.assertEqual(len(pending), 1)
            self.assertFalse(task.done())
            await self.approvals.resolve_request(pending[0].request_id, decision=ApprovalDecisionType.DENY)
            self.assertFalse((await task)[0])

    async def test_auto_approve_allows_noncritical(self) -> None:
        self.gatekeeper.set_auto_approve(True)
        ok, _, _ = await self.gatekeeper.verify_action("execute_shell", {"command": "echo hello"})
        self.assertTrue(ok)
        self.assertEqual(len(self.approvals.list_pending()), 0)


if __name__ == "__main__":
    unittest.main()


def test_dev_null_redirect_is_not_destructive():
    from brobuddy_core.security.policy import DESTRUCTIVE_COMMAND_PATTERNS

    def flagged(cmd: str) -> bool:
        return any(p.search(cmd) for p in DESTRUCTIVE_COMMAND_PATTERNS)

    assert not flagged("ls ~/.claude/projects/ 2>/dev/null | head -40")
    assert not flagged("make >/dev/null 2>&1")
    for cmd in ("cat img > /dev/disk2", "cat img >/dev/rdisk4", "echo x > /dev/sda", "cat x > /dev/nvme0n1"):
        assert flagged(cmd), cmd
