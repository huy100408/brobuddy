"""
Voice endpoints: selectable local Kokoro / cloud Fish Audio synthesis and STT.
"""

from __future__ import annotations

import asyncio
import logging
from typing import Any, Dict

from fastapi import APIRouter, Depends, File, Form, HTTPException, Request, UploadFile
from fastapi.responses import Response
from pydantic import BaseModel

from brobuddy_core.i18n import BCP47, normalize_language, vietnamese_address
from brobuddy_server.auth import verify_http_token
from brobuddy_server.headers import response_headers

logger = logging.getLogger("brobuddy.server.routes.voice")
router = APIRouter(prefix="/api/voice", tags=["voice"])


class SynthesizeRequest(BaseModel):
    text: str
    language: str = "en"


class StartupRequest(BaseModel):
    language: str = "en"


@router.post("/startup")
async def startup_greeting(req: StartupRequest, request: Request,
                           _token: str = Depends(verify_http_token)) -> Response:
    """Loading-screen greeting; clients use native speech on 204 and never await it for readiness."""
    state = request.app.state.server_state
    language = normalize_language(req.language)
    voice = state.agent.config.voice
    if language == "vi":
        address = vietnamese_address(voice.user_name, voice.vi_address_prefix, voice.honorific)
        greeting = f"Xin chào, {address}. BroBuddy đã sẵn sàng." if address else "Xin chào. BroBuddy đã sẵn sàng."
    else:
        address = voice.honorific.strip() or "Sir"
        greeting = f"Hello, {address}. BroBuddy is ready."
    try:
        audio = await asyncio.wait_for(state.speech.synthesize_startup(greeting, language=language), 4.5)
    except Exception:
        audio = b""
    return Response(content=audio or None, status_code=200 if audio else 204, media_type="audio/wav",
                    headers=response_headers({"TTS-Language": BCP47.get(language, "en-US")}))


@router.post("/synthesize")
async def synthesize_speech(
    req: SynthesizeRequest,
    request: Request,
    _token: str = Depends(verify_http_token),
) -> Response:
    """Synthesize text to WAV bytes with the saved TTS provider. Returns empty 204 when
    unavailable so the client falls back to native AVSpeech synthesis."""
    text = (req.text or "").strip()
    if not text:
        raise HTTPException(status_code=400, detail="Text cannot be empty")
    if len(text) > 5000:
        raise HTTPException(status_code=400, detail="Text too long (max 5000 chars)")

    server_state = request.app.state.server_state
    language = normalize_language(req.language)
    synthesizer = server_state.speech
    try:
        audio = await synthesizer.synthesize_to_bytes(text, language=language)
    except Exception:
        logger.warning("Selected TTS provider synthesis failed")
        raise HTTPException(status_code=502, detail="Speech synthesis failed")
    if not audio:
        return Response(status_code=204)
    report_engine = "fish" if synthesizer.tts_engine == "fish" else "kokoro"
    report_voice = synthesizer.fish_reference_id if report_engine == "fish" else synthesizer.kokoro_voice
    return Response(
        content=audio,
        media_type="audio/wav",
        headers=response_headers({
            "TTS-Language": BCP47.get(language, "en-US"),
            "TTS-Engine": report_engine,
            "TTS-Voice": report_voice,
        }),
    )


@router.post("/transcribe")
async def transcribe_audio(
    request: Request,
    file: UploadFile = File(...),
    language: str = Form(default="en"),
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    """Transcribe an uploaded WAV/audio blob to text in en-US or vi-VN."""
    raw = await file.read()
    if not raw:
        raise HTTPException(status_code=400, detail="Empty audio upload")
    if len(raw) > 10 * 1024 * 1024:
        raise HTTPException(status_code=400, detail="Audio too large (max 10MB)")

    server_state = request.app.state.server_state
    lang = normalize_language(language)
    try:
        from brobuddy_core.voice.transcription import SpeechTranscriber, WhisperUnavailableError

        transcriber = SpeechTranscriber(language=lang)
        text = await transcriber.transcribe_wav_bytes(raw, language=lang)
    except WhisperUnavailableError as exc:
        # Local model missing: tell the UI how to fix it. Audio is never sent to a cloud recogniser.
        raise HTTPException(status_code=503, detail=str(exc))
    except Exception:
        logger.exception("STT transcription failed")
        raise HTTPException(status_code=502, detail="Speech transcription failed")
    return {
        "text": text or "",
        "language": lang,
        "language_tag": BCP47.get(lang, "en-US"),
    }


@router.get("/languages")
async def voice_languages(
    request: Request,
    _token: str = Depends(verify_http_token),
) -> Dict[str, Any]:
    """List supported voice locales for the EN/VI switcher."""
    return {
        "languages": [
            {"code": "en", "tag": "en-US", "label": "English (US)"},
            {"code": "vi", "tag": "vi-VN", "label": "Tiếng Việt"},
        ],
    }
