"""Desktop credentials and memory belong to the computer, never a remote login."""
import json
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from brobuddy_core.config import load_config
from brobuddy_core.memory import MemoryStore
from brobuddy_core.tools import composio_tools
from brobuddy_server.settings import ProviderSettings
from tests.test_integrations import remote_device_headers
from tests.test_settings import test_app  # noqa: F401

AUTH = {"Authorization": "Bearer test-token-xyz"}


def test_core_default_is_keyless_and_ignores_plaintext_credentials(tmp_path, monkeypatch):
    cfg = tmp_path / "config.toml"
    cfg.write_text('[bridge]\napi_key="file-value"\n')
    monkeypatch.setenv("BROBUDDY_BRIDGE_API_KEY", "env-value")
    config = load_config(cfg)
    assert config.bridge.base_url == "http://127.0.0.1:11434/v1"
    assert not getattr(config.bridge, "api_key", "")
    monkeypatch.setenv("COMPOSIO_API_KEY", "env-value")
    with patch.object(composio_tools, "_key_loader", None), patch.object(composio_tools.sys, "platform", "other"):
        assert not composio_tools.is_configured()


def test_legacy_proxy_settings_do_not_send_keys_to_new_endpoint(test_app):
    state = test_app.state.server_state
    settings = state.provider_settings
    settings.path.write_text(json.dumps({"base_url": "http://127.0.0.1:20128/v1", "protocol": "openai",
        "model": "retired", "computer_use_enabled": False, "secret_account": "provider-old"}))
    settings.secrets.set("provider-old", "fixture")
    loaded = ProviderSettings(state.agent, state.agent_ws_manager, settings.path, settings.secrets)
    assert loaded.public()["base_url"] == "http://127.0.0.1:11434/v1"
    assert not loaded.public()["api_key_configured"]
    assert not loaded.client().api_key
    assert not loaded.public()["computer_use_enabled"]


def test_local_memory_ignores_legacy_identity_headers(test_app, tmp_path, monkeypatch):
    monkeypatch.setenv("BROBUDDY_MEMORY_PATH", str(tmp_path / "memory.json"))
    client = TestClient(test_app)
    store = MemoryStore()
    store.add("Prefers tea")
    for method in ("GET", "DELETE"):
        assert client.request(method, "/api/memory", headers={"X-Jarvis-User": "old"}).status_code == 401
    result = client.get("/api/memory", headers={**AUTH, "X-BroBuddy-User": "old"}).json()
    assert result["count"] == 1 and result["memories"][0]["text"] == "Prefers tea"
    assert client.delete("/api/memory/tea", headers=AUTH).status_code == 404
    assert client.delete("/api/memory/" + result["memories"][0]["id"], headers=AUTH).json()["ok"]
    assert not store.list()


@pytest.mark.parametrize("endpoint", ["test", "models"])
def test_probes_allow_keyless_loopback_but_not_remote_plaintext_keys(test_app, endpoint):
    url = "/api/settings/" + endpoint
    remote = TestClient(test_app, client=("192.0.2.10", 12345), base_url="http://mac.example.ts.net")
    headers = remote_device_headers(test_app)
    body = {"base_url": "http://localhost:1234/v1", "protocol": "openai", "model": "local"}
    with patch("brobuddy_core.provider.ProviderClient.test", return_value=True), \
            patch("brobuddy_core.provider.ProviderClient.models", return_value=[]):
        assert TestClient(test_app).post(url, headers=AUTH, json=body).status_code == 200
        assert remote.post(url, headers=headers, json={**body, "api_key": "fixture"}).status_code == 403
        assert TestClient(test_app).post(url, headers=AUTH, json={**body, "base_url": "https://other.example/v1"}).status_code == 422


def test_fish_write_is_local_only_even_with_legacy_headers(test_app):
    client = TestClient(test_app)
    settings = test_app.state.server_state.provider_settings
    with patch("brobuddy_server.routes.integrations.validate_key"):
        response = client.put("/api/integrations/fish", headers={**AUTH, "X-Jarvis-User": "old"},
                              json={"api_key": "fixture-fish"})
    assert response.status_code == 200
    assert "fixture-fish" not in response.text and "fixture-fish" not in settings.path.read_text()
    assert not settings.path.with_name("fish-account-sync.json").exists()
    assert client.delete("/api/integrations/fish", headers=AUTH).status_code == 200
    assert not settings.public()["fish_api_key_configured"]


def test_retired_cloud_session_files_are_removed(tmp_path):
    from brobuddy_server.__main__ import remove_retired_session_files
    for folder in (".brobuddy", ".jarvis"):
        (tmp_path / folder).mkdir()
        for name in ("sessions.json", "oauth_pending.json", "accounts.db", "pairing.json"):
            (tmp_path / folder / name).write_text("{}")
    remove_retired_session_files(tmp_path)
    for folder in (".brobuddy", ".jarvis"):
        assert sorted(p.name for p in (tmp_path / folder).iterdir()) == ["pairing.json"]
