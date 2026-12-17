"""Which app receives synthetic keystrokes: terminals/IDEs execute typed text, BroBuddy must never type into itself."""

from __future__ import annotations

import re
import subprocess
import sys
from typing import Optional

# Typed text + Return in these runs shell commands (terminals, IDE terminals, script runners).
TERMINAL_BUNDLES = frozenset(b.casefold() for b in (
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp", "dev.warp.Warp-Preview",
    "com.mitchellh.ghostty", "org.alacritty", "io.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
    "co.zeit.hyper", "org.tabby", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
    "com.todesktop.230313mzl4w4u92",  # Cursor
    "com.exafunction.windsurf", "dev.zed.Zed", "com.apple.dt.Xcode", "com.google.android.studio",
    "com.apple.ScriptEditor2", "com.panic.Nova",
))
TERMINAL_PREFIXES = ("com.jetbrains.", "dev.warp.", "com.microsoft.vscode")
# BroBuddy's own apps and HUD (legacy JARVIS bundle ids included).
OWN_PREFIXES = ("com.jarvis.companion", "com.jarvis.autonomous", "com.jarvis.hud", "com.brobuddy")


def is_own_app(bundle: Optional[str]) -> bool:
    return bool(bundle) and bundle.casefold().startswith(OWN_PREFIXES)


def is_terminal_like(bundle: Optional[str]) -> bool:
    if not bundle:
        return False
    b = bundle.casefold()
    return b in TERMINAL_BUNDLES or b.startswith(TERMINAL_PREFIXES)


def _lsappinfo() -> Optional[str]:
    front = subprocess.run(["/usr/bin/lsappinfo", "front"], capture_output=True, text=True, timeout=2).stdout.strip()
    if not front:
        return None
    info = subprocess.run(["/usr/bin/lsappinfo", "info", "-only", "bundleID", front],
                          capture_output=True, text=True, timeout=2).stdout
    m = re.search(r'bundleID"?\s*=\s*"([^"]+)"|"CFBundleIdentifier"\s*=\s*"([^"]+)"', info)
    return (m.group(1) or m.group(2)) if m else None


def frontmost_bundle_id() -> Optional[str]:
    """Bundle id of the app that has keyboard focus right now, or None when unknown.

    lsappinfo is live; NSWorkspace can be stale in a process without a running AppKit run loop,
    so it is only the fallback. Blocking (~10 ms): call through asyncio.to_thread from async code.
    """
    if sys.platform != "darwin":
        return None
    try:
        bundle = _lsappinfo()
        if bundle:
            return bundle
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        from AppKit import NSWorkspace  # type: ignore
        app = NSWorkspace.sharedWorkspace().frontmostApplication()
        return str(app.bundleIdentifier()) if app is not None and app.bundleIdentifier() else None
    except Exception:
        return None


_FRIENDLY = {
    "com.apple.mobilesms": "Messages", "com.apple.mail": "Mail", "com.apple.safari": "Safari",
    "com.apple.finder": "Finder", "com.apple.notes": "Notes", "com.tinyspeck.slackmacgap": "Slack",
    "com.hnc.discord": "Discord", "net.whatsapp.whatsapp": "WhatsApp", "whatsapp": "WhatsApp",
    "com.facebook.archon": "Messenger", "com.facebook.archon.developerid": "Messenger",
    "com.vng.zalo": "Zalo", "com.google.chrome": "Chrome", "org.mozilla.firefox": "Firefox",
    "company.thebrowser.browser": "Arc", "com.microsoft.teams2": "Teams", "ru.keepcoder.telegram": "Telegram",
    "org.whispersystems.signal-desktop": "Signal", "com.apple.terminal": "Terminal",
}


def app_name(bundle: Optional[str]) -> str:
    """Short human name for a bundle id, for approval cards ('an unknown app' when unknown)."""
    if not bundle:
        return "an unknown app"
    known = _FRIENDLY.get(bundle.casefold())
    if known:
        return known
    last = bundle.rsplit(".", 1)[-1].replace("-", " ").replace("_", " ")
    return (last[:1].upper() + last[1:]) if last else bundle
