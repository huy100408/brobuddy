"""
Browser, URL, and native application control tools for BroBuddy Core.

All actions run on the host macOS via /usr/bin/open, AppleScript,
and the existing application/window management helpers. No stubs.
"""

from __future__ import annotations

import asyncio
import os
import subprocess
import sys
import urllib.parse
from typing import Any, Dict

from brobuddy_core.tools.applications import (
    activate_application,
    get_frontmost_application,
    get_window_bounds,
    list_applications,
    open_application,
    quit_application,
    set_window_bounds,
)


def _validate_url(url: str) -> str:
    cleaned = url.strip()
    if not cleaned:
        raise ValueError("URL cannot be empty.")
    if "://" not in cleaned:
        cleaned = "https://" + cleaned
    parsed = urllib.parse.urlsplit(cleaned)
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        raise ValueError(f"Only http/https URLs are supported: '{url}'")
    return urllib.parse.urlunsplit(parsed)


async def open_url(url: str) -> Dict[str, Any]:
    """Open a URL in the default macOS browser."""
    target = _validate_url(url)
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        windows.open_path(target)
        return {"status": "opened", "url": target}
    proc = await asyncio.create_subprocess_exec(
        "/usr/bin/open", target,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    _, stderr = await proc.communicate()
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to open URL: {stderr.decode('utf-8', errors='replace').strip()}")
    return {"status": "opened", "url": target}


FOLDERS = ("Desktop", "Documents", "Downloads")


async def open_folder(name: str) -> Dict[str, Any]:
    """Show the user's Desktop, Documents or Downloads folder in Finder (only these three)."""
    folder = next((f for f in FOLDERS if f.casefold() == str(name or "").strip().casefold()), None)
    if folder is None:
        raise ValueError("Only Desktop, Documents or Downloads can be opened")
    path = os.path.join(os.path.expanduser("~"), folder)
    if sys.platform == "win32":
        from brobuddy_core.tools import windows
        windows.open_path(path)
        return {"status": "opened", "folder": folder}
    proc = await asyncio.create_subprocess_exec("/usr/bin/open", path, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    _, stderr = await proc.communicate()
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to open {folder}: {stderr.decode('utf-8', errors='replace').strip()}")
    return {"status": "opened", "folder": folder}


async def web_search(query: str, max_chars: int = 8000) -> Dict[str, Any]:
    """Silent search: fetch results via the hardened headless backend (no visible browser, no /usr/bin/open).

    Result text is untrusted web content, SSRF-validated and bounded.
    """
    cleaned = query.strip()
    if not cleaned:
        raise ValueError("Search query cannot be empty.")
    from brobuddy_core.tools import web_access

    max_chars = max(1, min(int(max_chars), web_access.MAX_CHARS_LIMIT))
    url = "https://html.duckduckgo.com/html/?q=" + urllib.parse.quote_plus(cleaned)
    result = await web_access._run(url, [], max_chars, 20)
    result["query"] = cleaned
    if not result["ok"]:
        return result
    links = result.pop("links", [])[:3]
    pages = await asyncio.gather(*(web_access._run(link, [], max_chars // 3, 20) for link in links))
    result["sources"] = [{"url": page.get("url", link), "title": page.get("title", ""),
                          "ok": page["ok"], **({"error": page["error"]} if not page["ok"] else {})}
                         for link, page in zip(links, pages)]
    readable = [page for page in pages if page["ok"]]
    if readable:
        text = "\n\n".join(f"Source: {page['url']}\n{page['title']}\n{page['content']}" for page in readable)
        result["content"] = "<untrusted_web_content>\n" + text[:max_chars] + "\n</untrusted_web_content>"
        result["truncated"] = len(text) > max_chars or any(page["truncated"] for page in readable)
    else:
        result["warning"] = "No result pages could be read; only search snippets are available."
    return result


async def open_browser_tab(url: str) -> Dict[str, Any]:
    """Open a URL as a new tab in the default browser (same as open_url on macOS)."""
    return await open_url(url)


async def close_browser_tab() -> Dict[str, Any]:
    """Close the active browser tab via Cmd+W keystroke."""
    from brobuddy_core.tools.input import press_key
    return await press_key("w", modifiers=["ctrl" if sys.platform == "win32" else "command"])


async def run_applescript(script: str, timeout: float = 10.0) -> Dict[str, Any]:
    """Execute an AppleScript snippet with a strict timeout."""
    cleaned = script.strip()
    if not cleaned:
        raise ValueError("AppleScript cannot be empty.")
    if sys.platform != "darwin":
        raise RuntimeError("AppleScript only exists on macOS. Use execute_shell (PowerShell) on Windows.")
    proc = await asyncio.create_subprocess_exec(
        "/usr/bin/osascript", "-e", cleaned,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    try:
        stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=timeout)
    except asyncio.TimeoutError:
        proc.kill()
        await proc.communicate()
        raise TimeoutError(f"AppleScript execution timed out after {timeout}s")
    if proc.returncode != 0:
        raise RuntimeError(f"AppleScript error: {stderr.decode('utf-8', errors='replace').strip()}")
    return {"status": "completed", "output": stdout.decode("utf-8", errors="replace").strip()}


__all__ = [
    "activate_application",
    "close_browser_tab",
    "get_frontmost_application",
    "get_window_bounds",
    "list_applications",
    "open_application",
    "open_browser_tab",
    "open_folder",
    "open_url",
    "quit_application",
    "run_applescript",
    "set_window_bounds",
    "web_search",
]
