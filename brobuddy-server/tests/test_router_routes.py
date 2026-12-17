"""Master-only AI provider (model router) settings API and WebSocket contract."""
import asyncio
import hashlib
import json
from unittest.mock import AsyncMock, Mock

import pytest
from fastapi.testclient import TestClient

from brobuddy_core.provider import ProviderClient, ProviderError, provider_origin
from brobuddy_core.providers import detect, kinds as K
from brobuddy_server import router_settings
from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig
from brobuddy_server.settings import ProviderSettings

URL = "/api/settings/router"
AUTH = {"Authorization": "Bearer local-test-master"}
KEY = "dummy-test-router-key"


class Detect:
    """Stands in for real machine detection (never spawn claude/codex or probe ports in route tests)."""

    def __init__(self):
        self.rows = {kind: detect.ProviderStatus(kind=kind, installed=False, status="not_installed", message="nope")
                     for kind in K.CLI_KINDS + K.LOCAL_KINDS}
        self.runs = 0

    def set(self, kind, status="ready", **kw):
        self.rows[kind] = detect.ProviderStatus(kind=kind, status=status, **kw)

    def __call__(self, keys=None, urls=None):
        self.runs += 1
        return [self.rows[kind] if kind in self.rows else
                detect.status_for_api(kind, bool((keys or {}).get(kind)), (urls or {}).get(kind)) for kind in K.ALL_KINDS]


@pytest.fixture
def api(tmp_path, monkeypatch):
    fake = Detect()
    monkeypatch.setattr(detect, "detect_all", fake)
    cfg = ServerConfig.load()
    cfg.server.auth_token = "local-test-master"
    app = create_app(config=cfg)
    state = app.state.server_state
    data = {}
    store = Mock(get=data.get, set=data.__setitem__, delete=data.pop)
    state.provider_settings = ProviderSettings(state.agent, state.agent_ws_manager, tmp_path / "settings.json", store)
    state.pairing.verify_device_token = lambda token: token == "paired"
    client = TestClient(app)
    client.fake, client.state, client.data = fake, state, data
    return client


def put(client, payload):
    return client.put(URL, headers=AUTH, json=payload)


@pytest.mark.parametrize("method,path", [("GET", URL), ("PUT", URL), ("POST", URL + "/test"), ("POST", URL + "/refresh"),
                                         ("POST", URL + "/auto"), ("POST", URL + "/models")])
def test_master_only(api, method, path):
    for headers, expected in [({}, 401), ({"Authorization": "Bearer paired"}, 403)]:
        assert api.request(method, path, json={}, headers=headers).status_code == expected


def test_fresh_shape_lists_every_provider_kind_with_detection_fields(api):
    api.fake.set(K.CLAUDE_CLI, installed=True, version="2.1.335", signed_in=True, models=list(K.CLAUDE_MODELS), message="Ready.")
    api.fake.set(K.CODEX_CLI, "not_signed_in", installed=True, version="0.173.0", signed_in=False,
                 message="Codex isn't signed in \u2014 open Terminal and run `codex` once.", fix="Run `codex login`.")
    api.fake.set(K.OLLAMA, installed=True, running=True, base_url="http://127.0.0.1:11434/v1", best_model="qwen3:8b",
                 models=[{"id": "qwen3:8b", "name": "qwen3:8b"}])
    body = api.get(URL, headers=AUTH).json()
    assert set(body) == {"enabled", "classifier_enabled", "tiers", "providers", "recommended"}
    assert "discovered" not in body and "claude_available" not in body and "20128" not in json.dumps(body)
    assert [row["kind"] for row in body["providers"]] == list(K.ALL_KINDS)
    fields = {"kind", "label", "group", "installed", "version", "signed_in", "running", "key_configured", "base_url",
              "models", "status", "available", "message", "fix", "install_url"}
    assert all(set(row) == fields for row in body["providers"])
    by = {row["kind"]: row for row in body["providers"]}
    assert (by["claude_cli"]["installed"], by["claude_cli"]["version"], by["claude_cli"]["signed_in"],
            by["claude_cli"]["available"], by["claude_cli"]["group"]) == (True, "2.1.335", True, True, "subscription")
    assert by["codex_cli"]["signed_in"] is False and by["codex_cli"]["status"] == "not_signed_in" and by["codex_cli"]["fix"]
    assert by["ollama"]["models"] == [{"id": "qwen3:8b", "name": "qwen3:8b"}] and by["ollama"]["group"] == "local"
    assert by["lmstudio"]["base_url"] == "http://127.0.0.1:1234/v1" and by["lmstudio"]["status"] == "not_installed"
    assert by["openai_api"]["status"] == "needs_key" and by["openai_compatible"]["status"] == "needs_url"
    assert body["enabled"] is True and body["recommended"]["provider"] == "claude_cli"   # fresh install: on, all tiers auto
    for name, model in {"light": "haiku", "normal": "sonnet", "hard": "opus", "very_hard_frontend": "opus"}.items():
        tier = body["tiers"][name]
        assert (tier["provider"], tier["model"], tier["enabled"]) == ("auto", "", True)
        assert tier["resolved"] == {"provider": "claude_cli", "model": model}


def test_routing_can_be_switched_off_and_stays_off(api):
    assert api.state.agent.model_router.enabled is True
    assert put(api, {"enabled": False}).json()["enabled"] is False and not api.state.agent.model_router.enabled
    assert _reload(api).router.enabled is False


def test_recommendation_follows_default_order_and_is_null_when_nothing_ready(api):
    first = api.get(URL, headers=AUTH).json()
    assert first["recommended"]["provider"] is None and first["tiers"]["normal"]["resolved"] is None
    api.fake.set(K.LMSTUDIO, installed=True, running=True, best_model="m", models=[{"id": "m", "name": "m"}])
    assert api.post(URL + "/refresh", headers=AUTH).json()["recommended"]["provider"] == "lmstudio"
    api.fake.set(K.CODEX_CLI, installed=True, signed_in=True)
    assert api.post(URL + "/refresh", headers=AUTH).json()["recommended"]["provider"] == "codex_cli"
    api.fake.set(K.CLAUDE_CLI, installed=True, signed_in=True)
    assert api.post(URL + "/refresh", headers=AUTH).json()["recommended"]["provider"] == "claude_cli"


def test_refresh_redetects_and_get_is_cached(api):
    api.get(URL, headers=AUTH)
    api.get(URL, headers=AUTH)
    assert api.fake.runs == 1
    api.post(URL + "/refresh", headers=AUTH)
    assert api.fake.runs == 2


def test_per_tier_selection_round_trips_and_reaches_the_router(api):
    api.fake.set(K.CLAUDE_CLI, installed=True, signed_in=True)
    api.fake.set(K.OLLAMA, installed=True, running=True, best_model="qwen3:8b", models=[{"id": "qwen3:8b", "name": "qwen3:8b"}])
    res = put(api, {"enabled": True, "tiers": {"light": {"provider": "ollama"}, "hard": {"provider": "claude_cli", "model": "opus"},
                                                "normal": {"enabled": False}}})
    assert res.status_code == 200
    tiers = res.json()["tiers"]
    assert tiers["light"]["resolved"] == {"provider": "ollama", "model": "qwen3:8b"} and tiers["light"]["base_url"] == "http://127.0.0.1:11434/v1"
    assert tiers["hard"]["resolved"] == {"provider": "claude_cli", "model": "opus"} and tiers["hard"]["base_url"] is None
    assert tiers["normal"]["enabled"] is False and tiers["very_hard_frontend"]["provider"] == "auto"
    router = api.state.agent.model_router
    assert router.enabled and not router.tiers["normal"].enabled
    light = router.client_factory(router.tiers["light"])
    hard = router.client_factory(router.tiers["hard"])
    assert (light.kind, light.model, light.base_url) == ("ollama", "qwen3:8b", "http://127.0.0.1:11434/v1")
    assert (hard.kind, hard.model, hard.protocol) == ("claude_cli", "opus", "openai")
    provider = api.state.provider_settings
    api.state.provider_settings = ProviderSettings(api.state.agent, api.state.agent_ws_manager, provider.path, provider.secrets)
    assert api.get(URL, headers=AUTH).json() == res.json()
    assert "router" not in provider.public()


def test_auto_tier_resolves_at_turn_time(api):
    api.fake.set(K.CODEX_CLI, installed=True, signed_in=True)
    put(api, {"enabled": True})
    router = api.state.agent.model_router
    assert router.client_factory(router.tiers["hard"]).kind == "codex_cli"
    api.fake.set(K.CLAUDE_CLI, installed=True, signed_in=True)     # user signs in later
    api.state.provider_settings.router.discovery._expiry = 0
    client = router.client_factory(router.tiers["hard"])
    assert (client.kind, client.model) == ("claude_cli", "opus")
    api.fake.rows[K.CLAUDE_CLI].status = api.fake.rows[K.CODEX_CLI].status = "not_signed_in"
    api.state.provider_settings.router.discovery._expiry = 0
    with pytest.raises(ProviderError) as info:
        router.client_factory(router.tiers["hard"])
    assert info.value.retryable and "No AI is ready" in info.value.friendly


def test_auto_endpoint_sets_everything_to_auto_and_keeps_keys(api):
    api.fake.set(K.CLAUDE_CLI, installed=True, signed_in=True)
    put(api, {"tiers": {"hard": {"provider": "openai_api", "model": "gpt-x"}}, "providers": {"openai_api": {"api_key": KEY}}})
    res = api.post(URL + "/auto", headers=AUTH)
    assert res.status_code == 200 and res.json()["enabled"] is True
    assert {t["provider"] for t in res.json()["tiers"].values()} == {"auto"}
    assert res.json()["tiers"]["hard"]["resolved"] == {"provider": "claude_cli", "model": "opus"}
    assert [row["key_configured"] for row in res.json()["providers"] if row["kind"] == "openai_api"] == [True]
    assert list(api.data.values()) == [KEY]


def test_keys_are_write_only_per_provider_and_shared_by_tiers(api):
    res = put(api, {"enabled": True, "providers": {"openai_api": {"api_key": KEY}},
                    "tiers": {"light": {"provider": "openai_api", "model": "small"}, "hard": {"provider": "openai_api", "model": "big"}}})
    assert res.status_code == 200 and KEY not in res.text and "secret_account" not in res.text
    row = next(r for r in res.json()["providers"] if r["kind"] == "openai_api")
    assert row["key_configured"] is True and row["status"] == "ready" and row["base_url"] == "https://api.openai.com/v1"
    assert list(api.data.values()) == [KEY]                       # one keychain entry for both tiers
    provider = api.state.provider_settings
    assert KEY not in provider.path.read_text()
    router = api.state.agent.model_router
    light, hard = (router.client_factory(router.tiers[t]) for t in ("light", "hard"))
    assert (light.api_key, light.model, hard.model, light.base_url) == (KEY, "small", "big", "https://api.openai.com/v1")
    assert put(api, {"providers": {"openai_api": {"api_key": "replacement"}}}).status_code == 200
    assert list(api.data.values()) == ["replacement"]
    cleared = put(api, {"providers": {"openai_api": {"clear_api_key": True}}})
    assert not api.data and next(r for r in cleared.json()["providers"] if r["kind"] == "openai_api")["key_configured"] is False
    with pytest.raises(ProviderError) as info:
        router.client_factory(router.tiers["light"])
    assert info.value.code == "needs_key" and info.value.retryable


def test_each_api_kind_uses_its_endpoint_and_protocol(api):
    keys = {k: f"key-{k}" for k in ("anthropic_api", "openai_api", "gemini_api", "openrouter_api", "openai_compatible")}
    providers = {k: {"api_key": v} for k, v in keys.items()}
    providers["openai_compatible"]["base_url"] = "https://llm.example.test/v1"
    assert put(api, {"providers": providers}).status_code == 200
    settings = api.state.provider_settings.router
    built = {k: settings._build(k, "m") for k in keys}
    assert built["anthropic_api"].protocol == "anthropic" and built["anthropic_api"].base_url == "https://api.anthropic.com/v1"
    assert built["gemini_api"].base_url == "https://generativelanguage.googleapis.com/v1beta/openai"
    assert built["openrouter_api"].base_url == "https://openrouter.ai/api/v1"
    assert built["openai_compatible"].base_url == "https://llm.example.test/v1"
    assert all(built[k].api_key == keys[k] for k in keys)


def test_origin_change_requires_a_new_key(api):
    assert put(api, {"providers": {"openai_compatible": {"base_url": "https://one.example.test/v1", "api_key": KEY}}}).status_code == 200
    assert put(api, {"providers": {"openai_compatible": {"base_url": "https://two.example.test/v1"}}}).status_code == 422
    assert put(api, {"providers": {"openai_compatible": {"base_url": "https://one.example.test/other-path"}}}).status_code == 200
    assert put(api, {"providers": {"openai_compatible": {"base_url": "https://two.example.test/v1", "api_key": "new"}}}).status_code == 200
    assert list(api.data.values()) == ["new"]


@pytest.mark.parametrize("bad", [
    {"tiers": {"normal": {"api_key": KEY}}}, {"tiers": {"normal": {"base_url": "https://x.test/v1"}}},
    {"tiers": {"normal": {"protocol": "openai"}}}, {"tiers": {"normal": {"clear_api_key": True}}},
    {"tiers": {"normal": {"provider": "9router"}}}, {"tiers": {"normal": {"provider": "openai_api", "model": ""}}},
    {"tiers": {"normal": {"model": 5}}}, {"tiers": {"normal": {"enabled": "false"}}}, {"tiers": {"bogus": {}}},
    {"tiers": {"normal": {"provider": "claude_cli", "model": "bad\nmodel"}}},
    {"providers": {"claude_cli": {"api_key": KEY}}}, {"providers": {"codex_cli": {"base_url": "http://127.0.0.1:1/v1"}}},
    {"providers": {"nope": {}}}, {"providers": {"openai_api": {"api_key": ""}}}, {"providers": {"openai_api": {"api_key": "bad\nkey"}}},
    {"providers": {"openai_api": {"api_key": KEY, "clear_api_key": True}}},
    {"providers": {"openai_api": {"base_url": "https://other.test/v1"}}},          # fixed endpoint
    {"providers": {"ollama": {"base_url": "https://example.test/v1"}}},            # local kinds are loopback only
    {"providers": {"ollama": {"api_key": KEY}}},
    {"providers": {"openai_compatible": {"base_url": "http://example.test/v1"}}},   # cleartext non-loopback
    {"providers": {"openai_compatible": {"base_url": "https://user:pass@example.test"}}},
    {"discovered": []}, {"claude_available": True}, {"recommended": {}}, {"enabled": "yes"}])
def test_validation(api, bad):
    assert put(api, bad).status_code == 422
    assert not api.data


def test_local_server_override_is_loopback_only_and_used(api):
    res = put(api, {"providers": {"lmstudio": {"base_url": "http://localhost:4321/v1"}},
                    "tiers": {"normal": {"provider": "lmstudio", "model": "m"}}})
    assert res.status_code == 200 and res.json()["tiers"]["normal"]["base_url"] == "http://localhost:4321/v1"
    router = api.state.agent.model_router
    assert router.client_factory(router.tiers["normal"]).base_url == "http://localhost:4321/v1"
    reset = put(api, {"providers": {"lmstudio": {"base_url": None}}})
    assert reset.json()["tiers"]["normal"]["base_url"] == "http://127.0.0.1:1234/v1"


def test_failed_commit_retains_previous_config(api, monkeypatch):
    assert put(api, {"providers": {"openai_api": {"api_key": KEY}}}).status_code == 200
    monkeypatch.setattr(api.state.provider_settings, "_persist", Mock(side_effect=OSError("blocked")))
    res = put(api, {"providers": {"openai_api": {"api_key": "replacement"}}, "tiers": {"normal": {"provider": "ollama"}}})
    assert res.status_code == 503 and list(api.data.values()) == [KEY]
    assert api.state.agent.model_router.tiers["normal"].provider == "auto"


def test_busy_agent_blocks_changes(api):
    api.state.agent._run_id = "running"
    assert put(api, {"enabled": True}).status_code == 409
    assert api.post(URL + "/auto", headers=AUTH).status_code == 409


# ---- test endpoint ---------------------------------------------------------------------------------------------
class FakeClient:
    protocol = "openai"

    def __init__(self, reply="OK", error=None, kind="claude_cli", model="sonnet"):
        self.reply, self.error, self.kind, self.model = reply, error, kind, model
        self.calls = []

    async def generate(self, messages, system, tools=None, max_tokens=4096):
        self.calls.append((messages, system, tools))
        if self.error:
            raise self.error
        return {"choices": [{"message": {"content": self.reply}}]}


def test_test_endpoint_success_uses_fixed_prompt_no_tools(api, monkeypatch):
    api.fake.set(K.CLAUDE_CLI, installed=True, signed_in=True)
    fake = FakeClient("OK \u2014 this reply is far longer than forty characters in total")
    monkeypatch.setattr(router_settings, "make_client", lambda kind, model, **kw: fake)
    res = api.post(URL + "/test", headers=AUTH, json={"tier": "hard"})
    assert res.status_code == 200
    body = res.json()
    assert body["success"] is True and body["error"] is None and body["error_code"] is None
    assert (body["provider"], body["model"]) == ("claude_cli", "opus") and len(body["reply"]) <= 40 and body["latency_ms"] >= 0
    ((messages, system, tools),) = fake.calls
    assert messages == [{"role": "user", "content": "Reply with the single word OK."}] and tools is None


def test_test_endpoint_explains_each_problem_in_plain_english(api, monkeypatch):
    fake = FakeClient()
    monkeypatch.setattr(router_settings, "make_client", lambda kind, model, **kw: fake)
    cases = [
        ("claude_cli", dict(status="not_signed_in", installed=True, signed_in=False), "not_signed_in", "isn't signed in"),
        ("codex_cli", dict(status="not_installed", installed=False), "not_installed", "isn't installed"),
        ("ollama", dict(status="not_running", installed=True, running=False), "not_running", "isn't running"),
        ("lmstudio", dict(status="no_models", installed=True, running=True), "no_model", "can't find that model"),
    ]
    for kind, row, code, words in cases:
        api.fake.set(kind, **row)
        body = api.post(URL + "/test", headers=AUTH, json={"provider": kind, "model": "x"}).json()
        assert body["success"] is False and body["error_code"] == code and words in body["error"], body
        assert body["fix"]
    assert fake.calls == []                                # never even started a model call
    body = api.post(URL + "/test", headers=AUTH, json={"provider": "openai_api", "model": "gpt-x"}).json()
    assert body["error_code"] == "needs_key" and not body["success"]
    body = api.post(URL + "/test", headers=AUTH, json={"provider": "auto"}).json()
    assert body["success"] is False and "No AI is ready" in body["error"]


@pytest.mark.parametrize("error,code", [
    (ProviderError("Provider HTTP 401 (invalid_api_key)."), "bad_key"), (ProviderError("Provider HTTP 429."), "rate_limited"),
    (ProviderError("Provider HTTP 404."), "no_model"), (ProviderError("boom", code="timeout"), "timeout"),
    (RuntimeError("secret-" + KEY), "failed")])
def test_test_endpoint_maps_errors_without_echoing_upstream_text(api, monkeypatch, error, code):
    put(api, {"providers": {"openai_api": {"api_key": KEY}}})
    monkeypatch.setattr(router_settings, "make_client", lambda kind, model, **kw: FakeClient(error=error))
    res = api.post(URL + "/test", headers=AUTH, json={"provider": "openai_api", "model": "gpt-x"})
    assert res.status_code == 200 and res.json()["error_code"] == code and KEY not in res.text and "secret-" not in res.text


def test_test_endpoint_empty_reply_and_timeout(api, monkeypatch):
    api.fake.set(K.CLAUDE_CLI, installed=True, signed_in=True)
    monkeypatch.setattr(router_settings, "make_client", lambda kind, model, **kw: FakeClient(reply="  "))
    assert api.post(URL + "/test", headers=AUTH, json={"provider": "claude_cli"}).json()["error_code"] == "empty_reply"

    class Slow(FakeClient):
        async def generate(self, *a, **k):
            await asyncio.sleep(5)
    monkeypatch.setattr(router_settings, "make_client", lambda kind, model, **kw: Slow())
    monkeypatch.setattr(router_settings, "TEST_TIMEOUT", 0.2)
    assert api.post(URL + "/test", headers=AUTH, json={"provider": "claude_cli"}).json()["error_code"] == "timeout"


@pytest.mark.parametrize("body", [{}, {"tier": "nope"}, {"tier": "normal", "provider": "ollama"}, {"provider": "9router"},
                                  {"provider": "ollama", "base_url": "http://127.0.0.1:1/v1"}, {"tier": "normal", "base_url": "x"},
                                  {"provider": "ollama", "model": 4}])
def test_test_endpoint_rejects_overrides(api, body):
    assert api.post(URL + "/test", headers=AUTH, json=body).status_code == 422


def test_models_endpoint(api, monkeypatch):
    claude = api.post(URL + "/models", headers=AUTH, json={"provider": "claude_cli"}).json()
    assert [m["id"] for m in claude["models"]] == ["haiku", "sonnet", "opus"] and claude["verified"] is False
    api.fake.set(K.OLLAMA, installed=True, running=True, models=[{"id": "qwen3:8b", "name": "qwen3:8b"}])
    assert api.post(URL + "/models", headers=AUTH, json={"provider": "ollama"}).json()["models"][0]["id"] == "qwen3:8b"
    put(api, {"providers": {"openai_api": {"api_key": KEY}}})

    async def models(self):
        assert self.api_key == KEY
        return [{"id": "gpt-x", "name": "GPT X"}]
    monkeypatch.setattr(ProviderClient, "models", models)
    assert api.post(URL + "/models", headers=AUTH, json={"provider": "openai_api"}).json()["models"] == [{"id": "gpt-x", "name": "GPT X"}]

    async def broken(self):
        raise RuntimeError(self.api_key)
    monkeypatch.setattr(ProviderClient, "models", broken)
    res = api.post(URL + "/models", headers=AUTH, json={"provider": "openai_api"})
    assert res.status_code == 502 and KEY not in res.text
    assert api.post(URL + "/models", headers=AUTH, json={"provider": "gemini_api"}).status_code == 502   # no key saved
    assert api.post(URL + "/models", headers=AUTH, json={"provider": "x"}).status_code == 422


# ---- persistence / migration -----------------------------------------------------------------------------------
def _reload(api):
    provider = api.state.provider_settings
    api.state.provider_settings = ProviderSettings(api.state.agent, api.state.agent_ws_manager, provider.path, provider.secrets)
    return api.state.provider_settings


def test_legacy_gateway_settings_migrate_to_provider_kinds(api):
    provider = api.state.provider_settings
    origin = "https://my.example.test/v1"
    account = "router-" + "a" * 32 + "-" + hashlib.sha256(repr(provider_origin(origin)).encode()).hexdigest()
    api.data[account] = KEY

    def tier(model, url, **kw):
        return {"model": model, "base_url": url, "protocol": "openai", "enabled": True, "secret_account": None, **kw}
    provider._data["router"] = {"enabled": True, "classifier_enabled": False, "tiers": {
        "light": tier("cc/claude-haiku-5-5", "http://127.0.0.1:20128/v1"), "normal": tier("qwen3", "http://127.0.0.1:11434/v1"),
        "hard": tier("my-model", origin, secret_account=account), "very_hard_frontend": tier("local", "http://localhost:1234/v1")}}
    provider._persist({**provider._data})
    settings = _reload(api).router
    assert settings.enabled and not api.state.provider_settings._blocked
    tiers = {n: (t.provider, t.model) for n, t in settings.tiers.items()}
    assert tiers == {"light": ("auto", ""), "normal": ("ollama", "qwen3"), "hard": ("openai_compatible", "my-model"),
                     "very_hard_frontend": ("lmstudio", "local")}
    router = api.state.agent.model_router
    hard = router.client_factory(router.tiers["hard"])
    assert (hard.base_url, hard.api_key) == (origin, KEY)
    assert "20128" not in json.dumps(api.get(URL, headers=AUTH).json())


def test_modified_on_disk_origin_cannot_reuse_secret(api):
    assert put(api, {"enabled": True, "providers": {"openai_compatible": {"api_key": KEY, "base_url": "https://original.test/v1"}}}).status_code == 200
    provider = api.state.provider_settings
    saved = json.loads(provider.path.read_text())
    saved["router"]["providers"]["openai_compatible"]["base_url"] = "https://changed.test/v1"
    provider.path.write_text(json.dumps(saved))
    _reload(api)
    assert api.state.agent.model_router.enabled is False
    assert api.post(URL + "/test", headers=AUTH, json={"provider": "claude_cli"}).status_code == 503
    assert list(api.data.values()) == [KEY]


@pytest.mark.asyncio
async def test_ws_forwarding(api):
    from brobuddy_core.events import RouterDecisionEvent
    state = api.state
    state.event_bridge.attach()
    state.agent_ws_manager.broadcast_json = AsyncMock()
    await state.event_bus.publish(RouterDecisionEvent(tier="hard", model_id="opus", provider="claude_cli",
                                                     latency_ms=2, escalated=True, reason="three_tool_errors"))
    frames = [call.args[0] for call in state.agent_ws_manager.broadcast_json.await_args_list]
    assert [f for f in frames if f["type"] == "router_decision"] == [{
        "type": "router_decision", "tier": "hard", "model_id": "opus", "provider": "claude_cli",
        "latency_ms": 2, "escalated": True, "reason": "three_tool_errors"}]
