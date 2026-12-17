"""Local Vietnamese voice: VieNeu-TTS v3 Turbo (Apache-2.0), fully offline.

The model runs in a separate long-lived process (vieneu_worker.py) using its own
environment, <install>/.venv-vieneu, created by the installer. When that
environment is missing or the worker fails, callers fall back to Fish Audio or
the system voice.
"""
from __future__ import annotations

import asyncio
import base64
import json
import os
from pathlib import Path
from typing import Mapping, Optional
from brobuddy_core.branding import env as brand_env, env_name

DEFAULT_VI_VOICE = "Hải Đăng"
_LINE_LIMIT = 64 * 1024 * 1024  # base64 WAV replies are single long lines


class VieNeuError(RuntimeError):
    """Sanitized VieNeu failure."""


class VieNeuEngine:
    def __init__(self, python: Optional[os.PathLike | str] = None, worker: Optional[os.PathLike | str] = None,
                 voice: str = DEFAULT_VI_VOICE, env: Optional[Mapping[str, str]] = None,
                 start_timeout: float = 300, request_timeout: float = 90) -> None:
        self.python = Path(python) if python else self.default_python()
        self.worker = Path(worker) if worker else self.default_worker()
        self.voice = voice
        self.env = dict(env or {})
        self.start_timeout = start_timeout
        self.request_timeout = request_timeout
        self._process: Optional[asyncio.subprocess.Process] = None
        self._lock: Optional[asyncio.Lock] = None
        self._next_id = 0
        self.ready = False

    @staticmethod
    def default_python() -> Path:
        override = brand_env("VIENEU_PYTHON")
        if override:
            return Path(override)
        # <install>/brobuddy-core/src/brobuddy_core/voice/vieneu_engine.py -> <install>
        return Path(__file__).resolve().parents[4] / ".venv-vieneu/bin/python3"

    @staticmethod
    def default_worker() -> Path:
        here = Path(__file__).resolve().parent
        source = here / "vieneu_worker.py"
        return source if source.exists() else here / "vieneu_worker.pyc"  # releases ship bytecode only

    def available(self) -> bool:
        return self.python.is_file() and self.worker.is_file()

    def _child_env(self) -> dict:
        # The voice environment must see only its own packages, never the server's.
        env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "PYTHONHOME")}
        # The worker cannot import brobuddy_core; hand it the resolved precision setting.
        precision = brand_env("VIENEU_PRECISION")
        if precision:
            env[env_name("VIENEU_PRECISION")] = precision
        env.update(self.env)
        env.update({"PYTHONIOENCODING": "utf-8", "HF_HUB_DISABLE_TELEMETRY": "1"})
        return env

    def _lock_for_loop(self) -> asyncio.Lock:
        if self._lock is None:
            self._lock = asyncio.Lock()
        return self._lock

    async def _start(self) -> asyncio.subprocess.Process:
        if self._process is not None and self._process.returncode is None and self.ready:
            return self._process
        await self._stop()
        if not self.available():
            raise VieNeuError("VieNeu voice is not installed.")
        env = self._child_env()
        process = await asyncio.create_subprocess_exec(
            str(self.python), "-u", str(self.worker),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL, env=env, limit=_LINE_LIMIT)
        self._process = process
        try:
            line = await asyncio.wait_for(process.stdout.readline(), self.start_timeout)
            if not json.loads(line or b"{}").get("ready"):
                raise VieNeuError("VieNeu voice did not start.")
        except (asyncio.TimeoutError, ValueError, VieNeuError):
            await self._stop()
            raise VieNeuError("VieNeu voice did not start.") from None
        self.ready = True
        return process

    async def _stop(self) -> None:
        self.ready = False
        process, self._process = self._process, None
        if process is not None and process.returncode is None:
            try:
                process.kill()
                await process.wait()
            except ProcessLookupError:
                pass

    async def preload(self) -> bool:
        """Start the worker and load the model now. Never raises."""
        if not self.available():
            return False
        try:
            async with self._lock_for_loop():
                await self._start()
            return True
        except Exception:
            return False

    async def synthesize(self, text: str) -> bytes:
        """Vietnamese text to WAV bytes (48 kHz mono). Raises VieNeuError."""
        async with self._lock_for_loop():
            process = await self._start()
            self._next_id += 1
            request_id = self._next_id
            try:
                request = json.dumps({"id": request_id, "text": text, "voice": self.voice}, ensure_ascii=False) + "\n"
                process.stdin.write(request.encode("utf-8"))
                await process.stdin.drain()
                deadline = asyncio.get_running_loop().time() + self.request_timeout
                while True:
                    # Replies to requests a caller gave up on (cancelled/timed out) arrive
                    # first; skip them so audio never shifts onto the wrong sentence.
                    remaining = deadline - asyncio.get_running_loop().time()
                    line = await asyncio.wait_for(process.stdout.readline(), max(remaining, 0.001))
                    if not line:
                        raise VieNeuError("VieNeu voice stopped.")
                    reply = json.loads(line)
                    if reply.get("id") == request_id:
                        break
            except (asyncio.TimeoutError, ConnectionError, BrokenPipeError, ValueError, VieNeuError):
                await self._stop()  # a fresh worker serves the next request
                raise VieNeuError("VieNeu voice failed.") from None
            if not reply.get("ok"):
                raise VieNeuError("VieNeu could not read that text.")
            audio = base64.b64decode(reply.get("wav", ""))
            if len(audio) < 44 or audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
                raise VieNeuError("VieNeu returned invalid audio.")
            return audio

    async def close(self) -> None:
        async with self._lock_for_loop():
            await self._stop()
