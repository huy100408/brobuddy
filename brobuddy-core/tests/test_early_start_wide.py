"""Wave 6: act while talking also goes to a site, opens a search engine (never the query) or a folder."""
import asyncio

import pytest

from brobuddy_core import early_start


class Early:
    def __init__(self, front="Mail"):
        self.calls, self.front = [], front

    async def act(self, tool, args):
        self.calls.append((tool, dict(args)))
        return True

    async def frontmost(self):
        return self.front


def run(coro):
    return asyncio.run(coro)


@pytest.mark.parametrize("partial,step", [
    ("go to youtube.com and", ("site", "https://youtube.com")),
    ("please visit github dot com, then", ("site", "https://github.com")),
    ("vào github chấm com rồi", ("site", "https://github.com")),
    ("mở trang vnexpress.net và", ("site", "https://vnexpress.net")),
    ("search youtube for", ("site", "https://www.youtube.com")),
    ("search on google for cute ca", ("site", "https://www.google.com")),
    ("tìm trên youtube nhạc", ("site", "https://www.youtube.com")),
    ("open downloads in Finder and", ("folder", "Downloads")),
    ("open my documents folder, then", ("folder", "Documents")),
    ("mở thư mục màn hình nền rồi", ("folder", "Desktop")),
    ("go to youtube.com", None),  # no continuation yet: the name may still grow
    ("go to youtube and", None),  # not a well-formed domain
    ("go to evil..com and", None), ("go to 192.168.1.1 and", None), ("go to localhost:8080 and", None),
    ("go to me@evil.com and", None), ("what if I go to x.com and", None),
    ("search for cats on youtube and", None),  # the site comes last: nothing to start early
    ("open Library in Finder and", None),  # only Desktop, Documents, Downloads
])
def test_safe_first_steps(partial, step):
    assert early_start.first_step(partial) == step


def test_search_opens_the_site_not_the_query_and_is_kept():
    async def go():
        e = Early()
        s = early_start.EarlyStarter(e.act, e.frontmost, resolve=lambda n: None)
        assert await s.partial("search youtube for") == "https://www.youtube.com"
        assert await s.partial("search youtube for cute cats") is None  # one step per utterance
        kept = await s.final("Search YouTube for cute cats.")
        return e.calls, kept
    calls, kept = run(go())
    assert calls == [("open_url", {"url": "https://www.youtube.com"})] and kept == "https://www.youtube.com"
    assert "cats" not in str(calls)


@pytest.mark.parametrize("partial,final,tool", [
    ("go to github.com and", "go to gitlab.com and sign in", "open_url"),
    ("open downloads in Finder and", "open documents in Finder and find the pdf", "open_folder"),
    ("search google for", None, "open_url"),
])
def test_changed_mind_or_cancel_switches_back_to_the_previous_app(partial, final, tool):
    async def go():
        e = Early(front="Mail")
        s = early_start.EarlyStarter(e.act, e.frontmost, resolve=lambda n: None)
        assert await s.partial(partial)
        await asyncio.sleep(0)
        if final is None:
            await s.cancel()
        else:
            assert await s.final(final) is None
        return e.calls
    calls = run(go())
    assert [c[0] for c in calls] == [tool, "activate_application"] and calls[1][1] == {"name": "Mail"}


def test_folder_kept_and_never_when_busy_or_disabled():
    async def go():
        e = Early()
        s = early_start.EarlyStarter(e.act, e.frontmost, resolve=lambda n: None)
        assert await s.partial("open downloads in finder and", busy=True) is None
        off = early_start.EarlyStarter(e.act, e.frontmost, resolve=lambda n: None, enabled=lambda: False)
        assert await off.partial("go to github.com and") is None
        assert await s.partial("open downloads in finder and") == "Downloads"
        return e.calls, await s.final("Open Downloads in Finder and sort by date")
    calls, kept = run(go())
    assert calls == [("open_folder", {"name": "Downloads"})] and kept == "Downloads"


def test_open_folder_tool_only_opens_the_three_folders(monkeypatch):
    from brobuddy_core.tools import browser
    opened = []

    class Proc:
        returncode = 0

        async def communicate(self):
            return b"", b""

    async def fake_exec(*argv, **kw):
        opened.append(argv)
        return Proc()

    monkeypatch.setattr(browser.asyncio, "create_subprocess_exec", fake_exec)
    monkeypatch.setattr(browser.sys, "platform", "darwin")
    assert run(browser.open_folder("downloads")) == {"status": "opened", "folder": "Downloads"}
    assert opened[0][0] == "/usr/bin/open" and opened[0][1].endswith("/Downloads")
    for bad in ("Library", "../Downloads", "/etc", ""):
        with pytest.raises(ValueError):
            run(browser.open_folder(bad))
    from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
    assert SecurityPolicy().evaluate("open_folder", {"name": "Downloads"}).severity == ActionSeverity.SAFE
