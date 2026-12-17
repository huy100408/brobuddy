"""Proactive morning briefing and alerts (pending approval, low battery).

Runs inside the server process as one asyncio task. Data comes from the
existing read-only tools, always through the SecurityGatekeeper. Delivery:
HUD card + speech, phone (the same WebSocket card; the app turns it into a
local notification) and Discord (bot text channel, else the webhook).
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
import time
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple
from brobuddy_core.branding import data_dir

logger = logging.getLogger("brobuddy.server.briefings")

CONFIG_PATH = (data_dir() / "briefings.json").resolve()
TICK_SECONDS = 60
BATTERY_CHECK_SECONDS = 300
# A briefing missed by more than this (Mac asleep, server off) is skipped for the day.
CATCH_UP_MINUTES = 120
BRIEFING_TOOL = "jarvis_briefing"
ALERT_TOOL = "jarvis_alert"
CARD_TOOL = "jarvis_card"
_TIME_RE = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


@dataclass
class BriefingsConfig:
    enabled: bool = False
    time: str = "08:00"
    alerts_enabled: bool = False
    channels: Dict[str, bool] = field(default_factory=lambda: {"hud": True, "phone": True, "discord": True})
    low_battery_threshold: int = 20
    last_run_date: str = ""
    language: str = ""  # language of the user's last task; the server has no other record of it

    def public(self) -> Dict[str, Any]:
        data = asdict(self)
        data.pop("last_run_date", None)
        data.pop("language", None)
        return data


def load_config(path: Path = CONFIG_PATH) -> BriefingsConfig:
    cfg = BriefingsConfig()
    try:
        if path.exists():
            apply_update(cfg, json.loads(path.read_text("utf-8")), allow_state=True)
    except Exception as e:
        logger.warning(f"briefings.json unreadable, using defaults: {type(e).__name__}")
    return cfg


def save_config(cfg: BriefingsConfig, path: Path = CONFIG_PATH) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(asdict(cfg), indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)


def apply_update(cfg: BriefingsConfig, payload: Any, allow_state: bool = False) -> BriefingsConfig:
    """Validate and apply a partial update; raises ValueError on bad input."""
    if not isinstance(payload, dict):
        raise ValueError("Briefing settings must be an object.")
    for key in ("enabled", "alerts_enabled"):
        if key in payload:
            if not isinstance(payload[key], bool):
                raise ValueError(f"{key} must be true or false.")
            setattr(cfg, key, payload[key])
    if "time" in payload:
        if not isinstance(payload["time"], str) or not _TIME_RE.match(payload["time"].strip()):
            raise ValueError("time must be HH:MM (24-hour).")
        cfg.time = payload["time"].strip()
    if "low_battery_threshold" in payload:
        value = payload["low_battery_threshold"]
        if type(value) is not int or not 5 <= value <= 95:
            raise ValueError("low_battery_threshold must be an integer from 5 to 95.")
        cfg.low_battery_threshold = value
    if "channels" in payload:
        channels = payload["channels"]
        if not isinstance(channels, dict) or any(
            k not in cfg.channels or not isinstance(v, bool) for k, v in channels.items()
        ):
            raise ValueError("channels accepts hud, phone and discord booleans.")
        cfg.channels = {**cfg.channels, **channels}
    if allow_state and isinstance(payload.get("last_run_date"), str):
        cfg.last_run_date = payload["last_run_date"]
    if allow_state and payload.get("language") in ("en", "vi"):
        cfg.language = payload["language"]
    return cfg


# ---- pure helpers (unit tested) ----

def is_due(now: datetime, time_str: str, last_run_date: str, catch_up_minutes: int = CATCH_UP_MINUTES) -> bool:
    """True once per day, from the target time until the catch-up window closes."""
    m = _TIME_RE.match(time_str or "")
    if not m or last_run_date == now.date().isoformat():
        return False
    target = now.replace(hour=int(m[1]), minute=int(m[2]), second=0, microsecond=0)
    late = (now - target).total_seconds()
    return 0 <= late <= catch_up_minutes * 60


def sanitize_reason(reason: str) -> str:
    """Policy reasons can quote the raw command or path; keep only the generic part."""
    text = re.sub(r"'[^']*'|\"[^\"]*\"", "", str(reason or ""))
    text = text.split(":", 1)[0]
    from brobuddy_core.security.secrets import redact_text
    return " ".join(redact_text(text).split())[:120]


def redact_approval(event: Any) -> Dict[str, str]:
    """Only the tool name, severity and a generic reason ever leave the Mac."""
    return {
        "tool": str(getattr(event, "tool_name", "") or "tool")[:60],
        "severity": str(getattr(event, "severity", "") or "DANGEROUS")[:20],
        "reason": sanitize_reason(getattr(event, "reason", "")),
    }


class AlertLimiter:
    """Dedupe identical alert keys within a cooldown and cap total alerts per window."""

    def __init__(self, clock: Callable[[], float] = time.monotonic, cooldown: float = 300,
                 max_per_window: int = 6, window: float = 600) -> None:
        self.clock, self.cooldown, self.max_per_window, self.window = clock, cooldown, max_per_window, window
        self._last: Dict[str, float] = {}
        self._sent: List[float] = []

    def allow(self, key: str) -> bool:
        now = self.clock()
        self._sent = [t for t in self._sent if now - t < self.window]
        last = self._last.get(key)
        if last is not None and now - last < self.cooldown:
            return False
        if len(self._sent) >= self.max_per_window:
            return False
        self._last[key] = now
        self._sent.append(now)
        return True


class LowBatteryMonitor:
    """Alert once below the threshold on battery; again only after recovery or every 30 min."""

    def __init__(self, clock: Callable[[], float] = time.monotonic, realert_seconds: float = 1800) -> None:
        self.clock, self.realert_seconds = clock, realert_seconds
        self._last_alert: Optional[float] = None

    def check(self, percent: Optional[int], charging: bool, threshold: int) -> bool:
        if percent is None:
            return False
        if charging or percent >= threshold:
            self._last_alert = None  # recovered: next drop alerts immediately
            return False
        now = self.clock()
        if self._last_alert is not None and now - self._last_alert < self.realert_seconds:
            return False
        self._last_alert = now
        return True


def parse_battery(result: Any) -> Tuple[Optional[int], bool]:
    if not isinstance(result, dict) or not isinstance(result.get("percent"), int):
        return None, False
    return result["percent"], "on battery power" not in str(result.get("summary", ""))


def due_reminders(reminders: List[Dict[str, Any]], now: datetime) -> Tuple[List[str], int]:
    """(texts of reminders due today or overdue, count of open undated ones)."""
    due, undated = [], 0
    for r in reminders or []:
        if r.get("done"):
            continue
        when = None
        raw = str(r.get("remind_at") or "").strip()
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
            try:
                when = datetime.strptime(raw, fmt)
                break
            except ValueError:
                continue
        if when is None:
            undated += 1
        elif when.date() <= now.date():
            due.append(str(r.get("text") or "")[:100])
    return due, undated


def compose_briefing(data: Dict[str, Any], language: str, address: str, now: datetime) -> str:
    """Short spoken-style summary. Vietnamese callers must pass the validated user name."""
    vi = language == "vi"
    lines = [f"Chào buổi sáng, {address}." if vi else f"Good morning, {address}."]

    cal = data.get("calendar")
    if not isinstance(cal, dict) or not cal.get("ok"):
        lines.append("Không đọc được Lịch." if vi else "Calendar unavailable.")
    else:
        events = cal.get("events") or []
        items = "; ".join(f"{e['start'] + ' ' if e.get('start') else ''}{e.get('title', '')}" for e in events[:6])
        if not events:
            lines.append("Hôm nay không có sự kiện nào." if vi else "No events on your calendar today.")
        else:
            lines.append(f"Hôm nay có {len(events)} sự kiện: {items}." if vi
                         else f"{len(events)} event{'s' if len(events) != 1 else ''} today: {items}.")

    rem = data.get("reminders")
    if not isinstance(rem, dict) or not rem.get("ok"):
        lines.append("Không đọc được nhắc nhở." if vi else "Reminders unavailable.")
    else:
        due, undated = due_reminders(rem.get("reminders") or [], now)
        if due:
            joined = "; ".join(due[:5])
            lines.append(f"{len(due)} nhắc nhở đến hạn: {joined}." if vi else f"{len(due)} reminder{'s' if len(due) != 1 else ''} due: {joined}.")
        if undated:
            lines.append(f"Còn {undated} nhắc nhở chưa có giờ." if vi else f"{undated} open reminder{'s' if undated != 1 else ''} without a date.")
        if not due and not undated:
            lines.append("Không có nhắc nhở nào đến hạn." if vi else "No reminders due.")

    percent, charging = parse_battery(data.get("battery"))
    if percent is not None:
        if vi:
            lines.append(f"Pin {percent}%{', đang cắm sạc' if charging else ''}.")
        else:
            lines.append(f"Battery {percent} percent{', on power' if charging else ''}.")

    system = data.get("system") if isinstance(data.get("system"), dict) else {}
    disk = system.get("disk") if isinstance(system.get("disk"), dict) else {}
    if isinstance(disk.get("free_gb"), (int, float)):
        lines.append(f"Ổ đĩa còn trống {disk['free_gb']:.0f} GB." if vi else f"{disk['free_gb']:.0f} GB disk free.")
    load = system.get("load_1_5_15")
    cpus = system.get("cpu_count") or 0
    if isinstance(load, list) and load and cpus and load[0] > cpus:
        lines.append("CPU đang tải cao." if vi else "CPU load is high.")

    server = data.get("server") if isinstance(data.get("server"), dict) else {}
    pending = int(server.get("pending_approvals") or 0)
    if pending:
        lines.append(f"Có {pending} yêu cầu đang chờ bạn duyệt." if vi else f"{pending} approval{'s' if pending != 1 else ''} waiting for you.")
    return " ".join(lines)


# ---- service ----

class BriefingService:
    def __init__(self, state: Any, path: Path = CONFIG_PATH,
                 clock: Callable[[], float] = time.monotonic,
                 now: Callable[[], datetime] = datetime.now) -> None:
        self.state = state
        self.path = path
        self.now = now
        self.clock = clock
        self.config = load_config(path)
        self.limiter = AlertLimiter(clock=clock)
        # Own budget: a burst of approval alerts must not swallow a battery alert for 30 minutes.
        self.battery_limiter = AlertLimiter(clock=clock)
        self.battery = LowBatteryMonitor(clock=clock)
        self._last_battery_check: Optional[float] = None
        self._task: Optional[asyncio.Task] = None
        self._pending: set = set()
        bus = getattr(state, "event_bus", None)
        if bus is not None:
            bus.subscribe("security_approval_required", self._on_approval)
            bus.subscribe("run_finished", self._on_run_finished)

    async def _on_run_finished(self, _event: Any) -> None:
        """Remember the language the user's last task ran in (the agent sets it per task)."""
        from brobuddy_core.i18n import normalize_language
        speech = getattr(getattr(self.state, "agent", None), "speech", None)
        language = normalize_language(getattr(speech, "language", "") or "en")
        if language != self.config.language:
            self.config.language = language
            try:
                save_config(self.config, self.path)
            except OSError as e:
                logger.info(f"Briefing language not saved: {type(e).__name__}")

    def update(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        draft = BriefingsConfig(**{**asdict(self.config), "channels": dict(self.config.channels)})
        apply_update(draft, payload)
        save_config(draft, self.path)
        self.config = draft
        return draft.public()

    async def start(self) -> None:
        if self._task is None or self._task.done():
            self._task = asyncio.create_task(self._loop(), name="brobuddy-briefings")

    async def stop(self) -> None:
        tasks = [t for t in (self._task, *self._pending) if t]
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        self._task = None
        self._pending.clear()

    async def _loop(self) -> None:
        while True:
            await asyncio.sleep(TICK_SECONDS)
            try:
                await self.tick()
            except asyncio.CancelledError:
                raise
            except Exception as e:
                logger.warning(f"Briefing tick failed: {type(e).__name__}")

    async def tick(self) -> None:
        cfg = self.config
        now = self.now()
        if cfg.enabled and is_due(now, cfg.time, cfg.last_run_date):
            cfg.last_run_date = now.date().isoformat()  # mark first so a failure cannot loop
            save_config(cfg, self.path)
            await self.run_briefing()
        if cfg.alerts_enabled:
            t = self.clock()
            if self._last_battery_check is None or t - self._last_battery_check >= BATTERY_CHECK_SECONDS:
                self._last_battery_check = t
                await self.check_battery()

    async def _call_tool(self, name: str, args: Dict[str, Any]) -> Any:
        """Read-only tools only, and always through the gatekeeper.

        Anything the policy would not auto-approve is skipped: an unattended
        briefing must never open an approval prompt.
        """
        from brobuddy_core.security.policy import ActionSeverity
        if self.state.tools.get_tool(name) is None:
            return None
        if self.state.policy.evaluate(name, args).severity != ActionSeverity.SAFE:
            return None
        approved, _reason, final_args = await self.state.gatekeeper.verify_action(name, args)
        if not approved:
            return None
        try:
            return await asyncio.wait_for(self.state.tools.execute(name, final_args), 30)
        except Exception as e:
            logger.info(f"Briefing source {name} unavailable: {type(e).__name__}")
            return None

    async def gather(self) -> Dict[str, Any]:
        calendar, reminders, battery, system = await asyncio.gather(
            self._call_tool("get_calendar_events", {"day_offset": 0}),
            self._call_tool("list_reminders", {}),
            self._call_tool("get_battery_status", {}),
            self._call_tool("get_system_status", {}),
        )
        try:
            server = self.state.get_system_metrics()
        except Exception:
            server = {}
        return {"calendar": calendar, "reminders": reminders, "battery": battery,
                "system": system, "server": server}

    def _voice(self) -> Tuple[str, str]:
        """(language, how to address the user). Vietnamese needs the user's name; else English."""
        from brobuddy_core.i18n import normalize_language, vietnamese_address
        voice = getattr(getattr(getattr(self.state, "agent", None), "config", None), "voice", None)
        # Clients send the language with each command; config.voice.language is only the CLI default.
        if normalize_language(self.config.language or getattr(voice, "language", "en")) == "vi":
            # Honour the explicitly chosen Vietnamese prefix (Anh/Chị/Bạn); name-only otherwise.
            address = vietnamese_address(
                getattr(voice, "user_name", ""),
                getattr(voice, "vi_address_prefix", None),
                getattr(voice, "honorific", None),
            )
            if address:
                return "vi", address
        return "en", (str(getattr(voice, "honorific", "") or "").strip() or "Sir")

    async def run_briefing(self, deliver: bool = True) -> Dict[str, Any]:
        language, address = self._voice()
        text = compose_briefing(await self.gather(), language, address, self.now())
        title = "Bản tin buổi sáng" if language == "vi" else "Morning briefing"
        delivered = await self.deliver(BRIEFING_TOOL, title, text, language, speak=True) if deliver else []
        return {"title": title, "text": text, "delivered": delivered}

    async def deliver(self, tool: str, title: str, text: str, language: str, speak: bool) -> List[str]:
        channels = self.config.channels
        delivered: List[str] = []
        manager = getattr(self.state, "agent_ws_manager", None)
        if manager is not None and (channels.get("hud") or channels.get("phone")):
            # tool_result shape renders as a card in the web HUD and the app with no
            # client changes; the app's AlertNotificationService notifies only for
            # BRIEFING_TOOL / ALERT_TOOL, so a phone-off card uses a neutral name.
            name = tool if channels.get("phone") else CARD_TOOL
            await manager.broadcast_json({"type": "tool_result", "call_id": f"{name}-{int(time.time())}",
                                          "tool_name": name, "success": True, "output": f"{title}\n{text}"[:4000]})
            delivered += [c for c in ("hud", "phone") if channels.get(c)]
        if speak and channels.get("hud"):
            say = getattr(getattr(self.state, "agent", None), "_say", None)
            if say is not None:
                try:
                    await say(text, language)
                except Exception as e:
                    logger.info(f"Briefing speech skipped: {type(e).__name__}")
        if channels.get("discord") and await self._discord(title, text):
            delivered.append("discord")
        return delivered

    async def _discord(self, title: str, text: str) -> bool:
        bot = getattr(self.state, "discord_bot", None)
        if bot is not None and await bot.send_text(f"**{title}**\n{text}"):
            return True
        hook = getattr(self.state, "discord", None)
        return bool(hook is not None and await hook.send_text(title, text))

    def _spawn(self, coro: Any) -> None:
        task = asyncio.create_task(coro)
        self._pending.add(task)
        task.add_done_callback(self._pending.discard)

    async def _on_approval(self, event: Any) -> None:
        if not self.config.alerts_enabled:
            return
        if not self.limiter.allow(f"approval:{getattr(event, 'request_id', '')}"):
            return
        info = redact_approval(event)
        language, address = self._voice()
        if language == "vi":
            title = "Cần bạn duyệt"
            text = f"{address}, BroBuddy cần bạn duyệt {info['tool']} ({info['severity']}). {info['reason']}".strip()
        else:
            title = "Approval needed"
            text = f"BroBuddy needs your approval for {info['tool']} ({info['severity']}). {info['reason']}".strip()
        # Background: the gatekeeper awaits every handler before showing the prompt,
        # so a slow Discord post must not delay it.
        self._spawn(self.deliver(ALERT_TOOL, title, text, language, speak=False))

    async def check_battery(self) -> bool:
        percent, charging = parse_battery(await self._call_tool("get_battery_status", {}))
        if not self.battery.check(percent, charging, self.config.low_battery_threshold):
            return False
        if not self.battery_limiter.allow("battery"):
            return False
        language, address = self._voice()
        if language == "vi":
            title, text = "Pin yếu", f"{address}, pin Mac còn {percent}% và chưa cắm sạc."
        else:
            title, text = "Low battery", f"Mac battery is at {percent} percent and not charging."
        await self.deliver(ALERT_TOOL, title, text, language, speak=False)
        return True
