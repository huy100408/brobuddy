"""Server lifecycle and explicit local ambient action dispatch."""
from __future__ import annotations

import asyncio
from fastapi import HTTPException

from brobuddy_core.ambient import AmbientService
from brobuddy_core.mascot import MascotService


class Phase4Runtime:
    def __init__(self, state, *, settings_path=None):
        self.state = state
        state.tools.event_bus = state.event_bus
        self.mascot = MascotService(state.event_bus)
        self.ambient = AmbientService(state.event_bus, path=settings_path, runner=self.dispatch,
                                      language=lambda: getattr(state.speech, 'language', 'en'))
        state.ambient = self.ambient

    async def start(self):
        await self.mascot.start()
        await self.ambient.start()

    async def stop(self):
        await self.ambient.stop()
        await self.mascot.stop()

    async def dispatch(self, action, suggestion):
        state, manager = self.state, self.state.agent_ws_manager
        if not state.agent.config.computer_use_enabled or getattr(state.agent.config, 'safe_mode', False):
            raise HTTPException(409, 'Enable computer access and turn off Safe Mode before selecting this action')
        from brobuddy_core.ambient import action_prompt
        prompt = action_prompt(action)
        async with manager._dispatch_lock:
            if manager._current_task is not None and not manager._current_task.done():
                raise HTTPException(409, 'Wait for the current task to finish')
            manager._current_task = asyncio.create_task(manager._run_agent_task(
                prompt, getattr(state.speech, 'language', 'en')))
        return {'status': 'accepted', 'id': suggestion.id, 'action_id': action['id']}
