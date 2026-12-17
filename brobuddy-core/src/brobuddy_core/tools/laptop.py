"""Fixed local laptop controls; never accept generated scripts or shell commands."""
from __future__ import annotations

import asyncio
import re
import sys
from typing import Any
from brobuddy_core.tools.applications import _run_applescript


async def control_volume(action: str = "get", level: int = 50) -> dict[str, Any]:
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.control_volume(action, level)
    scripts = {
        "get": "", "mute": "set volume output muted true\n", "unmute": "set volume output muted false\n",
        "up": "set v to (output volume of (get volume settings)) + 10\nif v > 100 then set v to 100\nset volume output volume v\n",
        "down": "set v to (output volume of (get volume settings)) - 10\nif v < 0 then set v to 0\nset volume output volume v\n",
    }
    if action == "set":
        if type(level) is not int or not 0 <= level <= 100:
            raise ValueError("Volume must be an integer from 0 to 100.")
        script = f"set volume output volume {level}\n"
    elif action in scripts:
        script = scripts[action]
    else:
        raise ValueError("Unsupported volume action.")
    raw = await _run_applescript(script + 'set s to get volume settings\nreturn ((output volume of s) as text) & "," & ((output muted of s) as text)')
    value, muted = raw.split(",")
    return {"ok": True, "volume": int(value), "muted": muted.strip() == "true"}


async def get_battery_status() -> dict[str, Any]:
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.get_battery_status()
    proc = await asyncio.create_subprocess_exec("/usr/bin/pmset", "-g", "batt", stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        out, err = await asyncio.wait_for(proc.communicate(), 5)
    except (asyncio.TimeoutError, asyncio.CancelledError):
        if proc.returncode is None:
            proc.kill()
        await proc.communicate()
        raise
    if proc.returncode:
        raise RuntimeError("The Mac battery status could not be read.")
    text = out.decode(errors="replace")
    percent = re.search(r"(\d+)%", text)
    if not percent:
        return {"ok": True, "summary": "No internal battery was reported by macOS"}
    state = "charging" if "; charging;" in text else "fully charged" if "; charged;" in text else "on battery power" if "Battery Power" in text else "connected to power"
    return {"ok": True, "percent": int(percent[1]), "summary": f"{percent[1]} percent, {state}"}


async def adjust_brightness(direction: str) -> dict[str, Any]:
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.adjust_brightness(direction)
    if direction not in ("up", "down"):
        raise ValueError("Brightness direction must be up or down.")
    from brobuddy_core.tools.input import check_accessibility_permissions
    if not check_accessibility_permissions():
        raise PermissionError("Enable Accessibility permission for BroBuddy before controlling brightness.")
    # Standard macOS brightness keys. External monitors may ignore them.
    await _run_applescript(f'tell application "System Events" to key code {144 if direction == "up" else 145}')
    return {"ok": True, "status": "key_sent", "direction": direction, "verified": False}


async def _fixed_command(*argv: str) -> None:
    proc = await asyncio.create_subprocess_exec(*argv, stdin=asyncio.subprocess.DEVNULL,
                                                stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL)
    try:
        await asyncio.wait_for(proc.wait(), 10)
    except (asyncio.TimeoutError, asyncio.CancelledError):
        if proc.returncode is None:
            proc.kill()
        await proc.wait()
        raise
    if proc.returncode:
        raise RuntimeError("macOS could not complete this action.")


async def sleep_display() -> dict:
    await _fixed_command("/usr/bin/pmset", "displaysleepnow")
    return {"ok": True, "status": "requested"}


async def set_do_not_disturb(enabled: bool) -> dict:
    if type(enabled) is not bool:
        raise ValueError("Expected a boolean.")
    shortcut = "BroBuddy DND On" if enabled else "BroBuddy DND Off"
    try:
        await _fixed_command("/usr/bin/shortcuts", "run", shortcut)
    except (OSError, RuntimeError):
        raise RuntimeError(f"Could not run '{shortcut}'. Create it in Shortcuts with the Set Focus action.") from None
    return {"ok": True, "status": "shortcut_ran"}


def _visible_frame() -> tuple[int, int, int, int]:
    from AppKit import NSScreen
    # AX coordinates start at the top left of the primary screen, Cocoa at bottom left.
    frame = NSScreen.mainScreen().visibleFrame()
    top = NSScreen.screens()[0].frame().size.height - frame.origin.y - frame.size.height
    return int(frame.origin.x), int(top), int(frame.size.width), int(frame.size.height)


async def snap_window(position: str) -> dict:
    if position not in ("left", "right", "full", "center"):
        raise ValueError("Unsupported window position.")
    x, y, w, h = _visible_frame()
    if position == "center":
        x, y, w, h = x + w // 8, y + h // 8, w * 3 // 4, h * 3 // 4
    elif position != "full":
        w //= 2
        if position == "right":
            x += w
    await _run_applescript(f'''tell application "System Events"
        tell (first application process whose frontmost is true)
            set win to front window
            set size of win to {{{w}, {h}}}
            set position of win to {{{x}, {y}}}
        end tell
    end tell''')
    return {"ok": True, "status": "updated", "position": position}


ROUTER_CONTROLS = frozenset({"snap_window", "sleep_display", "set_do_not_disturb"})


def register_laptop_tools(registry) -> None:
    registry.register("sleep_display", "Request display sleep only on macOS.",
                      {"type": "object", "properties": {}})(sleep_display)
    registry.register("set_do_not_disturb", "Run the user's BroBuddy DND On or Off macOS Shortcut with approval.", {
        "type": "object", "properties": {"enabled": {"type": "boolean"}}, "required": ["enabled"]})(set_do_not_disturb)
    registry.register("snap_window", "Arrange the active macOS window.", {
        "type": "object", "properties": {"position": {"type": "string", "enum": ["left", "right", "full", "center"]}},
        "required": ["position"]})(snap_window)
    registry.register("control_volume", "Read or adjust Mac output volume; returns measured volume and mute status.", {
        "type": "object", "properties": {"action": {"type": "string", "enum": ["get", "set", "mute", "unmute", "up", "down"]}, "level": {"type": "integer", "minimum": 0, "maximum": 100}}})(control_volume)
    registry.register("get_battery_status", "Read local battery and charging information.", {"type": "object", "properties": {}})(get_battery_status)
    registry.register("adjust_brightness", "Send one brightness key; display level cannot be verified, external monitors may not respond.", {"type": "object", "properties": {"direction": {"type": "string", "enum": ["up", "down"]}}, "required": ["direction"]})(adjust_brightness)
