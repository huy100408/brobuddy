"""MCP config loading never exposes env; unknown servers fail closed."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from brobuddy_core.tools.mcp_client import _public_spec, call_mcp_tool, load_mcp_servers


class TestMcpClient(unittest.IsolatedAsyncioTestCase):
    def test_load_keeps_env_internal_and_drops_it_from_public_spec(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "mcp.json"
            path.write_text(json.dumps({
                "mcpServers": {
                    "demo": {"command": "/usr/bin/true", "args": ["--stdio"], "env": {"SECRET": "never-print"}},
                    "bad name!": {"command": "/usr/bin/true", "args": []},
                    "shellish": {"command": "true\nnc", "args": []},
                }
            }), encoding="utf-8")
            servers = load_mcp_servers(path)
        self.assertEqual(list(servers), ["demo"])
        self.assertEqual(servers["demo"]["env"]["SECRET"], "never-print")
        public = json.dumps(_public_spec("demo", servers["demo"]))
        self.assertNotIn("never-print", public)
        self.assertNotIn("env", json.loads(public))

    async def test_unknown_server_does_not_spawn(self):
        with patch("brobuddy_core.tools.mcp_client.load_mcp_servers", return_value={}):
            with patch("brobuddy_core.tools.mcp_client.asyncio.create_subprocess_exec") as spawn:
                with self.assertRaisesRegex(RuntimeError, "Unknown MCP server"):
                    await call_mcp_tool("missing", "echo", {})
        spawn.assert_not_called()
