import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.tools import create_default_registry, skills, web_access


def _gai(ip):
    import ipaddress

    def fake(host, *a, **k):
        try:
            ipaddress.ip_address(host)
            return [(2, 1, 6, "", (host, 0))]
        except ValueError:
            return [(2, 1, 6, "", (ip, 0))]
    return fake


class TestWebAccess(unittest.IsolatedAsyncioTestCase):
    def test_ssrf_blocked(self):
        for url in ["http://127.0.0.1/", "http://[::1]/", "file:///etc/passwd", "http://u:p@example.com/"]:
            with self.assertRaises(ValueError):
                web_access.validate_public_url(url)
        with patch("socket.getaddrinfo", _gai("169.254.169.254")):
            with self.assertRaises(ValueError):
                web_access.validate_public_url("http://metadata.example/")
        with patch("socket.getaddrinfo", _gai("93.184.216.34")):
            self.assertTrue(web_access.validate_public_url("example.com").startswith("https://"))

    async def test_fetch_labels_and_bounds(self):
        async def backend(url, actions):
            return {"url": url, "html": "<title>T</title><script>x()</script><p>" + "a" * 500 + "</p>"}
        with patch("socket.getaddrinfo", _gai("93.184.216.34")), patch.object(web_access, "_backend", backend):
            r = await web_access.web_fetch("https://example.com", max_chars=100)
        self.assertTrue(r["ok"] and r["untrusted"] and r["truncated"])
        self.assertIn("<untrusted_web_content>", r["content"])
        self.assertNotIn("x()", r["content"])

    async def test_redirect_to_private_rejected(self):
        async def backend(url, actions):
            return {"url": "http://127.0.0.1/admin", "html": "secret"}
        with patch("socket.getaddrinfo", _gai("93.184.216.34")), patch.object(web_access, "_backend", backend):
            r = await web_access.web_fetch("https://example.com")
        self.assertFalse(r["ok"])

    async def test_interact_validation_and_policy(self):
        r = await web_access.web_interact("https://example.com", [{"action": "eval"}])
        self.assertFalse(r["ok"])
        pol = SecurityPolicy()
        self.assertEqual(pol.evaluate("web_fetch", {}).severity, ActionSeverity.SAFE)
        self.assertEqual(pol.evaluate("web_interact", {"actions": [{"action": "click"}]}).severity, ActionSeverity.DANGEROUS)
        self.assertEqual(
            pol.evaluate("web_interact", {"actions": [{"action": "type", "text": "my password"}]}).severity,
            ActionSeverity.CRITICAL,
        )

    async def test_missing_camoufox_uses_https_reader(self):
        with patch("socket.getaddrinfo", _gai("93.184.216.34")), patch.dict(
            "sys.modules", {"camoufox": None, "camoufox.async_api": None}
        ), patch.object(web_access, "_https_fetch", return_value={
            "url": "https://example.com", "html": "<p>fallback works</p>"
        }) as fetch:
            r = await web_access.web_fetch("https://example.com")
        self.assertTrue(r["ok"])
        self.assertIn("fallback works", r["content"])
        fetch.assert_called_once()

    async def test_interaction_without_camoufox_is_truthful(self):
        with patch("socket.getaddrinfo", _gai("93.184.216.34")), patch.dict(
            "sys.modules", {"camoufox": None, "camoufox.async_api": None}
        ):
            r = await web_access.web_interact("https://example.com", [{"action": "click", "selector": "a"}])
        self.assertFalse(r["ok"])
        self.assertIn("Camoufox", r["error"])


class TestSkills(unittest.IsolatedAsyncioTestCase):
    async def test_list_load_confined(self):
        with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as outside:
            root = Path(d)
            (root / "demo").mkdir()
            (root / "demo" / "SKILL.md").write_text("# Demo skill\nbody")
            (Path(outside) / "SKILL.md").write_text("leak")
            (root / "evil").symlink_to(outside)
            with patch.dict(os.environ, {"BROBUDDY_SKILLS_DIR": d}):
                lst = await skills.list_skills()
                self.assertEqual([s["name"] for s in lst["skills"]], ["demo"])
                self.assertTrue((await skills.load_skill("demo"))["ok"])
                self.assertFalse((await skills.load_skill("evil"))["ok"])
                self.assertFalse((await skills.load_skill("../x"))["ok"])

    def test_registered(self):
        names = {t.name for t in create_default_registry().list_tools()}
        self.assertTrue({"web_fetch", "web_interact", "list_skills", "load_skill"} <= names)
        self.assertEqual(SecurityPolicy().evaluate("load_skill", {}).severity, ActionSeverity.SAFE)


class TestSilentWebSearch(unittest.IsolatedAsyncioTestCase):
    async def test_search_headless_no_open(self):
        from brobuddy_core.tools import browser

        seen = {}

        async def backend(url, actions):
            seen["url"] = url
            return {"url": url, "html": "<title>R</title><p>result</p>"}

        async def boom(*a, **k):
            raise AssertionError("/usr/bin/open must not be used")

        with patch("socket.getaddrinfo", _gai("93.184.216.34")), \
                patch.object(web_access, "_backend", backend), \
                patch("asyncio.create_subprocess_exec", boom):
            r = await browser.web_search("hello world")
        self.assertTrue(r["ok"] and r["untrusted"])
        self.assertIn("q=hello+world", seen["url"])
        self.assertIn("<untrusted_web_content>", r["content"])

    async def test_search_ssrf_and_empty(self):
        from brobuddy_core.tools import browser

        with self.assertRaises(ValueError):
            await browser.web_search("  ")
        with patch("socket.getaddrinfo", _gai("127.0.0.1")):
            r = await browser.web_search("x")
        self.assertFalse(r["ok"])

    async def test_open_url_still_uses_open(self):
        from brobuddy_core.tools import browser

        calls = []

        class P:
            returncode = 0

            async def communicate(self):
                return b"", b""

        async def fake(*a, **k):
            calls.append(a)
            return P()

        with patch("asyncio.create_subprocess_exec", fake), patch("sys.platform", "darwin"):
            await browser.open_url("https://example.com")
        self.assertEqual(calls[0][0], "/usr/bin/open")
