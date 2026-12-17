"""Composio tools: gatekeeper severity per slug, input validation, and no key leakage."""
import asyncio
import unittest
from unittest.mock import MagicMock, patch

from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.tools import composio_tools, create_default_registry


class TestComposioPolicy(unittest.TestCase):
    def setUp(self):
        self.policy = SecurityPolicy(strict_mode=True, auto_approve_reads=True)

    def sev(self, slug):
        return self.policy.evaluate("composio_execute", {"tool_slug": slug}).severity

    def test_reads_are_safe_writes_ask_sends_are_critical(self):
        self.assertEqual(self.sev("GMAIL_FETCH_EMAILS"), ActionSeverity.SAFE)
        self.assertEqual(self.sev("GITHUB_GET_THE_AUTHENTICATED_USER"), ActionSeverity.SAFE)
        self.assertEqual(self.sev("GOOGLECALENDAR_CREATE_EVENT"), ActionSeverity.DANGEROUS)
        self.assertEqual(self.sev("GITHUB_LIST_AND_UPDATE_THING"), ActionSeverity.DANGEROUS)
        for slug in ("GMAIL_SEND_EMAIL", "GMAIL_DELETE_MESSAGE", "SLACK_POST_MESSAGE", "GITHUB_MERGE_A_PULL_REQUEST"):
            self.assertEqual(self.sev(slug), ActionSeverity.CRITICAL, slug)

    def test_discovery_is_safe_and_tools_registered(self):
        for name in ("composio_search_tools", "composio_list_connections", "composio_connect"):
            self.assertEqual(self.policy.evaluate(name, {}).severity, ActionSeverity.SAFE)
        names = set(create_default_registry()._tools)
        self.assertTrue({"composio_search_tools", "composio_connect", "composio_execute"} <= names)


class TestComposioTools(unittest.TestCase):
    def run_(self, coro):
        return asyncio.run(coro)

    def test_rejects_meta_tools_and_bad_slugs(self):
        for slug in ("COMPOSIO_MULTI_EXECUTE_TOOL", "COMPOSIO_REMOTE_BASH_TOOL", "x; rm", ""):
            self.assertFalse(self.run_(composio_tools.composio_execute(slug))["ok"], slug)
        self.assertFalse(self.run_(composio_tools.composio_connect("../evil"))["ok"])

    def test_disabled_loader_overrides_environment_and_cached_session(self):
        with patch.object(composio_tools, "_key_loader", return_value=""), patch.object(composio_tools, "_session", MagicMock()), patch.dict("os.environ", {"COMPOSIO_API_KEY": "fake-env-key"}):
            self.assertFalse(composio_tools.is_configured())
            result = self.run_(composio_tools.composio_list_connections())
            self.assertFalse(result["ok"])

    def test_sdk_exception_and_failed_result_are_sanitized(self):
        with patch.object(composio_tools, "_get_session", side_effect=RuntimeError("Authorization secret-example")):
            result = self.run_(composio_tools.composio_search_tools("mail"))
        self.assertNotIn("secret-example", str(result))
        session = MagicMock()
        session.execute.return_value = MagicMock(result_type="failed", error="secret-example", data={"error": "secret-example"})
        with patch.object(composio_tools, "_get_session", return_value=session):
            result = self.run_(composio_tools.composio_execute("GMAIL_FETCH_EMAILS"))
        self.assertNotIn("secret-example", str(result))

    def test_connection_identity_is_stable_and_local(self):
        state = {}
        with patch.object(composio_tools, "_load_state", return_value=state), \
                patch.object(composio_tools, "_save_state") as save, patch.object(composio_tools, "env", return_value=""):
            uid = composio_tools.user_id()
            self.assertTrue(uid.startswith("brobuddy-"))
            self.assertEqual(uid, composio_tools.user_id())
            save.assert_called_once()

    def test_model_schemas_hide_unconfigured_composio_for_both_protocols(self):
        from brobuddy_core.agent import BroBuddyAgent
        agent = MagicMock()
        agent._allowed_tools.return_value = None
        agent.tools.get_openai_schemas.return_value = [
            {"function": {"name": "composio_execute"}}, {"function": {"name": "web_search"}}]
        agent.tools.get_anthropic_schemas.return_value = [
            {"name": "composio_execute"}, {"name": "web_search"}]
        with patch.object(composio_tools, "is_configured", return_value=False):
            for protocol in ("openai", "anthropic"):
                schemas = BroBuddyAgent._tool_schemas(agent, protocol)
                self.assertEqual(len(schemas), 1)
                self.assertIn("web_search", str(schemas))
        agent._allowed_tools.return_value = frozenset()
        with patch.object(composio_tools, "is_configured", return_value=True):
            self.assertEqual(BroBuddyAgent._tool_schemas(agent, "openai"), [])

    def test_missing_key_is_a_clear_error(self):
        with patch.object(composio_tools, "_session", None), patch.object(composio_tools, "_api_key", return_value=""):
            result = self.run_(composio_tools.composio_list_connections())
        self.assertFalse(result["ok"])
        self.assertIn("not configured", result["error"])

    def test_execute_returns_bounded_untrusted_result_without_key(self):
        session = MagicMock()
        session.execute.return_value = MagicMock(result_type="completed", log_id="log_1", error=None,
                                                 data={"text": "x" * 50000})
        with patch.object(composio_tools, "_get_session", return_value=session):
            result = self.run_(composio_tools.composio_execute("GMAIL_FETCH_EMAILS", {"max_results": 1}))
        self.assertTrue(result["ok"])
        self.assertTrue(result["untrusted_content"])
        self.assertEqual(result["log_id"], "log_1")
        self.assertLessEqual(len(str(result["data"])), composio_tools.MAX_RESULT_CHARS + 20)
        self.assertNotIn("ak_secret", str(result))
        session.execute.assert_called_once_with("GMAIL_FETCH_EMAILS", arguments={"max_results": 1})


if __name__ == "__main__":
    unittest.main()
