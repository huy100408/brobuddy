"""
Local neural TTS via Kokoro-82M (Apache-2.0, hexgrad/kokoro).

Kokoro delivers near-human English narration locally with no API key:
  - 82M params, 24 kHz output, ~300MB weights on first run
  - Best voices: 'af_heart' (warm female US, grade A), 'af_bella' (alternate)

Kokoro has NO Vietnamese voice, so this engine only serves language 'en'.
Vietnamese uses VieNeu-TTS, then Fish Audio, via the chain in speech.py. Everything here degrades gracefully: missing dependency,
missing weights, or offline all return b"" / False so callers fall back.

Requires (install once on the Mac):
  pip install kokoro soundfile
  brew install espeak-ng        # English G2P fallback
"""

from __future__ import annotations

import asyncio
import io
import os
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from typing import List, Optional

from brobuddy_core.i18n import normalize_language

# Grade-A English voices, best first.
KOKORO_VOICES_EN = ("af_heart", "af_bella", "af_nicole", "am_fenrir")
DEFAULT_KOKORO_VOICE = "af_heart"
KOKORO_SAMPLE_RATE = 24000
# Timed-out/cancelled async callers must not run the model concurrently.
_SYNTHESIS_WORKER = ThreadPoolExecutor(max_workers=1, thread_name_prefix="brobuddy-tts")


def is_kokoro_available() -> bool:
    """True when the kokoro + soundfile stack imports cleanly."""
    try:
        import kokoro  # noqa: F401
        import soundfile  # noqa: F401
        return True
    except Exception:
        return False


class KokoroEngine:
    """Lazy Kokoro pipeline holder. Loads weights once, then reuses them.

    First synthesis downloads ~300MB weights and warms up the model
    (slow). Call :meth:`preload` at startup so the first real utterance
    doesn't pay that cost on the critical path.
    """

    def __init__(self, voice: str = DEFAULT_KOKORO_VOICE, speed: float = 1.0) -> None:
        self.voice = voice if voice in KOKORO_VOICES_EN else DEFAULT_KOKORO_VOICE
        self.speed = max(0.5, min(2.0, speed))
        self._pipeline: Optional[object] = None
        self._pipeline_error: Optional[str] = None
        self._prewarmed = False

    def set_voice(self, voice: str) -> None:
        if voice in KOKORO_VOICES_EN:
            self.voice = voice

    def _load_pipeline(self) -> bool:
        if self._pipeline is not None:
            return True
        if self._pipeline_error is not None:
            return False
        try:
            os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
            # Idle down CPU threads so synthesis doesn't fight the mic/VAD path.
            os.environ.setdefault("OMP_NUM_THREADS", "4")
            os.environ.setdefault("MKL_NUM_THREADS", "4")
            from kokoro import KPipeline
            self._pipeline = KPipeline(lang_code="a")
            return True
        except Exception as exc:
            self._pipeline_error = str(exc)[:200]
            return False

    async def preload(self) -> bool:
        """Load weights + synthesize a short silent-ish warmup off the hot path.

        Returns True when the pipeline is ready for low-latency synthesis.
        Safe to call at server startup; never raises.
        """
        if self._prewarmed:
            return self._pipeline is not None
        try:
            loop = asyncio.get_running_loop()
            ok = await loop.run_in_executor(_SYNTHESIS_WORKER, self._load_pipeline)
            if not ok:
                return False
            # Warmup: run one tiny synthesis so model graphs/kernels compile now.
            await loop.run_in_executor(_SYNTHESIS_WORKER, self._synthesize_sync, "Ready.")
            self._prewarmed = True
            return True
        except Exception:
            return False

    async def synthesize_to_wav(self, text: str) -> bytes:
        """Synthesize English text to WAV bytes (24kHz mono). b"" on any failure."""
        clean = " ".join((text or "").split())
        if not clean:
            return b""
        loop = asyncio.get_running_loop()
        return await loop.run_in_executor(_SYNTHESIS_WORKER, self._synthesize_sync, clean)

    def _synthesize_sync(self, text: str) -> bytes:
        if not is_kokoro_available() or not self._load_pipeline():
            return b""
        try:
            import soundfile as sf
            assert self._pipeline is not None
            chunks: List[bytes] = []
            # Bundle short utterances (Kokoro is weak under ~10 tokens).
            generator = self._pipeline(text, voice=self.voice, speed=self.speed)
            for _, _, audio in generator:
                buf = io.BytesIO()
                sf.write(buf, audio, KOKORO_SAMPLE_RATE, format="WAV")
                chunks.append(buf.getvalue())
            return _concat_wav(chunks)
        except Exception:
            return b""

    def synthesize_many_sync(self, texts: List[str]) -> List[bytes]:
        """Synthesize several chunks with ONE pipeline pass per chunk, no
        per-chunk executor hop. Returns parallel list of WAV bytes."""
        if not is_kokoro_available() or not self._load_pipeline():
            return [b""] * len(texts)
        try:
            import soundfile as sf
            assert self._pipeline is not None
            out: List[bytes] = []
            for text in texts:
                clean = " ".join((text or "").split())
                if not clean:
                    out.append(b"")
                    continue
                chunks: List[bytes] = []
                try:
                    for _, _, audio in self._pipeline(clean, voice=self.voice, speed=self.speed):
                        buf = io.BytesIO()
                        sf.write(buf, audio, KOKORO_SAMPLE_RATE, format="WAV")
                        chunks.append(buf.getvalue())
                    out.append(_concat_wav(chunks))
                except Exception:
                    out.append(b"")
            return out
        except Exception:
            return [b""] * len(texts)

    async def synthesize_many_to_wav(self, texts: List[str]) -> List[bytes]:
        """Async wrapper: all chunks synthesized in a single executor call."""
        if not texts:
            return []
        loop = asyncio.get_running_loop()
        return await loop.run_in_executor(_SYNTHESIS_WORKER, self.synthesize_many_sync, list(texts))

    async def synthesize_to_mp3(self, text: str) -> bytes:
        """Synthesize to WAV bytes (native, no ffmpeg subprocess).

        Kept under the old name for callers; output is 24kHz mono WAV which
        iOS AVAudioPlayer and afplay both play directly. Dropping the
        ffmpeg round-trip (two temp files + process spawn per utterance)
        removes the biggest per-utterance latency after model inference.
        """
        return await self.synthesize_to_wav(text)


def _concat_wav(chunks: List[bytes]) -> bytes:
    """Concatenate same-format WAV chunks by joining raw PCM frames."""
    if not chunks:
        return b""
    if len(chunks) == 1:
        return chunks[0]
    try:
        import soundfile as sf
        frames = []
        for c in chunks:
            data, _ = sf.read(io.BytesIO(c), dtype="int16")
            frames.append(data)
        import numpy as _np
        joined = _np.concatenate(frames, axis=0)
        buf = io.BytesIO()
        sf.write(buf, joined, KOKORO_SAMPLE_RATE, format="WAV")
        return buf.getvalue()
    except Exception:
        return chunks[0]


def _wav_to_mp3_sync(wav_bytes: bytes) -> bytes:
    try:
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as fin, \
             tempfile.NamedTemporaryFile(suffix=".mp3", delete=False) as fout:
            fin.write(wav_bytes)
            in_path, out_path = fin.name, fout.name
        try:
            proc = subprocess.run(
                ["ffmpeg", "-y", "-loglevel", "error", "-i", in_path,
                 "-codec:a", "libmp3lame", "-b:a", "128k", out_path],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60,
            )
            if proc.returncode == 0 and os.path.getsize(out_path) > 1024:
                with open(out_path, "rb") as f:
                    return f.read()
        finally:
            for p in (in_path, out_path):
                try:
                    os.unlink(p)
                except OSError:
                    pass
    except Exception:
        pass
    return b""


def split_for_kokoro(text: str, max_chars: int = 400) -> List[str]:
    """Chunk long text into Kokoro's goldilocks range (~100-200 tokens)."""
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
    chunks = GoogleSpeechSynthesizer.split_sentences(text)
    bundled: List[str] = []
    current = ""
    for c in chunks:
        candidate = f"{current} {c}".strip() if current else c
        if len(candidate) > max_chars and current:
            bundled.append(current)
            current = c
        else:
            current = candidate
    if current:
        bundled.append(current)
    return bundled or [text]


__all__ = [
    "KOKORO_VOICES_EN",
    "DEFAULT_KOKORO_VOICE",
    "KOKORO_SAMPLE_RATE",
    "KokoroEngine",
    "is_kokoro_available",
    "split_for_kokoro",
]
