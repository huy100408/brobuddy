"""
Speech-to-Text transcription service for BroBuddy Core.

Supports English (en-US) and Vietnamese (vi-VN). Runs offline with whisper.cpp and
Handy's Whisper Medium model (the same file the BroBuddy app downloads); there is no cloud
fallback: when the model or the pywhispercpp binding is missing, transcription raises
``WhisperUnavailableError`` and no audio ever leaves the Mac.
"""

from __future__ import annotations

import asyncio
import io
import os
import threading
import wave
from pathlib import Path
from typing import Any, Optional

from brobuddy_core.branding import env, legacy_support_dir, support_dir
from brobuddy_core.i18n import BCP47, normalize_language


class WhisperUnavailableError(RuntimeError):
    """The local speech model (or its binding) is missing. The message is safe to show in the UI."""

    MESSAGES = {
        "en": "Voice-to-text model isn't installed yet \u2014 open Settings \u203a Voice to download it.",
        "vi": "Ch\u01b0a c\u00f3 m\u00f4 h\u00ecnh nh\u1eadn gi\u1ecdng n\u00f3i. M\u1edf C\u00e0i \u0111\u1eb7t \u203a Gi\u1ecdng n\u00f3i \u0111\u1ec3 t\u1ea3i v\u1ec1.",
    }

    def __init__(self, language: str = "en") -> None:
        self.language = "vi" if language == "vi" else "en"
        super().__init__(self.MESSAGES[self.language])

def _whisper_model_path() -> Path:
    """BROBUDDY_WHISPER_MODEL, else the app's download; the data move skips this
    large file, so an older download in the legacy folder is used in place."""
    override = env("WHISPER_MODEL")
    if override:
        return Path(override)
    rel = Path("whisper") / "whisper-medium-q4_1.bin"
    current = support_dir() / rel
    legacy = legacy_support_dir() / rel
    return legacy if not current.is_file() and legacy.is_file() else current


WHISPER_MODEL = _whisper_model_path()
_whisper_lock = threading.Lock()
_whisper_model: Any = None


def _whisper() -> Any:
    """Loads the shared whisper.cpp model once; None when unavailable."""
    global _whisper_model
    if _whisper_model is None and WHISPER_MODEL.is_file():
        try:
            from pywhispercpp.model import Model  # type: ignore
        except ImportError:
            return None
        _whisper_model = Model(str(WHISPER_MODEL), print_progress=False, print_realtime=False)
    return _whisper_model


def wav_to_16k_mono(wav_bytes: bytes) -> "Any":
    """Decodes 8/16/32-bit PCM WAV into the float32 16 kHz mono array whisper expects."""
    import numpy as np

    with wave.open(io.BytesIO(wav_bytes), "rb") as wf:
        width, channels, rate = wf.getsampwidth(), wf.getnchannels(), wf.getframerate()
        frames = wf.readframes(wf.getnframes())
    if width == 1:
        audio = (np.frombuffer(frames, np.uint8).astype(np.float32) - 128) / 128
    elif width == 2:
        audio = np.frombuffer(frames, np.int16).astype(np.float32) / 32768
    elif width == 4:
        audio = np.frombuffer(frames, np.int32).astype(np.float32) / 2147483648
    else:
        raise ValueError("unsupported WAV sample width")
    audio = audio.reshape(-1, channels).mean(axis=1)
    if rate != 16000 and len(audio):
        n = int(len(audio) * 16000 / rate)
        audio = np.interp(np.linspace(0, len(audio) - 1, n), np.arange(len(audio)), audio)
    return audio.astype(np.float32)


class SpeechTranscriber:
    """Converts audio to text with the local whisper.cpp model only (never a cloud service)."""

    def __init__(self, language: str = "en-US") -> None:
        self.language = normalize_language(language)

    @property
    def stt_language_tag(self) -> str:
        """BCP-47 tag (en-US / vi-VN) for the active language."""
        return BCP47.get(self.language, "en-US")

    def set_language(self, language: str) -> None:
        self.language = normalize_language(language)

    async def transcribe_wav_bytes(self, wav_bytes: bytes, language: Optional[str] = None) -> str:
        """Transcribe raw WAV audio bytes into text."""
        if not wav_bytes:
            return ""

        loop = asyncio.get_running_loop()
        lang = normalize_language(language or self.language)
        return await loop.run_in_executor(None, self._transcribe_sync, wav_bytes, lang)

    def _transcribe_sync(self, wav_bytes: bytes, language: str) -> str:
        with _whisper_lock:  # one whisper context, not thread-safe
            model = _whisper()
            if model is not None:
                audio = wav_to_16k_mono(wav_bytes)
                if len(audio) < 4000:  # under 0.25 s: whisper only hallucinates on this
                    return ""
                segments = model.transcribe(audio, language="vi" if language == "vi" else "en")
                return " ".join(seg.text.strip() for seg in segments).strip()
        raise WhisperUnavailableError(language)
