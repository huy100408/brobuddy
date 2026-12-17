"""Fish Audio TTS. Fixed HTTPS destination; credentials stay server-side."""
from __future__ import annotations

import asyncio
from collections.abc import Callable

import aiohttp


class FishSpeechError(RuntimeError):
    """Sanitized failure that never includes credentials or response content."""


async def synthesize_fish(text: str, key_loader: Callable[[], str], *,
                          model: str, reference_id: str, language: str | None = None) -> bytes:
    key = await asyncio.to_thread(key_loader)
    if not key:
        raise FishSpeechError("Fish Audio API key is not configured.")
    payload = {"text": text, "reference_id": reference_id, "format": "wav"}
    if language == "vi":
        # Tell Fish the text is Vietnamese (it otherwise guesses per chunk) and use its
        # most stable mode; the default "balanced" trades pronunciation for speed.
        payload.update(language="vi", latency="normal")
    try:
        timeout = aiohttp.ClientTimeout(total=18, connect=5)
        async with aiohttp.ClientSession(timeout=timeout, trust_env=False) as session:
            async with session.post(
                "https://api.fish.audio/v1/tts",
                headers={"Authorization": f"Bearer {key}", "model": model},
                json=payload,
                allow_redirects=False,
            ) as response:
                if response.status != 200:
                    raise FishSpeechError(f"Fish Audio synthesis failed (HTTP {response.status}).")
                audio = bytearray()
                async for chunk in response.content.iter_chunked(65536):
                    audio.extend(chunk)
                    if len(audio) > 16 * 1024 * 1024:
                        raise FishSpeechError("Fish Audio response exceeded the audio limit.")
                if len(audio) < 44 or audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
                    raise FishSpeechError("Fish Audio returned invalid WAV audio.")
                return bytes(audio)
    except (aiohttp.ClientError, asyncio.TimeoutError):
        raise FishSpeechError("Fish Audio is unavailable. Check connectivity and credentials.") from None
