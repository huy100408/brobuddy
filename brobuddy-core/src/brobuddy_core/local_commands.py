"""Conservative, provider-free laptop command grammar and verified result summaries.

This is not an offline language model: only fully matched commands run locally.
Unknown/ambiguous compound requests are left intact for the provider, never half-run.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Any

from brobuddy_core.instant_commands import parse_instant


@dataclass
class LocalAction:
    tool: str
    args: dict[str, Any] = field(default_factory=dict)
    intent: str = "Checking your Mac"
    # Instant commands (instant_commands.py): quiet, repeatable with "again", dynamic arguments.
    silent: bool = False      # a finished result is shown, not spoken
    repeat: bool = False      # "again" / "a little more" may repeat it
    dynamic: str = ""         # "pointer": x/y are filled in from the pointer right before it runs
    done: str = ""            # result sentence, English
    done_vi: str = ""         # result sentence, Vietnamese


APPS = {
    "safari": "Safari", "chrome": "Google Chrome", "google chrome": "Google Chrome",
    "finder": "Finder", "terminal": "Terminal", "notes": "Notes", "music": "Music",
    "calculator": "Calculator", "calendar": "Calendar", "mail": "Mail",
    "messages": "Messages", "settings": "System Settings", "system settings": "System Settings",
    "vscode": "Visual Studio Code", "vs code": "Visual Studio Code", "visual studio code": "Visual Studio Code",
    "xcode": "Xcode", "photos": "Photos", "reminders": "Reminders", "preview": "Preview",
    "textedit": "TextEdit", "activity monitor": "Activity Monitor", "spotify": "Spotify",
    "discord": "Discord", "obsidian": "Obsidian", "app store": "App Store",
}
FOLDERS = {"downloads": "~/Downloads", "documents": "~/Documents", "desktop": "~/Desktop", "home": "~"}


# Additional exact phrases for the opt-in router. Reuse the original grammar's
# actions, validation and app allow-list rather than parsing arbitrary targets.
_ALIASES = {
    "what date is it": "check date", "what's today's date": "check date",
    "what is today's date": "check date", "hôm nay là ngày bao nhiêu": "check date",
    "hôm nay là ngày mấy": "check date", "hôm nay ngày bao nhiêu": "check date",
    "hôm nay thứ mấy": "check date", "bây giờ mấy giờ": "check time",
    "pin còn bao nhiêu": "check battery", "kiểm tra pin": "check battery",
    "pin còn bao nhiêu phần trăm": "check battery", "mức pin": "check battery",
    "what's my battery level": "check battery", "what is my battery level": "check battery",
    "tắt tiếng": "mute", "tắt âm thanh": "mute", "tắt nhạc": "mute", "bật tiếng": "unmute",
    "tăng âm lượng": "volume up", "giảm âm lượng": "volume down",
    "turn volume up": "volume up", "turn volume down": "volume down",
    "increase volume": "volume up", "decrease volume": "volume down",
    "tăng độ sáng": "brightness up", "giảm độ sáng": "brightness down",
    "tăng độ sáng màn hình": "brightness up", "giảm độ sáng màn hình": "brightness down",
    "maximize window": "snap window full", "center window": "snap window center",
    "phóng to cửa sổ": "snap window full", "đưa cửa sổ ra giữa": "snap window center",
}


def _one(text: str, extended: bool) -> LocalAction | None:
    lower = text.casefold().strip().rstrip("?!.")
    if extended:
        lower = _ALIASES.get(lower, lower)
        lower = re.sub(r"^(?:chuyển sang|chuyển tới) ", "switch to ", lower)
        if lower.partition(" ")[2] in APPS:
            lower = re.sub(r"^(?:thoát|tắt) ", "quit ", lower)
        lower = re.sub(r"^(?:(?:chỉnh|đặt) )?âm lượng (?:thành |ở mức |lên |xuống )?([0-9]{1,3})(?: ?(?:%|phần trăm))?$", r"volume \1", lower)
        snap = re.fullmatch(r"snap (?:the )?window (?:to (?:the )?)?(left|right|full|center)|(?:ghim|chia) cửa sổ (?:sang |về |ở )?(trái|phải|giữa|toàn màn hình)", lower)
        if snap:
            pos = snap[1] or {"trái": "left", "phải": "right", "giữa": "center", "toàn màn hình": "full"}[snap[2]]
            return LocalAction("snap_window", {"position": pos}, "Arranging the active window")
        if lower in ("sleep display", "sleep the display", "sleep screen", "turn off display",
                     "turn off the display", "ngủ màn hình", "tắt màn hình", "cho màn hình ngủ"):
            return LocalAction("sleep_display", intent="Putting the display to sleep")
        dnd = re.fullmatch(r"(enable|disable|turn on|turn off|bật|tắt) (?:do not disturb|dnd|(?:chế độ )?không làm phiền)|(?:do not disturb|dnd) (on|off)", lower)
        if dnd:
            enabled = (dnd[1] or dnd[2]) in ("enable", "turn on", "bật", "on")
            return LocalAction("set_do_not_disturb", {"enabled": enabled}, "Changing Do Not Disturb")
    if re.fullmatch(r"(?:check (?:the )?(?:time|date)(?: now)?|what(?:'s| is) (?:the )?(?:current )?(?:time|date)(?: now)?|what time is it(?: now)?|tell me (?:the )?(?:time|date)|mấy giờ(?: rồi)?|bây giờ là mấy giờ|hôm nay ngày mấy)", lower):
        return LocalAction("get_date_time", intent="Checking the time")
    if lower in ("check battery", "check the battery", "battery status", "battery level", "how much battery is left", "check my battery"):
        return LocalAction("get_battery_status", intent="Checking the battery")
    if lower in ("system status", "check system status", "check my laptop", "check my mac", "check disk space", "disk space", "how much disk space is left"):
        return LocalAction("get_system_status", intent="Checking your Mac's system status")
    if lower in ("list apps", "list applications", "list running apps", "what apps are running"):
        return LocalAction("list_applications", intent="Checking running applications")
    if lower in ("what app is active", "what is the active app", "check active app"):
        return LocalAction("get_frontmost_application", intent="Checking the active application")
    if lower in ("omniroute launch", "launch omniroute", "launch claude code", "open claude code", "open the claude code terminal"):
        return LocalAction("launch_omniroute", intent="Launching Claude Code through OmniRoute")
    if lower in ("list windows", "list my windows", "what windows are open"):
        return LocalAction("list_windows", intent="Listing open windows")
    if lower in ("show my screen", "show the screen", "show screen", "take a screenshot", "take screenshot"):
        return LocalAction("show_camera", intent="Showing the Mac screen in the HUD")
    if lower in ("list reminders", "show reminders", "show my reminders"):
        return LocalAction("list_reminders", intent="Checking your reminders")
    match = re.fullmatch(r"(open|launch|start|switch to|activate|quit|close|mở|đóng) (.+)", lower)
    if match and match[2] in APPS:
        verb, name = match[1], APPS[match[2]]
        tool = "quit_application" if verb in ("quit", "close", "đóng") else "activate_application" if verb in ("switch to", "activate") else "open_application"
        if tool == "open_application" and name in ("Spotify", "Music"):
            return LocalAction("play_music", {"app": name}, f"Playing music on {name}")
        return LocalAction(tool, {"name": name}, f"{'Quitting' if tool == 'quit_application' else 'Opening'} {name}")
    match = re.fullmatch(r"(turn on|play)(?: the)? (.+?)(?: (?:on|through|via|in) (spotify|music|apple music))?$", lower)
    if match:
        head, obj, app_word = match[1], match[2].strip(), (match[3] or "").strip()
        if obj in ("music", "some music", "spotify", "apple music"):
            app = "Music" if app_word in ("music", "apple music") or obj == "apple music" else "Spotify"
            return LocalAction("play_music", {"app": app}, f"Playing music on {app}")
        if app_word:
            app = "Music" if app_word in ("music", "apple music") else "Spotify"
            return LocalAction("play_music", {"app": app, "track": obj}, f"Playing {obj} on {app}")
    match = re.fullmatch(r"(?:list|show) (?:the |my )?(?:files in )?(downloads|documents|desktop|home)(?: folder)?", lower)
    if match:
        return LocalAction("list_directory", {"path": FOLDERS[match[1]]}, f"Listing files in {match[1]}")
    match = re.fullmatch(r"(?:set |change )?(?:the )?volume (?:to )?(\d{1,3})(?:\s*(?:%|percent))?", lower)
    if match and 0 <= int(match[1]) <= 100:
        return LocalAction("control_volume", {"action": "set", "level": int(match[1])}, f"Setting volume to {int(match[1])} percent")
    volume = {"mute": "mute", "mute volume": "mute", "mute sound": "mute", "unmute": "unmute", "unmute volume": "unmute", "unmute sound": "unmute", "volume up": "up", "turn up the volume": "up", "volume down": "down", "turn down the volume": "down", "check volume": "get", "what is the volume": "get"}
    if lower in volume:
        return LocalAction("control_volume", {"action": volume[lower]}, "Checking volume" if volume[lower] == "get" else "Adjusting volume")
    brightness = {"brightness up": "up", "increase brightness": "up", "turn up the brightness": "up", "brightness down": "down", "decrease brightness": "down", "turn down the brightness": "down"}
    if lower in brightness:
        return LocalAction("adjust_brightness", {"direction": brightness[lower]}, "Adjusting display brightness")
    # Typed content is literal data and is never split into follow-on commands.
    match = re.fullmatch(r"(?:type|type text) [\"“](.+)[\"”]", text.strip(), re.DOTALL | re.IGNORECASE)
    if match:
        return LocalAction("type_text", {"text": match[1]}, "Typing your text in the active window")
    match = re.fullmatch(r"press (enter|return|escape|tab|space|up|down|left|right)", lower)
    if match:
        return LocalAction("press_key", {"key": match[1]}, f"Pressing {match[1]}")
    match = re.fullmatch(r"scroll (up|down)", lower)
    if match:
        return LocalAction("mouse_scroll", {"clicks": 5 if match[1] == "up" else -5}, f"Scrolling {match[1]}")
    return None


# A leading "hey BroBuddy," is an address, not part of the command.
_WAKE_PREFIX = r"^(?:(?:hey|yo)\s+)?bro[\s-]?buddy[,: ]*"
_WAKE_PREFIX_VI = r"^(?:(?:hey|yo|này|nay)\s+)?bro[\s-]?buddy[,: ]*"

_IDENTITY = re.compile(
    r"^(?:who are you|what are you|who(?:'s| is) (?:your creator|brobuddy|bro buddy)|"
    r"who (?:built|made|created) you|tell me about yourself|introduce yourself|"
    r"bạn là ai|ban la ai|mày là ai|may la ai|"
    r"ai (?:tạo|tao|làm|lam)(?: ra)? (?:bạn|ban)|giới thiệu bản thân|gioi thieu ban than)$"
)

_IDENTITY_EN = (
    "I'm BroBuddy, your local-first desktop buddy. I can see your screen and lend a hand "
    "on your computer, and I always ask before anything risky. Brian Nguyen built me."
)
_IDENTITY_VI = (
    "Tôi là BroBuddy, người bạn đồng hành trên máy tính. Tôi nhìn được màn hình, giúp thao tác "
    "trên máy và luôn hỏi trước khi làm việc gì rủi ro. Brian Nguyen đã tạo ra tôi."
)


def identity_reply(command: str, language: str) -> str | None:
    """Spoken answer for 'who are you', or None so the model handles other phrasings."""
    text = re.sub(_WAKE_PREFIX_VI, "", command.strip(), flags=re.I)
    text = text.strip().rstrip("?!. ").casefold()
    if not _IDENTITY.fullmatch(text):
        return None
    return _IDENTITY_VI if language == "vi" else _IDENTITY_EN


def reminder_action(text: str, now=None) -> LocalAction | None:
    """'remind me to drink water in 20 minutes' / 'nhắc tôi nộp bài lúc 8 giờ tối' -> create_reminder.
    Anything without a clear task and time (or already past) goes to the model instead."""
    from datetime import datetime
    from brobuddy_core.reminder_time import confirmation, local_zone, parse_reminder
    now = now or datetime.now(local_zone())
    parsed = parse_reminder(text, now)
    if parsed.error or parsed.due is None:
        return None
    args = {"text": parsed.task, "when": parsed.due.isoformat(), "language": parsed.language}
    if parsed.repeat is not None:
        args["repeat"] = parsed.repeat.to_dict()
    return LocalAction("create_reminder", args, "Setting a reminder",
                       done=confirmation(parsed, now, vi=False), done_vi=confirmation(parsed, now, vi=True))


def plan_local(command: str, *, extended: bool = True) -> list[LocalAction] | None:
    text = re.sub(_WAKE_PREFIX, "", command.strip().replace("’", "'"), flags=re.I)
    text = re.sub(r"^please\s+", "", text, flags=re.I)
    text = re.sub(r"(?:,?\s+(?:please|sir))[.!?]*$", "", text, flags=re.I)
    # Preserve quoted typing exactly, including punctuation and the word 'then'.
    instant = parse_instant(text)
    if instant:
        return instant
    # Reminders before the "and/then" splitter: "remind me to eat and sleep at 9" is one reminder.
    reminder = reminder_action(text)
    if reminder:
        return [reminder]
    single = _one(text, extended)
    if single:
        return [single]
    from brobuddy_core.instant_more import parse_more
    more = parse_more(text)
    if more:
        return more
    if any(c in text for c in ('"', '“', '”')):
        return None
    parts = re.split(r"[, ]*\s+(?:and then|then|and)\s+|\s*;\s*", text, flags=re.I)
    if not 1 < len(parts) <= 6:
        return None
    from brobuddy_core.instant_more import parse_more
    planned = [parse_instant(part) or ([one] if (one := _one(part, extended)) else None) or parse_more(part)
               for part in parts]
    if not all(planned):
        return None
    actions = [a for group in planned for a in group]
    return actions if len(actions) <= 6 else None


_VI_WEEKDAYS = ("thứ hai", "thứ ba", "thứ tư", "thứ năm", "thứ sáu", "thứ bảy", "chủ nhật")
_VI_BATTERY = {"charging": "đang sạc", "fully charged": "đã sạc đầy", "on battery power": "đang dùng pin",
               "connected to power": "đang cắm sạc"}


def _summarize_vi(action: LocalAction, result: Any, name: str) -> str:
    """Vietnamese local replies; the speech layer reads the numbers out as words."""
    tool = action.tool
    if action.done_vi:
        return f"{action.done_vi}, {name}." if name else f"{action.done_vi}."
    if tool == "get_date_time":
        from datetime import datetime
        now = datetime.fromisoformat(result.get("iso") or result["local"].replace(" ", "T"))
        return f"Bây giờ là {now:%H:%M}, {_VI_WEEKDAYS[now.weekday()]}, ngày {now.day}/{now.month}/{now.year}, {name}."
    if tool == "get_battery_status":
        if "percent" not in result:
            return f"Máy Mac này không có pin trong, {name}."
        state = next((vi for en, vi in _VI_BATTERY.items() if en in result.get("summary", "")), "")
        return f"Pin còn {result['percent']} phần trăm{', ' + state if state else ''}, {name}."
    if tool == "get_system_status":
        disk = result.get("disk", {})
        return (f"Kiểm tra hệ thống xong: {result.get('os', 'macOS')}, {result.get('cpu_count', 'không rõ')} nhân CPU, "
                f"còn trống {disk.get('free_gb', 'không rõ')} gigabyte, {name}.")
    if tool == "control_volume":
        return f"Âm lượng {result['volume']} phần trăm, {'đang tắt tiếng' if result['muted'] else 'đang bật tiếng'}, {name}."
    if tool == "adjust_brightness":
        return f"Đã gửi phím chỉnh độ sáng, {name}. Không kiểm tra được mức sáng trên máy Mac này."
    if tool == "snap_window":
        return f"Đã sắp xếp cửa sổ, {name}."
    if tool == "sleep_display":
        return f"Đã gửi lệnh tắt màn hình, {name}."
    if tool == "set_do_not_disturb":
        return f"Đã chạy phím tắt Không làm phiền, {name}."
    if tool == "play_music":
        return f"Đang mở nhạc trên {action.args.get('app', 'Spotify')}, {name}."
    if tool in ("open_application", "activate_application", "quit_application"):
        return f"{'Đã đóng' if tool == 'quit_application' else 'Đã mở'} {action.args['name']}, {name}."
    if tool == "list_applications":
        names = ", ".join(item["name"] for item in result[:12])
        more = "; các ứng dụng khác hiển thị trên HUD" if len(result) > 12 else ""
        return f"Ứng dụng đang chạy: {names or 'không có'}{more}, {name}."
    if tool == "get_frontmost_application":
        return f"Ứng dụng đang mở phía trước là {result['name']}, {name}."
    if tool == "list_directory":
        names = ", ".join(item["name"] for item in result[:5])
        return f"Có {len(result)} mục{': ' + names if names else ''}, {name}."
    if tool == "list_reminders":
        return f"Đã kiểm tra lời nhắc, {name}. Danh sách hiển thị trên HUD."
    if tool == "show_camera":
        return f"Màn hình xem trước đã sẵn sàng trên HUD, {name}."
    if tool == "launch_omniroute":
        return f"Claude Code đang mở trong Terminal qua OmniRoute, {name}."
    if tool == "list_windows":
        return f"Có {result.get('count', 0)} cửa sổ đang hiển thị, {name}."
    done = {"type_text": "Đã nhập chữ", "press_key": "Đã nhấn phím", "mouse_scroll": "Đã cuộn"}.get(tool, "Đã xong")
    return f"{done}, {name}."


def summarize(action: LocalAction, result: Any, honorific: str = "Sir", language: str = "en") -> str:
    if language == "vi":
        return _summarize_vi(action, result, (honorific or "").strip())
    honorific = (honorific or "").strip() or "Sir"
    tool = action.tool
    if action.done:
        return f"{action.done}, {honorific}."
    if tool == "get_date_time":
        return f"The Mac's local time is {result['local']}, {honorific}."
    if tool == "get_battery_status":
        return f"Battery status: {result['summary']}, {honorific}."
    if tool == "get_system_status":
        disk = result.get("disk", {})
        return f"System check finished: {result.get('os', 'macOS')}, {result.get('cpu_count', 'unknown')} CPU cores, {disk.get('free_gb', 'unknown')} gigabytes of disk space free, {honorific}."
    if tool == "control_volume":
        return f"Volume is {result['volume']} percent, {'muted' if result['muted'] else 'unmuted'}, {honorific}."
    if tool == "adjust_brightness":
        return f"The brightness key was sent, {honorific}. The display level cannot be verified on this Mac."
    if tool == "snap_window":
        return f"Arranged the window, {honorific}."
    if tool == "sleep_display":
        return f"Display sleep requested, {honorific}."
    if tool == "set_do_not_disturb":
        return f"Ran the Do Not Disturb shortcut, {honorific}."
    if tool in ("open_application", "activate_application", "quit_application", "play_music"):
        if tool == "play_music":
            return f"Playing music on {action.args.get('app', 'Spotify')}, {honorific}."
        return f"{'Quit' if tool == 'quit_application' else 'Opened'} {action.args['name']}, {honorific}."
    if tool == "list_applications":
        names = ", ".join(item['name'] for item in result[:12])
        return f"Running applications: {names or 'none found'}{'; more are shown in the HUD' if len(result) > 12 else ''}, {honorific}."
    if tool == "get_frontmost_application":
        return f"The active application is {result['name']}, {honorific}."
    if tool == "list_directory":
        names = ", ".join(item['name'] for item in result[:5])
        return f"Found {len(result)} entries{': ' + names if names else ''}, {honorific}."
    if tool == "list_reminders":
        return f"Reminder check finished, {honorific}. Your reminders are in the HUD."
    if tool == "show_camera":
        return f"The screen preview is ready in the HUD, {honorific}."
    if tool == "launch_omniroute":
        return f"Claude Code is launching in Terminal through OmniRoute, {honorific}."
    if tool == "list_windows":
        return f"Window check finished: {result.get('count', 0)} visible windows, {honorific}."
    return f"{ {'type_text': 'Text entry', 'press_key': 'Key press', 'mouse_scroll': 'Scroll'}.get(tool, 'Action')} finished, {honorific}."
