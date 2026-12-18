"""
Speech-to-Text transcription service for BroBuddy Core.

Supports English (en-US) and Vietnamese (vi-VN). Runs offline with whisper.cpp and
the Whisper model picked in the app (Turbo, Medium or Small; same file); there is no cloud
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

from brobuddy_core import whisper_models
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
    """BROBUDDY_WHISPER_MODEL, else the model picked in the app (shared rule: brobuddy_core.whisper_models)."""
    return whisper_models.active()[1]


_whisper_lock = threading.Lock()
_whisper_model: Any = None
_whisper_loaded: Optional[Path] = None


def _whisper() -> Any:
    """Loads the selected whisper.cpp model; reloads when the user picks another one. None when unavailable."""
    global _whisper_model, _whisper_loaded
    path = _whisper_model_path()
    if _whisper_model is not None and _whisper_loaded == path:
        return _whisper_model
    if not path.is_file():
        return _whisper_model  # the picked model is gone mid-run: keep what is loaded
    try:
        from pywhispercpp.model import Model  # type: ignore
    except ImportError:
        return None
    _whisper_model = Model(str(path), print_progress=False, print_realtime=False, no_context=True)
    _whisper_loaded = path
    return _whisper_model


def decode_params(language: str) -> dict:
    """whisper.cpp settings measured best in scripts/bench_stt.py (Swift twin: WhisperEngine.transcribe)."""
    lang = "vi" if language == "vi" else "en"
    return {"language": lang, "initial_prompt": whisper_models.PROMPTS[lang]}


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
                audio = wav_to_16k_mono(wav_bytes)  # no trim/gain: raised noisy WER in bench_stt.py
                if len(audio) < 4000:  # under 0.25 s: whisper only hallucinates on this
                    return ""
                segments = model.transcribe(audio, **decode_params(language))
                return " ".join(seg.text.strip() for seg in segments).strip()
        raise WhisperUnavailableError(language)
