"""Pure, clock-injected mascot pose reducer plus an async EventBus adapter."""
from __future__ import annotations

import asyncio
import time

from brobuddy_core.events import MascotPoseEvent

INPUT_TOOLS = frozenset({'execute_shell', 'run_terminal_command', 'run_persistent_shell', 'run_shell_streaming',
                         'run_background_task', 'type_text', 'press_key', 'mouse_click', 'mouse_move',
                         'mouse_drag', 'mouse_scroll', 'click_element', 'click_point', 'run_applescript'})
READ_TOOLS = frozenset({'read_file', 'read_image', 'take_screenshot', 'list_directory', 'search_files',
                        'grep_files', 'point_at_element', 'web_fetch', 'web_search', 'extract_text',
                        'translate_summarize', 'list_windows'})
POSES = frozenset({'normal', 'coffee', 'typing', 'working', 'sleeping', 'angry', 'sad', 'success',
                   'tired', 'artist', 'shield'})


class MascotMapper:
    def __init__(self, *, clock=time.monotonic):
        self.clock = clock
        self.pose = None
        self.base = ('normal', 'idle')
        self.idle_since = clock()
        self.run_since = None
        self.hold = None
        self.drawings = {}

    def handle(self, event):
        data = event if isinstance(event, dict) else event.to_dict()
        kind, now = data.get('event_type', data.get('type', '')), self.clock()
        if kind == 'mascot_pose':
            return None
        if kind == 'agent_status':
            status = data.get('status')
            if status == 'idle':
                if self.idle_since is None:
                    self.idle_since = now
                self.run_since = None
                self.base = ('normal', 'idle')
            else:
                self.idle_since = None
                if self.run_since is None:
                    self.run_since = now
                self.base = {'thinking': ('coffee', 'waiting_on_model'), 'perceiving': ('working', 'reading_screen'),
                             'acting': ('working', 'executing'), 'rate_limited': ('tired', 'rate_limited'),
                             'paused_waiting_approval': ('coffee', 'waiting_for_approval')}.get(status, ('normal', str(status)))
        elif kind == 'tool_call':
            name = data.get('tool_name', '')
            self.idle_since = None
            if self.run_since is None:
                self.run_since = now
            self.base = ('typing', 'input_or_shell') if name in INPUT_TOOLS else ('working', 'reading' if name in READ_TOOLS else 'executing_tool')
        elif kind == 'tool_result' and isinstance(data.get('result'), dict) and (
                data['result'].get('status') == 'rate_limited' or data['result'].get('status_code') == 429):
            self.base = ('tired', 'rate_limited')
        elif kind == 'tool_result' and data.get('is_error'):
            self.base = ('angry', 'tool_error')
        elif kind in ('task_error', 'task_failed') or (kind == 'security_approval_resolved' and data.get('decision') == 'DENY'):
            self.base = ('sad', 'task_failed_or_denied')
        elif kind in ('run_finished', 'task_completed'):
            self.run_since, self.idle_since = None, now
            if kind == 'task_completed' or data.get('reason') == 'completed':
                self.base = ('normal', 'idle')
                # Never shorten a shield hold with a completion.
                if not self.hold or self.hold[0] != 'shield' or now >= self.hold[2]:
                    self.hold = ('success', 'task_done', now+4)
            else:
                self.base = ('sad', 'task_failed_or_denied')
        elif kind == 'rate_limited' or (kind == 'agent_status' and data.get('status') == 'rate_limited'):
            self.base = ('tired', 'rate_limited')
        elif kind == 'draw_strokes':
            self.drawings[data.get('id', '')] = now + data.get('auto_fade_seconds', 3)
        elif kind == 'draw_clear':
            if data.get('id'):
                self.drawings.pop(data['id'], None)
            else:
                self.drawings.clear()
        elif kind == 'security_shield':
            self.hold = ('shield', 'security_shield', now+4)
        return self.tick()

    def tick(self):
        now = self.clock()
        self.drawings = {key: end for key, end in self.drawings.items() if end > now}
        if self.hold and now < self.hold[2]:
            pose, reason = self.hold[:2]
        elif self.drawings:
            pose, reason = 'artist', 'drawing_active'
        elif self.base[0] in ('sad', 'angry', 'tired'):
            pose, reason = self.base
        elif self.run_since is not None and now-self.run_since > 120:
            pose, reason = 'tired', 'long_run'
        elif self.idle_since is not None and now-self.idle_since > 300:
            pose, reason = 'sleeping', 'idle_timeout'
        else:
            pose, reason = self.base
        if pose == self.pose:
            return None
        self.pose = pose
        return {'pose': pose, 'reason': reason}


class MascotService:
    def __init__(self, bus, *, clock=time.monotonic):
        self.bus, self.mapper, self.task = bus, MascotMapper(clock=clock), None
        bus.subscribe_all(self.on_event)

    async def on_event(self, event):
        change = self.mapper.handle(event)
        if change:
            await self.bus.publish(MascotPoseEvent(**change))

    async def start(self):
        if self.task is not None:
            return
        change = self.mapper.tick()
        if change:
            await self.bus.publish(MascotPoseEvent(**change))
        self.task = asyncio.create_task(self._ticks())

    async def _ticks(self):
        while True:
            await asyncio.sleep(.5)
            change = self.mapper.tick()
            if change:
                await self.bus.publish(MascotPoseEvent(**change))

    async def stop(self):
        if self.task is not None:
            self.task.cancel()
            await asyncio.gather(self.task, return_exceptions=True)
            self.task = None
