"""
macOS mouse and keyboard automation via PyObjC Quartz CGEvents with fallbacks.
"""

from __future__ import annotations

import asyncio
import subprocess
import sys
import time
from typing import List, Optional

try:
    import Quartz  # type: ignore
except ImportError:
    Quartz = None  # type: ignore

try:
    import pyautogui  # type: ignore
    pyautogui.FAILSAFE = True
except ImportError:
    pyautogui = None  # type: ignore


def check_accessibility_permissions() -> bool:
    """Verify if process has macOS TCC Accessibility permissions (True when not applicable)."""
    from brobuddy_core.macos_permissions import accessibility_trusted

    return accessibility_trusted() is not False


def _accessibility_denied() -> Optional[dict]:
    """Without Accessibility, posted CGEvents are dropped silently; fail loudly instead."""
    if sys.platform != "darwin" or check_accessibility_permissions():
        return None
    from brobuddy_core.macos_permissions import ACCESSIBILITY_PANE, accessibility_error

    return {"ok": False, "status": "error", "error": accessibility_error(), "settings_url": ACCESSIBILITY_PANE}


# Key code mapping for macOS virtual key codes
MACOS_KEY_CODES = {
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
    "escape": 53, "esc": 53, "command": 55, "cmd": 55, "shift": 56, "capslock": 57,
    "option": 58, "alt": 58, "control": 59, "ctrl": 59, "left": 123, "right": 124,
    "down": 125, "up": 126, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96,
    "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
}


async def mouse_move(x: int, y: int) -> dict:
    """Move mouse pointer to specified screen coordinates."""
    if (denied := _accessibility_denied()) is not None:
        return denied
    if Quartz is not None:
        point = Quartz.CGPoint(x, y)
        event = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, point, Quartz.kCGMouseButtonLeft)
        if event is not None:
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)
            return {"status": "success", "x": x, "y": y}

    if pyautogui is not None:
        pyautogui.moveTo(x, y)
        return {"status": "success", "x": x, "y": y}

    # AppleScript fallback
    script = f'tell application "System Events" to set the position of mouse to {{{x}, {y}}}'
    await _run_osascript(script)
    return {"status": "success", "x": x, "y": y}


async def mouse_click(
    x: int,
    y: int,
    button: str = "left",
    double: bool = False,
    target_description: Optional[str] = None,
    _click_gate: Optional[int] = None,
) -> dict:
    """Click at screen coordinates (left, right, or double-click).

    ``_click_gate`` is set only by the gatekeeper (the worst control class the approval covered): the
    control under the point is looked up again and the click refused when it is worse than approved.
    """
    if (denied := _accessibility_denied()) is not None:
        return denied
    if _click_gate is not None and sys.platform == "darwin":
        from brobuddy_core.security import sensitive
        from brobuddy_core.tools import pointer

        hit = await pointer._hit_test(x, y, 1.5)
        if hit:
            level, _kind, _word = sensitive.classify_click(
                hit["labels"], [target_description or ""], role=hit.get("role"), sensitive=hit["sensitive"])
            if level > int(_click_gate):
                return {"ok": False, "status": "error", "error": pointer._refused(
                    hit["labels"][0] if hit["labels"] else "", level)["error"]}
    btn = button.lower()
    point = Quartz.CGPoint(x, y) if Quartz is not None else None

    if Quartz is not None and point is not None:
        if btn == "right":
            down_type = Quartz.kCGEventRightMouseDown
            up_type = Quartz.kCGEventRightMouseUp
            mouse_btn = Quartz.kCGMouseButtonRight
        else:
            down_type = Quartz.kCGEventLeftMouseDown
            up_type = Quartz.kCGEventLeftMouseUp
            mouse_btn = Quartz.kCGMouseButtonLeft

        # First move to target point
        move_ev = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, point, mouse_btn)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, move_ev)
        await asyncio.sleep(0.02)

        clicks = 2 if double else 1
        for click_num in range(1, clicks + 1):
            down_ev = Quartz.CGEventCreateMouseEvent(None, down_type, point, mouse_btn)
            Quartz.CGEventSetIntegerValueField(down_ev, Quartz.kCGMouseEventClickState, click_num)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, down_ev)
            await asyncio.sleep(0.02)

            up_ev = Quartz.CGEventCreateMouseEvent(None, up_type, point, mouse_btn)
            Quartz.CGEventSetIntegerValueField(up_ev, Quartz.kCGMouseEventClickState, click_num)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, up_ev)
            if click_num < clicks:
                await asyncio.sleep(0.05)

        return {"status": "success", "x": x, "y": y, "button": btn, "double": double}

    if pyautogui is not None:
        if double:
            pyautogui.doubleClick(x, y, button=btn)
        else:
            pyautogui.click(x, y, button=btn)
        return {"status": "success", "x": x, "y": y, "button": btn, "double": double}

    # AppleScript fallback using cliclick (coordinates forced to int: no injection)
    script = f'do shell script "cliclick c:{int(x)},{int(y)}"'
    await _run_osascript(script)
    return {"status": "success", "x": x, "y": y}


async def mouse_drag(
    start_x: int,
    start_y: int,
    end_x: int,
    end_y: int,
    duration: float = 0.2,
) -> dict:
    """Click and drag from start coordinates to end coordinates."""
    if (denied := _accessibility_denied()) is not None:
        return denied
    if Quartz is not None:
        start_pt = Quartz.CGPoint(start_x, start_y)
        end_pt = Quartz.CGPoint(end_x, end_y)

        # Mouse down
        down_ev = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseDown, start_pt, Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, down_ev)
        await asyncio.sleep(0.05)

        # Drag steps
        steps = max(5, int(duration * 60))
        for i in range(1, steps + 1):
            curr_x = start_x + (end_x - start_x) * (i / steps)
            curr_y = start_y + (end_y - start_y) * (i / steps)
            curr_pt = Quartz.CGPoint(curr_x, curr_y)
            drag_ev = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseDragged, curr_pt, Quartz.kCGMouseButtonLeft)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, drag_ev)
            await asyncio.sleep(duration / steps)

        # Mouse up
        up_ev = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseUp, end_pt, Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, up_ev)
        return {"status": "success", "from": (start_x, start_y), "to": (end_x, end_y)}

    if pyautogui is not None:
        pyautogui.moveTo(start_x, start_y)
        pyautogui.dragTo(end_x, end_y, duration=duration, button="left")
        return {"status": "success", "from": (start_x, start_y), "to": (end_x, end_y)}

    return {"status": "error", "message": "No suitable mouse driver available"}


async def mouse_scroll(clicks: int, direction: str = "vertical") -> dict:
    """Scroll the mouse wheel (positive = scroll up, negative = scroll down)."""
    if (denied := _accessibility_denied()) is not None:
        return denied
    if Quartz is not None:
        wheel1 = clicks if direction == "vertical" else 0
        wheel2 = clicks if direction == "horizontal" else 0
        event = Quartz.CGEventCreateScrollWheelEvent2(None, Quartz.kCGScrollEventUnitLine, 2, wheel1, wheel2, 0)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)
        return {"status": "success", "clicks": clicks, "direction": direction}

    if pyautogui is not None:
        (pyautogui.hscroll if direction == "horizontal" else pyautogui.scroll)(clicks)
        return {"status": "success", "clicks": clicks}

    return {"status": "error", "message": "Scrolling driver unavailable"}


async def _keystroke_guard(executes: bool, frontmost_at_approval: Optional[str]) -> Optional[dict]:
    """Re-check keyboard focus right before sending keys (focus can move while an approval waits).

    BroBuddy's own app/HUD: always refused, so the agent can never approve its own prompts.
    A terminal/IDE that was not the app the gatekeeper evaluated: refused.
    Return/newline into a terminal/IDE without a gatekeeper evaluation: refused.
    """
    from brobuddy_core.security.frontmost import frontmost_bundle_id, is_own_app, is_terminal_like

    bundle = await asyncio.to_thread(frontmost_bundle_id)
    if is_own_app(bundle):
        # Clicking BroBuddy's approval card or chat can take focus: hand it back to the app behind.
        from brobuddy_core import self_aside
        bundle = await self_aside.focus_behind() or bundle
    if is_own_app(bundle):
        return {"ok": False, "status": "error", "error": "BroBuddy could not hand keyboard focus to the app behind it, so no keys were sent (it never types into itself). Ask the user to click the app they mean, then try again."}
    if is_terminal_like(bundle):
        if frontmost_at_approval is None and executes:
            return {"ok": False, "status": "error",
                    "error": f"'{bundle}' is a terminal/IDE; Return there runs commands and was not approved."}
        if frontmost_at_approval is not None and (bundle or "") != frontmost_at_approval:
            return {"ok": False, "status": "error",
                    "error": f"Keyboard focus moved to '{bundle}' after approval; keystrokes refused."}
    return None


async def type_text(text: str, interval: float = 0.01, _frontmost_at_approval: Optional[str] = None) -> dict:
    """Agent tool: type text into the focused app after the focus guard."""
    if sys.platform != "win32":
        refused = await _keystroke_guard("\n" in text or "\r" in text, _frontmost_at_approval)
        if refused is not None:
            return refused
    return await _type_text_raw(text, interval)


async def press_key(key: str, modifiers: Optional[List[str]] = None, _frontmost_at_approval: Optional[str] = None) -> dict:
    """Agent tool: press a key or shortcut after the focus guard."""
    if sys.platform != "win32":
        refused = await _keystroke_guard(str(key).lower() in ("return", "enter"), _frontmost_at_approval)
        if refused is not None:
            return refused
    return await _press_key_raw(key, modifiers)


async def _type_text_raw(text: str, interval: float = 0.01) -> dict:
    """Type a string of text onto the active window/input (no focus guard: direct user input)."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.type_text(text, interval)
    if (denied := _accessibility_denied()) is not None:
        return denied
    if Quartz is not None:
        for char in text:
            event = Quartz.CGEventCreateKeyboardEvent(None, 0, True)
            Quartz.CGEventKeyboardSetUnicodeString(event, len(char), char)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)

            up_event = Quartz.CGEventCreateKeyboardEvent(None, 0, False)
            Quartz.CGEventKeyboardSetUnicodeString(up_event, len(char), char)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, up_event)
            if interval > 0:
                await asyncio.sleep(interval)
        return {"status": "success", "length": len(text)}

    if pyautogui is not None:
        pyautogui.write(text, interval=interval)
        return {"status": "success", "length": len(text)}

    # AppleScript keystroke fallback
    escaped = text.replace("\\", "\\\\").replace('"', '\\"')
    script = f'tell application "System Events" to keystroke "{escaped}"'
    await _run_osascript(script)
    return {"status": "success", "length": len(text)}


async def _press_key_raw(key: str, modifiers: Optional[List[str]] = None) -> dict:
    """Press a special key or shortcut combination (e.g. Cmd+C, Enter). No focus guard: direct user input."""
    mods = [m.lower() for m in (modifiers or [])]
    key_lower = key.lower()
    if sys.platform == "win32":  # Windows shortcuts use Ctrl where the Mac uses Command
        mods = [{"command": "ctrl", "cmd": "ctrl", "control": "ctrl", "option": "alt"}.get(m, m) for m in mods]
    if (denied := _accessibility_denied()) is not None:
        return denied

    if Quartz is not None and key_lower in MACOS_KEY_CODES:
        key_code = MACOS_KEY_CODES[key_lower]
        flags = 0
        if "command" in mods or "cmd" in mods:
            flags |= Quartz.kCGEventFlagMaskCommand
        if "shift" in mods:
            flags |= Quartz.kCGEventFlagMaskShift
        if "option" in mods or "alt" in mods:
            flags |= Quartz.kCGEventFlagMaskAlternate
        if "control" in mods or "ctrl" in mods:
            flags |= Quartz.kCGEventFlagMaskControl

        down = Quartz.CGEventCreateKeyboardEvent(None, key_code, True)
        if flags:
            Quartz.CGEventSetFlags(down, flags)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, down)
        await asyncio.sleep(0.02)

        up = Quartz.CGEventCreateKeyboardEvent(None, key_code, False)
        if flags:
            Quartz.CGEventSetFlags(up, flags)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, up)
        return {"status": "success", "key": key, "modifiers": mods}

    if pyautogui is not None:
        if mods:
            pyautogui.hotkey(*mods, key_lower)
        else:
            pyautogui.press(key_lower)
        return {"status": "success", "key": key, "modifiers": mods}

    # AppleScript fallback
    mod_str = ""
    if mods:
        mapped_mods = []
        for m in mods:
            if m in ("command", "cmd"):
                mapped_mods.append("command down")
            elif m == "shift":
                mapped_mods.append("shift down")
            elif m in ("option", "alt"):
                mapped_mods.append("option down")
            elif m in ("control", "ctrl"):
                mapped_mods.append("control down")
        if mapped_mods:
            mod_str = f" using {{{', '.join(mapped_mods)}}}"

    if key_lower in MACOS_KEY_CODES:
        script = f'tell application "System Events" to key code {MACOS_KEY_CODES[key_lower]}{mod_str}'
    else:
        escaped_key = key.replace("\\", "\\\\").replace('"', '\\"')
        script = f'tell application "System Events" to keystroke "{escaped_key}"{mod_str}'
    await _run_osascript(script)
    return {"status": "success", "key": key, "modifiers": mods}


class InputController:
    """Object-oriented controller wrapping Quartz and AppleScript mouse/keyboard input.

    Used for the human's own remote input from the companion app, so it bypasses the agent's
    focus guard (the user may legitimately type into BroBuddy itself).
    """

    async def move(self, x: int, y: int) -> dict:
        return await mouse_move(x, y)

    async def click(self, x: int, y: int, button: str = "left", double_click: bool = False) -> dict:
        return await mouse_click(x, y, button=button, double=double_click)

    async def drag(self, from_x: int, from_y: int, to_x: int, to_y: int, button: str = "left", duration: float = 0.3) -> dict:
        return await mouse_drag(from_x, from_y, to_x, to_y, duration=duration)

    async def scroll(self, dx: int = 0, dy: int = 0) -> dict:
        res_v = await mouse_scroll(clicks=dy, direction="vertical") if dy != 0 else {}
        res_h = await mouse_scroll(clicks=dx, direction="horizontal") if dx != 0 else {}
        return {"status": "success", "dx": dx, "dy": dy, "vertical": res_v, "horizontal": res_h}

    async def type_text(self, text: str, interval: float = 0.01) -> dict:
        return await _type_text_raw(text, interval=interval)

    async def key_press(self, key: str) -> dict:
        return await _press_key_raw(key)

    async def hotkey(self, keys: List[str]) -> dict:
        if not keys:
            return {"status": "success"}
        main_key = keys[-1]
        modifiers = keys[:-1]
        return await _press_key_raw(main_key, modifiers=modifiers)


async def _run_osascript(script: str) -> str:
    proc = await asyncio.create_subprocess_exec(
        "/usr/bin/osascript",
        "-e",
        script,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    stdout, stderr = await proc.communicate()
    if proc.returncode != 0:
        raise RuntimeError(f"osascript failed: {stderr.decode('utf-8', errors='replace').strip()}")
    return stdout.decode("utf-8", errors="replace").strip()
