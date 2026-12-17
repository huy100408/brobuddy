"""
Automated unit tests for voice synthesis and wake-word listener.
"""

import unittest
from unittest.mock import AsyncMock, Mock, patch
from brobuddy_core.voice.listener import VoiceListener
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer


class TestVoice(unittest.IsolatedAsyncioTestCase):

    async def test_stream_yields_before_synthesizing_remaining_chunks(self):
        speech = GoogleSpeechSynthesizer()
        speech.split_sentences = lambda text: ["first", "second"]
        speech.synthesize_to_bytes = AsyncMock(side_effect=[b"one", b"two"])
        stream = speech.synthesize_stream("text")
        self.assertEqual(await anext(stream), b"one")
        self.assertEqual(speech.synthesize_to_bytes.await_count, 1)
        self.assertEqual(await anext(stream), b"two")
        await stream.aclose()

    async def test_selected_voice_updates_existing_kokoro_engine(self):
        speech = GoogleSpeechSynthesizer(kokoro_voice="am_fenrir")
        engine = Mock()
        engine.preload = AsyncMock(return_value=True)
        engine.synthesize_many_to_wav = AsyncMock(return_value=[b"fenrir_wav"])
        speech._kokoro = engine
        with patch("brobuddy_core.voice.kokoro_engine.is_kokoro_available", return_value=True):
            self.assertTrue(await speech.preload())
            engine.set_voice.assert_called_with("am_fenrir")
            self.assertEqual(await speech.synthesize_to_bytes("Checking now, Sir."), b"fenrir_wav")
            engine.set_voice.assert_called_with("am_fenrir")
            speech.kokoro_voice = "am_michael"
            await speech.synthesize_to_bytes("Ready.")
            engine.set_voice.assert_called_with("am_michael")

    def test_wake_word_detection(self) -> None:
        listener = VoiceListener(wake_words=["hey brobuddy", "brobuddy"])

        self.assertTrue(listener.is_wake_word("Hey BroBuddy, what is the weather?"))
        self.assertTrue(listener.is_wake_word("brobuddy open terminal"))
        self.assertTrue(listener.is_wake_word("Could you please help me, BroBuddy?"))
        self.assertFalse(listener.is_wake_word("Hello computer"))

    def test_command_extraction(self) -> None:
        listener = VoiceListener(wake_words=["hey brobuddy", "brobuddy"])

        cmd1 = listener.extract_command("Hey BroBuddy, open Safari")
        self.assertEqual(cmd1, "open Safari")

        cmd2 = listener.extract_command("BroBuddy: list my files")
        self.assertEqual(cmd2, "list my files")

    def test_strip_speech_markup_drops_asterisks(self) -> None:
        strip = GoogleSpeechSynthesizer.strip_speech_markup
        self.assertEqual(strip("Hello **sir**, I am ready."), "Hello sir, I am ready.")
        self.assertEqual(strip("*bold* and **strong**"), "bold and strong")
        chunks = GoogleSpeechSynthesizer.split_sentences("**Status:** all systems go.")
        self.assertTrue(chunks)
        self.assertNotIn("*", "".join(chunks))


if __name__ == "__main__":
    unittest.main()
