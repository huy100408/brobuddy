"""Reminder time parser: a big EN/VI fixture plus DST, midnight and past-time edge cases."""
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

import pytest

from brobuddy_core.reminder_time import (Repeat, confirmation, next_occurrence, parse_reminder,
                                         repeat_text, wall)

SEOUL = ZoneInfo("Asia/Seoul")
NOW = datetime(2026, 12, 16, 14, 0, tzinfo=SEOUL)  # Wednesday 2:00 PM


def at(day, hour, minute=0):
    return datetime(2026, 12, day, hour, minute, tzinfo=SEOUL)


# (utterance, expected task, expected due, expected repeat dict or None)
CASES = [
    # --- English, relative
    ("remind me to drink water in 20 minutes", "drink water", NOW + timedelta(minutes=20), None),
    ("Remind me in 20 minutes to drink water", "drink water", NOW + timedelta(minutes=20), None),
    ("remind me to stretch in an hour", "stretch", NOW + timedelta(hours=1), None),
    ("remind me in half an hour to check the oven", "check the oven", NOW + timedelta(minutes=30), None),
    ("remind me in 1.5 hours to call mom", "call mom", NOW + timedelta(minutes=90), None),
    ("remind me in 2 hours and 15 minutes to leave", "leave", NOW + timedelta(minutes=135), None),
    ("remind me in an hour and a half to eat", "eat", NOW + timedelta(minutes=90), None),
    ("remind me in 3 days to return the book", "return the book", NOW + timedelta(days=3), None),
    ("remind me in 10 min about the pizza", "the pizza", NOW + timedelta(minutes=10), None),
    ("hey brobuddy, remind me to feed the cat in 5 mins please", "feed the cat", NOW + timedelta(minutes=5), None),
    ("remind me to text Sam 45 minutes from now", "text Sam", NOW + timedelta(minutes=45), None),
    ("remind me in 1h30m to stand up", "stand up", NOW + timedelta(minutes=90), None),
    # --- English, absolute
    ("remind me to submit homework at 8pm", "submit homework", at(16, 20), None),
    ("remind me at 8:30 pm to read", "read", at(16, 20, 30), None),
    ("remind me at 20:00 to sleep", "sleep", at(16, 20), None),
    ("remind me to walk the dog at 7", "walk the dog", at(16, 19), None),           # 7 -> 7 PM (next one)
    ("remind me to call grandma at 3", "call grandma", at(16, 15), None),           # 3 -> 3 PM today
    ("remind me to wake up at 7am", "wake up", at(17, 7), None),                    # past today -> tomorrow
    ("remind me to brush teeth at 1:30 pm", "brush teeth", at(17, 13, 30), None),   # 1:30 PM passed -> tomorrow
    ("remind me tomorrow at 9 to call the dentist", "call the dentist", at(17, 9), None),
    ("remind me tomorrow morning to pack lunch", "pack lunch", at(17, 8), None),
    ("remind me to take out the trash tonight", "take out the trash", at(16, 20), None),
    ("remind me tonight at 9 to lock the door", "lock the door", at(16, 21), None),
    ("remind me this evening to water plants", "water plants", at(16, 20), None),
    ("remind me on friday to buy flowers", "buy flowers", at(18, 9), None),
    ("remind me next monday at 10am about the meeting", "the meeting", at(21, 10), None),
    ("remind me on wednesday at 6pm to go running", "go running", at(16, 18), None),  # today, still ahead
    ("remind me wednesday at 9am to jog", "jog", at(23, 9), None),                   # today's passed -> next week
    ("remind me on Dec 25 to open presents", "open presents", at(25, 9), None),
    ("remind me on the 24th of December at 6pm to wrap gifts", "wrap gifts", at(24, 18), None),
    ("remind me on 2027-01-02 at noon to renew passport", "renew passport", datetime(2027, 1, 2, 12, 0, tzinfo=SEOUL), None),
    ("remind me at midnight to post the video", "post the video", at(17, 0), None),
    ("remind me at noon to eat lunch", "eat lunch", at(17, 12), None),               # noon passed -> tomorrow
    ("remind me at half past 6 to stretch", "stretch", at(16, 18, 30), None),
    ("remind me at quarter to 5 to leave school", "leave school", at(16, 16, 45), None),
    ("set a reminder for 4:15 pm to call Alex", "call Alex", at(16, 16, 15), None),
    ("remind me the day after tomorrow to pay rent", "pay rent", at(18, 9), None),
    # --- English, repeats
    ("every weekday at 7am remind me to pack my bag", "pack my bag", at(17, 7), {"kind": "weekdays", "time": "07:00"}),
    ("remind me every day at 9pm to take vitamins", "take vitamins", at(16, 21), {"kind": "daily", "time": "21:00"}),
    ("remind me daily at 8am to drink water", "drink water", at(17, 8), {"kind": "daily", "time": "08:00"}),
    ("remind me every morning to make my bed", "make my bed", at(17, 8), {"kind": "daily", "time": "08:00"}),
    ("remind me every monday and thursday at 5pm to practice piano", "practice piano", at(17, 17),
     {"kind": "weekly", "time": "17:00", "days": [0, 3]}),
    ("remind me every 30 minutes to fix my posture", "fix my posture", NOW + timedelta(minutes=30),
     {"kind": "interval", "minutes": 30}),
    ("remind me every hour to drink water", "drink water", NOW + timedelta(hours=1), {"kind": "interval", "minutes": 60}),
    ("remind me on weekends at 10am to clean my room", "clean my room", at(19, 10),
     {"kind": "weekly", "time": "10:00", "days": [5, 6]}),
    # --- Vietnamese
    ("nhắc tôi nộp bài lúc 8 giờ tối", "nộp bài", at(16, 20), None),
    ("nhắc tôi uống nước sau 20 phút", "uống nước", NOW + timedelta(minutes=20), None),
    ("20 phút nữa nhắc tôi tắt bếp", "tắt bếp", NOW + timedelta(minutes=20), None),
    ("nhắc tôi gọi mẹ 30 phút nữa nhé", "gọi mẹ", NOW + timedelta(minutes=30), None),
    ("nhắc tôi đi ngủ nửa tiếng nữa", "đi ngủ", NOW + timedelta(minutes=30), None),
    ("nhắc tôi học bài sau 1 tiếng rưỡi", "học bài", NOW + timedelta(minutes=90), None),
    ("nhắc tôi làm bài tập tối nay", "làm bài tập", at(16, 20), None),
    ("nhắc tôi đi học chiều mai", "đi học", at(17, 15), None),
    ("nhắc tôi mang áo mưa sáng mai", "mang áo mưa", at(17, 8), None),
    ("sáng mai lúc 6 giờ 30 nhắc tôi dậy tập thể dục", "dậy tập thể dục", at(17, 6, 30), None),
    ("nhắc tôi gọi điện cho thầy lúc 9h30 sáng mai", "gọi điện cho thầy", at(17, 9, 30), None),
    ("nhắc tôi xem phim lúc 21:00", "xem phim", at(16, 21), None),
    ("nhắc tôi ăn trưa lúc 12 giờ trưa", "ăn trưa", at(17, 12), None),
    ("nhắc tôi đón em lúc 5 giờ chiều", "đón em", at(16, 17), None),
    ("nhắc tôi tưới cây lúc 7 giờ rưỡi tối", "tưới cây", at(16, 19, 30), None),
    ("nhắc tôi nộp học phí thứ sáu", "nộp học phí", at(18, 9), None),
    ("nhắc tôi đi bơi thứ bảy lúc 8 giờ sáng", "đi bơi", at(19, 8), None),
    ("nhắc tôi họp lớp ngày 25/12 lúc 7 giờ tối", "họp lớp", at(25, 19), None),
    ("nhắc tôi đăng bài lúc nửa đêm", "đăng bài", at(17, 0), None),
    ("nhac toi nop bai luc 8 gio toi", "nop bai", at(16, 20), None),                  # no accents
    ("nhac toi uong thuoc sau 15 phut", "uong thuoc", NOW + timedelta(minutes=15), None),
    ("nhắc tôi soạn cặp mỗi ngày lúc 7 giờ sáng", "soạn cặp", at(17, 7), {"kind": "daily", "time": "07:00"}),
    ("nhắc tôi đánh răng mỗi tối lúc 9 giờ", "đánh răng", at(16, 21), {"kind": "daily", "time": "21:00"}),
    ("nhắc tôi uống nước mỗi 30 phút", "uống nước", NOW + timedelta(minutes=30), {"kind": "interval", "minutes": 30}),
    ("nhắc tôi đi học các ngày trong tuần lúc 6 giờ 45 sáng", "đi học", at(17, 6, 45), {"kind": "weekdays", "time": "06:45"}),
    ("nhắc tôi học piano mỗi thứ hai và thứ năm lúc 5 giờ chiều", "học piano", at(17, 17),
     {"kind": "weekly", "time": "17:00", "days": [0, 3]}),
    ("đặt lời nhắc nộp bài lúc 10 giờ tối", "nộp bài", at(16, 22), None),
    ("nhắc em gọi cho Mai lúc 4 giờ chiều", "gọi cho Mai", at(16, 16), None),        # "Mai" is a name here
]


@pytest.mark.parametrize("text,task,due,repeat", CASES, ids=[c[0][:48] for c in CASES])
def test_fixture(text, task, due, repeat):
    parsed = parse_reminder(text, NOW)
    assert parsed.error == "", (text, parsed)
    assert parsed.task == task
    assert parsed.due == due, (text, parsed.due)
    assert (parsed.repeat.to_dict() if parsed.repeat else None) == repeat


@pytest.mark.parametrize("text,error", [
    ("what time is it", "not_reminder"),
    ("open safari", "not_reminder"),
    ("remind me to drink water", "no_time"),
    ("nhắc tôi uống nước", "no_time"),
    ("remind me in 20 minutes", "no_task"),
    ("remind me today at 9am to jog", "past"),
    ("nhắc tôi chạy bộ sáng nay", "past"),
    ("remind me at 25:00 to sleep", "bad_time"),
    ("remind me on Feb 30 to party", "bad_time"),
    ("remind me in 0 minutes to blink", "bad_time"),
    ("", "not_reminder"),
])
def test_errors(text, error):
    assert parse_reminder(text, NOW).error == error


def test_bare_when_for_ai_tool():
    assert parse_reminder("tomorrow 7am", NOW, require_trigger=False).due == at(17, 7)
    assert parse_reminder("sáng mai", NOW, require_trigger=False).due == at(17, 8)
    assert parse_reminder("in 5 minutes", NOW, require_trigger=False).due == NOW + timedelta(minutes=5)


def test_midnight_rollover_and_late_night():
    late = datetime(2026, 12, 16, 23, 50, tzinfo=SEOUL)
    assert parse_reminder("remind me in 20 minutes to sleep", late).due == datetime(2026, 12, 17, 0, 10, tzinfo=SEOUL)
    assert parse_reminder("remind me at 8 to wake up", late).due == at(17, 8)
    assert parse_reminder("remind me tomorrow at 12am to post", late).due == at(17, 0)
    assert parse_reminder("nhắc tôi dậy lúc 6 giờ sáng", late).due == at(17, 6)


def test_new_year_absolute_date_rolls_to_next_year():
    assert parse_reminder("remind me on Jan 1 to celebrate", NOW).due == datetime(2027, 1, 1, 9, 0, tzinfo=SEOUL)
    assert parse_reminder("nhắc tôi đi chơi ngày 1/1", NOW).due == datetime(2027, 1, 1, 9, 0, tzinfo=SEOUL)


def test_dst_spring_forward_and_fall_back():
    ny = ZoneInfo("America/New_York")
    # 2026-03-08 02:00 EST -> 03:00 EDT. 2:30 does not exist: it moves forward an hour.
    before = datetime(2026, 3, 7, 22, 0, tzinfo=ny)
    due = parse_reminder("remind me tomorrow at 2:30am to check the clock", before).due
    assert (due.hour, due.minute, due.utcoffset()) == (3, 30, timedelta(hours=-4))
    # A daily 7am repeat keeps 7am wall time across the change (not 8am / 6am).
    rule = Repeat("daily", time="07:00")
    sat = datetime(2026, 3, 7, 8, 0, tzinfo=ny)
    sun = next_occurrence(rule, sat)
    assert (sun.day, sun.hour) == (8, 7) and sun.utcoffset() == timedelta(hours=-4)
    assert sun.timestamp() - sat.timestamp() == 22 * 3600  # one real hour shorter
    # Fall back (2026-11-01): relative times are real elapsed minutes.
    fb = datetime(2026, 11, 1, 1, 30, tzinfo=ny)
    assert parse_reminder("remind me in 60 minutes to x", fb).due.timestamp() - fb.timestamp() == 3600
    nov = next_occurrence(rule, datetime(2026, 10, 31, 8, 0, tzinfo=ny))
    assert (nov.day, nov.hour, nov.utcoffset()) == (1, 7, timedelta(hours=-5))


def test_weekday_repeat_skips_weekend():
    fri_evening = datetime(2026, 12, 18, 9, 0, tzinfo=SEOUL)
    assert next_occurrence(Repeat("weekdays", time="07:00"), fri_evening) == at(21, 7)


def test_friendly_text():
    parsed = parse_reminder("every weekday at 7am remind me to pack my bag", NOW)
    assert confirmation(parsed, NOW, vi=False) == "Done! I'll remind you to pack my bag weekdays at 7:00 AM"
    assert confirmation(parsed, NOW, vi=True) == "Xong! Tôi sẽ nhắc bạn pack my bag thứ Hai–thứ Sáu lúc 7:00"
    rel = parse_reminder("remind me to drink water in 20 minutes", NOW)
    assert confirmation(rel, NOW, vi=False) == "Done! I'll remind you to drink water in 20 minutes (2:20 PM)"
    vi = parse_reminder("nhắc tôi nộp bài lúc 8 giờ tối", NOW)
    assert confirmation(vi, NOW, vi=True) == "Xong! Tôi sẽ nhắc bạn nộp bài lúc 20:00 hôm nay"
    assert repeat_text({"kind": "interval", "minutes": 90}, False) == "every 90 min"
    assert repeat_text({"kind": "weekly", "days": [0, 3], "time": "17:00"}, True) == "mỗi thứ Hai, thứ Năm lúc 17:00"
    assert "mình" not in confirmation(vi, NOW, vi=True)


def test_wall_is_aware():
    assert wall(SEOUL, NOW.date(), 8, 0).tzinfo is SEOUL
