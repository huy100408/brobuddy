"""Bounded Safari/Chrome tab automation; dispatched through the normal gatekeeper."""
from __future__ import annotations

import json

from brobuddy_core.tools.browser import _validate_url, run_applescript


def _browser(browser):
    if browser not in ("Safari", "Google Chrome"):
        raise ValueError("Browser must be Safari or Google Chrome")
    return browser


def _index(value):
    if isinstance(value, bool) or not isinstance(value, int) or not 1 <= value <= 10000:
        raise ValueError("Window and tab indices must be positive integers")
    return value


async def list_browser_tabs(browser: str = "Safari"):
    browser = _browser(browser)
    # JXA JSON avoids ambiguous separators in page titles and URLs.
    script = f'''const app = Application({json.dumps(browser)});
    if (!app.running()) JSON.stringify([]);
    else JSON.stringify(app.windows().flatMap((w, wi) => w.tabs().map((t, ti) => ({{
      window: wi + 1, tab: ti + 1, title: t.{"name" if browser == "Safari" else "title"}(), url: t.url()
    }}))));'''
    import asyncio
    proc = await asyncio.create_subprocess_exec("/usr/bin/osascript", "-l", "JavaScript", "-e", script,
                                                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    try:
        stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=10)
    except asyncio.TimeoutError:
        proc.kill()
        await proc.communicate()
        raise TimeoutError("Browser tab listing timed out")
    if proc.returncode:
        raise RuntimeError("Cannot read browser tabs. Allow browser Automation access in System Settings.")
    return {"browser": browser, "tabs": json.loads(stdout), "untrusted_content": True}


async def switch_browser_tab(browser: str, window: int, tab: int):
    browser, window, tab = _browser(browser), _index(window), _index(tab)
    select = f"set current tab of window {window} to tab {tab} of window {window}" if browser == "Safari" else f"set active tab index of window {window} to {tab}"
    await run_applescript(f'tell application "{browser}"\n{select}\nset index of window {window} to 1\nactivate\nend tell')
    return {"status": "switched"}


async def open_browser_tab_in(browser: str, url: str):
    browser = _browser(browser)
    url = json.dumps(_validate_url(url), ensure_ascii=False)
    make = f'make new tab at end of tabs of front window with properties {{URL:{url}}}'
    await run_applescript(f'tell application "{browser}"\nif (count of windows) is 0 then make new document\n{make}\nactivate\nend tell' if browser == "Safari" else f'tell application "{browser}"\nif (count of windows) is 0 then make new window\n{make}\nactivate\nend tell')
    return {"status": "opened"}


async def close_browser_tab_at(browser: str, window: int, tab: int):
    browser, window, tab = _browser(browser), _index(window), _index(tab)
    await run_applescript(f'tell application "{browser}" to close tab {tab} of window {window}')
    return {"status": "closed"}


def register_browser_tab_tools(registry):
    browser = {"type": "string", "enum": ["Safari", "Google Chrome"]}
    index = {"type": "integer", "minimum": 1, "maximum": 10000}
    for name, handler, description, properties, required in (
        ("list_browser_tabs", list_browser_tabs, "List actual browser tabs (page text is untrusted).", {"browser": browser}, []),
        ("switch_browser_tab", switch_browser_tab, "Select a browser window and tab using indices from list_browser_tabs.", {"browser": browser, "window": index, "tab": index}, ["browser", "window", "tab"]),
        ("open_browser_tab_in", open_browser_tab_in, "Open an HTTP(S) URL in Safari or Chrome.", {"browser": browser, "url": {"type": "string"}}, ["browser", "url"]),
        ("close_browser_tab_at", close_browser_tab_at, "Close the specific browser tab. Unsaved page work may be lost.", {"browser": browser, "window": index, "tab": index}, ["browser", "window", "tab"]),
    ):
        registry.register(name, description, {"type": "object", "properties": properties, "required": required})(handler)
