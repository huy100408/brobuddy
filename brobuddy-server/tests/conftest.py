"""Shared setup for brobuddy-server tests."""

import os
import tempfile
from pathlib import Path

# Keep test runs out of the real home folder: modules resolve ~/.brobuddy and
# ~/Library/Application Support/BroBuddy at import time, so HOME must point at a
# throwaway folder before any brobuddy module is imported. Model caches stay put.
if not os.environ.get("BROBUDDY_TEST_HOME"):
    _real_home = Path.home()
    os.environ.setdefault("HF_HOME", str(_real_home / ".cache" / "huggingface"))
    os.environ.setdefault("TORCH_HOME", str(_real_home / ".cache" / "torch"))
    os.environ["BROBUDDY_TEST_HOME"] = tempfile.mkdtemp(prefix="brobuddy-test-home-")
    os.environ["HOME"] = os.environ["BROBUDDY_TEST_HOME"]


# Never touch this Mac's login Keychain from tests.
import brobuddy_server.config as _server_config  # noqa: E402

_server_config.mirror_token_to_keychain = lambda token: None

# The server only trusts the master token from this computer and checks Host
# (anti DNS-rebinding). Model the real local HUD by default: a loopback peer
# talking to http://127.0.0.1. Tests for other devices pass client=/base_url=.
import starlette.testclient as _starlette_testclient  # noqa: E402

_original_testclient_init = _starlette_testclient.TestClient.__init__


def _local_testclient_init(self, app, *args, **kwargs):
    if not args:
        kwargs.setdefault("base_url", "http://127.0.0.1")
    kwargs.setdefault("client", ("127.0.0.1", 50000))
    _original_testclient_init(self, app, *args, **kwargs)


_starlette_testclient.TestClient.__init__ = _local_testclient_init


import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def _no_real_ax_hit_test(monkeypatch):
    """Never query the developer's live desktop through Accessibility from server tests."""
    from brobuddy_core.tools import pointer

    monkeypatch.setattr(pointer, "_element_at_point", lambda x, y: None)
    monkeypatch.setattr(pointer, "_focused_field_probe", lambda: {"sensitive": False})
