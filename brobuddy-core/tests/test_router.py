"""Offline routing, execution and gateway boundary tests."""
import asyncio
import json
from unittest.mock import AsyncMock, Mock

import pytest

from brobuddy_core.local_commands import plan_local


@pytest.mark.parametrize("text,tool,args", [
    ("open Safari", "open_application", {"name": "Safari"}),
    ("mở Safari", "open_application", {"name": "Safari"}),
    ("quit Notes", "quit_application", {"name": "Notes"}),
    ("thoát Safari", "quit_application", {"name": "Safari"}),
    ("switch to Chrome", "activate_application", {"name": "Google Chrome"}),
    ("chuyển sang Finder", "activate_application", {"name": "Finder"}),
    ("tắt nhạc", "control_volume", {"action": "mute"}),
    ("mute", "control_volume", {"action": "mute"}),
    ("bật tiếng", "control_volume", {"action": "unmute"}),
    ("tăng âm lượng", "control_volume", {"action": "up"}),
    ("giảm âm lượng", "control_volume", {"action": "down"}),
    ("volume down", "control_volume", {"action": "down"}),
    ("turn volume up", "control_volume", {"action": "up"}),
    ("chỉnh âm lượng 30%", "control_volume", {"action": "set", "level": 30}),
    ("set volume to 0%", "control_volume", {"action": "set", "level": 0}),
    ("tăng độ sáng", "adjust_brightness", {"direction": "up"}),
    ("brightness down", "adjust_brightness", {"direction": "down"}),
    ("mấy giờ rồi?", "get_date_time", {}), ("what date is it?", "get_date_time", {}),
    ("hôm nay là ngày bao nhiêu", "get_date_time", {}),
    ("pin còn bao nhiêu", "get_battery_status", {}), ("battery level", "get_battery_status", {}),
    ("ghim cửa sổ sang trái", "snap_window", {"position": "left"}),
    ("snap window right", "snap_window", {"position": "right"}),
    ("maximize window", "snap_window", {"position": "full"}),
    ("center window", "snap_window", {"position": "center"}),
    ("ngủ màn hình", "sleep_display", {}), ("sleep display", "sleep_display", {}),
    ("turn on do not disturb", "set_do_not_disturb", {"enabled": True}),
    ("tắt không làm phiền", "set_do_not_disturb", {"enabled": False}),
])
def test_grammar(text, tool, args):
    action, = plan_local(text)
    assert (action.tool, action.args) == (tool, args)


@pytest.mark.parametrize("text", ["open the door for me", "mở lòng", "lock screen", "khóa màn hình",
    "chỉnh âm lượng 101%", "set volume to -1", "mở Safari rồi gửi mail", "snap window left; delete files",
    "put computer to sleep", "mute and lock screen", "tắt nhạc sau 1 giờ", "turn on do not disturb tomorrow"])
def test_not_instant(text):
    assert plan_local(text) is None


def test_native_tools_have_policy_and_no_arbitrary_shortcut():
    from brobuddy_core.tools import create_default_registry
    from brobuddy_core.security.policy import SecurityPolicy, ActionSeverity
    from brobuddy_core.security import shield
    tools = create_default_registry()
    for name in ("sleep_display", "snap_window", "set_do_not_disturb"):
        assert name in {t.name for t in tools.list_tools()}
        evaluation = SecurityPolicy(strict_mode=False).evaluate(name, {})
        assert evaluation.severity != ActionSeverity.SAFE
        if name == "set_do_not_disturb":
            assert shield.needs_ticket(name) and evaluation.requires_human


@pytest.mark.asyncio
async def test_fixed_controls(monkeypatch):
    from brobuddy_core.tools import laptop
    execute = AsyncMock()
    monkeypatch.setattr(laptop, "_fixed_command", execute)
    await laptop.set_do_not_disturb(False)
    execute.assert_awaited_once_with("/usr/bin/shortcuts", "run", "BroBuddy DND Off")
    with pytest.raises(ValueError):
        await laptop.set_do_not_disturb("other")
    await laptop.sleep_display()
    execute.assert_awaited_with("/usr/bin/pmset", "displaysleepnow")
    monkeypatch.setattr(laptop, "_visible_frame", lambda: (0, 25, 1000, 700))
    script = AsyncMock()
    monkeypatch.setattr(laptop, "_run_applescript", script)
    await laptop.snap_window("right")
    assert "{500, 25}" in script.call_args.args[0]
    with pytest.raises(ValueError):
        await laptop.snap_window("other")


@pytest.mark.asyncio
@pytest.mark.parametrize("text,tier", [
    ("mở Safari", "local_instant"), ("what time is it", "local_instant"),
    ("classify this intent", "light"), ("Explain DNS briefly", "light"),
    ("giải thích ngắn gọn về DNS", "light"), ("hello", "light"),
    ("tag these notes", "light"), ("extract memories", "light"),
    ("draft a reply", "normal"), ("nghiên cứu thị trường", "normal"),
    ("plan my week", "normal"), ("open Safari then find a flight", "normal"),
    ("automate this 5-step GUI workflow", "hard"), ("debug my script", "hard"),
    ("sửa lỗi terminal", "hard"), ("plan a security audit", "hard"),
    ("refactor across multiple files", "hard"), ("it didn't work", "hard"),
    ("nó vẫn không chạy", "hard"), ("fix the terminal error", "hard"),
    ("Build a Three.js scene", "very_hard_frontend"), ("Create a complex UI", "very_hard_frontend"),
    ("tạo giao diện web tương tác", "very_hard_frontend"),
    ("create a data visualization with canvas", "very_hard_frontend"),
    ("What is Canvas?", "light"),
])
async def test_tiers(text, tier):
    from brobuddy_core.router import ModelRouter
    decision = await ModelRouter(enabled=True).route(text)
    assert decision.tier == tier


@pytest.mark.asyncio
async def test_classifier_only_on_uncertain_turn_and_cached():
    from brobuddy_core.router import ModelRouter
    classify = AsyncMock(return_value="hard")
    router = ModelRouter(enabled=True, classifier=classify)
    for _ in range(2):
        assert (await router.route("make it better", turn_id="a")).tier == "hard"
    assert (await router.route("make it better", turn_id="b")).tier == "hard"
    assert (await router.route("What is HTTP?")).tier == "light"
    assert (await router.route("open Safari", attachments=True)).tier == "normal"
    assert (await router.route("ok", tool_hints=["ambient_bubble"])).tier == "light"
    assert (await router.route("continue", previous_tier="hard")).tier == "hard"
    assert classify.await_count == 2
    classify.return_value = "local_instant"
    assert (await router.route("ambiguous task")).tier == "normal"
    assert await ModelRouter(classifier=classify).route("ambiguous task") is None
    assert classify.await_count == 3


@pytest.mark.asyncio
async def test_escalation_signals():
    from brobuddy_core.router import ModelRouter
    router = ModelRouter(enabled=True, plan_limit=4)
    run = await router.route("draft an email")
    for failed in [True, True, False, True, True]:
        run.observe_tool("open_application", None, failed)
        assert run.tier == "normal"
    run.observe_tool("open_application", None, True)
    assert run.tier == "hard" and run.escalated
    for name, result, error in [("verify_changes", {}, True), ("save_file", {"verified": False}, False)]:
        run = await router.route("draft an email")
        run.observe_tool(name, result, error)
        assert run.tier == "hard" and run.escalated
    run = await router.route("draft an email")
    run.observe_plan("1. a\n2. b\n3. c\n4. d\n5. e", [])
    assert run.tier == "hard" and run.escalated


def answer(text):
    return {"choices": [{"message": {"role": "assistant", "content": text}}]}


def calls(count, text=""):
    out = answer(text)
    out["choices"][0]["message"]["tool_calls"] = [
        {"id": str(i), "type": "function", "function": {"name": "open_application", "arguments": '{"name":"Notes"}'}}
        for i in range(count)]
    return out


def client(model, replies, protocol="openai"):
    return Mock(model=model, protocol=protocol, generate=AsyncMock(side_effect=replies))


@pytest.fixture
def agent():
    from brobuddy_core.agent import BroBuddyAgent
    from brobuddy_core.config import BroBuddyCoreConfig
    from brobuddy_core.events import EventBus
    from brobuddy_core.tools import create_default_registry
    config = BroBuddyCoreConfig()
    config.computer_use_enabled = True
    config.voice.google_tts_enabled = False
    gate = Mock(verify_action=AsyncMock(return_value=(True, None, {"name": "Notes"})))
    agent = BroBuddyAgent(config, create_default_registry(), gate, None, Mock(), EventBus())
    agent.tools.execute = AsyncMock(return_value={"ok": False})
    agent._say = AsyncMock()
    agent.events = []
    for kind in ("router_decision", "agent_thought"):
        agent.event_bus.subscribe(kind, agent.events.append)
    agent.provider_factory = Mock(return_value=client("legacy", [answer("legacy reply")]))
    return agent


def install(agent, normal, hard, **kwargs):
    from brobuddy_core.router import ModelRouter, TierConfig
    clients = {"normal": normal, "hard": hard}
    agent.model_router = ModelRouter(enabled=True, tiers={name: TierConfig(model=name, protocol=c.protocol)
                                                        for name, c in clients.items()},
                                    client_factory=lambda cfg: clients[cfg.model], **kwargs)


@pytest.mark.asyncio
async def test_disabled_uses_legacy(agent):
    # "tăng âm lượng" is an instant command now (instant_more.py); use a request only a model can answer.
    assert await agent.execute_task("kể một chuyện cười") == "legacy reply"
    agent.provider_factory.assert_called_once()
    assert not any(e.event_type == "router_decision" for e in agent.events)


@pytest.mark.asyncio
async def test_local_denial_stops_before_execution(agent):
    from brobuddy_core.router import ModelRouter
    agent.model_router = ModelRouter(enabled=True, client_factory=Mock(side_effect=AssertionError))
    agent.gatekeeper.verify_action.return_value = (False, "denied", {})
    with pytest.raises(RuntimeError, match="denied"):
        await agent.execute_task("ghim cửa sổ sang trái")
    agent.tools.execute.assert_not_awaited()
    agent.gatekeeper.verify_action.assert_awaited_once()
    agent.provider_factory.assert_not_called()
    event, = agent.events
    assert event.tier == "local_instant" and event.run_id and event.latency_ms >= 0


@pytest.mark.asyncio
@pytest.mark.parametrize("error", ["Provider HTTP 429.", "credits_required", "Provider HTTP 404.", "HTTP 402"])
async def test_provider_failure_chain(agent, error):
    from brobuddy_core.provider import ProviderError
    normal = client("normal", [ProviderError(error)])
    hard = client("hard", [ProviderError("Provider HTTP 404.")])
    install(agent, normal, hard)
    assert await agent.execute_task("draft an email") == "legacy reply"
    assert [e.model_id for e in agent.events if e.event_type == "router_decision"] == ["normal", "hard", "legacy"]
    assert error not in str(agent.events)


@pytest.mark.asyncio
async def test_escalates_in_loop_and_translates_history(agent):
    normal = client("normal", [calls(3)])
    hard = client("hard", [{"content": [{"type": "text", "text": "recovered"}]}], "anthropic")
    install(agent, normal, hard)
    assert await agent.execute_task("draft email", conversation_id="c") == "recovered"
    assert agent.gatekeeper.verify_action.await_count == agent.tools.execute.await_count == 3
    messages = hard.generate.call_args.kwargs["messages"]
    assert messages[1]["content"][0]["type"] == "tool_use"
    assert [b["tool_use_id"] for b in messages[2]["content"]] == ["0", "1", "2"]
    assert "input_schema" in hard.generate.call_args.kwargs["tools"][0]
    assert any(e.event_type == "agent_thought" and "hard" in e.thought for e in agent.events)
    first, second = [e for e in agent.events if e.event_type == "router_decision"]
    assert first.tier == "normal" and second.tier == "hard" and second.escalated
    assert second.conversation_id == "c" and first.run_id == second.run_id
    assert second.reason == "three_tool_errors"
    normal.generate.side_effect = [answer("next")]
    assert await agent.execute_task("draft more", conversation_id="c") == "next"
    assert normal.generate.call_args.kwargs["messages"][-2]["content"] == "recovered"


@pytest.mark.asyncio
async def test_long_plan_reroutes_before_dispatch(agent):
    install(agent, client("normal", [calls(5)]), client("hard", [answer("replanned")]))
    assert await agent.execute_task("draft email") == "replanned"
    agent.tools.execute.assert_not_called()
    assert len(agent.messages) == 2


@pytest.mark.asyncio
async def test_provider_discovery_is_cached_and_force_refreshes(monkeypatch):
    from brobuddy_core.providers import detect
    from brobuddy_core.router_discovery import ProviderDiscovery
    runs = []
    monkeypatch.setattr(detect, "detect_all", lambda keys, urls: runs.append((dict(keys), dict(urls))) or [
        detect.ProviderStatus(kind="claude_cli", status="ready")])
    probe = ProviderDiscovery(lambda: {"anthropic_api": True}, lambda: {})
    await probe.refresh()
    await probe.refresh()
    assert len(runs) == 1 and runs[0][0] == {"anthropic_api": True}
    await probe.refresh(force=True)
    assert len(runs) == 2 and probe.recommended()[0] == "claude_cli" and probe.status("claude_cli").available


def test_default_tiers_are_auto_with_no_gateway_models():
    from brobuddy_core.router import default_tiers
    tiers = default_tiers()
    assert set(tiers) == {"light", "normal", "hard", "very_hard_frontend"}
    assert all(t.provider == "auto" and t.model == "" and not t.base_url for t in tiers.values())
    import brobuddy_core.router as router_module, brobuddy_core.router_discovery as discovery
    source = open(router_module.__file__).read() + open(discovery.__file__).read()
    assert "20128" not in source and "cc/claude" not in source


def test_default_client_resolves_auto_per_tier(monkeypatch):
    from brobuddy_core.providers import detect
    from brobuddy_core.router import ModelRouter, _client
    monkeypatch.setattr(detect, "cached_detect", lambda *a, **k: [detect.ProviderStatus(kind="claude_cli", status="ready")])
    router = ModelRouter(enabled=True)
    models = {name: _client(cfg).model for name, cfg in router.tiers.items()}
    assert models == {"light": "haiku", "normal": "sonnet", "hard": "opus", "very_hard_frontend": "opus"}
    assert _client(router.tiers["hard"]).kind == "claude_cli"
    monkeypatch.setattr(detect, "cached_detect", lambda *a, **k: [])
    from brobuddy_core.provider import ProviderError
    with pytest.raises(ProviderError):
        _client(router.tiers["hard"])


@pytest.mark.asyncio
async def test_friendly_reason_reaches_the_user_when_every_provider_fails(agent):
    from brobuddy_core.provider import ProviderError
    signed_out = ProviderError("raw", retryable=True, code="not_signed_in",
                               friendly="Claude Code isn't signed in \u2014 open Terminal and run `claude` once.")
    install(agent, client("normal", [signed_out]), client("hard", [signed_out]))
    agent.provider_factory = Mock(return_value=client("legacy", [ProviderError("Provider HTTP 500.")]))
    with pytest.raises(Exception, match="isn't signed in"):
        await agent.execute_task("draft an email")
    agent.tools.execute.assert_not_called()


@pytest.mark.asyncio
async def test_router_decision_reports_provider_kind(agent):
    a = client("sonnet", [answer("hi")])
    a.kind = "claude_cli"
    install(agent, a, client("hard", [answer("x")]))
    assert await agent.execute_task("draft an email") == "hi"
    event, = [e for e in agent.events if e.event_type == "router_decision"]
    assert (event.provider, event.model_id) == ("claude_cli", "sonnet")


@pytest.mark.asyncio
async def test_cli_provider_tool_calls_still_go_through_the_gatekeeper(agent, tmp_path, monkeypatch):
    """A CLI backend is a pure LLM: its tool request reaches registry + HITL gate like any other provider."""
    import os
    import providers_fakes as fakes
    from brobuddy_core.providers.claude_cli import ClaudeCliClient
    from brobuddy_core.router import ModelRouter, TierConfig
    bindir = tmp_path / "bin"
    monkeypatch.setenv("PATH", f"{bindir}{os.pathsep}/usr/bin:/bin")
    request = '<tool_call>{"name": "open_application", "arguments": {"name": "Notes"}}</tool_call>'
    fakes.make_cli(bindir, "claude", events=fakes.claude_events(request))
    turns = iter([fakes.claude_events(request), fakes.claude_events("All done.")])
    made = []

    def factory(cfg):
        made.append(1)
        fakes.set_scenario(bindir, events=next(turns))
        return ClaudeCliClient("sonnet", sandbox=tmp_path)
    agent.model_router = ModelRouter(enabled=True, tiers={"normal": TierConfig("", provider="claude_cli")}, client_factory=factory)
    agent.gatekeeper.verify_action.return_value = (False, "denied by user", {})
    assert await agent.execute_task("draft an email") == "All done."
    agent.gatekeeper.verify_action.assert_awaited_once()
    kwargs = agent.gatekeeper.verify_action.await_args.kwargs
    assert (kwargs["tool_name"], kwargs["tool_args"]) == ("open_application", {"name": "Notes"})
    agent.tools.execute.assert_not_called()          # denied -> never executed


@pytest.mark.asyncio
@pytest.mark.parametrize("status,detail", [(400, "Your credit balance is too low"), (403, "credits-required"),
                                          (429, "rate limit"), (404, "missing")])
async def test_real_http_fallback_without_secret_in_events(agent, status, detail):
    from brobuddy_core.router import ModelRouter, TierConfig
    requests = []

    async def serve(reader, writer):
        headers = await reader.readuntil(b"\r\n\r\n")
        length = int(headers.lower().split(b"content-length: ")[1].split(b"\r")[0])
        request = json.loads(await reader.readexactly(length))
        requests.append(request["model"])
        problem = request["model"] == "a"
        data = {"error": {"message": detail + " private-account-info"}} if problem else answer("ok")
        writer.write(f"HTTP/1.1 {status if problem else 200} Reply\r\nConnection: close\r\n\r\n".encode()
                     + json.dumps(data).encode())
        await writer.drain()
        writer.close()

    async with await asyncio.start_server(serve, "127.0.0.1", 0) as server:
        base = "http://127.0.0.1:%s/v1" % server.sockets[0].getsockname()[1]
        agent.model_router = ModelRouter(enabled=True, tiers={"normal": TierConfig("a", base),
                                                            "hard": TierConfig("b", base)})
        assert await agent.execute_task("draft a message") == "ok"
        assert requests == ["a", "b"]
        assert "private-account-info" not in str(agent.events)


@pytest.mark.asyncio
@pytest.mark.parametrize("text", ["that didn't work", "it's still broken", "it is not working", "không được!", "vẫn chưa được"])
async def test_reported_failure_escalates(text):
    from brobuddy_core.router import ModelRouter
    turn = await ModelRouter(enabled=True).route(text)
    assert turn.tier == "hard" and turn.escalated


@pytest.mark.asyncio
async def test_declared_five_step_local_plan_is_not_instant():
    from brobuddy_core.router import ModelRouter
    turn = await ModelRouter(enabled=True).route("open Safari then open Notes then open Mail then open Finder then open Terminal")
    assert turn.tier == "hard" and not turn.actions


@pytest.mark.asyncio
async def test_classifier_uses_only_light_and_no_tools():
    from brobuddy_core.router import ModelRouter
    light = client("light", [answer("very_hard_frontend")])
    build = Mock(return_value=light)
    router = ModelRouter(enabled=True, classifier_enabled=True, client_factory=build)
    result = await router.route("make it prettier")
    assert result.tier == "very_hard_frontend"
    build.assert_called_once_with(router.tiers["light"])
    assert not light.generate.call_args.kwargs.get("tools")


@pytest.mark.parametrize("text,tier", [
    ("research this website", "normal"), ("click the UI button", "normal"),
    ("Debug this dashboard", "hard"), ("Open the website", "normal"),
    ("Tìm trang web của trường", "normal"), ("Generate a UI mockup", "very_hard_frontend"),
    ("a Three.js visualization", "very_hard_frontend"), ("Write an interactive dashboard", "very_hard_frontend"),
    ("Phân loại ý định", "light"), ("What is a dashboard?", "light")])
@pytest.mark.asyncio
async def test_ui_work_not_always_generation(text, tier):
    from brobuddy_core.router import ModelRouter
    assert (await ModelRouter(enabled=True).route(text)).tier == tier


@pytest.mark.asyncio
async def test_disabled_tier_skips_client_lookup_and_keeps_gate(agent):
    from brobuddy_core.router import ModelRouter, TierConfig
    factory = Mock(return_value=client("hard", [calls(1), answer("action declined")]))
    agent.model_router = ModelRouter(enabled=True, tiers={"normal": TierConfig("normal", enabled=False),
                                                        "hard": TierConfig("hard")}, client_factory=factory)
    agent.gatekeeper.verify_action.return_value = (False, "denied", {})
    assert await agent.execute_task("draft email") == "action declined"
    assert all(call.args[0].model == "hard" for call in factory.call_args_list)
    agent.gatekeeper.verify_action.assert_awaited_once()
    agent.tools.execute.assert_not_called()
    event, = [e for e in agent.events if e.event_type == "router_decision"]
    assert event.tier == "hard" and event.reason == "tier_disabled"
