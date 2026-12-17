"""
Selectable Kokoro / Fish Audio / VieNeu TTS synthesis and macOS playback pipeline.

Kokoro-82M provides local English narration; VieNeu-TTS (voice "Hải Đăng") provides
local Vietnamese; Fish Audio is an explicit cloud opt-in. Selecting Kokoro never calls Fish. If synthesis is unavailable,
callers can fall back to native OS speech (/usr/bin/say, AVSpeechSynthesizer).

Latency design:
  - Pipeline weights load once and are prewarmed at server startup
    (KokoroEngine.preload), so first-utterance cost is paid off-path.
  - Long replies synthesize per sentence-chunk in ONE executor hop
    (synthesize_many_to_wav) instead of one hop per chunk.
  - Playback streams: the first chunk plays while the rest render.

Requires (install once on the Mac):
  pip install kokoro soundfile
  brew install espeak-ng        # English G2P fallback
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import AsyncIterator, List, Optional

from brobuddy_core.i18n import normalize_language

logger = logging.getLogger("brobuddy.voice.speech")
from brobuddy_core.voice.vi_text import normalize_vietnamese_speech
from brobuddy_core.branding import support_dir

try:
    import pygame  # type: ignore
except ImportError:
    pygame = None  # type: ignore

DEFAULT_KOKORO_VOICE = "af_heart"


class GoogleSpeechSynthesizer:
    """Synthesizes speech with Kokoro and plays audio via afplay or pygame.

    The class name is kept for compatibility with existing callers/tests.
    """

    #: TTS engine preference: "kokoro" (English, local; "auto" maps here),
    #: "fish" (Fish Audio, opt-in), or "native" (returns b"" so clients use OS
    #: speech). Vietnamese always prefers VieNeu (Hải Đăng), then Fish, then OS.
    tts_engine: str = "kokoro"
    kokoro_voice: str = DEFAULT_KOKORO_VOICE

    def __init__(self, language: str = "en", speed: float = 1.0,
                 tts_engine: str = "kokoro", kokoro_voice: str = DEFAULT_KOKORO_VOICE) -> None:
        self.language = normalize_language(language)
        self.speed = speed
        self.tts_engine = self._normalize_engine(tts_engine)
        self.kokoro_voice = kokoro_voice
        self._pygame_initialized = False
        self._playback_procs: set = set()  # afplay / say children, so "stop everything" can kill them
        self._kokoro: Optional[object] = None
        self.fish_key_loader = None
        self.fish_model = "s2.1-pro-free"
        # BroBuddy product voices (public defaults, not credentials).
        # English voice. Vietnamese replies use fish_reference_id_vi.
        self.fish_reference_id = "5d54f31470f743a796e3ee669941d449"
        self.fish_reference_id_vi = "744c96768ad9470099d989a1b1135d3a"
        # Vietnamese voice: local VieNeu-TTS (Hải Đăng) first, then Fish, then the system voice.
        from brobuddy_core.voice.vieneu_engine import VieNeuEngine
        self.vieneu: Optional[VieNeuEngine] = VieNeuEngine()
        # Rendered Hải Đăng greetings, so a cold start (model still loading) speaks in
        # the same voice instantly instead of a different fallback voice.
        self.voice_cache_dir: Optional[Path] = support_dir() / "voice-cache"
        self._greeting_cache_task: Optional[asyncio.Task] = None

    @classmethod
    def _normalize_engine(cls, engine: str) -> str:
        if engine == "fish":
            return "fish"
        if engine in ("kokoro", "auto"):
            return "kokoro"
        if engine == "native":
            return "native"
        return "kokoro"

    @staticmethod
    def strip_speech_markup(text: str) -> str:
        """Remove markdown markers so TTS never speaks asterisks and HUD never shows them."""
        if not text:
            return ""
        clean = text.replace("**", "").replace("*", "")
        return " ".join(clean.split())

    @classmethod
    def spoken_text(cls, text: str, language: str) -> str:
        """Markup-free text, with Vietnamese numbers, dates and units written as words."""
        clean = cls.strip_speech_markup(text)
        return normalize_vietnamese_speech(clean) if language == "vi" else clean

    @staticmethod
    def split_sentences(text: str) -> List[str]:
        """Split a response into speakable sentence chunks for streaming TTS."""
        clean = " ".join(GoogleSpeechSynthesizer.strip_speech_markup(text).split())
        if not clean:
            return []
        parts = re.split(r"(?<=[.!?…。！？])\s+", clean)
        chunks: List[str] = []
        current = ""
        for part in parts:
            candidate = f"{current} {part}".strip() if current else part
            if len(candidate) > 280 and current:
                chunks.append(current)
                current = part
            else:
                current = candidate
        if current:
            chunks.append(current)
        return chunks or [clean]

    async def preload(self) -> bool:
        """Warm the Kokoro pipeline now so first synthesis is fast. Never raises."""
        try:
            from brobuddy_core.voice.kokoro_engine import (
                KOKORO_VOICES_EN,
                is_kokoro_available,
                KokoroEngine,
            )
        except Exception:
            return False
        if not is_kokoro_available():
            return False
        if self._kokoro is None:
            voice = self.kokoro_voice if self.kokoro_voice in KOKORO_VOICES_EN else KOKORO_VOICES_EN[0]
            self._kokoro = KokoroEngine(voice=voice, speed=self.speed)
        else:
            try:
                self._kokoro.set_voice(self.kokoro_voice)  # type: ignore[attr-defined]
                self._kokoro.speed = self.speed  # type: ignore[attr-defined]
            except Exception:
                pass
        try:
            return bool(await self._kokoro.preload())  # type: ignore[attr-defined]
        except Exception:
            return False

    async def _fish_configured(self) -> bool:
        try:
            return self.fish_key_loader is not None and bool(await asyncio.to_thread(self.fish_key_loader))
        except Exception:
            return False

    async def _vieneu_chunks(self, chunks: List[str]) -> Optional[List[bytes]]:
        """All chunks from the local Vietnamese voice, or None so callers fall back."""
        if self.vieneu is None or not self.vieneu.available():
            return None
        try:
            return [await self.vieneu.synthesize(self.spoken_text(chunk, "vi")) for chunk in chunks]
        except Exception as exc:
            logger.warning("VieNeu Vietnamese voice failed (%s); using the fallback voice", type(exc).__name__)
            return None

    def _greeting_path(self, text: str) -> Optional[Path]:
        if self.voice_cache_dir is None or self.vieneu is None:
            return None
        key = hashlib.sha256(f"{self.vieneu.voice}|{self.spoken_text(text, 'vi')}".encode("utf-8")).hexdigest()[:32]
        return Path(self.voice_cache_dir) / f"greeting-vi-{key}.wav"

    async def _cache_greeting(self, text: str, path: Path) -> None:
        audios = await self._vieneu_chunks([text])
        if not audios or not audios[0]:
            return
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(".tmp")
            tmp.write_bytes(audios[0])
            tmp.replace(path)
        except OSError:
            pass

    async def wait_for_greeting_cache(self) -> None:
        task = self._greeting_cache_task
        if task is not None:
            await asyncio.gather(task, return_exceptions=True)

    async def preload_vietnamese(self) -> bool:
        """Load the local Vietnamese voice off the request path. Never raises."""
        try:
            return bool(self.vieneu is not None and await self.vieneu.preload())
        except Exception:
            return False

    async def synthesize_startup(self, text: str, language: str = "en") -> bytes:
        """Saved Fish voice first, bounded to three seconds; local/native fallback."""
        lang = normalize_language(language)
        cached = self._greeting_path(text) if lang == "vi" and self.vieneu is not None and self.vieneu.available() else None
        if cached is not None:
            try:
                return cached.read_bytes()
            except OSError:
                if self._greeting_cache_task is None or self._greeting_cache_task.done():
                    # Render in the background (after the model loads) for every later startup.
                    self._greeting_cache_task = asyncio.create_task(self._cache_greeting(text, cached))
        if lang == "vi" and self.vieneu is not None and self.vieneu.ready:
            try:
                if cached is not None and self._greeting_cache_task is not None:
                    # Model is warm: give the background render up to 3 s, then use its file.
                    await asyncio.wait_for(asyncio.shield(self._greeting_cache_task), 3)
                    if cached.exists():
                        return cached.read_bytes()
                else:
                    audios = await asyncio.wait_for(self._vieneu_chunks([text]), 3)
                    if audios and audios[0]:
                        return audios[0]
            except (asyncio.TimeoutError, OSError):
                pass
        if await self._fish_configured():
            from brobuddy_core.voice.fish import synthesize_fish
            try:
                reference = self.fish_reference_id_vi if lang == "vi" else self.fish_reference_id
                return await asyncio.wait_for(synthesize_fish(
                    self.spoken_text(text, lang), self.fish_key_loader, model=self.fish_model,
                    reference_id=reference, language=lang), 3)
            except Exception:
                pass
        fallback = GoogleSpeechSynthesizer(language=lang, tts_engine="kokoro", kokoro_voice=self.kokoro_voice)
        fallback._kokoro = self._kokoro
        fallback.vieneu = None  # never start a second voice worker that a timeout would orphan
        try:
            return await asyncio.wait_for(fallback.synthesize_to_bytes(text, language=lang), 1)
        except Exception:
            return b""

    async def synthesize_to_bytes(self, text: str, language: Optional[str] = None) -> bytes:
        """Synthesize text to WAV audio bytes (24kHz mono). b"" when unavailable."""
        lang = normalize_language(language or self.language)
        if self.tts_engine == "native":
            return b""
        audios = await self.synthesize_chunks([text], language=lang)
        return audios[0] if audios else b""

    async def synthesize_chunks(self, chunks: List[str], language: Optional[str] = None) -> List[bytes]:
        """Synthesize many chunks in a single executor hop. b"" per failed chunk."""
        lang = normalize_language(language or self.language)
        if lang == "vi":
            local = await self._vieneu_chunks(chunks)
            if local is not None:
                return local
        # Vietnamese has no Kokoro voice. Speak it with the Fish voice when a
        # key is saved, even if English stays on Kokoro. No key → empty audio,
        # and the caller falls back to the macOS Vietnamese voice.
        if lang == "vi" and self.fish_key_loader is not None and await self._fish_configured():
            from brobuddy_core.voice.fish import synthesize_fish
            voice_id = self.fish_reference_id_vi or "744c96768ad9470099d989a1b1135d3a"
            try:
                return [await synthesize_fish(self.spoken_text(chunk, "vi"), self.fish_key_loader,
                                             model=self.fish_model, reference_id=voice_id, language="vi")
                        for chunk in chunks]
            except Exception:
                return [b""] * len(chunks)
        if self.tts_engine == "fish":
            from brobuddy_core.voice.fish import synthesize_fish
            if self.fish_key_loader is None:
                raise RuntimeError("Fish Audio API key is not configured.")
            return [await synthesize_fish(self.strip_speech_markup(chunk), self.fish_key_loader,
                                         model=self.fish_model, reference_id=self.fish_reference_id)
                    for chunk in chunks]
        if self.tts_engine == "native" or lang != "en":
            return [b""] * len(chunks)
        try:
            from brobuddy_core.voice.kokoro_engine import (
                KOKORO_VOICES_EN,
                is_kokoro_available,
                KokoroEngine,
            )
        except Exception:
            return [b""] * len(chunks)
        if not is_kokoro_available():
            return [b""] * len(chunks)
        if self._kokoro is None:
            voice = self.kokoro_voice if self.kokoro_voice in KOKORO_VOICES_EN else KOKORO_VOICES_EN[0]
            self._kokoro = KokoroEngine(voice=voice, speed=self.speed)
        else:
            try:
                self._kokoro.set_voice(self.kokoro_voice)  # type: ignore[attr-defined]
                self._kokoro.speed = self.speed  # type: ignore[attr-defined]
            except Exception:
                pass
        try:
            return await self._kokoro.synthesize_many_to_wav(chunks)  # type: ignore[attr-defined]
        except Exception:
            return [b""] * len(chunks)

    async def synthesize_stream(self, text: str, language: Optional[str] = None) -> AsyncIterator[bytes]:
        """Yield audio per sentence-chunk, first chunk first.

        Synthesis of chunk N+1 overlaps playback of chunk N on the caller
        side, cutting time-to-first-audio roughly in half for long replies.
        """
        chunks = self.split_sentences(text)
        if not chunks:
            return
        for chunk in chunks:
            audio = await self.synthesize_to_bytes(chunk, language=language)
            if audio:
                yield audio

    async def stop_playback(self) -> None:
        """Kill any local audio that is playing right now (afplay, say, pygame)."""
        for proc in list(self._playback_procs):
            try:
                proc.kill()
            except (ProcessLookupError, OSError):
                pass
        self._playback_procs.clear()
        if pygame is not None and self._pygame_initialized:
            try:
                pygame.mixer.music.stop()
            except Exception:
                pass

    async def _wait_tracked(self, proc) -> None:
        self._playback_procs.add(proc)
        try:
            await proc.wait()
        finally:
            self._playback_procs.discard(proc)

    async def speak(self, text: str, play_local: bool = True, language: Optional[str] = None) -> bytes:
        """Synthesize text, optionally play audio on macOS, and return raw audio bytes for mobile/client streaming."""
        lang = normalize_language(language or self.language)
        audio_bytes = await self.synthesize_to_bytes(text, lang)
        if play_local:
            if audio_bytes:
                asyncio.create_task(self.play_audio_bytes(audio_bytes))
            else:
                asyncio.create_task(self.speak_macos_native(text, lang))
        return audio_bytes

    async def speak_streaming(self, text: str, play_local: bool = True,
                              language: Optional[str] = None):
        """Speak chunk-by-chunk: first audio plays while later chunks render.

        Returns the concatenated audio bytes (for WS streaming) after all
        chunks complete. Yields nothing; callers needing per-chunk bytes
        should use synthesize_stream + play_audio_bytes directly.
        """
        lang = normalize_language(language or self.language)
        chunks = self.split_sentences(text)
        if not chunks:
            return b""
        audios = await self.synthesize_chunks(chunks, language=lang)
        combined = _concat_wav_bytes([a for a in audios if a])
        if play_local:
            if combined:
                asyncio.create_task(self.play_audio_bytes(combined))
            else:
                asyncio.create_task(self.speak_macos_native(text, lang))
        return combined

    async def speak_macos_native(self, text: str, language: str = "en") -> None:
        """Speak out loud using macOS built-in voice synthesizer (/usr/bin/say)."""
        is_vi = language == "vi"
        voice = "Linh" if is_vi else "Daniel"
        clean = GoogleSpeechSynthesizer.spoken_text(re.sub(r'[_#`]', '', text), language).strip()
        if not clean:
            return
        if sys.platform == "win32":
            from brobuddy_core.tools import windows
            try:
                await windows.speak(clean)
            except Exception:
                pass
            return
        try:
            proc = await asyncio.create_subprocess_exec(
                "/usr/bin/say",
                "-v",
                voice,
                clean,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            await self._wait_tracked(proc)
        except Exception:
            pass

    async def play_audio_bytes(self, audio_bytes: bytes) -> None:
        """Play WAV audio bytes on macOS using native afplay or pygame."""
        if not audio_bytes:
            return

        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tmp:
            tmp.write(audio_bytes)
            tmp_path = tmp.name

        try:
            if sys.platform == "win32":
                from brobuddy_core.tools import windows
                await windows.play_wav(tmp_path)
                return
            # Method 1: Built-in macOS CoreAudio player (/usr/bin/afplay)
            if os.path.exists("/usr/bin/afplay"):
                proc = await asyncio.create_subprocess_exec(
                    "/usr/bin/afplay",
                    "-q",
                    "1",
                    tmp_path,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                await self._wait_tracked(proc)
                return

            # Method 2: Pygame mixer fallback
            if pygame is not None:
                loop = asyncio.get_running_loop()
                await loop.run_in_executor(None, self._play_pygame_sync, tmp_path)
        finally:
            if os.path.exists(tmp_path):
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass

    def _play_pygame_sync(self, file_path: str) -> None:
        if not self._pygame_initialized:
            pygame.mixer.init()
            self._pygame_initialized = True
        pygame.mixer.music.load(file_path)
        pygame.mixer.music.play()
        while pygame.mixer.music.get_busy():
            pygame.time.Clock().tick(10)


def _concat_wav_bytes(chunks: List[bytes]) -> bytes:
    """Concatenate WAV chunk bytes into one WAV. Falls back to first chunk."""
    if not chunks:
        return b""
    if len(chunks) == 1:
        return chunks[0]
    try:
        from brobuddy_core.voice.kokoro_engine import _concat_wav
        return _concat_wav(chunks)
    except Exception:
        return chunks[0]