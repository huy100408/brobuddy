"""Tests for action taint/tier propagation (no model calls)."""
import pytest
from brobuddy_core.events import EventBus
from brobuddy_core.security import shield


@pytest.mark.asyncio
async def test_ambient_context_seeds_agent_run_taint_and_tier(monkeypatch):
    from types import SimpleNamespace
    from brobuddy_core.agent import BroBuddyAgent
    from brobuddy_core.ambient import action_context, route_action
    from brobuddy_core.config import BroBuddyCoreConfig
    from brobuddy_core.router import ModelRouter
    from brobuddy_core.tools.registry import ToolRegistry
    config = BroBuddyCoreConfig()
    config.harness.turn_timeout_seconds = 30
    agent = BroBuddyAgent(config, ToolRegistry(), SimpleNamespace(), SimpleNamespace(), SimpleNamespace(), EventBus())
    async def execute(*args):
        assert shield.current_run().tainted
        assert 'ambient:terminal_error' in shield.current_run().taint_sources
        return 'done'
    monkeypatch.setattr(agent, '_execute_conversation', execute)
    token = action_context.set({'source':'terminal_error','tier':'hard'})
    try:
        assert await agent.execute_task('diagnose') == 'done'
        router = ModelRouter(enabled=True)
        assert route_action(router, None).tier == 'hard'
        assert route_action(ModelRouter(enabled=False), None) is None
    finally:
        action_context.reset(token)
    assert shield.current_run() is None
    assert agent.tools.event_bus is agent.event_bus


@pytest.mark.asyncio
async def test_daemon_starts_and_stops_ambient_lifecycle():
    import asyncio
    from types import SimpleNamespace
    from unittest.mock import AsyncMock, Mock
    from brobuddy_core.daemon import BroBuddyDaemon
    from brobuddy_core.config import BroBuddyCoreConfig
    d = BroBuddyDaemon.__new__(BroBuddyDaemon)
    d.config = BroBuddyCoreConfig()
    d.config.voice.wake_word_enabled = False
    d.screen = SimpleNamespace(check_permissions=lambda: True)
    d.listener = SimpleNamespace(stop=Mock())
    d.ambient = SimpleNamespace(start=AsyncMock(), stop=AsyncMock())
    d.mascot = SimpleNamespace(start=AsyncMock(), stop=AsyncMock())
    task = asyncio.create_task(d.start())
    await asyncio.sleep(.01)
    task.cancel()
    await asyncio.gather(task, return_exceptions=True)
    d.ambient.start.assert_awaited_once()
    d.ambient.stop.assert_awaited_once()
    d.mascot.start.assert_awaited_once()
    d.mascot.stop.assert_awaited_once()

