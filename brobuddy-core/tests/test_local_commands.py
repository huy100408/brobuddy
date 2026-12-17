"""Provider-free parsing, narration ordering, gating, and native controls."""
import asyncio
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch, MagicMock

from brobuddy_core.agent import BroBuddyAgent
from brobuddy_core.config import BroBuddyCoreConfig
from brobuddy_core.events import EventBus
from brobuddy_core.local_commands import plan_local, summarize, LocalAction
from brobuddy_core.security.policy import SecurityPolicy, ActionSeverity
from brobuddy_core.tools import create_default_registry
from brobuddy_core.tools.laptop import control_volume, adjust_brightness
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer


class TestLocalCommands(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        import brobuddy_core.tools.input as input_mod
        if input_mod.Quartz is None:
            input_mod.Quartz = MagicMock()
        self.lock_patch = patch.object(input_mod.Quartz, 'CGSessionCopyCurrentDictionary', return_value={})
        self.lock_patch.start()
        self.addCleanup(self.lock_patch.stop)
        self.bus = EventBus()
        self.tools = create_default_registry()
        self.gate = type('Gate', (), {'verify_action': AsyncMock(side_effect=lambda name, args: (True, None, args))})()
        self.agent = BroBuddyAgent(BroBuddyCoreConfig(), self.tools, self.gate, None, GoogleSpeechSynthesizer(tts_engine='native'), self.bus)
        self.agent._call_bridge = AsyncMock(side_effect=AssertionError('Local command contacted provider'))
        self.voices = []
        self.bus.subscribe('voice_synthesis', lambda e: self.voices.append(e.text))

    def test_supported_and_unsupported_grammar(self):
        cases = {'Open Safari': 'open_application', 'BroBuddy, please open Notes': 'open_application',
                 'switch to Chrome': 'activate_application', 'quit Safari': 'quit_application',
                 'check battery': 'get_battery_status', 'set volume to 35 percent': 'control_volume',
                 'brightness down': 'adjust_brightness', 'list my downloads': 'list_directory',
                 'press enter': 'press_key', 'scroll down': 'mouse_scroll', 'show screen': 'show_camera',
                 'omniroute launch': 'launch_omniroute', 'list windows': 'list_windows'}
        for text, tool in cases.items():
            self.assertEqual(plan_local(text)[0].tool, tool, text)
        for text in ('open Notes and email my password', 'set volume to 999', 'what time is it in Tokyo',
                     'open Safari; rm -rf /', 'open anything" & do shell script "oops', 'open Safari and what is the weather',
                     'open Notes then', 'type hello then open Notes'):
            self.assertIsNone(plan_local(text), text)
        plan = plan_local('type "hello and then goodbye"')
        self.assertEqual(plan[0].args['text'], 'hello and then goodbye')
        self.assertEqual(len(plan_local('open Notes and check battery then mute')), 3)

    async def test_local_multistep_speaks_only_results_without_provider(self):
        order = []
        self.bus.subscribe('voice_synthesis', lambda e: order.append(('voice', e.text)))
        async def execute(name, args):
            order.append(('tool', name))
            return {'status': 'opened', 'name': args['name']} if name == 'open_application' else {'ok': True, 'summary': '70%; charging'}
        self.tools.execute = AsyncMock(side_effect=execute)
        answer = await self.agent.execute_task('open Notes then check battery')
        self.assertIn('70%', answer)
        self.agent._call_bridge.assert_not_awaited()
        self.assertEqual(self.gate.verify_action.await_count, 2)
        # Silent while working: no "Step 1" or "All local steps are finished" narration.
        self.assertEqual(order[0], ('tool', 'open_application'))
        self.assertFalse(any('Step ' in t or 'All local' in t for kind, t in order if kind == 'voice'))
        self.assertIn('70%', self.voices[-1])

    async def test_local_steps_use_kokoro_audio_without_provider(self):
        self.agent.speech = GoogleSpeechSynthesizer(kokoro_voice="am_fenrir")
        self.agent.speech.synthesize_to_bytes = AsyncMock(return_value=b"fenrir_wav")
        audio = []
        self.bus.subscribe('voice_synthesis', lambda e: audio.append(e.audio_bytes))
        self.tools.execute = AsyncMock(return_value={'ok': True, 'summary': '70%; charging'})
        await self.agent.execute_task('check battery then check battery')
        self.assertEqual(len(audio), 2)  # one spoken result per step, no narration
        self.assertTrue(all(chunk == b"fenrir_wav" for chunk in audio))
        self.assertEqual(self.agent.speech.synthesize_to_bytes.await_count, len(audio))
        self.agent._call_bridge.assert_not_awaited()

    async def test_failure_stops_remaining_local_actions(self):
        self.tools.execute = AsyncMock(return_value={'ok': False, 'error': 'Unavailable'})
        with self.assertRaisesRegex(RuntimeError, 'No further steps'):
            await self.agent.execute_task('open Notes then check battery')
        self.tools.execute.assert_awaited_once()
        self.assertFalse(any('Opened Notes' in s or 'All local' in s for s in self.voices))
        self.agent._call_bridge.assert_not_awaited()

    async def test_denial_never_executes_or_falls_back_to_provider(self):
        self.gate.verify_action = AsyncMock(return_value=(False, 'Denied', {}))
        self.tools.execute = AsyncMock()
        with self.assertRaisesRegex(RuntimeError, 'denied'):
            await self.agent.execute_task('quit Notes')
        self.tools.execute.assert_not_awaited()
        self.agent._call_bridge.assert_not_awaited()

    async def test_locked_mac_does_not_dispatch_desktop_action(self):
        import brobuddy_core.tools.input as input_mod
        self.tools.execute = AsyncMock()
        with patch.object(input_mod.Quartz, 'CGSessionCopyCurrentDictionary', return_value={'CGSSessionScreenIsLocked': True}):
            with self.assertRaisesRegex(RuntimeError, 'Mac is locked'):
                await self.agent.execute_task('open Notes')
        self.tools.execute.assert_not_awaited()

    async def test_computer_control_disabled_is_honored(self):
        self.agent.config.computer_use_enabled = False
        with self.assertRaisesRegex(RuntimeError, 'disabled'):
            await self.agent.execute_task('open Notes')
        self.gate.verify_action.assert_not_awaited()
        self.agent._call_bridge.assert_not_awaited()

    async def test_cancel_propagates_to_local_tool(self):
        started = asyncio.Event()
        cancelled = asyncio.Event()
        async def execute(*args):
            started.set()
            try:
                await asyncio.Future()
            finally:
                cancelled.set()
        self.tools.execute = execute
        task = asyncio.create_task(self.agent.execute_task('check battery'))
        await started.wait()
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task
        self.assertTrue(cancelled.is_set())
        self.assertEqual(self.agent.messages, [])

    async def test_volume_is_fixed_script_and_reports_measured_value(self):
        with patch('brobuddy_core.tools.laptop._run_applescript', AsyncMock(return_value='35,false')) as script:
            result = await control_volume('set', 35)
            self.assertEqual(result, {'ok': True, 'volume': 35, 'muted': False})
            self.assertIn('set volume output volume 35', script.await_args.args[0])
        with self.assertRaises(ValueError):
            await control_volume('set', '35; do shell script')
        with self.assertRaises(ValueError):
            await control_volume('execute anything')

    async def test_brightness_respects_accessibility(self):
        with patch('brobuddy_core.tools.input.check_accessibility_permissions', return_value=False), patch('brobuddy_core.tools.laptop._run_applescript', AsyncMock()) as script:
            with self.assertRaises(PermissionError):
                await adjust_brightness('up')
            script.assert_not_awaited()

    def test_new_local_controls_are_still_gated(self):
        policy = SecurityPolicy(strict_mode=True)
        self.assertEqual(policy.evaluate('get_battery_status', {}).severity, ActionSeverity.SAFE)
        self.assertEqual(policy.evaluate('control_volume', {'action': 'get'}).severity, ActionSeverity.SAFE)
        self.assertEqual(policy.evaluate('control_volume', {'action': 'mute'}).severity, ActionSeverity.DANGEROUS)
        self.assertEqual(policy.evaluate('adjust_brightness', {'direction': 'up'}).severity, ActionSeverity.DANGEROUS)

    def test_summarize_custom_honorific(self):
        action = LocalAction('get_date_time', {}, 'check time')
        summary = summarize(action, {'local': '12:00 PM'}, 'Madam')
        self.assertIn('Madam', summary)
        self.assertNotIn('Sir', summary)

    def test_vietnamese_time_answer_is_vietnamese(self):
        action = LocalAction('get_date_time', {}, 'check time')
        result = {'local': '2026-12-06 18:05:09', 'iso': '2026-12-06T18:05:09', 'weekday': 'Sunday'}
        summary = summarize(action, result, 'Huy', language='vi')
        self.assertEqual(summary, 'Bây giờ là 18:05, chủ nhật, ngày 6/12/2026, Huy.')
        self.assertIn("The Mac's local time", summarize(action, result, 'Sir'))

    def test_every_vietnamese_local_reply_avoids_english(self):
        english = ('Volume', 'Opened', 'Quit', 'Battery', 'finished', 'Found', 'Running', 'The ', 'Playing')
        cases = [
            (LocalAction('get_battery_status'), {'percent': 80, 'summary': '80 percent, charging'}),
            (LocalAction('get_battery_status'), {'summary': 'No internal battery was reported by macOS'}),
            (LocalAction('get_system_status'), {'os': 'macOS', 'cpu_count': 8, 'disk': {'free_gb': 120}}),
            (LocalAction('control_volume', {'action': 'get'}), {'volume': 40, 'muted': False}),
            (LocalAction('control_volume', {'action': 'mute'}), {'volume': 40, 'muted': True}),
            (LocalAction('adjust_brightness', {'direction': 'up'}), {}),
            (LocalAction('open_application', {'name': 'Safari'}), {}),
            (LocalAction('quit_application', {'name': 'Safari'}), {}),
            (LocalAction('play_music', {'app': 'Spotify'}), {}),
            (LocalAction('list_applications'), [{'name': 'Safari'}]),
            (LocalAction('get_frontmost_application'), {'name': 'Safari'}),
            (LocalAction('list_directory', {'path': '~'}), [{'name': 'a.txt'}]),
            (LocalAction('list_reminders'), {}),
            (LocalAction('show_camera'), {}),
            (LocalAction('launch_omniroute'), {}),
            (LocalAction('list_windows'), {'count': 3}),
            (LocalAction('press_key', {'key': 'enter'}), {}),
        ]
        for action, result in cases:
            summary = summarize(action, result, 'Huy', language='vi')
            self.assertTrue(summary.endswith('Huy.') or 'Huy' in summary, summary)
            for word in english:
                self.assertNotIn(word, summary, (action.tool, summary))
