"""WAV decoding for the whisper.cpp transcriber."""

import io
import unittest
import wave

import numpy as np

from brobuddy_core.voice.transcription import wav_to_16k_mono


def _wav(samples: np.ndarray, rate: int, channels: int) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wf:
        wf.setnchannels(channels)
        wf.setsampwidth(2)
        wf.setframerate(rate)
        wf.writeframes(samples.astype("<i2").tobytes())
    return buf.getvalue()


class TestWavTo16kMono(unittest.TestCase):
    def test_stereo_44k_downmixed_and_resampled(self):
        left = np.full(44100, 16384, np.int16)  # 1 s at 0.5
        right = np.zeros(44100, np.int16)
        audio = wav_to_16k_mono(_wav(np.column_stack([left, right]).ravel(), 44100, 2))
        self.assertEqual(audio.dtype, np.float32)
        self.assertAlmostEqual(len(audio), 16000, delta=1)
        self.assertAlmostEqual(float(audio.mean()), 0.25, places=3)

    def test_16k_mono_passthrough(self):
        audio = wav_to_16k_mono(_wav(np.full(1600, -32768, np.int16), 16000, 1))
        self.assertEqual(len(audio), 1600)
        self.assertEqual(float(audio[0]), -1.0)


if __name__ == "__main__":
    unittest.main()


class TestNoCloudFallback(unittest.TestCase):
    def test_missing_whisper_raises_and_never_touches_the_network(self):
        import asyncio
        import sys
        import types
        from unittest import mock

        from brobuddy_core.voice import transcription as tr

        def boom(*a, **k):
            raise AssertionError("cloud speech recognition was attempted")

        fake = types.SimpleNamespace(Recognizer=boom, AudioFile=boom, recognize_google=boom)
        wav = _wav(np.full(16000, 1000, np.int16), 16000, 1)
        with mock.patch.dict(sys.modules, {"speech_recognition": fake}), \
                mock.patch.object(tr, "_whisper", return_value=None):
            self.assertFalse(hasattr(tr, "sr"))
            with self.assertRaises(tr.WhisperUnavailableError) as ctx:
                asyncio.run(tr.SpeechTranscriber("en-US").transcribe_wav_bytes(wav))
            self.assertIn("Settings", str(ctx.exception))
            with self.assertRaises(tr.WhisperUnavailableError) as ctx:
                asyncio.run(tr.SpeechTranscriber("vi-VN").transcribe_wav_bytes(wav, language="vi"))
            self.assertIn("Chưa có mô hình nhận giọng nói", str(ctx.exception))
