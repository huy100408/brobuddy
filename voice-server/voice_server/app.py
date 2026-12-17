"""BroBuddy cloud voice: VieNeu-TTS v3 Turbo "Hải Đăng" over HTTPS for signed-in users.

Lets the iPhone speak Vietnamese with Hải Đăng when no Mac is reachable.

- POST /v1/tts {"text": "..."} -> audio/wav (48 kHz mono). Bearer = the user's Supabase
  access token; it is checked against Supabase Auth (publishable key only, no secrets
  here) and cached briefly by its hash. The token is never logged or echoed.
- Per-account rate limit, bounded text, one render at a time (CPU-bound model).
- Runs behind Caddy (TLS) on 127.0.0.1 only.
"""
from __future__ import annotations

import asyncio
import hashlib
import io
import json
import logging
import os
import time
import urllib.error
import urllib.request
from collections import defaultdict, deque
from contextlib import asynccontextmanager
from typing import Optional

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel

from voice_server.vi_text import normalize_vietnamese_speech

logger = logging.getLogger("brobuddy.voice_server")

VOICE = os.environ.get("VOICE_NAME", "Hải Đăng")
MAX_CHARS = 1000
TOKEN_CACHE_SECONDS = 300


class TTSRequest(BaseModel):
    text: str


class _State:
    tts = None
    render_lock: Optional[asyncio.Lock] = None
    tokens: dict[str, tuple[str, float]] = {}
    hits: dict[str, deque] = defaultdict(deque)


state = _State()


def _rate_per_minute() -> int:
    return int(os.environ.get("VOICE_RATE_PER_MINUTE", "40"))


async def _verify_with_supabase(token: str) -> Optional[str]:
    """The Supabase user id for a valid access token, else None."""
    url = os.environ["SUPABASE_URL"].rstrip("/") + "/auth/v1/user"
    request = urllib.request.Request(url, headers={
        "apikey": os.environ["SUPABASE_PUBLISHABLE_KEY"],
        "Authorization": f"Bearer {token}",
    })

    def call() -> Optional[str]:
        try:
            with urllib.request.urlopen(request, timeout=8) as reply:
                return json.loads(reply.read()).get("id") or None
        except (urllib.error.URLError, ValueError, TimeoutError):
            return None

    return await asyncio.to_thread(call)


async def _user_for(request: Request) -> str:
    header = request.headers.get("authorization", "")
    token = header[7:].strip() if header.lower().startswith("bearer ") else ""
    if not token or len(token) > 4096:
        raise HTTPException(401, "Sign in to BroBuddy first.")
    key = hashlib.sha256(token.encode()).hexdigest()
    cached = state.tokens.get(key)
    now = time.monotonic()
    if cached and cached[1] > now:
        return cached[0]
    user = await _verify_with_supabase(token)
    if not user:
        raise HTTPException(401, "Sign in to BroBuddy first.")
    if len(state.tokens) > 5000:
        state.tokens.clear()
    state.tokens[key] = (user, now + TOKEN_CACHE_SECONDS)
    return user


def _check_rate(user: str) -> None:
    window = state.hits[user]
    now = time.monotonic()
    while window and now - window[0] > 60:
        window.popleft()
    if len(window) >= _rate_per_minute():
        raise HTTPException(429, "Too many voice requests. Try again in a minute.")
    window.append(now)


def _load_model():
    from vieneu import Vieneu
    precision = os.environ.get("VOICE_PRECISION", "int8")
    return Vieneu(precision=precision if precision in ("int8", "fp32") else "int8")


def _render(text: str) -> bytes:
    import soundfile
    audio = state.tts.infer(text, voice=VOICE)
    buffer = io.BytesIO()
    soundfile.write(buffer, audio, getattr(state.tts, "sample_rate", 48000), format="WAV", subtype="PCM_16")
    return buffer.getvalue()


@asynccontextmanager
async def lifespan(_: FastAPI):
    state.render_lock = asyncio.Lock()
    state.tts = await asyncio.to_thread(_load_model)
    await asyncio.to_thread(_render, "Sẵn sàng.")  # warm up before taking traffic
    yield


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.exception_handler(HTTPException)
async def _error(_: Request, exc: HTTPException) -> JSONResponse:
    return JSONResponse({"error": exc.detail}, status_code=exc.status_code)


@app.get("/health")
async def health() -> dict:
    return {"ok": state.tts is not None, "voice": VOICE}


@app.post("/v1/tts")
async def tts(body: TTSRequest, request: Request) -> Response:
    user = await _user_for(request)
    text = " ".join(body.text.split())
    if not text:
        raise HTTPException(400, "Nothing to say.")
    if len(text) > MAX_CHARS:
        raise HTTPException(413, f"Send at most {MAX_CHARS} characters at a time.")
    _check_rate(user)
    spoken = normalize_vietnamese_speech(text)
    async with state.render_lock:
        try:
            audio = await asyncio.to_thread(_render, spoken)
        except Exception as exc:
            logger.warning("render failed: %s", type(exc).__name__)
            raise HTTPException(500, "The voice could not read that text.") from None
    return Response(audio, media_type="audio/wav", headers={"Cache-Control": "no-store"})
