"""Reminder scheduler delivery (fake clock, no real notifications) and the /api/reminders routes."""
import asyncio
from datetime import datetime, timedelta
from types import SimpleNamespace
from zoneinfo import ZoneInfo

import pytest
from fastapi.testclient import TestClient

from brobuddy_core import reminders
from brobuddy_server import reminders_service as rs

TZ = ZoneInfo("Asia/Seoul")
T0 = datetime(2026, 12, 16, 14, 0, tzinfo=TZ)


class Manager:
    def __init__(self, clients=1):
        self.sent, self.client_count = [], clients

    async def broadcast_json(self, payload):
        self.sent.append(payload)


class Agent:
    def __init__(self):
        self.said = []

    async def _say(self, text, language):
        self.said.append((text, language))


def make(tmp_path, clients=1):
    store = reminders.ReminderStore(tmp_path / "r.json", tz=TZ)
    clock = {"now": T0}
    notes = []

    async def notify(title, body):
        notes.append((title, body))
    state = SimpleNamespace(agent_ws_manager=Manager(clients), agent=Agent())
    svc = rs.ReminderService(state, store, now=lambda: clock["now"], notify=notify)
    return svc, store, clock, state, notes


def test_delivery_bubble_voice_and_no_notification_when_app_connected(tmp_path):
    svc, store, clock, state, notes = make(tmp_path)
    r = store.create("drink water", T0 + timedelta(minutes=20), now=T0)
    assert asyncio.run(svc.tick()) == []
    clock["now"] = T0 + timedelta(minutes=20, seconds=5)
    [payload] = asyncio.run(svc.tick())
    assert payload == {**payload, "type": "reminder_due", "id": r["id"], "missed": False, "text": "drink water",
                       "time_label": "2:20 PM", "line": "Hey! Reminder: drink water.", "snooze_minutes": [5, 10]}
    assert state.agent_ws_manager.sent == [payload]
    assert state.agent.said == [("Hey! Reminder: drink water.", "en")]
    assert notes == []
    assert asyncio.run(svc.tick()) == []  # fires once


def test_missed_on_wake_vietnamese_and_notification_fallback(tmp_path):
    svc, store, clock, state, notes = make(tmp_path, clients=0)
    store.create("nộp bài", T0 + timedelta(hours=6), language="vi", now=T0)
    clock["now"] = T0 + timedelta(hours=9)  # woke at 23:00
    [payload] = asyncio.run(svc.tick())
    assert payload["missed"] and payload["line"] == "Lúc 20:00 có một lời nhắc bị lỡ: nộp bài."
    assert notes == [("BroBuddy nhắc bạn", payload["line"])]
    assert "mình" not in payload["line"]


def test_restart_survives_and_fires_overdue(tmp_path):
    svc, store, clock, state, _ = make(tmp_path)
    store.create("stretch", T0 + timedelta(minutes=1), now=T0)
    # new service + store over the same file after a restart, started late
    svc2, _, clock2, state2, _ = make(tmp_path)
    clock2["now"] = T0 + timedelta(minutes=30)
    [payload] = asyncio.run(svc2.tick())
    assert payload["missed"] and payload["time_label"] == "2:01 PM"


def test_service_loop_start_stop_and_change_broadcast(tmp_path):
    svc, store, clock, state, _ = make(tmp_path)

    async def run():
        await svc.start()
        store.create("x", T0 + timedelta(days=1), now=T0)
        await asyncio.sleep(0.05)
        await svc.stop()
    asyncio.run(run())
    assert {"type": "reminders_changed"} in state.agent_ws_manager.sent
    assert svc._changed not in store.listeners


@pytest.fixture
def client(tmp_path, monkeypatch):
    from brobuddy_server.app import create_app
    from brobuddy_server.config import ServerConfig
    store = reminders.ReminderStore(tmp_path / "r.json", tz=TZ)
    reminders.set_default_store(store)
    cfg = ServerConfig()
    cfg.server.auth_token = "t" * 40
    app = create_app(cfg)
    app.state.server_state.reminders.store = store
    c = TestClient(app)  # no lifespan: the routes don't need the scheduler running
    c.headers["Authorization"] = "Bearer " + "t" * 40
    yield c
    reminders.set_default_store(None)


def test_routes(client):
    made = client.post("/api/reminders", json={"phrase": "remind me to drink water in 20 minutes"})
    assert made.status_code == 201 and made.json()["reminder"]["text"] == "drink water"
    bare = client.post("/api/reminders", json={"phrase": "feed the cat tomorrow at 7am"})
    assert bare.status_code == 201 and bare.json()["reminder"]["text"] == "feed the cat"
    vi = client.post("/api/reminders", json={"phrase": "nhắc tôi nộp bài lúc 8 giờ tối mai"})
    assert vi.json()["reminder"]["language"] == "vi"
    assert client.post("/api/reminders", json={"phrase": "hello"}).status_code == 422
    assert client.post("/api/reminders", json={"text": "x", "when": "in 5 minutes", "evil": 1}).status_code == 422
    listing = client.get("/api/reminders").json()
    assert len(listing["reminders"]) == 3 and listing["next_due"]
    rid = made.json()["reminder"]["id"]
    assert client.patch(f"/api/reminders/{rid}", json={"active": False}).json()["active"] is False
    assert client.patch(f"/api/reminders/{rid}", json={"active": "no"}).status_code == 422
    assert client.post(f"/api/reminders/{rid}/snooze", json={"minutes": 10}).json()["active"] is True
    assert client.post(f"/api/reminders/{rid}/snooze", json={"minutes": 11}).status_code == 422
    assert client.post(f"/api/reminders/{rid}/done").json()["done"] is True
    assert client.delete(f"/api/reminders/{rid}").status_code == 200
    assert client.delete(f"/api/reminders/{rid}").status_code == 404


def test_routes_need_master_token(client):
    assert client.get("/api/reminders", headers={"Authorization": "Bearer nope"}).status_code == 401
