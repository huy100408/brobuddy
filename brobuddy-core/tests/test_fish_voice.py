"""Fish transport uses a fixed host, bounded requests, and sanitized failures."""
import asyncio
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

from brobuddy_core.voice.fish import FishSpeechError, synthesize_fish
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer

WAV = b"RIFF" + bytes(4) + b"WAVE" + bytes(40)


class TestFishVoice(unittest.IsolatedAsyncioTestCase):
    async def test_fixed_destination_headers_payload_and_audio(self):
        response = MagicMock(status=200)
        async def chunks(size):
            yield WAV
        response.content.iter_chunked = chunks
        request = MagicMock()
        request.__aenter__ = AsyncMock(return_value=response)
        session = MagicMock()
        session.post.return_value = request
        context = MagicMock()
        context.__aenter__ = AsyncMock(return_value=session)
        with patch('brobuddy_core.voice.fish.aiohttp.ClientSession', return_value=context):
            audio = await synthesize_fish('Hello', lambda: 'test-fish-key', model='s2.1-pro-free', reference_id='a'*32)
        self.assertEqual(audio, WAV)
        args, kwargs = session.post.call_args
        self.assertEqual(args[0], 'https://api.fish.audio/v1/tts')
        self.assertFalse(kwargs['allow_redirects'])
        self.assertEqual(kwargs['headers']['model'], 's2.1-pro-free')
        self.assertEqual(kwargs['json'], {'text': 'Hello', 'reference_id': 'a'*32, 'format': 'wav'})

    async def test_http_failure_never_leaks_response_or_key(self):
        response = MagicMock(status=401)
        request = MagicMock()
        request.__aenter__ = AsyncMock(return_value=response)
        session = MagicMock()
        session.post.return_value = request
        context = MagicMock()
        context.__aenter__ = AsyncMock(return_value=session)
        with patch('brobuddy_core.voice.fish.aiohttp.ClientSession', return_value=context):
            with self.assertRaisesRegex(FishSpeechError, r'HTTP 401') as err:
                await synthesize_fish('Hello', lambda: 'never-leak-this', model='s2.1-pro-free', reference_id='a'*32)
        self.assertNotIn('never-leak-this', str(err.exception))
        response.text.assert_not_called()

    async def test_fish_selection_routes_to_fish_and_kokoro_never_does(self):
        speech = GoogleSpeechSynthesizer(tts_engine='fish')
        speech.fish_key_loader = lambda: 'test-key'
        with patch('brobuddy_core.voice.fish.synthesize_fish', AsyncMock(return_value=WAV)) as fish:
            self.assertEqual(await speech.synthesize_to_bytes('**Hello**'), WAV)
            fish.assert_awaited_once()
            self.assertEqual(fish.await_args.args[0], 'Hello')
            speech.tts_engine = 'kokoro'
            with patch('brobuddy_core.voice.kokoro_engine.is_kokoro_available', return_value=False):
                self.assertEqual(await speech.synthesize_to_bytes('Local only'), b'')
            self.assertEqual(fish.await_count, 1)

    async def test_cancellation_is_not_swallowed(self):
        speech = GoogleSpeechSynthesizer(tts_engine='fish')
        speech.fish_key_loader = lambda: 'test-key'
        with patch('brobuddy_core.voice.fish.synthesize_fish', AsyncMock(side_effect=asyncio.CancelledError)):
            with self.assertRaises(asyncio.CancelledError):
                await speech.synthesize_to_bytes('Hello')

    async def test_vietnamese_payload_declares_language_and_stable_quality(self):
        response = MagicMock(status=200)
        async def chunks(size):
            yield WAV
        response.content.iter_chunked = chunks
        request = MagicMock()
        request.__aenter__ = AsyncMock(return_value=response)
        session = MagicMock()
        session.post.return_value = request
        context = MagicMock()
        context.__aenter__ = AsyncMock(return_value=session)
        with patch('brobuddy_core.voice.fish.aiohttp.ClientSession', return_value=context):
            await synthesize_fish('Xin chào', lambda: 'test-fish-key', model='s2.1-pro-free',
                                  reference_id='b'*32, language='vi')
        self.assertEqual(session.post.call_args.kwargs['json'], {
            'text': 'Xin chào', 'reference_id': 'b'*32, 'format': 'wav', 'language': 'vi', 'latency': 'normal'})

    async def test_vietnamese_reply_is_spelled_out_before_fish(self):
        speech = GoogleSpeechSynthesizer(tts_engine='kokoro')
        speech.fish_key_loader = lambda: 'test-key'
        speech.vieneu = None  # Fish path only; the local voice has its own tests
        with patch('brobuddy_core.voice.fish.synthesize_fish', AsyncMock(return_value=WAV)) as fish:
            await speech.synthesize_to_bytes('Năm **2026**, 14:30.', language='vi')
        self.assertEqual(fish.await_args.args[0], 'Năm hai nghìn không trăm hai mươi sáu, mười bốn giờ ba mươi phút.')
        self.assertEqual(fish.await_args.kwargs['language'], 'vi')

    async def test_vietnamese_startup_is_spelled_out(self):
        speech = GoogleSpeechSynthesizer()
        speech.fish_key_loader = lambda: 'test-key'
        speech.vieneu = None
        with patch('brobuddy_core.voice.fish.synthesize_fish', AsyncMock(return_value=WAV)) as fish:
            await speech.synthesize_startup('Hôm nay 6/12', language='vi')
        self.assertEqual(fish.await_args.args[0], 'Hôm nay ngày sáu tháng mười hai')
        self.assertEqual(fish.await_args.kwargs['language'], 'vi')

    async def test_vietnamese_system_voice_is_spelled_out(self):
        process = MagicMock()
        process.wait = AsyncMock(return_value=0)
        with patch('brobuddy_core.voice.speech.sys.platform', 'darwin'), patch(
                'brobuddy_core.voice.speech.asyncio.create_subprocess_exec', AsyncMock(return_value=process)) as run:
            await GoogleSpeechSynthesizer().speak_macos_native('Năm 2026', 'vi')
        self.assertEqual(run.await_args.args[:4], ('/usr/bin/say', '-v', 'Linh', 'Năm hai nghìn không trăm hai mươi sáu'))
