import io
import unittest
from unittest.mock import patch

from brobuddy_core.tools import create_default_registry
import importlib

pa = importlib.import_module("brobuddy_core.tools.public_api")


class _Resp(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


class _Opener:
    def __init__(self, body):
        self.body, self.urls = body, []

    def open(self, req, timeout=None):
        self.urls.append((req.full_url, req.get_method(), timeout))
        return _Resp(self.body)


class TestPublicApi(unittest.IsolatedAsyncioTestCase):
    async def test_exchange_rate_ok_and_labeled(self):
        op = _Opener(b'{"date":"2026-01-02","rates":{"VND":25000}}')
        with patch.object(pa.urllib.request, "build_opener", return_value=op):
            r = await pa.public_api("exchange_rate", "usd", "vnd")
        self.assertTrue(r["ok"] and r["untrusted"])
        self.assertIn("untrusted", r["summary"])
        url, method, timeout = op.urls[0]
        self.assertTrue(url.startswith("https://api.frankfurter.app/"))
        self.assertEqual((method, timeout), ("GET", pa.TIMEOUT_S))

    async def test_unknown_api_and_bad_args_make_no_request(self):
        with patch.object(pa.urllib.request, "build_opener") as bo:
            self.assertFalse((await pa.public_api("evil", "http://x"))["ok"])
            self.assertFalse((await pa.public_api("holidays", "../x", "US"))["ok"])
            self.assertFalse((await pa.public_api("exchange_rate", "US"))["ok"])
        bo.assert_not_called()

    async def test_response_cap(self):
        op = _Opener(b"x" * (pa.MAX_BYTES + 10))
        with patch.object(pa.urllib.request, "build_opener", return_value=op):
            r = await pa.public_api("earthquakes", "week")
        self.assertFalse(r["ok"])

    async def test_country_path_quoted_and_network_error(self):
        op = _Opener(b'[{"name":{"common":"X"},"capital":["Y"],"population":1}]')
        with patch.object(pa.urllib.request, "build_opener", return_value=op):
            r = await pa.public_api("country", "a/b?c")
        self.assertTrue(r["ok"])
        self.assertIn("a%2Fb%3Fc", op.urls[0][0])
        with patch.object(pa.urllib.request, "build_opener", side_effect=OSError("down")):
            self.assertFalse((await pa.public_api("wikipedia", "Hanoi"))["ok"])

    def test_registered(self):
        self.assertTrue(create_default_registry())


if __name__ == "__main__":
    unittest.main()
