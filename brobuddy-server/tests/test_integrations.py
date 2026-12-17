"""Local-only integrations, vendor validation, disable and startup greeting."""
import asyncio
from unittest.mock import AsyncMock, MagicMock, patch

import pytest
from fastapi.testclient import TestClient
from uvicorn.middleware.proxy_headers import ProxyHeadersMiddleware

from brobuddy_server.routes.integrations import validate_key
from tests.test_settings import test_app

HEADERS = {"Authorization": "Bearer test-token-xyz"}


def remote_device_headers(app) -> dict:
    """Turn remote access on and pair a device: other computers only get device tokens."""
    state = app.state.server_state
    state.provider_settings.set_remote_access(True)
    token = state.pairing.redeem(state.pairing.code, "test phone", ip="127.0.0.1")[0]
    return {"Authorization": f"Bearer {token}"}


@pytest.mark.parametrize("name", ["fish", "composio"])
def test_authenticated_local_set_clear(test_app, name):
    client = TestClient(test_app, client=("127.0.0.1", 50000))
    assert client.get("/api/integrations").status_code == 401
    assert client.put(f"/api/integrations/{name}", json={"api_key": "fake-key"}).status_code == 401
    assert client.delete(f"/api/integrations/{name}").status_code == 401
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock) as validate:
        response = client.put(f"/api/integrations/{name}", json={"api_key": "fake-only-test-key"}, headers=HEADERS)
    assert response.status_code == 200
    validate.assert_awaited_once_with(name, "fake-only-test-key")
    assert response.json()[name]["configured"]
    assert "fake-only-test-key" not in response.text
    settings = test_app.state.server_state.provider_settings
    assert "fake-only-test-key" not in settings.path.read_text()
    voice = settings.public()["fish_reference_id"]
    assert client.delete(f"/api/integrations/{name}", headers=HEADERS).json()[name]["configured"] is False
    assert settings.public()["fish_reference_id"] == voice
    if name == "composio":
        from brobuddy_core.tools import composio_tools
        with patch.dict("os.environ", {"COMPOSIO_API_KEY": "fake-env-key"}):
            assert not composio_tools.is_configured()
    else:
        assert settings.public()["tts_engine"] == "kokoro"


@pytest.mark.parametrize("peer,base_url,forwarding,expected", [
    ("::1", "http://127.0.0.1", {}, 200),
    ("192.0.2.10", "https://mac.example.ts.net", {}, 200),
    ("192.0.2.10", "http://localhost", {}, 403),
    ("192.0.2.10", "http://mac.example.ts.net", {"Forwarded": "for=127.0.0.1;proto=https"}, 403),
    ("192.0.2.10", "http://mac.example.ts.net", {"X-Forwarded-Proto": "https", "X-Forwarded-For": "127.0.0.1"}, 403),
    ("192.0.2.10", "https://mac.example.ts.net", {"Forwarded": "for=127.0.0.1;proto=http"}, 403),
    ("127.0.0.1", "http://127.0.0.1", {"X-Forwarded-Proto": "https", "X-Forwarded-For": "192.0.2.10"}, 403),
    ("127.0.0.1", "http://127.0.0.1", {"X-Forwarded-For": "192.0.2.10"}, 403),
])
def test_key_submission_requires_direct_https_or_loopback(test_app, peer, base_url, forwarding, expected):
    device = remote_device_headers(test_app)
    app = ProxyHeadersMiddleware(test_app, trusted_hosts="127.0.0.1")
    client = TestClient(app, base_url=base_url, client=(peer, 50000))
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock) as validate:
        response = client.put("/api/integrations/fish", json={"api_key": "fake-ingress-key"},
                              headers={**device, **forwarding})
        assert response.status_code == expected
        if expected == 200:
            validate.assert_awaited_once_with("fish", "fake-ingress-key")
        else:
            assert "fake-ingress-key" not in response.text
            validate.assert_not_awaited()
    assert client.get("/api/integrations", headers=device).json()["fish"]["configured"] == (expected == 200)


def test_spoofed_forwarding_cannot_elevate_even_when_proxy_trusts_all(test_app):
    # Defense in depth: the app must reject spoofed forwarding headers on its own,
    # without relying on the ASGI proxy layer's trust list. Model the worst case,
    # where uvicorn is configured to trust forwarded headers from any peer, and a
    # remote plaintext client claims loopback + HTTPS via X-Forwarded-*.
    device = remote_device_headers(test_app)
    app = ProxyHeadersMiddleware(test_app, trusted_hosts="*")
    client = TestClient(app, base_url="http://mac.example.ts.net", client=("192.0.2.10", 50000))
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock) as validate:
        response = client.put(
            "/api/integrations/fish",
            json={"api_key": "fake-spoofed-key"},
            headers={**device, "X-Forwarded-Proto": "https", "X-Forwarded-For": "127.0.0.1"},
        )
    assert response.status_code == 403
    assert "fake-spoofed-key" not in response.text
    validate.assert_not_awaited()


def test_remote_plaintext_is_rejected_before_any_key_parsing(test_app):
    device = remote_device_headers(test_app)
    client = TestClient(test_app, base_url="http://mac.example.ts.net", client=("192.0.2.10", 50000))
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock) as validate:
        response = client.put("/api/integrations/fish", content=b'{"api_key": "fake-body-key"', headers=device)
    assert response.status_code == 403
    assert "fake-body-key" not in response.text
    validate.assert_not_awaited()


@pytest.mark.parametrize("forwarding", [{}, {"X-Forwarded-For": "127.0.0.1", "X-Forwarded-Proto": "https"}])
def test_unauthenticated_is_401_before_ingress_and_key_parsing(test_app, forwarding):
    remote_device_headers(test_app)
    app = ProxyHeadersMiddleware(test_app, trusted_hosts="127.0.0.1")
    client = TestClient(app, base_url="http://mac.example.ts.net", client=("192.0.2.10", 50000))
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock) as validate:
        response = client.put("/api/integrations/fish", json={"api_key": "fake-unauth-key"}, headers=forwarding)
    assert response.status_code == 401
    assert "fake-unauth-key" not in response.text
    validate.assert_not_awaited()


def test_bad_key_never_reaches_vendor(test_app):
    client = TestClient(test_app, client=("127.0.0.1", 50000))
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock) as validate:
        for key in ("", "bad\nkey", 123, "a" * 8193):
            assert client.put("/api/integrations/fish", json={"api_key": key}, headers=HEADERS).status_code == 422
        malformed = client.put("/api/integrations/fish", content=b'{"api_key": "fake-bad-json-key"', headers=HEADERS)
        assert malformed.status_code == 422
        assert "fake-bad-json-key" not in malformed.text
        validate.assert_not_awaited()


@pytest.mark.parametrize("name,host", [("fish", "api.fish.audio"), ("composio", "backend.composio.dev")])
def test_validation_vendor_only_no_redirects_or_response_body(name, host):
    response = MagicMock(status=200)
    request = MagicMock()
    request.__aenter__ = AsyncMock(return_value=response)
    session = MagicMock()
    session.get.return_value = request
    session_cm = MagicMock()
    session_cm.__aenter__ = AsyncMock(return_value=session)
    with patch("aiohttp.ClientSession", return_value=session_cm) as factory:
        asyncio.run(validate_key(name, "fake-key"))
    args, kwargs = session.get.call_args
    assert args[0].startswith(f"https://{host}/")
    assert kwargs["allow_redirects"] is False
    assert factory.call_args.kwargs["trust_env"] is False
    response.read.assert_not_called()
    response.json.assert_not_called()


def test_validation_failure_does_not_store_or_echo(test_app):
    from fastapi import HTTPException
    client = TestClient(test_app, client=("127.0.0.1", 50000))
    with patch("brobuddy_server.routes.integrations.validate_key", new_callable=AsyncMock,
               side_effect=HTTPException(422, "The integration rejected this API key.")):
        response = client.put("/api/integrations/fish", json={"api_key": "fake-rejected-key"}, headers=HEADERS)
    assert response.status_code == 422
    assert "fake-rejected-key" not in response.text
    assert not client.get("/api/integrations", headers=HEADERS).json()["fish"]["configured"]


def test_startup_greeting_uses_name_and_returns_native_fallback(test_app):
    client = TestClient(test_app)
    state = test_app.state.server_state
    state.agent.config.voice.user_name = "Alex"
    state.speech.synthesize_startup = AsyncMock(return_value=b"wav-test")
    response = client.post("/api/voice/startup", json={"language": "vi"}, headers=HEADERS)
    assert response.status_code == 200
    text = state.speech.synthesize_startup.call_args.args[0]
    assert "Alex" in text and "Sir" not in text
    state.speech.synthesize_startup = AsyncMock(return_value=b"")
    assert client.post("/api/voice/startup", json={}, headers=HEADERS).status_code == 204
    assert client.post("/api/voice/startup", json={}).status_code == 401


def test_startup_greeting_uses_the_saved_address_per_language(test_app):
    client = TestClient(test_app)
    state = test_app.state.server_state
    voice = state.agent.config.voice
    voice.user_name, voice.vi_address_prefix, voice.honorific = "Huy", "Anh", "Commander"

    state.speech.synthesize_startup = AsyncMock(return_value=b"wav-vi")
    response = client.post("/api/voice/startup", json={"language": "vi"}, headers=HEADERS)
    assert response.status_code == 200
    vi_text = state.speech.synthesize_startup.call_args.args[0]
    assert "Anh Huy" in vi_text and "Sir" not in vi_text and "Commander" not in vi_text

    state.speech.synthesize_startup = AsyncMock(return_value=b"wav-en")
    assert client.post("/api/voice/startup", json={"language": "en"}, headers=HEADERS).status_code == 200
    en_text = state.speech.synthesize_startup.call_args.args[0]
    assert "Commander" in en_text and "Anh Huy" not in en_text


def test_fish_skip_disables_vietnamese_network(test_app):
    settings = test_app.state.server_state.provider_settings
    settings.set_integration("fish", "fake-test-key")
    settings.set_integration("fish", None)
    with patch("brobuddy_core.voice.fish.synthesize_fish", new_callable=AsyncMock) as fish:
        assert asyncio.run(test_app.state.server_state.speech.synthesize_to_bytes("Chào Alex", "vi")) == b""
        fish.assert_not_awaited()


def test_startup_saved_reference_even_when_main_engine_is_kokoro():
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
    speech = GoogleSpeechSynthesizer(tts_engine="kokoro")
    speech.fish_key_loader = lambda: "fake-test-key"
    speech.fish_reference_id_vi = "a" * 32
    with patch("brobuddy_core.voice.fish.synthesize_fish", new_callable=AsyncMock, return_value=b"audio") as fish:
        assert asyncio.run(speech.synthesize_startup("Chào Alex", "vi")) == b"audio"
        assert fish.call_args.kwargs["reference_id"] == "a" * 32
    speech.fish_key_loader = lambda: ""
    with patch("brobuddy_core.voice.fish.synthesize_fish", new_callable=AsyncMock) as fish:
        assert asyncio.run(speech.synthesize_startup("Chào Alex", "vi")) == b""
        fish.assert_not_awaited()
