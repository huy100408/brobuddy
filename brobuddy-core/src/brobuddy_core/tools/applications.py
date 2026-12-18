"""
macOS Application and Window management tools via AppleScript.
"""

from __future__ import annotations

import asyncio
import subprocess
import sys
from typing import Any, Dict, List, Optional


async def _run_applescript(script: str, timeout: float = 10.0, argv: tuple = ()) -> str:
    """Run an AppleScript snippet with strict timeout to prevent hung system dialogs.

    ``argv`` reaches an ``on run argv`` handler as data, never as script text.
    """
    proc = await asyncio.create_subprocess_exec(
        "/usr/bin/osascript",
        "-e",
        script,
        *[str(a) for a in argv],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    try:
        stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=timeout)
    except (asyncio.TimeoutError, asyncio.CancelledError):
        if proc.returncode is None:
            proc.kill()
        await proc.communicate()
        raise

    if proc.returncode != 0:
        err_msg = stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"AppleScript error: {err_msg}")
    return stdout.decode("utf-8", errors="replace").strip()


async def list_applications() -> List[Dict[str, Any]]:
    """List all currently active and visible GUI applications on macOS."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.list_applications()
    script = """
    tell application "System Events"
        set appList to {}
        set procList to (every application process whose visible is true)
        repeat with p in procList
            set end of appList to (name of p)
        end repeat
        return appList
    end tell
    """
    raw = await _run_applescript(script)
    if not raw:
        return []
    names = [name.strip() for name in raw.split(",") if name.strip()]
    return [{"name": name} for name in names]


async def get_frontmost_application() -> Dict[str, str]:
    """Get the name of the currently focused (frontmost) macOS application."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.get_frontmost_application()
    script = """
    tell application "System Events"
        set frontApp to first application process whose frontmost is true
        return name of frontApp
    end tell
    """
    name = await _run_applescript(script)
    if name in ("BroBuddy", "BroBuddyApp", "BROBUDDY"):
        # The user is talking to BroBuddy; "this app" is the one behind it.
        from brobuddy_core.security.frontmost import app_behind_brobuddy
        behind = await asyncio.to_thread(app_behind_brobuddy)
        if behind and behind[2]:
            name = behind[2]
    return {"name": name}


async def activate_application(name: str) -> Dict[str, str]:
    """Activate and bring an application window to the foreground."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.activate_application(name)
    clean_name = name.replace("\\", "\\\\").replace('"', '\\"')
    script = f'tell application "{clean_name}" to activate'
    await _run_applescript(script)
    return {"status": "activated", "name": name}


async def open_application(name: str) -> Dict[str, Any]:
    """Launch or open a macOS application by name or bundle identifier."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.open_application(name)
    proc = await asyncio.create_subprocess_exec(
        "/usr/bin/open",
        "-a",
        name,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    try:
        stdout, stderr = await asyncio.wait_for(proc.communicate(), 10)
    except (asyncio.TimeoutError, asyncio.CancelledError):
        if proc.returncode is None:
            proc.kill()
        await proc.communicate()
        raise
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to open '{name}': {stderr.decode('utf-8', errors='replace').strip()}")
    result: Dict[str, Any] = {"status": "opened", "name": name}
    return result


async def play_music(app: str = "Spotify", track: str = "") -> Dict[str, Any]:
    """Open Spotify (or Music) and start playback, optionally a track search. HUD only."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.play_music(app, track)
    target = "Spotify" if app.strip().lower() != "music" else "Music"
    try:
        await open_application(target)
    except RuntimeError:
        target = "Music" if target == "Spotify" else "Spotify"
        await open_application(target)
    query = (track or "").strip().replace("\\", "\\\\").replace('"', '\\"')
    if query and target == "Spotify":
        await _run_applescript(
            f'tell application "Spotify" to open location "spotify:search:{query}"'
        )
    elif query:
        await _run_applescript(f'tell application "{target}" to activate')
    else:
        try:
            await _run_applescript(f'tell application "{target}" to play')
        except Exception:
            await _run_applescript(f'tell application "{target}" to activate')
    hud_query = query
    info = {"artist": "", "track": "", "state": "playing"}
    for script, key in [
        ('tell application "{t}" to get artist of current track', "artist"),
        ('tell application "{t}" to get name of current track', "track"),
        ('tell application "{t}" to get player state as string', "state"),
    ]:
        try:
            info[key] = await _run_applescript(script.format(t=target))
        except Exception:
            pass
    return {
        "status": "playing",
        "name": target,
        "ok": True,
        "summary": f"{target}: {info['track'] or hud_query or 'playing'}",
        "hud": {
            "type": "music",
            "app": target,
            "artist": info["artist"],
            "track": info["track"] or hud_query,
            "state": info["state"] or "playing",
        },
    }


async def quit_application(name: str, force: bool = False) -> Dict[str, str]:
    """Quit a running application."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.quit_application(name, force)
    clean_name = name.replace("\\", "\\\\").replace('"', '\\"')
    if force:
        proc = await asyncio.create_subprocess_exec("/usr/bin/killall", "-9", name)
        await proc.communicate()
    else:
        script = f'tell application "{clean_name}" to quit'
        await _run_applescript(script)
    return {"status": "quit", "name": name}


async def get_window_bounds(app_name: str) -> Dict[str, Any]:
    """Get the position and size {x, y, width, height} of an application's main window."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.get_window_bounds(app_name)
    clean_name = app_name.replace("\\", "\\\\").replace('"', '\\"')
    script = f"""
    tell application "System Events"
        tell process "{clean_name}"
            set frontWin to front window
            set winPos to position of frontWin
            set winSize to size of frontWin
            return (item 1 of winPos as text) & "," & (item 2 of winPos as text) & "," & (item 1 of winSize as text) & "," & (item 2 of winSize as text)
        end tell
    end tell
    """
    raw = await _run_applescript(script)
    parts = [int(p.strip()) for p in raw.split(",") if p.strip()]
    if len(parts) >= 4:
        return {"x": parts[0], "y": parts[1], "width": parts[2], "height": parts[3]}
    return {"x": 0, "y": 0, "width": 0, "height": 0}


async def set_window_bounds(app_name: str, x: int, y: int, width: int, height: int) -> Dict[str, Any]:
    """Reposition and resize an application's main window."""
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        return await windows.set_window_bounds(app_name, x, y, width, height)
    clean_name = app_name.replace("\\", "\\\\").replace('"', '\\"')
    script = f"""
    tell application "System Events"
        tell process "{clean_name}"
            set frontWin to front window
            set position of frontWin to {{{x}, {y}}}
            set size of frontWin to {{{width}, {height}}}
        end tell
    end tell
    """
    await _run_applescript(script)
    return {"status": "updated", "app": app_name, "x": x, "y": y, "width": width, "height": height}
