"""Hải Đăng voice service tests: fake model and fake Supabase, no network."""
import asyncio
import sys
import textwrap
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

FAKE_VIENEU = textwrap.dedent("""
    import numpy as np
    CALLS = []
    class Vieneu:
        sample_rate = 48000
        def __init__(self, *a, **k):
            self.opts = k
        def infer(self, text, voice=None, **k):
            CALLS.append((voice, text))
            return np.zeros(480, dtype=np.float32)
""")


@pytest.fixture()
def client(tmp_path, monkeypatch):
    (tmp_path / "vieneu").mkdir()
    (tmp_path / "vieneu/__init__.py").write_text(FAKE_VIENEU)
    monkeypatch.syspath_prepend(str(tmp_path))
    for name in [m for m in sys.modules if m == "vieneu" or m.startswith("voice_server")]:
        del sys.modules[name]
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("SUPABASE_PUBLISHABLE_KEY", "sb_publishable_test")
    monkeypatch.setenv("VOICE_RATE_PER_MINUTE", "3")
    from fastapi.testclient import TestClient
    import voice_server.app as app_module

    users = {"good-token": "user-1", "other-token": "user-2"}
    calls = {"auth": 0}

    async def fake_verify(token: str):
        calls["auth"] += 1
        return users.get(token)

    monkeypatch.setattr(app_module, "_verify_with_supabase", fake_verify)
    with TestClient(app_module.app) as test_client:
        test_client.calls = calls
        test_client.module = app_module
        yield test_client


def _post(client, text="Xin chào", token="good-token"):
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    return client.post("/v1/tts", json={"text": text}, headers=headers)


def test_health_needs_no_auth(client):
    assert client.get("/health").json()["ok"] is True


def test_signed_in_user_gets_hai_dang_wav(client):
    import vieneu
    reply = _post(client, "Năm 2026 lúc 14:30.")
    assert reply.status_code == 200
    assert reply.headers["content-type"] == "audio/wav"
    assert reply.content[:4] == b"RIFF" and reply.content[8:12] == b"WAVE"
    voice, text = vieneu.CALLS[-1]
    assert voice == "Hải Đăng"
    assert text == "Năm hai nghìn không trăm hai mươi sáu lúc mười bốn giờ ba mươi phút."


def test_requests_without_a_valid_account_are_rejected(client):
    assert _post(client, token=None).status_code == 401
    assert _post(client, token="forged").status_code == 401


def test_token_checks_are_cached(client):
    _post(client)
    _post(client)
    assert client.calls["auth"] == 1


def test_text_is_bounded(client):
    assert _post(client, "a" * 1001).status_code == 413
    assert _post(client, "   ").status_code == 400


def test_each_account_is_rate_limited(client):
    assert [_post(client).status_code for _ in range(4)] == [200, 200, 200, 429]
    assert _post(client, token="other-token").status_code == 200


def test_errors_never_echo_tokens(client):
    reply = _post(client, token="forged-secret-value")
    assert "forged-secret-value" not in reply.text


def test_text_rules_match_the_mac_copy():
    # The service ships its own copy; it must never drift from BroBuddy's rules.
    mac = ROOT.parent / "brobuddy-core/src/brobuddy_core/voice/vi_text.py"
    assert (ROOT / "voice_server/vi_text.py").read_text() == mac.read_text()
