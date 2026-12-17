"""
macOS TCC permission checks (Accessibility, Screen Recording) for the current process.

Uses ctypes against system frameworks so it works without pyobjc. pyobjc's Quartz
module does not export AXIsProcessTrusted, which made the old check always pass.
"""

from __future__ import annotations

import ctypes
import os
import sys
from typing import Optional

ACCESSIBILITY_PANE = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
SCREEN_RECORDING_PANE = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"

_APP_SERVICES = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
_CORE_GRAPHICS = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
_LIBSYSTEM = "/usr/lib/libSystem.B.dylib"


def _bool_call(lib_path: str, symbol: str) -> Optional[bool]:
    try:
        fn = getattr(ctypes.CDLL(lib_path), symbol)
    except (OSError, AttributeError):
        return None
    fn.restype = ctypes.c_bool
    fn.argtypes = []
    try:
        return bool(fn())
    except Exception:
        return None


def accessibility_trusted() -> Optional[bool]:
    """True/False on macOS, None when it cannot be determined (not macOS or API missing)."""
    if sys.platform != "darwin":
        return None
    return _bool_call(_APP_SERVICES, "AXIsProcessTrusted")


def input_monitoring_allowed() -> Optional[bool]:
    """Preflight only: never launch a permission prompt on behalf of a tool."""
    if sys.platform != "darwin":
        return None
    return _bool_call(_CORE_GRAPHICS, "CGPreflightListenEventAccess")


def screen_recording_allowed() -> Optional[bool]:
    """True/False on macOS 10.15+, None when it cannot be determined."""
    if sys.platform != "darwin":
        return None
    return _bool_call(_CORE_GRAPHICS, "CGPreflightScreenCaptureAccess")


def _pid_path(lib: ctypes.CDLL, pid: int) -> str:
    buf = ctypes.create_string_buffer(4096)
    n = lib.proc_pidpath(ctypes.c_int(pid), buf, ctypes.c_uint32(4096))
    return buf.value.decode("utf-8", errors="replace") if n > 0 else ""


def responsible_process_path() -> str:
    """Executable path of the process macOS TCC charges permissions to.

    When BroBuddy.app spawns the server, TCC asks about BroBuddy.app, not python;
    under launchd the python binary itself is responsible.
    """
    fallback = os.path.realpath(sys.executable)
    if sys.platform != "darwin":
        return fallback
    try:
        lib = ctypes.CDLL(_LIBSYSTEM)
        fn = lib.responsibility_get_pid_responsible_for_pid
        fn.restype = ctypes.c_int
        fn.argtypes = [ctypes.c_int]
        pid = fn(os.getpid())
        path = _pid_path(lib, pid if pid > 0 else os.getpid())
        return path or fallback
    except (OSError, AttributeError):
        return fallback


def display_name(path: str) -> str:
    """'BroBuddy.app' for anything inside an app bundle, else the executable name."""
    marker = ".app/"
    if marker in path:
        head = path[: path.index(marker) + len(marker) - 1]
        return os.path.basename(head)
    return os.path.basename(path) or "python"


def responsible_process_name() -> str:
    return display_name(responsible_process_path())


def screen_recording_error() -> str:
    return (
        f"Screen Recording permission is off for {responsible_process_name()}; "
        "open System Settings > Privacy & Security > Screen Recording and turn it on, then restart BroBuddy."
    )


def accessibility_error() -> str:
    return (
        f"Accessibility permission is off for {responsible_process_name()}; "
        "open System Settings > Privacy & Security > Accessibility and turn it on."
    )


def status() -> dict:
    path = responsible_process_path()
    return {
        "platform": sys.platform,
        "accessibility": accessibility_trusted(),
        "screen_recording": screen_recording_allowed(),
        "process": display_name(path),
        "process_path": path,
        "panes": {
            "accessibility": ACCESSIBILITY_PANE,
            "screen_recording": SCREEN_RECORDING_PANE,
        },
    }
