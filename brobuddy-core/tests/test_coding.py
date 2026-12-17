"""OmniRoute/Claude Code tools, env scrub, and memory."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.tools import create_default_registry
from brobuddy_core.tools.claude_env import child_env
from brobuddy_core.tools.coding import _redact_cmd, dispatch_subagent


class TestCodingTools(unittest.IsolatedAsyncioTestCase):
    def test_registry_includes_coding_and_mcp(self):
        names = [s["function"]["name"] for s in create_default_registry().get_openai_schemas()]
        for name in (
            "launch_omniroute", "dispatch_subagent", "list_coding_sessions",
            "list_windows", "open_in_terminal", "open_in_editor",
            "remember_fact", "recall_memory", "list_mcp_tools", "call_mcp_tool",
        ):
            self.assertIn(name, names)
        for legacy in ("remember", "recall"):
            self.assertNotIn(legacy, names)

    def test_child_env_scrubs_billing_redirects(self):
        env = child_env({
            "PATH": "/usr/bin",
            "HOME": "/Users/test",
            "ANTHROPIC_API_KEY": "sk-secret",
            "ANTHROPIC_BASE_URL": "https://example.invalid",
            "CLAUDE_CODE_USE_BEDROCK": "1",
            "CLAUDECODE": "1",
            "EDITOR": "vim",
        })
        self.assertEqual(env["PATH"], "/usr/bin")
        self.assertEqual(env["EDITOR"], "vim")
        self.assertNotIn("ANTHROPIC_API_KEY", env)
        self.assertNotIn("ANTHROPIC_BASE_URL", env)
        self.assertNotIn("CLAUDE_CODE_USE_BEDROCK", env)
        self.assertNotIn("CLAUDECODE", env)
        self.assertNotIn("sk-secret", json.dumps(env))

    def test_redact_token_flags(self):
        self.assertIn("***", _redact_cmd("omniroute launch --token sk-live-secret"))
        self.assertNotIn("sk-live-secret", _redact_cmd("omniroute launch --token sk-live-secret"))
        self.assertNotIn("sk-env", _redact_cmd("ANTHROPIC_API_KEY=sk-env claude"))

    def test_policy_gates_delegated_work(self):
        policy = SecurityPolicy(strict_mode=True)
        self.assertEqual(policy.evaluate("list_windows", {}).severity, ActionSeverity.SAFE)
        self.assertEqual(policy.evaluate("list_mcp_tools", {}).severity, ActionSeverity.SAFE)
        self.assertEqual(policy.evaluate("launch_omniroute", {}).severity, ActionSeverity.DANGEROUS)
        self.assertEqual(policy.evaluate("dispatch_subagent", {"prompt": "x"}).severity, ActionSeverity.DANGEROUS)
        self.assertEqual(policy.evaluate("call_mcp_tool", {"server": "a", "tool": "b"}).severity, ActionSeverity.DANGEROUS)

    async def test_dispatch_rejects_empty_prompt(self):
        with patch("brobuddy_core.tools.coding.asyncio.create_subprocess_exec") as spawn:
            result = await dispatch_subagent("")
        self.assertFalse(result["ok"])
        spawn.assert_not_called()

