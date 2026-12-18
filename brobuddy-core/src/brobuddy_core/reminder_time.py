"""Natural EN/VI reminder phrases -> (task, first fire time, repeat rule). No model, no network.

``parse_reminder("remind me to drink water in 20 minutes", now)`` and
``parse_reminder("nhắc tôi nộp bài lúc 8 giờ tối", now)`` both work, with or without Vietnamese
accents. Matching runs on accent-folded text (instant_commands.fold) and every matched time phrase
is cut out of the *original* text, so the task keeps the user's own words and accents.

Times are wall-clock in the given timezone (``now.tzinfo``, a zoneinfo zone for DST-correct
repeats). A wall time that does not exist (spring-forward gap) moves forward by the gap; an
ambiguous one (fall-back) takes the first occurrence.
"""
from __future__ import annotations

import os
import re
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, tzinfo
from typing import Optional

from brobuddy_core.instant_commands import fold

PERIOD_DEFAULT = {"morning": 8, "noon": 12, "afternoon": 15, "evening": 20, "night": 21}
DEFAULT_HOUR = 9  # a day without a time ("tomorrow", "every day")
MAX_AHEAD_DAYS = 366 * 2
WEEKDAYS = (0, 1, 2, 3, 4)


@dataclass
class Repeat:
    kind: str                      # daily | weekdays | weekly | interval
    days: list[int] = field(default_factory=list)  # weekly: 0=Mon..6=Sun
    time: str = ""                 # HH:MM for daily/weekdays/weekly
    minutes: int = 0               # interval

    def to_dict(self) -> dict:
        if self.kind == "interval":
            return {"kind": "interval", "minutes": self.minutes}
        out = {"kind": self.kind, "time": self.time}
        if self.kind == "weekly":
            out["days"] = sorted(set(self.days))
        return out


@dataclass
class ParsedReminder:
    task: str = ""
    due: Optional[datetime] = None
    repeat: Optional[Repeat] = None
    error: str = ""                # "" | not_reminder | no_task | no_time | past | bad_time
    relative: bool = False
    language: str = "en"           # "vi" when the request was Vietnamese


# ------------------------------------------------------------------ timezone helpers

def local_zone() -> tzinfo:
    """This Mac's zone as a zoneinfo (DST-aware). Falls back to the current fixed offset."""
    try:
        from zoneinfo import ZoneInfo
        name = os.environ.get("TZ", "").lstrip(":")
        if not name:
            link = os.path.realpath("/etc/localtime")
            name = link.split("zoneinfo/", 1)[1] if "zoneinfo/" in link else ""
        if name:
            return ZoneInfo(name)
    except Exception:
        pass
    return datetime.now().astimezone().tzinfo  # type: ignore[return-value]


def wall(tz: tzinfo, day: date, hour: int, minute: int) -> datetime:
    """Aware datetime for a wall-clock time; gap times move forward (2:30 -> 3:30 on DST day)."""
    naive = datetime(day.year, day.month, day.day, hour, minute, tzinfo=tz)
    return datetime.fromtimestamp(naive.timestamp(), tz)


def elapsed(start: datetime, delta: timedelta) -> datetime:
    """``start`` plus real elapsed time (aware ``+`` is wall-clock arithmetic across DST)."""
    return datetime.fromtimestamp(start.timestamp() + delta.total_seconds(), start.tzinfo)


def next_occurrence(rule: Repeat, after: datetime) -> datetime:
    """First fire time strictly after ``after`` (aware) for a repeat rule."""
    if rule.kind == "interval":
        return elapsed(after, timedelta(minutes=max(1, rule.minutes)))
    hour, minute = (int(x) for x in rule.time.split(":"))
    days = {"daily": range(7), "weekdays": WEEKDAYS}.get(rule.kind, rule.days) or range(7)
    tz = after.tzinfo
    for offset in range(0, 8):
        day = after.date() + timedelta(days=offset)
        if day.weekday() in days:
            candidate = wall(tz, day, hour, minute)
            if candidate > after:
                return candidate
    raise ValueError("repeat rule has no days")


# ------------------------------------------------------------------ vocabulary (folded)

_NUM_EN = {"a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
           "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20,
           "thirty": 30, "forty": 40, "forty five": 45, "fifty": 50, "sixty": 60, "ninety": 90,
           "a couple of": 2, "a couple": 2, "a few": 3, "couple of": 2}
_NUM_VI = {"mot": 1, "hai": 2, "ba": 3, "bon": 4, "nam": 5, "muoi": 10, "muoi lam": 15, "hai muoi": 20,
           "ba muoi": 30, "bon muoi lam": 45}
_NUM = r"\d+(?:[.,]\d+)?|" + "|".join(sorted((re.escape(k) for k in {**_NUM_EN, **_NUM_VI}), key=len, reverse=True))

_UNIT = {"s": 1 / 60, "sec": 1 / 60, "secs": 1 / 60, "second": 1 / 60, "seconds": 1 / 60, "giay": 1 / 60,
         "m": 1, "min": 1, "mins": 1, "minute": 1, "minutes": 1, "phut": 1,
         "h": 60, "hr": 60, "hrs": 60, "hour": 60, "hours": 60, "tieng": 60, "gio": 60, "g": 60,
         "d": 1440, "day": 1440, "days": 1440, "ngay": 1440,
         "week": 10080, "weeks": 10080, "tuan": 10080}
_UNIT_RX = r"seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?|giay|phut|tieng|gio|ngay|tuan|[smhd]"

_WD_EN = {"monday": 0, "mon": 0, "tuesday": 1, "tue": 1, "tues": 1, "wednesday": 2, "wed": 2,
          "thursday": 3, "thu": 3, "thurs": 3, "friday": 4, "fri": 4, "saturday": 5, "sat": 5,
          "sunday": 6, "sun": 6}
_WD_EN_RX = r"monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues|tue|wed|thurs|thu|fri|sat|sun"
_WD_VI = {"thu hai": 0, "thu 2": 0, "thu ba": 1, "thu 3": 1, "thu tu": 2, "thu 4": 2, "thu nam": 3, "thu 5": 3,
          "thu sau": 4, "thu 6": 4, "thu bay": 5, "thu 7": 5, "chu nhat": 6, "cn": 6}
_WD_VI_RX = r"thu (?:hai|ba|tu|nam|sau|bay|[2-7])|chu nhat|cn"
_MONTHS = {m: i for i, names in enumerate((
    ("january", "jan"), ("february", "feb"), ("march", "mar"), ("april", "apr"), ("may",), ("june", "jun"),
    ("july", "jul"), ("august", "aug"), ("september", "sep", "sept"), ("october", "oct"),
    ("november", "nov"), ("december", "dec")), 1) for m in names}
_MONTH_RX = "|".join(sorted(_MONTHS, key=len, reverse=True))

_PERIOD_EN = {"morning": "morning", "afternoon": "afternoon", "evening": "evening", "night": "night",
              "tonight": "evening", "noon": "noon"}
_PERIOD_VI = {"sang": "morning", "trua": "noon", "chieu": "afternoon", "toi": "evening", "dem": "night",
              "khuya": "night"}

_TRIGGER = re.compile(
    r"^(?:(?:hey|yo|nay) )?(?:bro ?buddy[,:]? )?(?:(?:please|hay|lam on|lam on hay|lam on) )?"
    r"(?P<t>remind me|set (?:a |an )?reminder|create (?:a )?reminder|add (?:a )?reminder|reminder:?|"
    r"don'?t let me forget|ping me|"
    r"(?:hay |nho |nho nhac )?nhac(?: nho)? (?:toi|em|minh|anh|chi|con|tui|tao|t|bo|me)|"
    r"dat (?:loi |cai )?nhac(?: nho)?|tao (?:loi )?nhac(?: nho)?|them (?:loi )?nhac)\b")
_EVERY_TRIGGER = re.compile(r"\b(?:remind me|nhac (?:toi|em|minh|anh|chi|con|tui|tao|t|bo|me))\b")
_CONNECT_EN = re.compile(r"^(?:\s|,|:)*(?:(?:to|about|that|of|for)\b)?\s*", re.I)
_CONNECT_VI = re.compile(r"^(?:\s|,|:)*(?:(?:la|rang|ve viec|ve|de|phai|nho)\b\s*)*", re.I)
_POLITE_TAIL = re.compile(r"(?:[\s,]+(?:please|thanks|thank you|nhe|nha|nhé|nha|giup toi|giup|giùm|giùm tôi|giúp tôi|"
                          r"giúp|với|voi|ok|okay|nhá|nhó|đi|di))+[\s.!?]*$", re.I)


def _num(word: str) -> float:
    word = word.strip()
    if word in _NUM_EN:
        return float(_NUM_EN[word])
    if word in _NUM_VI:
        return float(_NUM_VI[word])
    return float(word.replace(",", "."))


class _Text:
    """Folded working copy plus the original; matched spans are blanked in the folded copy."""

    def __init__(self, text: str) -> None:
        folded, idx, nfc = fold(text)
        self.nfc, self.idx = nfc, idx
        self.s = folded
        self.cut: list[tuple[int, int]] = []

    def take(self, rx: re.Pattern, skip=None) -> Optional[re.Match]:
        pos = 0
        while (m := rx.search(self.s, pos)) is not None:
            if skip is None or not skip(m):
                self.blank(m.start(), m.end())
                return m
            pos = m.end()
        return None

    def blank(self, a: int, b: int) -> None:
        self.s = self.s[:a] + " " * (b - a) + self.s[b:]
        self.cut.append((a, b))

    def original(self, a: int, b: int) -> str:
        if a >= b or a >= len(self.idx):
            return ""
        return self.nfc[self.idx[a]:self.idx[b - 1] + 1]

    def remainder(self) -> str:
        keep = [True] * len(self.nfc)
        for a, b in self.cut:
            for i in range(a, min(b, len(self.idx))):
                keep[self.idx[i]] = False
        return "".join(c if k else " " for c, k in zip(self.nfc, keep))


def _rx(p: str) -> re.Pattern:
    return re.compile(r"(?<![\w:])(?:" + p + r")(?![\w:])")


# Order matters: repeats, then relative offsets, then dates, then clock times.
_R_INTERVAL = _rx(rf"(?:every|moi|cu) (?:(?P<n>{_NUM}) )?(?P<u>minutes?|mins?|hours?|hrs?|phut|tieng|gio)(?: mot lan)?|hourly|hang gio")
_R_WEEKDAYS = _rx(r"(?:every|on|each) (?:weekday|work ?day|business day)s?|weekdays|on weekdays|"
                  r"(?:cac |moi )?ngay (?:trong tuan|thuong|di hoc|lam viec)|(?:tu )?thu (?:hai|2) (?:den|toi|-) thu (?:sau|6)|"
                  r"monday (?:to|through|thru|-) friday|mon ?- ?fri")
_R_WEEKEND = _rx(r"(?:every|on) weekends?|moi cuoi tuan|cuoi tuan nao cung")
_R_WEEKLY = _rx(rf"(?:every|each|on every|moi|hang|vao moi) (?P<d>(?:{_WD_VI_RX}|{_WD_EN_RX})s?(?:(?:,| and| va| ,)\s*(?:{_WD_VI_RX}|{_WD_EN_RX})s?)*)")
_R_DAILY = _rx(r"every ?day|everyday|daily|each day|moi ngay|hang ngay|hàng ngày|ngay nao cung|"
               r"every (?P<pe>morning|afternoon|evening|night)|moi (?P<pv>sang|trua|chieu|toi|dem)|"
               r"hang (?P<ph>sang|toi)|(?P<pp>sang|toi) nao cung")
_R_WEEK = _rx(r"every week|weekly|moi tuan|hang tuan")

_REL = _rx(rf"(?:in|after|within|sau|trong(?: vong)?) (?P<n>{_NUM}|half an?|nua) ?(?P<u>{_UNIT_RX})"
           rf"(?:(?: and)? (?:(?P<half>a half|ruoi)|(?P<n2>{_NUM}) ?(?P<u2>{_UNIT_RX})))?(?: nua| from now| later)?|"
           rf"(?P<n3>{_NUM}|nua) ?(?P<u3>{_UNIT_RX})(?: (?P<half3>ruoi)|(?: (?P<n4>\d+) ?(?:phut|p)))? nua|"
           rf"(?P<n5>{_NUM}) (?P<u5>{_UNIT_RX}) from now|in (?P<h6>\d+)h ?(?P<m6>\d+)m?")

_DAY_EN = _rx(rf"the day after tomorrow|day after tomorrow|tomorrow|tmr|tmrw|today|tonight|"
              rf"this (?P<this>morning|afternoon|evening)|"
              rf"(?:(?P<nx>next|this|on|coming) )?(?P<wd>{_WD_EN_RX})(?: (?P<wp>morning|afternoon|evening|night))?|"
              rf"(?:on )?(?P<mon>{_MONTH_RX}) (?P<md>\d{{1,2}})(?:st|nd|rd|th)?(?:,? (?P<my>\d{{4}}))?|"
              rf"(?:on )?(?:the )?(?P<dm>\d{{1,2}})(?:st|nd|rd|th)? (?:of )?(?P<mon2>{_MONTH_RX})(?:,? (?P<my2>\d{{4}}))?|"
              rf"(?:on )?(?P<iy>\d{{4}})-(?P<im>\d{{1,2}})-(?P<id>\d{{1,2}})")
_DAY_VI = _rx(rf"(?P<vp>sang|trua|chieu|toi|dem|khuya) (?P<vd>nay|mai|mot|ngay mai|ngay kia)|"
              rf"(?:ngay )?(?:hom nay|bua nay)|ngay mai|(?:ngay )?mai|ngay kia|ngay mot|"
              rf"(?:vao )?(?P<vwd>{_WD_VI_RX})(?: (?P<vnx>tuan sau|tuan toi|toi|nay|sau))?(?: (?P<vwp>sang|trua|chieu|toi|dem))?|"
              rf"(?:vao )?ngay (?P<vdd>\d{{1,2}})(?:/| thang )(?P<vmm>\d{{1,2}})(?:(?:/| nam )(?P<vyy>\d{{4}}))?|"
              rf"(?:vao )?(?P<sd>\d{{1,2}})/(?P<sm>\d{{1,2}})(?:/(?P<sy>\d{{4}}))?")

_CLOCK_VI = _rx(r"(?:(?:vao )?luc |vao |dung )?(?P<h>\d{1,2}) ?(?:gio|g|h)(?: ?(?:(?P<m>\d{1,2})(?: ?phut| ?p)?|(?P<ruoi>ruoi)|kem (?P<kem>\d{1,2})(?: phut)?))?"
                r"(?: (?P<p>sang|trua|chieu|toi|dem|khuya))?|"
                r"(?:luc |vao )?(?P<nd>nua dem|giua trua|giua dem)")
_CLOCK_EN = _rx(r"(?:(?:at|by|around|@) ?)?(?P<h>\d{1,2})(?::(?P<m>\d{2}))? ?(?P<ap>a\.?m\.?|p\.?m\.?)(?: (?:in the |at )?(?P<p>morning|afternoon|evening|night|tonight))?|"
                r"(?:at|by|around|@) ?(?P<h2>\d{1,2})(?::(?P<m2>\d{2}))?(?: ?o'?clock)?(?: (?:in the |at |this |tomorrow )?(?P<p2>morning|afternoon|evening|night|tonight))?|"
                r"(?P<h3>\d{1,2}):(?P<m3>\d{2})(?: (?:in the |at )?(?P<p3>morning|afternoon|evening|night|tonight))?|"
                r"(?:at )?(?P<hp>half|quarter) (?P<hpd>past|to) (?P<hph>\d{1,2})(?: ?(?P<hpap>am|pm))?|"
                r"(?:at |by )?(?P<w>noon|midday|midnight)|"
                r"in the (?P<pi>morning|afternoon|evening)|at night")
_CLOCK_VI_COLON = _rx(r"(?:(?:vao )?luc |vao )?(?P<h>\d{1,2}):(?P<m>\d{2})(?: (?P<p>sang|trua|chieu|toi|dem|khuya))?")


@dataclass
class _Clock:
    hour: int
    minute: int
    period: str = ""     # morning/noon/afternoon/evening/night or am/pm
    explicit: bool = True  # an actual time (not just "this evening")


def _hour_for(h: int, period: str) -> Optional[int]:
    if not 0 <= h <= 24:
        return None
    if h == 24:
        return 0
    if period in ("am", "morning"):
        return 0 if h == 12 else h if h < 12 else (h if period == "morning" and h < 13 else None)
    if period in ("pm", "afternoon", "evening"):
        return h + 12 if h < 12 else h
    if period == "noon":
        return h if h in (11, 12) else h + 12 if 1 <= h <= 3 else h
    if period == "night":
        return 0 if h == 12 else h + 12 if 6 <= h < 12 else h
    return h


def _vi_period(word: Optional[str], text: _Text, m: re.Match, group: str) -> str:
    """'tối' (evening) vs 'tôi'/'tới' when folded: trust accents when the user typed them."""
    if not word:
        return ""
    if word == "toi":
        original = text.original(m.start(group), m.end(group)).lower()
        if original in ("tôi", "tới"):
            return ""
    return _PERIOD_VI[word]


def parse_reminder(text: str, now: datetime, *, require_trigger: bool = True) -> ParsedReminder:
    parsed = _parse(text, now, require_trigger)
    if parsed.task and parsed.language == "en" and fold(parsed.task)[0] != parsed.task.lower():
        parsed.language = "vi"
    return parsed


def _parse(text: str, now: datetime, require_trigger: bool) -> ParsedReminder:
    """Parse one reminder request. ``now`` must be aware. ``require_trigger=False`` parses a bare
    time phrase (the AI tool's ``when`` argument), e.g. "tomorrow 7am" / "sáng mai"."""
    if not isinstance(text, str) or not text.strip() or len(text) > 500:
        return ParsedReminder(error="not_reminder")
    tz = now.tzinfo
    t = _Text(text.strip())
    trig = _TRIGGER.search(t.s)
    if trig is None:
        # "every weekday at 7am remind me to pack my bag": the trigger may come after the time.
        trig = _EVERY_TRIGGER.search(t.s) if require_trigger else None
        if trig is None and require_trigger:
            return ParsedReminder(error="not_reminder")
    trigger_vi = bool(trig and re.search(r"\b(?:nhac|dat|tao|them)\b", trig.group(0)))
    if trig is not None:
        t.blank(trig.start(), trig.end())

    repeat: Optional[Repeat] = None
    period = ""
    clock: Optional[_Clock] = None

    # ---- repeats
    m = t.take(_R_INTERVAL)
    if m:
        if m.group(0) in ("hourly", "hang gio"):
            minutes = 60
        else:
            n = _num(m["n"]) if m["n"] else 1
            minutes = round(n * _UNIT[m["u"]])
        if not 1 <= minutes <= 7 * 1440:
            return ParsedReminder(error="bad_time")
        repeat = Repeat("interval", minutes=minutes)
    if repeat is None and t.take(_R_WEEKDAYS):
        repeat = Repeat("weekdays")
    if repeat is None and t.take(_R_WEEKEND):
        repeat = Repeat("weekly", days=[5, 6])
    if repeat is None:
        m = t.take(_R_WEEKLY)
        if m:
            days = []
            for word in re.findall(rf"{_WD_VI_RX}|{_WD_EN_RX}", m["d"]):
                days.append(_WD_EN[word] if word in _WD_EN else _WD_VI[word])
            repeat = Repeat("weekly", days=sorted(set(days)))
    if repeat is None:
        m = t.take(_R_DAILY)
        if m:
            repeat = Repeat("daily")
            if m["pe"]:
                period = _PERIOD_EN[m["pe"]]
            elif m["pv"] or m["ph"] or m["pp"]:
                # after "mỗi", folded "toi" can only be "tối" (evening)
                period = _PERIOD_VI[m["pv"] or m["ph"] or m["pp"]]
    if repeat is None and t.take(_R_WEEK):
        repeat = Repeat("weekly", days=[now.weekday()])

    # ---- relative offsets
    rel: Optional[timedelta] = None
    if repeat is None or repeat.kind != "interval":
        m = t.take(_REL)
        if m:
            minutes = 0.0
            if m["h6"]:
                minutes = int(m["h6"]) * 60 + int(m["m6"])
            else:
                n = m["n"] or m["n3"] or m["n5"]
                u = m["u"] or m["u3"] or m["u5"]
                value = 0.5 if n.startswith(("half", "nua")) else _num(n)
                minutes = value * _UNIT[u]
                if m["half"] or m["half3"]:
                    minutes += 0.5 * _UNIT[u]
                if m["n2"]:
                    minutes += _num(m["n2"]) * _UNIT[m["u2"]]
                if m["n4"]:
                    minutes += int(m["n4"])
            if not 0 < minutes <= MAX_AHEAD_DAYS * 1440:
                return ParsedReminder(error="bad_time")
            rel = timedelta(minutes=minutes)

    # ---- day
    day: Optional[date] = None
    day_explicit_today = False
    weekday_next = False
    # A capitalised "Mai" is a name ("gọi cho Mai"), not "tomorrow".
    m = t.take(_DAY_VI, lambda m: m.group(0) == "mai" and t.original(m.start(), m.end()) != "mai") if rel is None else None
    vi_day = m is not None
    if m is None and rel is None:
        m = t.take(_DAY_EN)
    if m is not None:
        g = m.group(0)
        today = now.date()
        if vi_day:
            if m["vd"]:
                period = _vi_period(m["vp"], t, m, "vp") or ("evening" if m["vp"] == "toi" else "")
                day = today + timedelta(days={"nay": 0, "mai": 1, "ngay mai": 1, "mot": 2, "ngay kia": 2}[m["vd"]])
                day_explicit_today = m["vd"] == "nay"
            elif m["vwd"]:
                target = _WD_VI[m["vwd"]]
                ahead = (target - today.weekday()) % 7
                if m["vnx"] in ("tuan sau", "tuan toi") or (m["vnx"] in ("toi", "sau") and ahead == 0):
                    ahead = ahead or 7
                day, weekday_next = today + timedelta(days=ahead), ahead == 0
                if m["vwp"]:
                    period = _vi_period(m["vwp"], t, m, "vwp") or period
                if m["vnx"] == "toi":  # "thứ hai tối" (evening) vs "thứ hai tới" (next)
                    if t.original(m.start("vnx"), m.end("vnx")).lower() == "tối":
                        period = "evening"
            elif m["vdd"] or m["sd"]:
                d, mo, y = (m["vdd"], m["vmm"], m["vyy"]) if m["vdd"] else (m["sd"], m["sm"], m["sy"])
                day = _absolute(int(d), int(mo), int(y) if y else None, today)
                if day is None:
                    return ParsedReminder(error="bad_time")
            elif "kia" in g or "mot" in g:
                day = today + timedelta(days=2)
            elif "mai" in g:
                day = today + timedelta(days=1)
            else:
                day, day_explicit_today = today, True
        else:
            if "after tomorrow" in g:
                day = today + timedelta(days=2)
            elif g in ("tomorrow", "tmr", "tmrw"):
                day = today + timedelta(days=1)
            elif g == "today":
                day, day_explicit_today = today, True
            elif g == "tonight":
                day, day_explicit_today, period = today, True, "evening"
            elif m["this"]:
                day, day_explicit_today, period = today, True, m["this"]
            elif m["wd"]:
                target = _WD_EN[m["wd"]]
                ahead = (target - today.weekday()) % 7
                if m["nx"] == "next" and ahead == 0:
                    ahead = 7
                day, weekday_next = today + timedelta(days=ahead), ahead == 0
                if m["wp"]:
                    period = _PERIOD_EN[m["wp"]]
            else:
                if m["mon"]:
                    d, mo, y = m["md"], _MONTHS[m["mon"]], m["my"]
                elif m["mon2"]:
                    d, mo, y = m["dm"], _MONTHS[m["mon2"]], m["my2"]
                else:
                    d, mo, y = m["id"], m["im"], m["iy"]
                day = _absolute(int(d), int(mo), int(y) if y else None, today)
                if day is None:
                    return ParsedReminder(error="bad_time")
        # "tomorrow morning", "tomorrow at 7" are handled by the clock pass below.
        mm = re.compile(r"(?<!\w)(?:morning|afternoon|evening|night)(?!\w)").search(t.s) if not vi_day else None
        if mm and not period and rel is None:
            prev = t.s[:mm.start()].rstrip()
            if prev.endswith(("in the", "this", "")) and not re.search(r"\d\s*$", prev):
                period = _PERIOD_EN[mm.group(0)]
                t.blank(mm.start(), mm.end())

    # ---- clock time
    if rel is None and (repeat is None or repeat.kind != "interval"):
        m = t.take(_CLOCK_VI)
        if m:
            if m["nd"]:
                clock = _Clock(12, 0, "noon") if m["nd"] == "giua trua" else _Clock(0, 0, "am")
            else:
                h = int(m["h"])
                minute = int(m["m"]) if m["m"] else 30 if m["ruoi"] else 0
                if m["kem"]:
                    h, minute = h - 1, 60 - int(m["kem"])
                p = _vi_period(m["p"], t, m, "p") if m["p"] else ""
                clock = _Clock(h, minute, p or period)
        if clock is None:
            m = t.take(_CLOCK_VI_COLON) if vi_day or trigger_vi else None
            if m:
                p = _vi_period(m["p"], t, m, "p") if m["p"] else ""
                clock = _Clock(int(m["h"]), int(m["m"]), p or period)
        if clock is None:
            m = t.take(_CLOCK_EN)
            if m:
                g = m.group(0)
                if m["h"]:
                    ap = "am" if m["ap"].startswith("a") else "pm"
                    clock = _Clock(int(m["h"]), int(m["m"] or 0), ap)
                elif m["h2"]:
                    clock = _Clock(int(m["h2"]), int(m["m2"] or 0), _PERIOD_EN.get(m["p2"] or "", "") or period)
                elif m["h3"]:
                    clock = _Clock(int(m["h3"]), int(m["m3"]), _PERIOD_EN.get(m["p3"] or "", "") or period)
                elif m["hp"]:
                    h = int(m["hph"])
                    delta = 30 if m["hp"] == "half" else 15
                    if m["hpd"] == "to":
                        h, minute = h - 1, 60 - delta
                    else:
                        minute = delta
                    clock = _Clock(h, minute, m["hpap"] or period)
                elif m["w"]:
                    clock = _Clock(12, 0, "pm") if m["w"] in ("noon", "midday") else _Clock(0, 0, "am")
                    if m["w"] == "midnight" and day is None:
                        day = now.date() + timedelta(days=1)
                elif m["pi"]:
                    period = m["pi"]
                elif g == "at night":
                    period = "night"

    # ---- task
    task = _task(t.remainder(), vi=trigger_vi)
    if require_trigger and not task:
        return ParsedReminder(error="no_task")
    result = _resolve(task, now, rel, repeat, clock, period, day, day_explicit_today, weekday_next)
    result.language = "vi" if trigger_vi else "en"
    return result


def _resolve(task: str, now: datetime, rel: Optional[timedelta], repeat: Optional[Repeat], clock: Optional["_Clock"],
             period: str, day: Optional[date], day_explicit_today: bool, weekday_next: bool) -> ParsedReminder:
    tz = now.tzinfo

    # ---- resolve
    if rel is not None:
        return ParsedReminder(task=task, due=elapsed(now, rel), repeat=repeat if repeat and repeat.kind == "interval" else None,
                              relative=True)
    if repeat is not None and repeat.kind == "interval":
        return ParsedReminder(task=task, due=next_occurrence(repeat, now), repeat=repeat)

    hour_minute: Optional[tuple[int, int]] = None
    ambiguous = False
    if clock is not None:
        if not 0 <= clock.minute <= 59:
            return ParsedReminder(task=task, error="bad_time")
        h = _hour_for(clock.hour, clock.period)
        if h is None or not 0 <= h <= 23:
            return ParsedReminder(task=task, error="bad_time")
        hour_minute = (h, clock.minute)
        ambiguous = not clock.period and 1 <= clock.hour <= 11
    elif period:
        hour_minute = (PERIOD_DEFAULT[period], 0)

    if repeat is not None:
        hm = hour_minute or (DEFAULT_HOUR, 0)
        if ambiguous and hm[0] < 7:  # "every day at 3" means the afternoon
            hm = (hm[0] + 12, hm[1])
        repeat.time = f"{hm[0]:02d}:{hm[1]:02d}"
        if repeat.kind == "weekly" and not repeat.days:
            repeat.days = [now.weekday()]
        return ParsedReminder(task=task, due=next_occurrence(repeat, now), repeat=repeat)

    if day is None and hour_minute is None:
        return ParsedReminder(task=task, error="no_time")
    if hour_minute is None:
        hour_minute = (DEFAULT_HOUR, 0)
    target_day = day or now.date()
    candidates = [hour_minute]
    if ambiguous:
        candidates = [hour_minute, (hour_minute[0] + 12, hour_minute[1])]
    if day is None or day_explicit_today or weekday_next:
        for hm in candidates:
            due = wall(tz, target_day, *hm)
            if due > now:
                return ParsedReminder(task=task, due=due)
        if day_explicit_today:
            return ParsedReminder(task=task, error="past")
        # no day said and the time has passed today: the next one
        bump = 7 if weekday_next else 1
        return ParsedReminder(task=task, due=wall(tz, target_day + timedelta(days=bump), *candidates[0]))
    due = wall(tz, target_day, *candidates[0])
    if due <= now:
        return ParsedReminder(task=task, error="past")
    return ParsedReminder(task=task, due=due)


def _absolute(d: int, mo: int, y: Optional[int], today: date) -> Optional[date]:
    try:
        candidate = date(y or today.year, mo, d)
    except ValueError:
        return None
    if y is None and candidate < today:
        try:
            candidate = date(today.year + 1, mo, d)
        except ValueError:
            return None
    if (candidate - today).days > MAX_AHEAD_DAYS or candidate < today:
        return None
    return candidate


def _task(rest: str, *, vi: bool) -> str:
    text = " ".join(rest.split())
    text = re.sub(r"^[\s,;:.\-–—]+", "", text)
    for _ in range(3):
        before = text
        text = _CONNECT_VI.sub("", text) if vi else _CONNECT_EN.sub("", text)
        text = _CONNECT_EN.sub("", text) if not vi else text
        text = _POLITE_TAIL.sub("", text)
        # dangling time words left behind by a removed phrase ("at", "on", "lúc", "vào")
        text = re.sub(r"(?:^|\s)(?:at|on|in|by|for|lúc|luc|vào|vao|nhé|nha)\s*$", "", text, flags=re.I)
        text = re.sub(r"^(?:at|on|in|lúc|luc|vào|vao)\s+", "", text, flags=re.I)
        text = text.strip(" ,;:.!?-–—")
        if text == before:
            break
    return text[:200]


# ------------------------------------------------------------------ friendly text

_VI_WD = ("thứ Hai", "thứ Ba", "thứ Tư", "thứ Năm", "thứ Sáu", "thứ Bảy", "Chủ nhật")
_EN_WD = ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")


def clock_text(when: datetime, vi: bool) -> str:
    if vi:
        return f"{when.hour}:{when.minute:02d}"
    h = when.hour % 12 or 12
    return f"{h}:{when.minute:02d} {'AM' if when.hour < 12 else 'PM'}"


def when_text(when: datetime, now: datetime, vi: bool) -> str:
    """'at 8:00 PM', 'tomorrow at 7:00 AM', 'Fri, Dec 25 at 9:00 AM' / VI equivalents."""
    days = (when.date() - now.date()).days
    clock = clock_text(when, vi)
    if vi:
        if days == 0:
            return f"lúc {clock} hôm nay"
        if days == 1:
            return f"lúc {clock} ngày mai"
        if 1 < days < 7:
            return f"lúc {clock} {_VI_WD[when.weekday()]}"
        return f"lúc {clock} ngày {when.day}/{when.month}"
    if days == 0:
        return f"at {clock}"
    if days == 1:
        return f"tomorrow at {clock}"
    if 1 < days < 7:
        return f"{_EN_WD[when.weekday()]} at {clock}"
    return f"{when:%b} {when.day} at {clock}"


def repeat_text(rule: Optional[dict], vi: bool) -> str:
    if not rule:
        return ""
    kind = rule.get("kind")
    if kind == "interval":
        n = int(rule.get("minutes") or 0)
        if n % 60 == 0:
            return f"mỗi {n // 60} tiếng" if vi else ("every hour" if n == 60 else f"every {n // 60} hours")
        return f"mỗi {n} phút" if vi else f"every {n} min"
    hm = rule.get("time", "")
    try:
        h, mi = (int(x) for x in hm.split(":"))
        clock = clock_text(datetime(2000, 1, 1, h, mi), vi)
    except ValueError:
        clock = hm
    if kind == "daily":
        return f"hằng ngày lúc {clock}" if vi else f"every day at {clock}"
    if kind == "weekdays":
        return f"thứ Hai–thứ Sáu lúc {clock}" if vi else f"weekdays at {clock}"
    days = rule.get("days") or []
    if sorted(days) == [5, 6]:
        return f"cuối tuần lúc {clock}" if vi else f"weekends at {clock}"
    names = ", ".join((_VI_WD if vi else _EN_WD)[d] for d in sorted(days) if 0 <= d <= 6)
    return f"mỗi {names} lúc {clock}" if vi else f"every {names} at {clock}"


def confirmation(parsed: ParsedReminder, now: datetime, vi: bool) -> str:
    """The sentence BroBuddy says after setting it (without the trailing address)."""
    assert parsed.due is not None
    if parsed.repeat is not None:
        rule = repeat_text(parsed.repeat.to_dict(), vi)
        return (f"Xong! Tôi sẽ nhắc bạn {parsed.task} {rule}" if vi
                else f"Done! I'll remind you to {parsed.task} {rule}")
    if parsed.relative:
        minutes = round((parsed.due - now).total_seconds() / 60)
        span = _span(minutes, vi)
        return (f"Xong! {span} nữa tôi sẽ nhắc bạn {parsed.task} ({clock_text(parsed.due, True)})" if vi
                else f"Done! I'll remind you to {parsed.task} in {span} ({clock_text(parsed.due, False)})")
    return (f"Xong! Tôi sẽ nhắc bạn {parsed.task} {when_text(parsed.due, now, True)}" if vi
            else f"Done! I'll remind you to {parsed.task} {when_text(parsed.due, now, False)}")


def _span(minutes: int, vi: bool) -> str:
    if minutes < 60:
        return f"{max(1, minutes)} phút" if vi else f"{max(1, minutes)} minute{'s' if minutes != 1 else ''}"
    h, m = divmod(minutes, 60)
    if vi:
        return f"{h} tiếng" + (f" {m} phút" if m else "")
    return f"{h} hour{'s' if h != 1 else ''}" + (f" {m} min" if m else "")
