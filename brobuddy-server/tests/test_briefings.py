"""Briefings: schedule math, rate limits, approval redaction, low battery, degradation."""

from __future__ import annotations

import asyncio
from datetime import datetime
from types import SimpleNamespace

import pytest

from brobuddy_server import briefings as b
from brobuddy_core.events import EventBus, SecurityApprovalRequiredEvent
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_core.tools.calendar_events import parse_calendar_output


class Clock:
    def __init__(self) -> None:
        self.t = 1000.0

    def __call__(self) -> float:
        return self.t


def test_is_due_once_per_day_within_window():
    day = "2026-12-02"
    assert not b.is_due(datetime(2026, 12, 2, 7, 59), "08:00", "")
    assert b.is_due(datetime(2026, 12, 2, 8, 0), "08:00", "")
    assert b.is_due(datetime(2026, 12, 2, 9, 30), "08:00", "2026-12-01")
    assert not b.is_due(datetime(2026, 12, 2, 8, 5), "08:00", day)  # already ran today
    assert not b.is_due(datetime(2026, 12, 2, 15, 0), "08:00", "")  # outside catch-up window
    assert not b.is_due(datetime(2026, 12, 2, 8, 0), "bad", "")


def test_apply_update_validates():
    cfg = b.BriefingsConfig()
    assert cfg.enabled is False and cfg.alerts_enabled is False
    b.apply_update(cfg, {"enabled": True, "time": "07:30", "channels": {"discord": False}, "low_battery_threshold": 15})
    assert cfg.enabled and cfg.time == "07:30" and cfg.channels == {"hud": True, "phone": True, "discord": False}
    for bad in ({"time": "25:00"}, {"enabled": "yes"}, {"channels": {"email": True}}, {"low_battery_threshold": 1}):
        with pytest.raises(ValueError):
            b.apply_update(cfg, bad)
    b.apply_update(cfg, {"last_run_date": "2026-01-01"})
    assert cfg.last_run_date == ""  # schedule state is not client-settable


def test_alert_limiter_dedupes_and_caps():
    clock = Clock()
    lim = b.AlertLimiter(clock=clock, cooldown=300, max_per_window=3, window=600)
    assert lim.allow("a")
    assert not lim.allow("a")
    assert lim.allow("b") and lim.allow("c")
    assert not lim.allow("d")  # window cap
    clock.t += 601
    assert lim.allow("a") and lim.allow("d")


def test_low_battery_realert_and_recovery():
    clock = Clock()
    mon = b.LowBatteryMonitor(clock=clock, realert_seconds=1800)
    assert not mon.check(50, False, 20)
    assert mon.check(15, False, 20)
    clock.t += 600
    assert not mon.check(14, False, 20)
    clock.t += 1200
    assert mon.check(12, False, 20)  # 30 minutes later
    assert not mon.check(12, True, 20)  # charging resets
    assert mon.check(11, False, 20)  # dropped again after recovery: immediate
    assert not mon.check(None, False, 20)


def test_parse_battery():
    assert b.parse_battery({"ok": True, "percent": 15, "summary": "15 percent, on battery power"}) == (15, False)
    assert b.parse_battery({"ok": True, "percent": 15, "summary": "15 percent, charging"}) == (15, True)
    assert b.parse_battery({"ok": True, "summary": "No internal battery"}) == (None, False)
    assert b.parse_battery(None) == (None, False)


def test_approval_redaction_drops_args_secrets_and_snapshot():
    event = SecurityApprovalRequiredEvent(
        request_id="r1", tool_name="execute_shell",
        tool_args={"command": "curl -H 'Authorization: " + "Bearer " + "abcdefghijklmnopqrstuvwxyz123" + "' x"},
        severity="CRITICAL",
        reason="Destructive or elevated shell command detected: 'rm -rf / --token ghp_" + "a" * 36 + "'",
        screen_snapshot_base64="AAAA",
    )
    info = b.redact_approval(event)
    assert info == {"tool": "execute_shell", "severity": "CRITICAL", "reason": "Destructive or elevated shell command detected"}
    flat = str(info)
    assert "rm -rf" not in flat and "ghp_" not in flat and "Bearer" not in flat and "AAAA" not in flat


def test_due_reminders_and_compose_degrades():
    now = datetime(2026, 12, 2, 8, 0)
    rems = [
        {"text": "Pay rent", "remind_at": "2026-12-01 09:00", "done": False},
        {"text": "Call mom", "remind_at": "2026-12-02", "done": False},
        {"text": "Later", "remind_at": "2026-12-09 09:00", "done": False},
        {"text": "Sometime", "remind_at": "in 30 minutes", "done": False},
        {"text": "Done", "remind_at": "2026-12-01", "done": True},
    ]
    assert b.due_reminders(rems, now) == (["Pay rent", "Call mom"], 1)
    text = b.compose_briefing({"calendar": None, "reminders": None, "battery": None, "system": None, "server": {}}, "en", "Sir", now)
    assert "Calendar unavailable." in text and "Reminders unavailable." in text
    full = b.compose_briefing({
        "calendar": {"ok": True, "events": [{"start": "09:30", "title": "Standup", "all_day": False}]},
        "reminders": {"ok": True, "reminders": rems},
        "battery": {"ok": True, "percent": 80, "summary": "80 percent, charging"},
        "system": {"disk": {"free_gb": 120.4}, "load_1_5_15": [1.0], "cpu_count": 8},
        "server": {"pending_approvals": 1},
    }, "en", "Sir", now)
    assert "09:30 Standup" in full and "2 reminders due" in full and "Battery 80 percent, on power" in full
    assert "120 GB disk free" in full and "1 approval waiting" in full
    vi = b.compose_briefing({}, "vi", "Huy", now)
    assert vi.startswith("Chào buổi sáng, Huy.") and "Sir" not in vi and "Thưa ngài" not in vi


def test_parse_calendar_output():
    raw = "34200\tfalse\tStandup\n0\ttrue\tHoliday\ngarbage\n"
    assert parse_calendar_output(raw) == [
        {"start": "", "all_day": True, "title": "Holiday"},
        {"start": "09:30", "all_day": False, "title": "Standup"},
    ]


# ---- service with fakes (no network, no real tools) ----

class FakeTools:
    def __init__(self, results):
        self.results, self.calls = results, []

    def get_tool(self, name):
        return object() if name in self.results else None

    async def execute(self, name, args, extra=None):
        self.calls.append(name)
        value = self.results[name]
        if isinstance(value, Exception):
            raise value
        return value


class FakeGatekeeper:
    def __init__(self):
        self.verified = []

    async def verify_action(self, name, args, **_):
        self.verified.append(name)
        return True, None, args


class FakeManager:
    def __init__(self):
        self.sent = []

    async def broadcast_json(self, payload):
        self.sent.append(payload)


class FakeBot:
    def __init__(self):
        self.sent = []

    async def send_text(self, text):
        self.sent.append(text)
        return True


def make_state(results, language="en", user_name=""):
    said = []

    async def _say(text, lang):
        said.append((text, lang))

    voice = SimpleNamespace(language=language, user_name=user_name, honorific="Sir")
    return SimpleNamespace(
        event_bus=EventBus(), policy=SecurityPolicy(), gatekeeper=FakeGatekeeper(),
        tools=FakeTools(results), agent_ws_manager=FakeManager(), discord_bot=FakeBot(), discord=None,
        agent=SimpleNamespace(config=SimpleNamespace(voice=voice), _say=_say),
        get_system_metrics=lambda: {"pending_approvals": 0}, said=said,
    )


def test_briefing_runs_through_gatekeeper_and_delivers(tmp_path):
    state = make_state({
        "get_calendar_events": RuntimeError("no permission"),
        "list_reminders": {"ok": True, "reminders": []},
        "get_battery_status": {"ok": True, "percent": 90, "summary": "90 percent, charging"},
        "get_system_status": {"ok": True},
    })
    svc = b.BriefingService(state, path=tmp_path / "b.json")
    out = asyncio.run(svc.run_briefing())
    assert "Calendar unavailable." in out["text"]
    assert sorted(state.gatekeeper.verified) == sorted(state.tools.calls)
    assert set(out["delivered"]) == {"hud", "phone", "discord"}
    assert state.agent_ws_manager.sent[0]["tool_name"] == b.BRIEFING_TOOL
    assert state.said and state.discord_bot.sent


def test_non_safe_tool_is_never_called(tmp_path):
    state = make_state({"execute_shell": {"ok": True}})
    svc = b.BriefingService(state, path=tmp_path / "b.json")
    assert asyncio.run(svc._call_tool("execute_shell", {"command": "ls"})) is None
    assert state.gatekeeper.verified == [] and state.tools.calls == []


def test_vietnamese_without_name_falls_back_to_english(tmp_path):
    state = make_state({}, language="vi", user_name="Thưa ngài")
    svc = b.BriefingService(state, path=tmp_path / "b.json")
    assert svc._voice() == ("en", "Sir")
    state.agent.config.voice.user_name = "Huy"
    assert svc._voice() == ("vi", "Huy")


def test_vietnamese_briefing_uses_the_chosen_address_prefix(tmp_path):
    state = make_state({}, language="vi", user_name="Huy")
    state.agent.config.voice.vi_address_prefix = "Anh"
    svc = b.BriefingService(state, path=tmp_path / "b.json")
    assert svc._voice() == ("vi", "Anh Huy")
    out = asyncio.run(svc.run_briefing(deliver=False))
    assert "Chào buổi sáng, Anh Huy." in out["text"]


def test_language_follows_the_last_task_and_persists(tmp_path):
    # The real server never sets config.voice.language; clients send it per command.
    from brobuddy_core.events import RunFinishedEvent
    path = tmp_path / "b.json"
    state = make_state({}, language="en", user_name="Huy")
    state.agent.speech = SimpleNamespace(language="vi")
    svc = b.BriefingService(state, path=path)
    assert svc._voice() == ("en", "Sir")
    asyncio.run(state.event_bus.publish(RunFinishedEvent()))
    assert svc._voice() == ("vi", "Huy")
    assert b.BriefingService(make_state({}, user_name="Huy"), path=path)._voice() == ("vi", "Huy")
    assert "language" not in svc.config.public()


def test_battery_alert_survives_an_approval_burst(tmp_path):
    clock = Clock()
    state = make_state({"get_battery_status": {"ok": True, "percent": 12, "summary": "12 percent, on battery power"}})
    svc = b.BriefingService(state, path=tmp_path / "b.json", clock=clock)
    svc.update({"alerts_enabled": True})
    for i in range(10):
        svc.limiter.allow(f"approval:r{i}")
    assert asyncio.run(svc.check_battery())


def test_tick_schedules_once_and_persists(tmp_path):
    path = tmp_path / "b.json"
    state = make_state({"list_reminders": {"ok": True, "reminders": []}})
    now = datetime(2026, 12, 2, 8, 1)
    svc = b.BriefingService(state, path=path, now=lambda: now)
    svc.update({"enabled": True, "time": "08:00"})

    async def run():
        await svc.tick()
        await svc.tick()
    asyncio.run(run())
    assert len(state.agent_ws_manager.sent) == 1
    assert b.load_config(path).last_run_date == "2026-12-02"


def test_approval_alert_is_redacted_debounced_and_opt_in(tmp_path):
    state = make_state({})
    state.discord_bot.sent.clear()
    svc = b.BriefingService(state, path=tmp_path / "b.json")
    event = SecurityApprovalRequiredEvent(request_id="r1", tool_name="write_file", severity="DANGEROUS",
                                          tool_args={"path": "/secret/x", "content": "hunter2"},
                                          reason="Modifying file on disk: '/secret/x'")

    async def run():
        await state.event_bus.publish(event)  # alerts off: nothing
        svc.update({"alerts_enabled": True})
        await state.event_bus.publish(event)
        await state.event_bus.publish(event)  # duplicate request id: deduped
        await asyncio.gather(*list(svc._pending))
    asyncio.run(run())
    assert len(state.agent_ws_manager.sent) == 1
    sent = state.agent_ws_manager.sent[0]
    assert sent["tool_name"] == b.ALERT_TOOL
    blob = sent["output"] + "".join(state.discord_bot.sent)
    assert "write_file" in blob and "DANGEROUS" in blob
    assert "/secret/x" not in blob and "hunter2" not in blob
    assert not state.said  # alerts are not spoken


def test_low_battery_alert_and_phone_channel_off(tmp_path):
    clock = Clock()
    state = make_state({"get_battery_status": {"ok": True, "percent": 12, "summary": "12 percent, on battery power"}})
    svc = b.BriefingService(state, path=tmp_path / "b.json", clock=clock)
    svc.update({"alerts_enabled": True, "channels": {"phone": False, "discord": False}})

    async def run():
        assert await svc.check_battery()
        assert not await svc.check_battery()
    asyncio.run(run())
    assert [p["tool_name"] for p in state.agent_ws_manager.sent] == [b.CARD_TOOL]
    assert not state.discord_bot.sent


def test_routes_require_auth_and_validate(tmp_path):
    from fastapi.testclient import TestClient
    from brobuddy_server.app import create_app
    from brobuddy_server.config import ServerConfig

    cfg = ServerConfig.load()
    cfg.server.auth_token = "test-token-xyz"
    app = create_app(config=cfg)
    svc = app.state.server_state.briefings
    svc.path = tmp_path / "b.json"
    svc.config = b.BriefingsConfig()

    async def fake_run(deliver=True):
        return {"title": "Morning briefing", "text": "hi", "delivered": [] if not deliver else ["hud"]}
    svc.run_briefing = fake_run
    client = TestClient(app)
    h = {"Authorization": "Bearer test-token-xyz"}
    assert client.get("/api/settings/briefings").status_code == 401
    assert client.post("/api/briefing/run").status_code == 401
    assert client.get("/api/settings/briefings", headers=h).json()["enabled"] is False
    assert client.put("/api/settings/briefings", json={"time": "9am"}, headers=h).status_code == 422
    resp = client.put("/api/settings/briefings", json={"enabled": True, "time": "07:15"}, headers=h)
    assert resp.status_code == 200 and resp.json()["time"] == "07:15"
    assert b.load_config(svc.path).enabled is True
    assert client.post("/api/briefing/run?deliver=false", headers=h).json()["delivered"] == []
