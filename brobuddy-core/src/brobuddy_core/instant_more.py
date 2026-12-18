"""More instant (no-AI) commands: apps, time, volume, brightness, timers, close window, new note, web search.

Same contract as instant_commands.py: whole-utterance match on accent-folded text, EN + VI, anything
else returns None and goes to the model. Every action is an ordinary tool call, so it still passes the
gatekeeper and the current mode (``close this`` is cmd+w, which asks like ``close tab``).
"""
from __future__ import annotations

import re
import urllib.parse
from datetime import datetime, timedelta
from typing import Optional

from brobuddy_core.instant_commands import _FRAME, _key, fold

# Folded spoken name -> macOS app name. local_commands.APPS (safari, chrome, notes, ...) is merged in.
MORE_APPS = {
    "slack": "Slack", "zoom": "zoom.us", "microsoft word": "Microsoft Word", "word": "Microsoft Word",
    "excel": "Microsoft Excel", "microsoft excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint",
    "pages": "Pages", "numbers": "Numbers", "keynote": "Keynote", "firefox": "Firefox", "arc": "Arc",
    "brave": "Brave Browser", "edge": "Microsoft Edge", "microsoft edge": "Microsoft Edge", "maps": "Maps",
    "facetime": "FaceTime", "contacts": "Contacts", "clock": "Clock", "weather": "Weather", "books": "Books",
    "podcasts": "Podcasts", "freeform": "Freeform", "shortcuts": "Shortcuts", "telegram": "Telegram",
    "whatsapp": "WhatsApp", "zalo": "Zalo", "messenger": "Messenger", "figma": "Figma", "notion": "Notion",
    "teams": "Microsoft Teams", "microsoft teams": "Microsoft Teams",
    # Vietnamese names
    "ghi chu": "Notes", "may tinh": "Calculator", "lich": "Calendar", "cai dat": "System Settings",
    "anh": "Photos", "ban do": "Maps", "danh ba": "Contacts", "nhac nho": "Reminders", "tin nhan": "Messages",
}

_APP_OPEN = re.compile(r"(?:open|launch|start|mo|khoi dong)(?: (?:the|ung dung|app))? (?P<app>.+?)(?: app)?")
_APP_QUIT = re.compile(r"(?:quit|close|exit|thoat|dong|tat)(?: (?:the|ung dung|app))? (?P<app>.+?)(?: app)?")
_TIME = re.compile(
    r"what(?:'s| is) the time|time please|what time is it|what day is it(?: today)?|what(?:'s| is) (?:the )?date(?: today)?"
    r"|what(?:'s| is) today(?:'s date)?|what(?:'s| is) the day today|today'?s date"
    r"|may gio roi|bay gio la may gio(?: roi)?|bay gio may gio(?: roi)?|hom nay (?:la )?(?:ngay|thu) (?:may|bao nhieu)"
    r"|hom nay ngay bao nhieu|hom nay la ngay gi")
_BATTERY = re.compile(r"what(?:'s| is) my battery(?: level| at)?|how much battery(?: do i have)?(?: left)?"
                      r"|pin con bao nhieu(?: phan tram)?|kiem tra pin|muc pin|con bao nhieu pin")
_VOLUME = {
    "up": r"louder|make it louder|turn it louder|to len|to hon|van to(?: len)?|tang (?:am luong|tieng)(?: len)?|cho to len",
    "down": r"quieter|softer|make it quieter|nho lai|nho hon|nho xuong|van nho(?: lai)?|giam (?:am luong|tieng)(?: xuong)?|cho nho lai",
    "mute": r"tat tieng|tat am(?: thanh)?|im lang",
    "unmute": r"bat tieng|mo tieng|bat am thanh",
}
_VOLUME_SET = re.compile(r"(?:(?:chinh|dat) )?am luong (?:thanh |o muc |len |xuong )?(?P<n>\d{1,3})(?: ?(?:%|phan tram))?")
_BRIGHT = {
    "up": r"brighter|make (?:it|the screen) brighter|screen brighter|sang (?:len|hon)|tang do sang(?: man hinh)?|lam sang man hinh",
    "down": r"dimmer|dim the screen|make (?:it|the screen) dimmer|toi (?:lai|hon|di)|giam do sang(?: man hinh)?|lam toi man hinh",
}
_UNITS = {"second": 1, "sec": 1, "giay": 1, "minute": 60, "min": 60, "phut": 60, "hour": 3600, "hr": 3600,
          "tieng": 3600, "gio": 3600}
_TIMER = re.compile(
    r"(?:set |start )?(?:a )?timer (?:for )?(?P<n>\d{1,3}) ?(?P<u>seconds?|secs?|minutes?|mins?|hours?|hrs?)"
    r"|(?P<n2>\d{1,3}) ?(?P<u2>seconds?|secs?|minutes?|mins?|hours?|hrs?) timer"
    r"|(?:dat |bat )?(?:hen gio|bam gio|dem nguoc) (?P<n3>\d{1,3}) ?(?P<u3>giay|phut|tieng|gio)")
# "close the window" / "thu nho cua so" stay with the model (instant_commands' must-not-match list).
_CLOSE_THIS = re.compile(r"close this|close it|dong cai nay|dong cai do")
_MINIMIZE = re.compile(r"minimi[sz]e(?: this| this window)?|an cua so(?: nay)?")
_NEW_NOTE = re.compile(r"(?:make |create |start )?(?:a )?new note|tao (?:mot )?ghi chu(?: moi)?|ghi chu moi")
_SEARCH = re.compile(
    r"(?:search (?:google|the web|online|the internet) for|google search(?: for)?|search for (?=.+ on google$)|look up (?=.+ on google$)"
    r"|tim (?:kiem )?tren (?:google|mang|web|internet)|tra google|tim google) (?P<q>.+?)(?: on google)?")


def _local(tool: str, args: dict, intent: str, **kw):
    from brobuddy_core.local_commands import LocalAction
    return LocalAction(tool, args, intent, **kw)


def _apps() -> dict:
    from brobuddy_core.local_commands import APPS
    return {**APPS, **MORE_APPS}


def parse_more(text: str, *, now: Optional[datetime] = None) -> Optional[list]:
    """Actions for a whole-utterance command, or None (hand it to the model)."""
    if not text or len(text) > 200:
        return None
    folded, idx, nfc = fold(text.replace("\u2019", "'"))
    frame = _FRAME.match(folded.strip())
    if frame is None or not frame["core"]:
        return None
    core = frame["core"]
    offset = len(folded) - len(folded.lstrip()) + frame.start("core")
    full = lambda rx: rx.fullmatch(core)  # noqa: E731

    if full(_TIME):
        return [_local("get_date_time", {}, "Checking the time")]
    if full(_BATTERY):
        return [_local("get_battery_status", {}, "Checking the battery")]
    for action, rx in _VOLUME.items():
        if re.fullmatch(rx, core):
            return [_local("control_volume", {"action": action}, "Adjusting volume")]
    m = full(_VOLUME_SET)
    if m and 0 <= int(m["n"]) <= 100:
        return [_local("control_volume", {"action": "set", "level": int(m["n"])}, f"Setting volume to {int(m['n'])} percent")]
    for direction, rx in _BRIGHT.items():
        if re.fullmatch(rx, core):
            return [_local("adjust_brightness", {"direction": direction}, "Adjusting display brightness")]
    m = full(_TIMER)
    if m:
        n = int(m["n"] or m["n2"] or m["n3"])
        unit = (m["u"] or m["u2"] or m["u3"]).rstrip("s") if not m["u3"] else m["u3"]
        seconds = n * next(v for k, v in _UNITS.items() if unit.startswith(k))
        if not 1 <= seconds <= 24 * 3600:
            return None
        from brobuddy_core.reminder_time import local_zone
        due = (now or datetime.now(local_zone())) + timedelta(seconds=seconds)
        lang = "vi" if m["n3"] else "en"
        word = {1: ("second", "giây"), 60: ("minute", "phút"), 3600: ("hour", "tiếng")}[seconds // n]
        return [_local("create_reminder", {"text": "Hết giờ" if lang == "vi" else "Timer done", "when": due.isoformat(),
                                           "language": lang}, "Setting a timer",
                       done=f"Timer set for {n} {word[0]}{'s' if n != 1 else ''}", done_vi=f"Đã hẹn giờ {n} {word[1]}")]
    if full(_CLOSE_THIS):
        return [_key("w", ("command",), "Closing this window", "Closed it", "Đã đóng")]
    if full(_MINIMIZE):
        return [_key("m", ("command",), "Minimizing the window", "Minimized the window", "Đã thu nhỏ cửa sổ")]
    if full(_NEW_NOTE):
        # Notes is opened first; cmd+n then goes to the now-frontmost app (the gatekeeper checks which one).
        return [_local("open_application", {"name": "Notes"}, "Opening Notes", silent=True,
                       done="Opened Notes", done_vi="Đã mở Ghi chú"),
                _key("n", ("command",), "Starting a new note", "Started a new note", "Đã tạo ghi chú mới")]
    m = full(_SEARCH)
    if m:
        start, end = m.span("q")
        query = nfc[idx[offset + start]: idx[offset + end - 1] + 1].strip() if end > start else ""
        if not query or len(query) > 150 or any(ord(c) < 32 for c in query):
            return None
        url = "https://www.google.com/search?q=" + urllib.parse.quote_plus(query)
        return [_local("open_url", {"url": url}, "Searching Google", silent=True,
                       done=f"Opened a Google search for \u201c{query[:60]}\u201d",
                       done_vi=f"Đã mở tìm kiếm Google cho \u201c{query[:60]}\u201d")]
    apps = _apps()
    for rx, tool in ((_APP_OPEN, "open_application"), (_APP_QUIT, "quit_application")):
        m = full(rx)
        if m and m["app"] in apps:
            name = apps[m["app"]]
            verb = "Quitting" if tool == "quit_application" else "Opening"
            return [_local(tool, {"name": name}, f"{verb} {name}")]
    return None
