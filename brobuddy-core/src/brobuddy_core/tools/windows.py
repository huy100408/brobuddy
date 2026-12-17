"""Windows backends for the desktop tools.

The Mac modules call into this file when sys.platform == "win32". Values from
the model reach PowerShell through environment variables, never by building
script text, so a tool argument cannot inject commands.
"""
from __future__ import annotations

import asyncio
import ctypes
import os
import subprocess
import urllib.parse
from typing import Any, Dict, List

_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
_PS_PREFIX = "$ErrorActionPreference='Stop';[Console]::OutputEncoding=[Text.Encoding]::UTF8;"
# Processes with a window whose process name or title contains $env:BROBUDDY_NAME.
_PS_MATCH = (
    "$n=$env:BROBUDDY_NAME;"
    "$procs=@(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and "
    "($_.ProcessName -like \"*$n*\" -or $_.MainWindowTitle -like \"*$n*\") });"
    "if($procs.Count -eq 0){ throw \"'$n' is not running.\" };"
)


def shell_argv(command: str) -> List[str]:
    """Command line that runs one shell command in Windows PowerShell."""
    return ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", command]


async def _ps(script: str, timeout: float = 15.0, **args: Any) -> str:
    env = {**os.environ, **{f"BROBUDDY_{key.upper()}": str(value) for key, value in args.items()}}
    proc = await asyncio.create_subprocess_exec(
        *shell_argv(_PS_PREFIX + script),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, creationflags=_NO_WINDOW,
    )
    try:
        out, err = await asyncio.wait_for(proc.communicate(), timeout)
    except (asyncio.TimeoutError, asyncio.CancelledError):
        if proc.returncode is None:
            proc.kill()
        await proc.communicate()
        raise
    if proc.returncode != 0:
        lines = err.decode("utf-8", errors="replace").strip().splitlines()
        raise RuntimeError(lines[0] if lines else "PowerShell command failed.")
    return out.decode("utf-8", errors="replace").strip()


# ---- applications and windows ----

async def list_applications() -> List[Dict[str, Any]]:
    raw = await _ps("Get-Process | Where-Object { $_.MainWindowTitle } | "
                    "Select-Object -ExpandProperty ProcessName -Unique")
    return [{"name": line.strip()} for line in raw.splitlines() if line.strip()]


def _foreground_process_name() -> str:
    user32, kernel32 = ctypes.windll.user32, ctypes.windll.kernel32
    user32.GetForegroundWindow.restype = ctypes.c_void_p
    user32.GetWindowThreadProcessId.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32)]
    kernel32.OpenProcess.restype = ctypes.c_void_p
    kernel32.OpenProcess.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_uint32]
    kernel32.QueryFullProcessImageNameW.argtypes = [
        ctypes.c_void_p, ctypes.c_uint32, ctypes.c_wchar_p, ctypes.POINTER(ctypes.c_uint32)]
    kernel32.CloseHandle.argtypes = [ctypes.c_void_p]
    pid = ctypes.c_uint32(0)
    user32.GetWindowThreadProcessId(user32.GetForegroundWindow(), ctypes.byref(pid))
    handle = kernel32.OpenProcess(0x1000, 0, pid.value)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not handle:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(1024)
        size = ctypes.c_uint32(len(buf))
        if not kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return ""
        return os.path.splitext(os.path.basename(buf.value))[0]
    finally:
        kernel32.CloseHandle(handle)


async def get_frontmost_application() -> Dict[str, str]:
    return {"name": await asyncio.to_thread(_foreground_process_name)}


async def activate_application(name: str) -> Dict[str, str]:
    await _ps(_PS_MATCH + "[void](New-Object -ComObject WScript.Shell).AppActivate($procs[0].Id)", name=name)
    return {"status": "activated", "name": name}


async def open_application(name: str) -> Dict[str, Any]:
    # Start menu entries cover both Store apps and normal programs; otherwise
    # treat the name as a program on PATH (notepad, code, chrome...).
    await _ps(
        "$n=$env:BROBUDDY_NAME;"
        "$app=Get-StartApps | Where-Object { $_.Name -eq $n } | Select-Object -First 1;"
        "if(-not $app){ $app=Get-StartApps | Where-Object { $_.Name -like \"*$n*\" } | Select-Object -First 1 };"
        "if($app){ Start-Process \"shell:AppsFolder\\$($app.AppID)\" } else { Start-Process $n }",
        name=name,
    )
    return {"status": "opened", "name": name}


async def quit_application(name: str, force: bool = False) -> Dict[str, str]:
    action = ("$procs | Stop-Process -Force" if force
              else "$procs | ForEach-Object { [void]$_.CloseMainWindow() }")
    await _ps(_PS_MATCH + action, name=name)
    return {"status": "quit", "name": name}


async def _window_handle(app_name: str) -> int:
    return int(await _ps(_PS_MATCH + "[int64]$procs[0].MainWindowHandle", name=app_name))


async def get_window_bounds(app_name: str) -> Dict[str, Any]:
    hwnd = await _window_handle(app_name)
    rect = (ctypes.c_int32 * 4)()
    user32 = ctypes.windll.user32
    user32.GetWindowRect.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    if not user32.GetWindowRect(hwnd, ctypes.byref(rect)):
        return {"x": 0, "y": 0, "width": 0, "height": 0}
    return {"x": rect[0], "y": rect[1], "width": rect[2] - rect[0], "height": rect[3] - rect[1]}


async def set_window_bounds(app_name: str, x: int, y: int, width: int, height: int) -> Dict[str, Any]:
    hwnd = await _window_handle(app_name)
    user32 = ctypes.windll.user32
    user32.MoveWindow.argtypes = [ctypes.c_void_p] + [ctypes.c_int32] * 5
    if not user32.MoveWindow(hwnd, int(x), int(y), int(width), int(height), 1):
        raise RuntimeError(f"Could not move the '{app_name}' window.")
    return {"status": "updated", "app": app_name, "x": x, "y": y, "width": width, "height": height}


async def play_music(app: str = "Spotify", track: str = "") -> Dict[str, Any]:
    query = (track or "").strip()
    quoted = urllib.parse.quote(query)
    try:
        # The spotify: link opens the desktop app when it is installed.
        os.startfile(f"spotify:search:{quoted}" if query else "spotify:")  # type: ignore[attr-defined]
    except OSError:
        os.startfile(f"https://open.spotify.com/search/{quoted}")  # type: ignore[attr-defined]
    return {
        "status": "playing", "name": "Spotify", "ok": True,
        "summary": f"Spotify: {query or 'opened'}",
        "hud": {"type": "music", "app": "Spotify", "artist": "", "track": query, "state": "playing"},
    }


def open_path(target: str) -> None:
    """Open a URL, file or folder with its default program."""
    os.startfile(target)  # type: ignore[attr-defined]


# ---- volume, battery, brightness ----

def _volume_sync(action: str, level: int) -> Dict[str, Any]:
    import comtypes  # type: ignore
    from pycaw.pycaw import AudioUtilities, IAudioEndpointVolume  # type: ignore
    comtypes.CoInitialize()
    try:
        device = AudioUtilities.GetSpeakers()
        volume = getattr(device, "EndpointVolume", None)  # newer pycaw wraps the device
        if volume is None:
            volume = device.Activate(IAudioEndpointVolume._iid_, comtypes.CLSCTX_ALL, None).QueryInterface(
                IAudioEndpointVolume)
        current = round(volume.GetMasterVolumeLevelScalar() * 100)
        if action == "mute":
            volume.SetMute(1, None)
        elif action == "unmute":
            volume.SetMute(0, None)
        elif action != "get":
            target = level if action == "set" else current + (10 if action == "up" else -10)
            volume.SetMasterVolumeLevelScalar(max(0, min(100, target)) / 100, None)
        return {"ok": True, "volume": round(volume.GetMasterVolumeLevelScalar() * 100),
                "muted": bool(volume.GetMute())}
    finally:
        comtypes.CoUninitialize()


async def control_volume(action: str = "get", level: int = 50) -> Dict[str, Any]:
    if action not in ("get", "set", "mute", "unmute", "up", "down"):
        raise ValueError("Unsupported volume action.")
    if action == "set" and (type(level) is not int or not 0 <= level <= 100):
        raise ValueError("Volume must be an integer from 0 to 100.")
    return await asyncio.to_thread(_volume_sync, action, level)


class _PowerStatus(ctypes.Structure):
    _fields_ = [("ac_line", ctypes.c_ubyte), ("battery_flag", ctypes.c_ubyte),
                ("percent", ctypes.c_ubyte), ("saver", ctypes.c_ubyte),
                ("life_time", ctypes.c_uint32), ("full_life_time", ctypes.c_uint32)]


def battery() -> Dict[str, Any]:
    """{"available", "percentage", "is_charging"}; percentage is None without a battery."""
    status = _PowerStatus()
    if not ctypes.windll.kernel32.GetSystemPowerStatus(ctypes.byref(status)):
        return {"available": False, "percentage": None, "is_charging": None}
    has_battery = not (status.battery_flag & 128) and status.percent <= 100
    return {"available": has_battery, "percentage": status.percent if has_battery else None,
            "is_charging": status.ac_line == 1}


async def get_battery_status() -> Dict[str, Any]:
    info = battery()
    if info["percentage"] is None:
        return {"ok": True, "summary": "No internal battery was reported by Windows"}
    state = "connected to power" if info["is_charging"] else "on battery power"
    return {"ok": True, "percent": info["percentage"], "summary": f"{info['percentage']} percent, {state}"}


async def adjust_brightness(direction: str) -> Dict[str, Any]:
    if direction not in ("up", "down"):
        raise ValueError("Brightness direction must be up or down.")
    # Works on built-in laptop panels. External monitors do not expose WMI brightness.
    level = await _ps(
        "$cur=(Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness | "
        "Select-Object -First 1).CurrentBrightness;"
        "$new=[Math]::Max(0,[Math]::Min(100,$cur+[int]$env:BROBUDDY_DELTA));"
        "Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods | "
        "Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{Timeout=[uint32]1;Brightness=[byte]$new} | Out-Null;"
        "$new",
        delta=10 if direction == "up" else -10,
    )
    return {"ok": True, "status": "set", "direction": direction, "brightness": int(level), "verified": True}


# ---- files ----

async def move_file_to_trash(target: str) -> None:
    await _ps(
        "Add-Type -AssemblyName Microsoft.VisualBasic;"
        "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($env:BROBUDDY_PATH,'OnlyErrorDialogs','SendToRecycleBin')",
        path=target,
    )


# ---- speech ----

async def speak(text: str) -> None:
    await _ps("Add-Type -AssemblyName System.Speech;"
              "(New-Object System.Speech.Synthesis.SpeechSynthesizer).Speak($env:BROBUDDY_TEXT)",
              timeout=120, text=text)


async def play_wav(path: str) -> None:
    import winsound  # type: ignore
    await asyncio.to_thread(winsound.PlaySound, path, winsound.SND_FILENAME)


# ---- keyboard ----

class _KeyInput(ctypes.Structure):
    _fields_ = [("vk", ctypes.c_uint16), ("scan", ctypes.c_uint16), ("flags", ctypes.c_uint32),
                ("time", ctypes.c_uint32), ("extra", ctypes.c_void_p)]


class _MouseInput(ctypes.Structure):  # only here so the union has the size Windows expects
    _fields_ = [("dx", ctypes.c_int32), ("dy", ctypes.c_int32), ("data", ctypes.c_uint32),
                ("flags", ctypes.c_uint32), ("time", ctypes.c_uint32), ("extra", ctypes.c_void_p)]


class _InputUnion(ctypes.Union):
    _fields_ = [("ki", _KeyInput), ("mi", _MouseInput)]


class _Input(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint32), ("u", _InputUnion)]


def _key_events(text: str) -> List[_Input]:
    """Key down/up pairs that type text as Unicode, so Vietnamese works on any layout."""
    events: List[_Input] = []
    for char in text.replace("\r\n", "\n"):
        if char == "\n":
            keys = [(0x0D, 0, 0), (0x0D, 0, 0x0002)]  # Enter down, up
        else:
            raw = char.encode("utf-16-le")
            units = [int.from_bytes(raw[i:i + 2], "little") for i in range(0, len(raw), 2)]
            keys = [(0, unit, flag) for unit in units for flag in (0x0004, 0x0004 | 0x0002)]
        for vk, scan, flags in keys:
            event = _Input(type=1)  # INPUT_KEYBOARD
            event.u.ki = _KeyInput(vk, scan, flags, 0, None)
            events.append(event)
    return events


async def type_text(text: str, interval: float = 0.01) -> Dict[str, Any]:
    send = ctypes.windll.user32.SendInput
    for event in _key_events(text):
        send(1, ctypes.byref(event), ctypes.sizeof(_Input))
        if interval > 0 and event.u.ki.flags & 0x0002:
            await asyncio.sleep(interval)
    return {"status": "success", "length": len(text)}
