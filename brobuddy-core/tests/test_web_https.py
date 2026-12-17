"""Offline checks for the pinned HTTPS reader and silent search."""
import gzip
import socket
import unittest
from email.message import Message
from unittest.mock import MagicMock, patch

from brobuddy_core.tools import browser, web_access


def public_dns(host, port, **kwargs):
    return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", port))]


def response(body=b"<p>readable</p>", status=200, **headers):
    result = MagicMock()
    result.status = status
    result.headers = Message()
    for key, value in headers.items():
        result.headers[key.replace("_", "-")] = str(value)
    result.getheader.side_effect = lambda key, default=None: result.headers.get(key, default)
    result.read1.side_effect = [body, b""]
    return result


class TestHTTPSReader(unittest.TestCase):
    def fetch(self, replies):
        conn = MagicMock()
        conn.getresponse.side_effect = replies
        with patch("socket.getaddrinfo", public_dns), patch.object(web_access, "_PinnedHTTPSConnection", return_value=conn):
            return web_access._https_fetch("https://example.com"), conn

    def test_plain_and_gzip(self):
        for reply in [response(), response(gzip.compress(b"<p>readable</p>"), Content_Encoding="gzip")]:
            result, conn = self.fetch([reply])
            self.assertEqual(result["html"], "<p>readable</p>")
            conn.close.assert_called_once()

    def test_redirect_to_private_or_http_never_connected(self):
        for location in ["https://127.0.0.1/private", "http://example.com/insecure"]:
            conn = MagicMock()
            conn.getresponse.return_value = response(status=302, Location=location)
            with patch("socket.getaddrinfo", side_effect=lambda host, port, **kw: [
                (2, 1, 6, "", ("127.0.0.1" if host == "127.0.0.1" else "93.184.216.34", port))
            ]), patch.object(web_access, "_PinnedHTTPSConnection", return_value=conn) as factory:
                with self.assertRaises(ValueError):
                    web_access._https_fetch("https://example.com")
            self.assertEqual(factory.call_count, 1)

    def test_redirect_revalidated_and_bounded(self):
        result, conn = self.fetch([response(status=302, Location="/next"), response()])
        self.assertEqual(result["url"], "https://example.com/next")
        self.assertEqual(conn.request.call_count, 2)
        with self.assertRaisesRegex(ValueError, "redirect"):
            self.fetch([response(status=302, Location="/loop")] * 6)

    def test_response_and_decompression_bounds(self):
        replies = [response(Content_Length=web_access.MAX_RESPONSE_BYTES + 1),
                   response(b"x" * (web_access.MAX_RESPONSE_BYTES + 1)),
                   response(gzip.compress(b"x" * (web_access.MAX_RESPONSE_BYTES + 1)), Content_Encoding="gzip")]
        for reply in replies:
            with self.assertRaisesRegex(ValueError, "size limit"):
                self.fetch([reply])

    def test_bad_encoding_status_and_body(self):
        for reply in [response(status=403), response(Content_Encoding="br"),
                      response(Content_Type="application/octet-stream"),
                      response(b"bad", Content_Encoding="gzip")]:
            with self.assertRaises((ValueError, web_access.zlib.error)):
                self.fetch([reply])

    def test_deadline(self):
        with patch.object(web_access, "FETCH_TIMEOUT", -1):
            with self.assertRaises(TimeoutError):
                self.fetch([response()])

    def test_dns_timeout_is_bounded(self):
        with patch.object(web_access, "_DNS_SLOTS"), patch.object(web_access.threading, "Thread"), patch.object(web_access.threading, "Event") as event:
            event.return_value.wait.return_value = False
            with self.assertRaises(TimeoutError):
                web_access._resolve("example.com", 443, 0.01)

    def test_mixed_public_private_dns_rejected(self):
        with patch("socket.getaddrinfo", return_value=public_dns("example.com", 443) + [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("10.0.0.1", 443))
        ]):
            with self.assertRaises(ValueError):
                web_access.validate_public_url("https://example.com")

    def test_rebinding_blocked_at_connect(self):
        conn = web_access._PinnedHTTPSConnection("example.com", timeout=15)
        with patch("socket.getaddrinfo", return_value=[(2, 1, 6, "", ("127.0.0.1", 443))]), patch("socket.socket") as sock:
            with self.assertRaisesRegex(ValueError, "non-public"):
                conn.connect()
            sock.assert_not_called()

    def test_connect_uses_numeric_sockaddr_and_original_tls_hostname(self):
        context = MagicMock()
        conn = web_access._PinnedHTTPSConnection("example.com", context=context, timeout=15)
        with patch("socket.getaddrinfo", side_effect=public_dns) as dns, patch("socket.socket") as factory:
            conn.connect()
        self.assertEqual(dns.call_count, 1)
        factory.return_value.connect.assert_called_once_with(("93.184.216.34", 443))
        context.wrap_socket.assert_called_once_with(factory.return_value, server_hostname="example.com")


class TestSearchPages(unittest.IsolatedAsyncioTestCase):
    async def test_reads_three_results_without_visible_browser(self):
        async def backend(url, actions):
            if "duckduckgo" in url:
                links = "".join(f'<a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2F{i}">Page</a>' for i in range(5))
                return {"url": url, "html": links}
            return {"url": url, "html": "<title>Source</title><p>actual page evidence</p>"}

        with patch("socket.getaddrinfo", public_dns), patch.object(web_access, "_backend", side_effect=backend) as fetch, patch("asyncio.create_subprocess_exec", side_effect=AssertionError("visible browser")):
            result = await browser.web_search("query")
        self.assertEqual(fetch.call_count, 4)
        self.assertEqual(len(result["sources"]), 3)
        self.assertIn("actual page evidence", result["content"])
        self.assertIn("https://example.com/2", result["content"])
        self.assertTrue(result["untrusted"])

    async def test_failure_is_truthful(self):
        with patch("socket.getaddrinfo", public_dns), patch.object(web_access, "_https_fetch", side_effect=OSError("internal details")):
            result = await browser.web_search("query")
        self.assertFalse(result["ok"])
        self.assertNotIn("internal details", result["error"])
