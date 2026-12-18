"""
Unit tests for Provider and AI Module Settings API endpoints.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig


class InMemorySecretStore:
    def __init__(self):
        self.data: dict[str, str] = {}

    def get(self, account: str) -> str | None:
        return self.data.get(account)

    def set(self, account: str, value: str) -> None:
        self.data[account] = value

    def delete(self, account: str) -> None:
        self.data.pop(account, None)


@pytest.fixture
def test_app(tmp_path, monkeypatch):
    cfg = ServerConfig.load()
    cfg.server.auth_token = "test-token-xyz"
    app = create_app(config=cfg)

    # Inject in-memory secret store and temporary settings path
    server_state = app.state.server_state
    secret_store = InMemorySecretStore()
    settings_path = tmp_path / "provider-settings.json"

    from brobuddy_server.settings import ProviderSettings
    server_state.provider_settings = ProviderSettings(
        agent=server_state.agent,
        manager=server_state.agent_ws_manager,
        path=settings_path,
        secret_store=secret_store,
    )

    return app


def test_settings_get(test_app):
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}

    resp = client.get("/api/settings", headers=headers)
    assert resp.status_code == 200
    data = resp.json()
    assert "base_url" in data
    assert "protocol" in data
    assert "model" in data
    assert "api_key_configured" in data
    assert "computer_use_enabled" in data


def test_settings_unauthorized(test_app):
    client = TestClient(test_app)
    resp = client.get("/api/settings")
    assert resp.status_code == 401


def test_settings_put_success(test_app):
    client = TestClient(test_app, client=("127.0.0.1", 50000))
    headers = {"Authorization": "Bearer test-token-xyz"}

    update_payload = {
        "base_url": "http://127.0.0.1:11434/v1",
        "protocol": "openai",
        "model": "gpt-4o-mini",
        "computer_use_enabled": False,
        "api_key": "sk-secret-test-key",
    }
    resp = client.put("/api/settings", json=update_payload, headers=headers)
    assert resp.status_code == 200
    data = resp.json()
    assert data["model"] == "gpt-4o-mini"
    assert data["protocol"] == "openai"
    assert data["api_key_configured"] is True
    assert data["computer_use_enabled"] is False

    # Verify secret is write-only and never leaked in GET
    get_resp = client.get("/api/settings", headers=headers)
    assert get_resp.status_code == 200
    get_data = get_resp.json()
    assert get_data["model"] == "gpt-4o-mini"
    assert get_data["api_key_configured"] is True
    assert "sk-secret" not in str(get_data)


def test_settings_clear_api_key(test_app):
    client = TestClient(test_app, client=("127.0.0.1", 50000))
    headers = {"Authorization": "Bearer test-token-xyz"}

    # Set key first
    client.put("/api/settings", json={
        "base_url": "http://127.0.0.1:11434/v1",
        "protocol": "openai",
        "model": "gpt-4o",
        "computer_use_enabled": True,
        "api_key": "sk-first-key",
    }, headers=headers)

    # Now clear it
    clear_resp = client.put("/api/settings", json={
        "base_url": "http://127.0.0.1:11434/v1",
        "protocol": "openai",
        "model": "gpt-4o",
        "computer_use_enabled": True,
        "clear_api_key": True,
    }, headers=headers)
    assert clear_resp.status_code == 200
    assert clear_resp.json()["api_key_configured"] is False


def test_settings_invalid_url(test_app):
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}

    resp = client.put("/api/settings", json={
        "base_url": "http://malicious-external-site.com/v1",  # Non-loopback HTTP is rejected
        "protocol": "openai",
        "model": "test-model",
        "computer_use_enabled": True,
    }, headers=headers)
    assert resp.status_code in {422, 503}


def test_chat_uses_configured_timeout_instead_of_thirty_second_cap(test_app):
    state = test_app.state.server_state
    state.agent.config.bridge.timeout_seconds = 120
    assert state.provider_settings.client().timeout == 120


def test_legacy_fish_key_requires_secure_transport(test_app):
    headers = {"Authorization": "Bearer test-token-xyz"}
    payload = test_app.state.server_state.provider_settings.public() | {"fish_api_key": "fake-fish-test-key"}
    client = TestClient(test_app, client=("192.0.2.2", 50000))
    assert client.put("/api/settings", json=payload, headers=headers).status_code == 403
    local = TestClient(test_app, client=("127.0.0.1", 50000))
    assert local.put("/api/settings", json=payload, headers=headers).status_code == 200


@pytest.mark.parametrize("secret_field,value,extra", [
    ("api_key", "sk-fake-ai-key", {}),
    ("mac_admin_password", "fake-admin-password", {"admin_consent_accepted": True}),
])
def test_other_secrets_require_secure_transport(test_app, secret_field, value, extra):
    headers = {"Authorization": "Bearer test-token-xyz"}
    payload = test_app.state.server_state.provider_settings.public() | {secret_field: value} | extra
    remote = TestClient(test_app, client=("192.0.2.2", 50000))
    assert remote.put("/api/settings", json=payload, headers=headers).status_code == 403
    assert value not in remote.put("/api/settings", json=payload, headers=headers).text
    local = TestClient(test_app, client=("127.0.0.1", 50000))
    assert local.put("/api/settings", json=payload, headers=headers).status_code == 200


def test_fish_key_is_write_only_and_provider_toggle_persists(test_app):
    import json
    from brobuddy_server.settings import ProviderSettings
    state = test_app.state.server_state
    settings = state.provider_settings
    payload = settings.public()
    payload.update(tts_engine="fish", kokoro_voice="am_fenrir", fish_api_key="test-fish-secret")
    result = settings.save(payload)
    assert result["tts_engine"] == "fish"
    assert result["fish_api_key_configured"]
    assert "test-fish-secret" not in json.dumps(result)
    assert "test-fish-secret" not in settings.path.read_text()
    assert state.speech.tts_engine == "fish"
    assert settings.fish_key() == "test-fish-secret"
    payload = result | {"tts_engine": "kokoro"}
    settings.save(payload)
    assert state.speech.tts_engine == "kokoro"
    assert state.speech.kokoro_voice == "am_fenrir"
    # Older clients omitting the field must not force Kokoro.
    settings.save(settings.public() | {"tts_engine": "fish"})
    older = settings.public()
    del older["tts_engine"]
    assert settings.save(older)["tts_engine"] == "fish"
    reloaded = ProviderSettings(state.agent, state.agent_ws_manager, settings.path, settings.secrets)
    assert reloaded.public()["tts_engine"] == "fish"
    assert reloaded.public()["kokoro_voice"] == "am_fenrir"


def test_english_fish_voice_defaults_and_migrates_to_new_voice(test_app):
    import json
    from brobuddy_server.settings import (DEFAULT_FISH_REFERENCE_ID_EN, LEGACY_FISH_REFERENCE_ID_EN,
                                          ProviderSettings)
    assert DEFAULT_FISH_REFERENCE_ID_EN == "5d54f31470f743a796e3ee669941d449"
    state = test_app.state.server_state
    settings = state.provider_settings
    assert settings.public()["fish_reference_id"] == DEFAULT_FISH_REFERENCE_ID_EN
    saved = json.loads(settings.path.read_text()) if settings.path.exists() else settings.public()
    for stored, expected in ((LEGACY_FISH_REFERENCE_ID_EN, DEFAULT_FISH_REFERENCE_ID_EN),
                             ("0123456789abcdef0123456789abcdef", "0123456789abcdef0123456789abcdef")):
        settings.path.write_text(json.dumps(saved | {"fish_reference_id": stored}))
        reloaded = ProviderSettings(state.agent, state.agent_ws_manager, settings.path, settings.secrets)
        assert reloaded.public()["fish_reference_id"] == expected  # a custom voice is kept

def test_fish_requires_key_and_valid_voice_model(test_app):
    from brobuddy_server.settings import SettingsError
    settings = test_app.state.server_state.provider_settings
    for extra in ({"tts_engine": "fish"}, {"fish_reference_id": "invalid"},
                  {"fish_model": "invalid"}, {"fish_api_key": "bad\nkey"}):
        with pytest.raises(SettingsError):
            settings.save(settings.public() | extra)
    settings.save(settings.public() | {"fish_api_key": "fake-fish-key"})
    assert settings.save(settings.public() | {"clear_fish_api_key": True})["fish_api_key_configured"] is False


def test_fish_storage_failure_rolls_back_and_keeps_kokoro(test_app, monkeypatch):
    from brobuddy_server.settings import SettingsError
    settings = test_app.state.server_state.provider_settings
    old = settings.public()
    def fail(data):
        raise OSError("Disk full")
    monkeypatch.setattr(settings, "_persist", fail)
    with pytest.raises(SettingsError):
        settings.save(old | {"tts_engine": "fish", "fish_api_key": "fake-fish-key"})
    assert settings.public() == old
    assert not settings.secrets.data


def test_fish_voice_route_reports_selected_provider(test_app):
    from unittest.mock import AsyncMock
    state = test_app.state.server_state
    state.speech.tts_engine = "fish"
    state.speech.synthesize_to_bytes = AsyncMock(return_value=b"test-audio")
    client = TestClient(test_app)
    response = client.post("/api/voice/synthesize", json={"text": "Test"}, headers={"Authorization": "Bearer test-token-xyz"})
    assert response.status_code == 200
    assert response.headers["x-brobuddy-tts-engine"] == "fish"
    assert response.headers["x-brobuddy-tts-voice"] == state.speech.fish_reference_id
    # Older apps read the pre-rename names.
    assert response.headers["x-jarvis-tts-engine"] == "fish"


def test_settings_honorific(test_app):
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}
    resp = client.get("/api/settings", headers=headers)
    assert resp.status_code == 200
    assert resp.json()["honorific"] == "Sir"

    payload = resp.json() | {"honorific": "Commander"}
    resp = client.put("/api/settings", json=payload, headers=headers)
    assert resp.status_code == 200
    assert resp.json()["honorific"] == "Commander"

    # Verify agent applied it
    assert test_app.state.server_state.agent.config.voice.honorific == "Commander"
    assert test_app.state.server_state.agent._honorific() == "Commander"


def test_settings_user_name_validation_and_vi_reader(test_app):
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}
    base = client.get("/api/settings", headers=headers).json()
    assert base["fish_reference_id_vi"] == "744c96768ad9470099d989a1b1135d3a"
    assert client.put("/api/settings", json=base | {"user_name": "Sir"}, headers=headers).status_code == 422
    ok = client.put("/api/settings", json=base | {"user_name": "Huy"}, headers=headers)
    assert ok.status_code == 200 and ok.json()["user_name"] == "Huy"
    assert test_app.state.server_state.agent._vi_name() == "Huy"


def test_profile_address_and_pronouns_thread_to_agent(test_app):
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}
    resp = client.put("/api/settings", json={
        "user_name": "Huy", "vi_address_prefix": "Anh", "pronouns": "they/them",
    }, headers=headers)
    assert resp.status_code == 200
    # The public address is the validated name-based Vietnamese form.
    assert resp.json()["vi_address"] == "Anh Huy"
    voice = test_app.state.server_state.agent.config.voice
    assert (voice.user_name, voice.vi_address_prefix, voice.pronouns) == ("Huy", "Anh", "they/them")
    assert test_app.state.server_state.agent._vi_name() == "Anh Huy"
    assert voice.honorific == "Sir"  # the Vietnamese profile save never touches the English address


def test_english_address_save_preserves_vietnamese_prefix_and_pronouns(test_app):
    settings = test_app.state.server_state.provider_settings
    settings.save({"user_name": "Huy", "vi_address_prefix": "Chị", "pronouns": "she/her"})
    result = settings.save({"honorific": "Commander"})
    assert result["honorific"] == "Commander"
    assert result["vi_address"] == "Chị Huy"
    voice = test_app.state.server_state.agent.config.voice
    assert (voice.honorific, voice.vi_address_prefix, voice.pronouns) == ("Commander", "Chị", "she/her")


def test_profile_address_and_pronouns_are_validated(test_app):
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}
    for body in ({"vi_address_prefix": "Dr"}, {"pronouns": "xe/xem"}, {"pronouns": 5}):
        assert client.put("/api/settings", json=body, headers=headers).status_code == 422
    # An explicit name-only choice is allowed and clears any saved prefix.
    assert client.put("/api/settings", json={"user_name": "Huy", "vi_address_prefix": ""},
                      headers=headers).status_code == 200


def test_version_in_health_endpoint(test_app):
    client = TestClient(test_app)
    resp = client.get("/api/health")
    assert resp.status_code == 200
    data = resp.json()
    assert data["version"] == "0.2.0"
    assert data["server_version"] == "0.2.0"


def test_auto_approve_and_mac_admin_password_flow(test_app):
    from brobuddy_server.settings import SettingsError
    client = TestClient(test_app)
    headers = {"Authorization": "Bearer test-token-xyz"}
    settings = test_app.state.server_state.provider_settings

    # Verify defaults
    public_data = settings.public()
    assert "auto_approve" not in public_data and "turbo_mode" not in public_data  # retired switches
    assert public_data["mac_admin_password_configured"] is False

    # Attempting to save mac_admin_password without consent raises 422
    with pytest.raises(SettingsError) as exc_info:
        settings.save(public_data | {"mac_admin_password": "supersecretpassword", "admin_consent_accepted": False})
    assert exc_info.value.status == 422

    # Saving with consent succeeds
    updated = settings.save(public_data | {
        "auto_approve": True,
        "mac_admin_password": "supersecretpassword",
        "admin_consent_accepted": True,
    })
    assert "auto_approve" not in updated  # retired switch (ignored): approval_mode replaced it
    assert updated["mac_admin_password_configured"] is True
    assert settings.admin_password() == "supersecretpassword"
    assert test_app.state.server_state.agent.gatekeeper.approval_mode == "auto"

    # Clearing password
    cleared = settings.save(settings.public() | {"clear_mac_admin_password": True})
    assert cleared["mac_admin_password_configured"] is False
    assert settings.admin_password() is None
