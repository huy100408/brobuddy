"""Local VieNeu-TTS Vietnamese voice: sidecar process protocol, failure handling and routing."""
import asyncio
import io
import os
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
from brobuddy_core.voice.vieneu_engine import DEFAULT_VI_VOICE, VieNeuEngine, VieNeuError

WORKER = Path(__file__).parents[1] / "src/brobuddy_core/voice/vieneu_worker.py"
WAV = b"RIFF" + bytes(4) + b"WAVE" + bytes(40)

# Stands in for the real `vieneu` package: prints noise to stdout like real libraries do.
FAKE_VIENEU = textwrap.dedent("""
    import numpy as np, os
    class Vieneu:
        sample_rate = 48000
        def __init__(self, *a, **k):
            self.opts = k
            print("loading model... noise on stdout")
        def infer(self, text, voice=None, **k):
            print("progress 100% noise on stdout")
            if text == "crash":
                os._exit(3)
            if text == "fail":
                raise RuntimeError("synthesis failed")
            if text.startswith("slow"):
                import time; time.sleep(1.0)
            with open(os.environ["FAKE_VIENEU_LOG"] + ".opts", "w") as opts:
                opts.write(repr(sorted(self.opts.items())))
            with open(os.environ["FAKE_VIENEU_LOG"], "a", encoding="utf-8") as log:
                log.write(f"{voice}|{text}\\n")
            return np.zeros(480 * len(text), dtype=np.float32)  # length identifies the text
""")


class VieNeuEngineTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        (root / "vieneu").mkdir()
        (root / "vieneu/__init__.py").write_text(FAKE_VIENEU)
        self.log = root / "calls.log"
        self.env = {"PYTHONPATH": str(root), "FAKE_VIENEU_LOG": str(self.log)}
        self.engine = VieNeuEngine(python=sys.executable, worker=WORKER, env=self.env, request_timeout=20)

    async def asyncTearDown(self):
        await self.engine.close()
        self.tmp.cleanup()

    async def test_synthesizes_wav_with_hai_dang_despite_stdout_noise(self):
        self.assertEqual(DEFAULT_VI_VOICE, "Hải Đăng")
        self.assertTrue(await self.engine.preload())
        self.assertTrue(self.engine.ready)
        audio = await self.engine.synthesize("Xin chào anh")
        self.assertEqual(audio[:4], b"RIFF")
        self.assertEqual(audio[8:12], b"WAVE")
        self.assertEqual(self.log.read_text(encoding="utf-8"), "Hải Đăng|Xin chào anh\n")

    async def test_failed_line_raises_but_worker_keeps_serving(self):
        with self.assertRaises(VieNeuError):
            await self.engine.synthesize("fail")
        self.assertEqual((await self.engine.synthesize("lại"))[:4], b"RIFF")

    async def test_crashed_worker_restarts_on_next_request(self):
        with self.assertRaises(VieNeuError):
            await self.engine.synthesize("crash")
        self.assertFalse(self.engine.ready)
        self.assertEqual((await self.engine.synthesize("sau khi khởi động lại"))[:4], b"RIFF")

    async def test_concurrent_requests_are_serialized(self):
        results = await asyncio.gather(*(self.engine.synthesize(f"câu {i}") for i in range(4)))
        self.assertTrue(all(r[:4] == b"RIFF" for r in results))
        self.assertEqual(len(self.log.read_text(encoding="utf-8").splitlines()), 4)

    async def test_cancelled_request_never_leaks_audio_into_the_next(self):
        # A caller timing out mid-render must not shift every later reply by one.
        with self.assertRaises(asyncio.TimeoutError):
            await asyncio.wait_for(self.engine.synthesize("slow câu dài"), 0.3)
        reply = await self.engine.synthesize("ngắn")
        frames = (len(reply) - 44) // 2
        self.assertEqual(frames, 480 * len("ngắn"))

    async def test_worker_uses_the_fast_int8_model_by_default(self):
        await self.engine.synthesize("xin chào")
        self.assertIn("('precision', 'int8')", Path(str(self.log) + ".opts").read_text())

    def test_worker_ignores_inherited_python_path(self):
        # The voice environment must see only its own packages, never the server's.
        with patch.dict(os.environ, {"PYTHONPATH": "/server/src", "PYTHONHOME": "/x"}):
            child = VieNeuEngine(python=sys.executable, worker=WORKER)._child_env()
            self.assertNotIn("PYTHONPATH", child)
            self.assertNotIn("PYTHONHOME", child)
            self.assertEqual(self.engine._child_env()["PYTHONPATH"], self.env["PYTHONPATH"])

    def test_missing_sidecar_environment_is_unavailable(self):
        engine = VieNeuEngine(python="/nonexistent/python3", worker=WORKER)
        self.assertFalse(engine.available())

    def test_default_location_is_next_to_the_install(self):
        with patch.dict(os.environ, {}, clear=False):
            os.environ.pop("BROBUDDY_VIENEU_PYTHON", None)
            expected = Path(__file__).parents[2] / ".venv-vieneu/bin/python3"
            self.assertEqual(VieNeuEngine.default_python(), expected)


class VietnameseRoutingTests(unittest.IsolatedAsyncioTestCase):
    def _speech(self, vieneu):
        speech = GoogleSpeechSynthesizer()
        speech.voice_cache_dir = None
        speech.fish_key_loader = lambda: "test-key"
        speech.vieneu = vieneu
        return speech

    async def test_vietnamese_prefers_local_vieneu_over_fish(self):
        vieneu = AsyncMock()
        vieneu.available = lambda: True
        vieneu.synthesize = AsyncMock(return_value=WAV)
        with patch("brobuddy_core.voice.fish.synthesize_fish", AsyncMock(return_value=b"fish")) as fish:
            audios = await self._speech(vieneu).synthesize_chunks(["Năm 2026."], language="vi")
        self.assertEqual(audios, [WAV])
        vieneu.synthesize.assert_awaited_once_with("Năm hai nghìn không trăm hai mươi sáu.")
        fish.assert_not_awaited()

    async def test_vieneu_failure_falls_back_to_fish(self):
        vieneu = AsyncMock()
        vieneu.available = lambda: True
        vieneu.synthesize = AsyncMock(side_effect=VieNeuError("down"))
        with patch("brobuddy_core.voice.fish.synthesize_fish", AsyncMock(return_value=b"fish")) as fish:
            audios = await self._speech(vieneu).synthesize_chunks(["Xin chào"], language="vi")
        self.assertEqual(audios, [b"fish"])
        fish.assert_awaited_once()

    async def test_english_never_uses_vieneu(self):
        vieneu = AsyncMock()
        vieneu.available = lambda: True
        speech = self._speech(vieneu)
        speech.tts_engine = "native"
        await speech.synthesize_chunks(["Hello"], language="en")
        vieneu.synthesize.assert_not_awaited()

    async def test_startup_greeting_is_cached_in_the_local_voice(self):
        # Cold start: the model is still loading, so the first greeting falls back,
        # but a Hải Đăng copy is rendered for every later startup.
        with tempfile.TemporaryDirectory() as cache:
            vieneu = AsyncMock()
            vieneu.available = lambda: True
            vieneu.ready = False
            vieneu.synthesize = AsyncMock(return_value=WAV)
            speech = self._speech(vieneu)
            speech.voice_cache_dir = Path(cache)
            with patch("brobuddy_core.voice.fish.synthesize_fish", AsyncMock(return_value=b"fish")):
                self.assertEqual(await speech.synthesize_startup("Xin chào, Huy.", language="vi"), b"fish")
                await speech.wait_for_greeting_cache()
                vieneu.ready = True
                self.assertEqual(await speech.synthesize_startup("Xin chào, Huy.", language="vi"), WAV)
                vieneu.ready = False  # still served from disk while the model reloads
                self.assertEqual(await speech.synthesize_startup("Xin chào, Huy.", language="vi"), WAV)
            vieneu.synthesize.assert_awaited_once()

    async def test_startup_fallback_never_starts_a_second_voice_worker(self):
        vieneu = AsyncMock()
        vieneu.available = lambda: True
        vieneu.ready = False
        speech = self._speech(vieneu)
        speech.fish_key_loader = None
        speech.voice_cache_dir = None
        with patch("brobuddy_core.voice.vieneu_engine.VieNeuEngine.available", lambda self: True), \
                patch("brobuddy_core.voice.vieneu_engine.VieNeuEngine.synthesize", AsyncMock(return_value=WAV)) as spawned:
            await speech.synthesize_startup("Xin chào", language="vi")
        spawned.assert_not_awaited()

    async def test_startup_uses_vieneu_only_when_already_warm(self):
        vieneu = AsyncMock()
        vieneu.available = lambda: True
        vieneu.ready = True
        vieneu.synthesize = AsyncMock(return_value=WAV)
        self.assertEqual(await self._speech(vieneu).synthesize_startup("Chào anh", language="vi"), WAV)
        vieneu.ready = False
        with patch("brobuddy_core.voice.fish.synthesize_fish", AsyncMock(return_value=b"fish")):
            self.assertEqual(await self._speech(vieneu).synthesize_startup("Chào anh", language="vi"), b"fish")


if __name__ == "__main__":
    unittest.main()
