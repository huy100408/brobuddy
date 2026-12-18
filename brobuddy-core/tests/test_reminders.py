"""Reminder store + scheduler step + tools + instant command (fake clock, restart, missed-on-wake)."""
import asyncio
import json
import os
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

import pytest

from brobuddy_core import reminders
from brobuddy_core.local_commands import plan_local, reminder_action, summarize
from brobuddy_core.reminder_time import Repeat
from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy

TZ = ZoneInfo("Asia/Seoul")
T0 = datetime(2026, 12, 16, 14, 0, tzinfo=TZ)


@pytest.fixture
def store(tmp_path):
    s = reminders.ReminderStore(tmp_path / "reminders" / "reminders.json", tz=TZ)
    reminders.set_default_store(s)
    yield s
    reminders.set_default_store(None)


def test_create_list_atomic_and_private(store):
    r = store.create("drink water", T0 + timedelta(minutes=20), now=T0)
    assert r["active"] and not r["done"] and r["remind_at"] == "2026-12-16 14:20"
    assert oct(os.stat(store.path).st_mode & 0o777) == "0o600"
    assert not [p for p in store.path.parent.iterdir() if p.name.startswith(".reminders-")]  # no temp left
    assert json.loads(store.path.read_text())["reminders"][0]["text"] == "drink water"
    with pytest.raises(ValueError):
        store.create("   ", T0)
    with pytest.raises(ValueError):
        store.create("x", datetime(2026, 12, 16, 15))  # naive time refused


def test_fire_once_then_restart_does_not_refire(store):
    r = store.create("stretch", T0 + timedelta(minutes=5), now=T0)
    assert store.fire_due(T0 + timedelta(minutes=4)) == []
    fired = store.fire_due(T0 + timedelta(minutes=5, seconds=10))
    assert [f.reminder["id"] for f in fired] == [r["id"]] and not fired[0].missed
    # A new store over the same file (server restart) sees it already fired.
    again = reminders.ReminderStore(store.path, tz=TZ)
    assert again.fire_due(T0 + timedelta(minutes=6)) == []
    assert again.get(r["id"])["active"] is False and again.get(r["id"])["last_fired_at"]


def test_missed_while_asleep_fires_once_marked_missed(store):
    one = store.create("submit homework", T0 + timedelta(hours=6), now=T0)          # 20:00
    daily = store.create("pack bag", None, Repeat("daily", time="07:00"), now=T0)  # tomorrow 07:00
    wake = datetime(2026, 12, 18, 9, 0, tzinfo=TZ)  # Mac slept through both (and one more 07:00)
    fired = {f.reminder["id"]: f for f in store.fire_due(wake)}
    assert set(fired) == {one["id"], daily["id"]}
    assert fired[one["id"]].missed and fired[one["id"]].scheduled_for.hour == 20
    assert fired[daily["id"]].missed  # once, not once per missed morning
    assert store.get(daily["id"])["due_at"] == "2026-12-19T07:00:00+09:00"
    assert store.fire_due(wake + timedelta(seconds=30)) == []


def test_on_time_within_grace_is_not_missed(store):
    store.create("tea", T0 + timedelta(minutes=1), now=T0)
    assert store.fire_due(T0 + timedelta(minutes=2, seconds=30))[0].missed is False


def test_snooze_done_toggle_delete_clear(store):
    r = store.create("call mom", T0 + timedelta(minutes=1), now=T0)
    store.fire_due(T0 + timedelta(minutes=1))
    s = store.snooze(r["id"], 5, now=T0 + timedelta(minutes=1))
    assert s["active"] and s["due_at"] == (T0 + timedelta(minutes=6)).isoformat()
    with pytest.raises(ValueError):
        store.snooze(r["id"], 7)
    assert store.done(r["id"])["done"] is True
    with pytest.raises(ValueError):  # a passed one-shot cannot just be switched back on
        store.set_active(r["id"], True, now=T0 + timedelta(hours=1))
    rep = store.create("vitamins", None, Repeat("weekdays", time="07:00"), now=T0)
    off = store.set_active(rep["id"], False)
    assert off["active"] is False
    on = store.set_active(rep["id"], True, now=datetime(2026, 12, 19, 8, 0, tzinfo=TZ))  # Saturday
    assert on["due_at"] == "2026-12-21T07:00:00+09:00"
    copy = store.snooze(rep["id"], 10, now=T0)  # snoozing a repeat makes a one-off copy
    assert copy["id"] != rep["id"] and copy["repeat"] is None
    store.delete(copy["id"])
    with pytest.raises(KeyError):
        store.delete(copy["id"])
    assert store.clear() == 2 and store.list() == []


def test_legacy_files_imported_once(tmp_path):
    folder = tmp_path / "reminders"
    folder.mkdir()
    (folder / "reminder-1a2b3c4d.json").write_text(json.dumps(
        {"id": "reminder-1a2b3c4d", "text": "Pay rent", "remind_at": "2099-01-01 09:00", "done": False}))
    (folder / "reminder-deadbeef.json").write_text(json.dumps(
        {"id": "reminder-deadbeef", "text": "Someday", "remind_at": "whenever", "done": False}))
    s = reminders.ReminderStore(folder / "reminders.json", tz=TZ)
    items = {r["id"]: r for r in s.list()}
    assert items["reminder-1a2b3c4d"]["active"] and items["reminder-1a2b3c4d"]["remind_at"] == "2099-01-01 09:00"
    assert items["reminder-deadbeef"]["due_at"] is None and not items["reminder-deadbeef"]["active"]
    assert (folder / "reminders.json").exists()


def test_repeat_validation():
    assert reminders.repeat_from_dict(None) is None
    for bad in ({"kind": "hourly"}, {"kind": "daily", "time": "7am"}, {"kind": "weekly", "time": "07:00", "days": [9]},
                {"kind": "interval", "minutes": 0}, {"kind": "daily", "time": "07:00", "x": 1}, "daily"):
        with pytest.raises(ValueError):
            reminders.repeat_from_dict(bad)


def test_tools_and_policy(store):
    from brobuddy_core.tools.reminder_tools import clear_reminders, create_reminder, list_reminders, set_reminder
    ok = asyncio.run(create_reminder("drink water", "in 20 minutes"))
    assert ok["ok"] and ok["reminder"]["source"] == "ai" and "drink water" in ok["message"]
    vi = asyncio.run(create_reminder("nộp bài", "8 giờ tối mai"))
    assert vi["ok"] and vi["reminder"]["language"] == "vi" and vi["message"].startswith("Xong!")
    rep = asyncio.run(create_reminder("pack my bag", "7am", "every weekday"))
    assert rep["reminder"]["repeat"] == {"kind": "weekdays", "time": "07:00"}
    assert not asyncio.run(create_reminder("x", "2000-01-01T09:00:00+09:00"))["ok"]
    assert not asyncio.run(create_reminder("x", "whenever you like"))["ok"]
    legacy = asyncio.run(set_reminder("Someday", "whenever"))
    assert legacy["ok"] and legacy["due_at"] is None
    listed = asyncio.run(list_reminders())
    assert listed["count"] == 4 and all("remind_at" in r for r in listed["reminders"])
    policy = SecurityPolicy()
    assert policy.evaluate("create_reminder", {"text": "x", "when": "in 5 minutes"}).severity == ActionSeverity.SAFE
    clear = policy.evaluate("clear_reminders", {})
    assert clear.severity != ActionSeverity.SAFE and clear.requires_human
    assert policy.evaluate("delete_reminder", {"reminder_id": "rem-1"}).severity == ActionSeverity.DANGEROUS
    assert asyncio.run(clear_reminders())["deleted"] == 4


def test_instant_command_grammar():
    now = T0
    act = reminder_action("remind me to drink water in 20 minutes", now)
    assert act.tool == "create_reminder" and act.args["text"] == "drink water"
    assert act.args["when"] == (now + timedelta(minutes=20)).isoformat() and act.args["language"] == "en"
    assert summarize(act, {"ok": True}, "Sir") == "Done! I'll remind you to drink water in 20 minutes (2:20 PM), Sir."
    vi = reminder_action("nhắc tôi nộp bài lúc 8 giờ tối", now)
    assert vi.args["language"] == "vi" and summarize(vi, {}, "anh Brian", "vi") == \
        "Xong! Tôi sẽ nhắc bạn nộp bài lúc 20:00 hôm nay, anh Brian."
    rep = reminder_action("every weekday at 7am remind me to pack my bag", now)
    assert rep.args["repeat"] == {"kind": "weekdays", "time": "07:00"}
    # no time / not a reminder -> the model handles it
    assert reminder_action("remind me to drink water", now) is None
    assert plan_local("remind me to eat and sleep in 10 minutes")[0].tool == "create_reminder"


def test_instant_args_round_trip_through_tool(store):
    from brobuddy_core.tools.reminder_tools import create_reminder
    act = reminder_action("every weekday at 7am remind me to pack my bag")
    out = asyncio.run(create_reminder(**act.args))
    assert out["ok"] and out["reminder"]["repeat"] == {"kind": "weekdays", "time": "07:00"}
