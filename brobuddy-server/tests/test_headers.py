"""X-BroBuddy-* headers, with the pre-rename X-Jarvis-* names still accepted."""

from fastapi.testclient import TestClient
from starlette.datastructures import Headers

from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig
from brobuddy_server.headers import header, response_headers


def test_header_prefers_new_name_and_accepts_legacy():
    assert header(Headers({"x-jarvis-user": "old"}), "user") == "old"
    assert header(Headers({"X-BroBuddy-User": "new", "X-Jarvis-User": "old"}), "user") == "new"
    assert header(Headers({"x-brobuddy-user": ""}), "user") == ""  # supplied empty is still supplied
    assert header(Headers({}), "user") is None


def test_response_headers_carry_both_names():
    assert response_headers({"TTS-Engine": "fish"}) == {"X-BroBuddy-TTS-Engine": "fish", "X-Jarvis-TTS-Engine": "fish"}


def test_both_token_headers_authenticate():
    config = ServerConfig()
    config.server.auth_token = "secret_test_token_12345"
    client = TestClient(create_app(config=config))
    for name in ("X-BroBuddy-Token", "X-Jarvis-Token"):
        assert client.post("/api/auth/verify", headers={name: "secret_test_token_12345"}).status_code == 200
        assert client.post("/api/auth/verify", headers={name: "wrong"}).status_code == 401
