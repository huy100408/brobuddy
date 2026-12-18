from fastapi.testclient import TestClient

from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


def test_usage_endpoint_is_master_token_only_and_has_no_text(monkeypatch, tmp_path):
    monkeypatch.setenv("HOME", str(tmp_path))
    from brobuddy_core import usage
    usage.record("agent", provider="claude_cli", measured=usage.measure(
        [{"role": "user", "content": "top secret words"}], "S" * 400, "T" * 4000))
    usage.record("instant", provider="local")
    config = ServerConfig()
    config.server.auth_token = "m" * 43
    app = create_app(config)
    state = app.state.server_state
    monkeypatch.setattr(state.pairing, "verify_device_token", lambda t: t == "paired")
    client = TestClient(app)
    assert client.get("/api/usage").status_code == 401
    assert client.get("/api/usage", headers={"Authorization": "Bearer paired"}).status_code == 403
    response = client.get("/api/usage", headers={"Authorization": "Bearer " + "m" * 43})
    assert response.status_code == 200
    body = response.json()
    assert body["today"]["calls"] == 1 and body["today"]["instant"] == 1 and body["week"]["tokens"] > 1000
    assert body["tip"] == "tools" and body["parts"][0]["part"] == "tools" and body["estimated"] is True
    assert "secret" not in response.text
