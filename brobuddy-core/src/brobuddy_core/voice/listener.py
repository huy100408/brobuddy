"""
Microphone listener and wake-word detector for BroBuddy Core.
"""

from __future__ import annotations

import asyncio
from typing import Callable, Coroutine, List, Optional
from brobuddy_core.i18n import BCP47, normalize_language
from brobuddy_core.voice.transcription import SpeechTranscriber


class VoiceListener:
    """Listens for the 'Hey BroBuddy' wake word and records speech commands."""

    def __init__(
        self,
        wake_words: Optional[List[str]] = None,
        on_command: Optional[Callable[[str], Coroutine[None, None, None]]] = None,
        language: str = "en-US",
    ) -> None:
        self.wake_words = [w.lower() for w in (wake_words or ["hey brobuddy", "brobuddy"])]
        self.on_command = on_command
        self.language = normalize_language(language)
        self.transcriber = SpeechTranscriber(language=self.language)
        self._running = False

    def set_language(self, language: str) -> None:
        """Switch STT language at runtime (en ↔ vi)."""
        self.language = normalize_language(language)
        self.transcriber.set_language(self.language)

    def is_wake_word(self, text: str) -> bool:
        """Check if recognized phrase contains any configured wake word."""
        cleaned = text.lower().strip()
        return any(w in cleaned for w in self.wake_words)

    def extract_command(self, text: str) -> str:
        """Strip the wake word from the spoken phrase to extract the core command."""
        cleaned = text.lower().strip()
        for w in self.wake_words:
            if cleaned.startswith(w):
                return text[len(w):].strip(" ,.:;!?")
            elif w in cleaned:
                idx = cleaned.find(w)
                return text[idx + len(w):].strip(" ,.:;!?")
        return text

    async def start(self) -> None:
        """Start background microphone listening loop if audio hardware is accessible."""
        # The desktop app captures the microphone itself and posts audio to /voice/transcribe
        # (local whisper). This class no longer opens the mic or calls any cloud recogniser.
        return

    def stop(self) -> None:
        """Stop listening."""
        self._running = False

    def _listen_single_phrase(self) -> str:
        """No cloud speech recognition: there is nothing to listen with in-process."""
        return ""
