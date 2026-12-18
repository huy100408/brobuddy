"""Shared fixtures for brobuddy-core tests."""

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

import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def _no_real_frontmost_app(monkeypatch):
    """Keystroke policy depends on the focused app; tests must not depend on the developer's desktop.

    Tests that need a specific app patch frontmost_bundle_id themselves (that patch wins).
    """
    from brobuddy_core.security import frontmost, gatekeeper

    monkeypatch.setattr(frontmost, "frontmost_bundle_id", lambda: None)
    monkeypatch.setattr(gatekeeper, "frontmost_bundle_id", lambda: None)


@pytest.fixture(autouse=True)
def _no_real_ax_hit_test(monkeypatch):
    """Click/point/draw safety rates the real on-screen control through Accessibility. Tests must never
    query the developer's live desktop: no element found unless a test patches the lookup itself."""
    from brobuddy_core.tools import pointer

    monkeypatch.setattr(pointer, "_element_at_point", lambda x, y: None)
    monkeypatch.setattr(pointer, "_focused_field_probe", lambda: {"sensitive": False})


@pytest.fixture(autouse=True)
def _unlocked_session(monkeypatch):
    """The agent refuses desktop actions while the Mac is locked. Tests must not depend on whether the
    developer's screen happens to be locked; a test that needs the locked path patches it itself."""
    from brobuddy_core.tools import input as _input

    if getattr(_input, "Quartz", None) is not None:
        monkeypatch.setattr(_input.Quartz, "CGSessionCopyCurrentDictionary", lambda: {}, raising=False)
