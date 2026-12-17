from unittest.mock import AsyncMock

import pytest

from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy
from brobuddy_core.tools import browser_tabs


@pytest.mark.asyncio
@pytest.mark.parametrize('browser', ['Firefox', 'Safari"\ndo shell script "id', ''])
async def test_rejects_other_browsers(browser):
    with pytest.raises(ValueError):
        await browser_tabs.switch_browser_tab(browser, 1, 1)


@pytest.mark.asyncio
@pytest.mark.parametrize('index', [0, -1, True, '1', 1.5, 10001])
async def test_rejects_invalid_tab_index(index):
    with pytest.raises(ValueError):
        await browser_tabs.close_browser_tab_at('Safari', 1, index)


@pytest.mark.asyncio
async def test_switch_and_close_exact_tab(monkeypatch):
    run = AsyncMock()
    monkeypatch.setattr(browser_tabs, 'run_applescript', run)
    await browser_tabs.switch_browser_tab('Google Chrome', 2, 3)
    assert 'set active tab index of window 2 to 3' in run.call_args.args[0]
    await browser_tabs.close_browser_tab_at('Safari', 4, 5)
    assert run.call_args.args[0] == 'tell application "Safari" to close tab 5 of window 4'


@pytest.mark.asyncio
async def test_url_injection_is_quoted(monkeypatch):
    run = AsyncMock()
    monkeypatch.setattr(browser_tabs, 'run_applescript', run)
    await browser_tabs.open_browser_tab_in('Safari', 'https://example.com/" & do shell script "id')
    assert '\\"' in run.call_args.args[0]
    with pytest.raises(ValueError):
        await browser_tabs.open_browser_tab_in('Safari', 'javascript:alert(1)://bad')


def test_tab_and_pointer_policies():
    policy = SecurityPolicy()
    for tool in ['list_browser_tabs', 'switch_browser_tab', 'open_browser_tab_in', 'point_at']:
        assert policy.evaluate(tool, {}).severity == ActionSeverity.SAFE
    assert policy.evaluate('close_browser_tab_at', {}).severity == ActionSeverity.DANGEROUS

@pytest.mark.asyncio
@pytest.mark.parametrize('browser, title_property', [('Safari', 'name'), ('Google Chrome', 'title')])
async def test_lists_native_tabs_as_untrusted_json(monkeypatch, browser, title_property):
    proc = AsyncMock()
    proc.returncode = 0
    proc.communicate.return_value = (b'[{"window":1,"tab":2,"title":"Page","url":"https://example.com"}]', b'')
    create = AsyncMock(return_value=proc)
    monkeypatch.setattr('asyncio.create_subprocess_exec', create)
    result = await browser_tabs.list_browser_tabs(browser)
    assert result['tabs'][0]['tab'] == 2
    assert result['untrusted_content'] is True
    assert f't.{title_property}()' in create.call_args.args[-1]
    assert create.call_args.args[:3] == ('/usr/bin/osascript', '-l', 'JavaScript')
