"""Shared machinery for CLI-backed providers (Claude Code, Codex).

The CLI is used as a pure text LLM: we send it a transcript on stdin and read text back. Its own
tools are switched off on the command line AND we abort if its event stream ever reports a tool
(belt and braces). Tool calls the model wants are returned to the agent loop through the
`<tool_call>` text protocol, so the registry and HITL approvals still gate every action.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import signal
import subprocess
import time
from pathlib import Path
from typing import Any, Callable, Optional

from brobuddy_core.provider import ProviderClient, ProviderError
from brobuddy_core.providers import detect
from brobuddy_core.providers.toolproto import (
    TagFilter, ToolCallSyntaxError, parse_reply, render_conversation, reply_message, tool_names, tools_prompt)

MAX_OUTPUT = 4 * 1024 * 1024
_STDERR_KEEP = 8192
RETRYABLE = {"not_installed", "not_signed_in", "rate_limited", "no_model"}

_SIGNED_OUT = re.compile(r"not logged in|not signed in|please run /?login|/login|log ?in required|unauthori[sz]ed|"
                         r"\b401\b|invalid (?:api key|x-api-key|authentication|bearer)|authentication[_ ](?:error|failed)|"
                         r"missing bearer|oauth token (?:has )?expired|token expired|credentials", re.I)
_LIMIT = re.compile(r"rate.?limit|\b429\b|usage limit|limit reached|quota|too many requests|overloaded|\b529\b|out of credits", re.I)
_NO_MODEL = re.compile(r"model.{0,60}(?:not found|not available|invalid|unknown|does not exist|not supported)|"
                       r"(?:unknown|invalid) model|\b404\b", re.I)


def classify(*texts: str) -> str:
    blob = " ".join(t for t in texts if t)[:6000]
    if _SIGNED_OUT.search(blob):
        return "not_signed_in"
    if _LIMIT.search(blob):
        return "rate_limited"
    if _NO_MODEL.search(blob):
        return "no_model"
    return "failed"


def kill_tree(proc: asyncio.subprocess.Process) -> None:
    if proc.returncode is not None:
        return
    try:
        if os.name == "nt":
            subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True, timeout=5, check=False)
        else:
            os.killpg(proc.pid, signal.SIGKILL)
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        proc.kill()
    except (ProcessLookupError, OSError):
        pass


class CliClient(ProviderClient):
    """Base class. Subclasses set `kind`/`binary_name` and implement the four hooks below."""

    kind = ""
    binary_name = ""
    protocol = "openai"          # replies are OpenAI-shaped, so history/translation just works

    def __init__(self, model: str = "", *, binary: str | None = None, timeout: float = 300.0,
                 first_event_timeout: float = 120.0, idle_timeout: float = 90.0,
                 sandbox: Path | None = None, repair_attempts: int = 1) -> None:
        # No super().__init__: there is no URL or API key. isinstance(ProviderClient) stays true so the
        # agent's streaming path (speech) works unchanged.
        self.base_url = ""
        self.api_key = ""
        self.model = (model or "").strip()
        self.timeout = timeout
        self.first_event_timeout = first_event_timeout
        self.idle_timeout = idle_timeout
        self.binary = binary
        self.sandbox = sandbox
        self.repair_attempts = repair_attempts
        self.last_argv: list[str] = []   # for tests/diagnostics: flags only, never prompt text
        self.last_usage: dict[str, int] = {}   # token counts the CLI reported for the last reply

    # ---- hooks -------------------------------------------------------------------------------------------
    def build_argv(self, binary: str, system: str, images: list[dict], files: dict[str, Path]) -> list[str]:
        raise NotImplementedError

    def stdin_bytes(self, system: str, transcript: str, images: list[dict]) -> bytes:
        raise NotImplementedError

    def on_event(self, event: dict, run: "_Run") -> None:
        raise NotImplementedError

    def prepare_files(self, system: str, images: list[dict], sandbox: Path) -> dict[str, Path]:
        return {}

    # ---- errors ------------------------------------------------------------------------------------------
    def fail(self, code: str) -> ProviderError:
        message, fix = detect.friendly(self.kind, code)
        return ProviderError(message, retryable=code in RETRYABLE, code=code, friendly=message, fix=fix)

    # ---- public API (what the agent loop calls) ---------------------------------------------------------
    async def generate(self, messages: list, system: str, tools: list | None = None, max_tokens: int = 4096) -> dict:
        return await self._complete(messages, system, tools, None, None)

    async def generate_stream(self, messages: list, system: str, tools: list | None = None,
                              max_tokens: int = 4096, on_text: Optional[Callable[[str], None]] = None,
                              on_tool: Optional[Callable[[], None]] = None) -> dict:
        return await self._complete(messages, system, tools, on_text, on_tool)

    async def models(self) -> list[dict[str, str]]:
        return []

    # ---- internals ---------------------------------------------------------------------------------------
    async def _complete(self, messages, system, tools, on_text, on_tool) -> dict:
        allowed = tool_names(tools)
        transcript, images = render_conversation(messages)
        system_text = system + ("\n\n" + tools_prompt(tools) if allowed else "")
        attempts = 0
        self.last_usage = spent = {}   # provider-reported token usage, summed over repair attempts
        while True:
            emit = on_text if attempts == 0 else None   # never speak a repaired answer twice
            tag = TagFilter() if (allowed and emit) else None

            def delta(text: str) -> None:
                if emit is None:
                    return
                if tag is None:
                    emit(text)
                    return
                safe, started = tag.feed(text)
                if safe:
                    emit(safe)
                if started and on_tool is not None:
                    on_tool()

            reply = await self._run(system_text, transcript, images, delta)
            if tag is not None and emit:
                rest = tag.flush()
                if rest:
                    emit(rest)
            try:
                text, calls = parse_reply(reply, allowed)
            except ToolCallSyntaxError:
                if attempts >= self.repair_attempts:
                    message = "The AI wrote a tool request BroBuddy couldn't read, so nothing was run."
                    raise ProviderError(message, code="bad_tool_call", friendly=message,
                                        fix="Try again, or pick another model.") from None
                attempts += 1
                from brobuddy_core.providers.toolproto import defang
                transcript = transcript.replace(
                    "\nWrite the next assistant message now.",
                    f"\n<assistant>{defang(reply)[:2000]}</assistant>\n<instructions>Your last message had a tool_call "
                    "that was not valid. Reply again. Use only listed tools and exactly "
                    '<tool_call>{"name": "...", "arguments": {...}}</tool_call> with valid JSON.</instructions>'
                    "\nWrite the next assistant message now.", 1)
                continue
            if calls and on_tool is not None and tag is None:
                on_tool()
            if not text and not calls:
                raise self.fail("empty_reply")
            message = reply_message(text, calls)
            if spent:
                message["usage"] = spent
            return message

    def _sandbox(self) -> Path:
        return self.sandbox or detect.sandbox_dir()

    async def _run(self, system: str, transcript: str, images: list[dict], on_delta: Callable[[str], None]) -> str:
        binary = self.binary or detect.find_binary(self.binary_name)
        if not binary:
            raise self.fail("not_installed")
        sandbox = self._sandbox()
        files = self.prepare_files(system, images, sandbox)
        argv = self.build_argv(binary, system, images, files)
        self.last_argv = list(argv)
        run = _Run(on_delta)
        proc: asyncio.subprocess.Process | None = None
        stderr_task: asyncio.Task | None = None
        try:
            kwargs: dict[str, Any] = {}
            if os.name == "nt":
                kwargs["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP  # type: ignore[attr-defined]
            else:
                kwargs["start_new_session"] = True
            try:
                proc = await asyncio.create_subprocess_exec(
                    *argv, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.PIPE, cwd=str(sandbox), env=detect.clean_env(binary),
                    limit=8 * 1024 * 1024, **kwargs)
            except OSError:
                raise self.fail("not_installed") from None
            stderr_task = asyncio.create_task(self._drain_stderr(proc, run))
            payload = self.stdin_bytes(system, transcript, images)
            try:
                assert proc.stdin is not None
                proc.stdin.write(payload)
                await proc.stdin.drain()
                proc.stdin.close()
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass  # the CLI exited early; its exit/stderr explains why
            await self._read_events(proc, run)
            if run.error:
                kill_tree(proc)
                raise self.fail(run.error)
            if proc.returncode is None:
                try:
                    await asyncio.wait_for(proc.wait(), 3 if run.done else 10)
                except asyncio.TimeoutError:
                    kill_tree(proc)
            await asyncio.wait_for(proc.wait(), 5)
            if stderr_task is not None:
                await asyncio.wait({stderr_task}, timeout=1)
            if not run.done and proc.returncode not in (0, None):
                raise self.fail(classify(run.stderr))
            text = run.final if run.final is not None else "".join(run.parts)
            spent = getattr(self, "last_usage", None)
            if spent is not None:
                for key, value in run.usage.items():
                    spent[key] = spent.get(key, 0) + value
            return text
        except asyncio.TimeoutError:
            raise self.fail("timeout") from None
        finally:
            if proc is not None:
                kill_tree(proc)
                try:
                    await asyncio.wait_for(proc.wait(), 5)
                except (asyncio.TimeoutError, ProcessLookupError):
                    pass
            if stderr_task is not None and not stderr_task.done():
                stderr_task.cancel()
                await asyncio.gather(stderr_task, return_exceptions=True)
            for path in files.values():
                try:
                    path.unlink()
                except OSError:
                    pass

    async def _drain_stderr(self, proc: asyncio.subprocess.Process, run: "_Run") -> None:
        assert proc.stderr is not None
        try:
            while True:
                chunk = await proc.stderr.read(4096)
                if not chunk:
                    return
                run.stderr = (run.stderr + chunk.decode("utf-8", "replace"))[-_STDERR_KEEP:]
        except (asyncio.CancelledError, ValueError, OSError):
            return

    async def _read_events(self, proc: asyncio.subprocess.Process, run: "_Run") -> None:
        assert proc.stdout is not None
        start = time.monotonic()
        seen = False
        total = 0
        while not run.done:
            remaining = self.timeout - (time.monotonic() - start)
            if remaining <= 0:
                raise asyncio.TimeoutError
            wait = min(remaining, self.idle_timeout if seen else self.first_event_timeout)
            try:
                line = await asyncio.wait_for(proc.stdout.readline(), wait)
            except (ValueError, asyncio.LimitOverrunError):
                raise self.fail("failed") from None
            if not line:
                return
            seen = True
            total += len(line)
            if total > MAX_OUTPUT * 4:
                raise self.fail("failed")
            try:
                event = json.loads(line)
            except ValueError:
                continue   # banners / log lines are not events
            if isinstance(event, dict):
                self.on_event(event, run)
                if run.error:
                    return
            if sum(len(p) for p in run.parts) > MAX_OUTPUT:
                raise self.fail("failed")


class _Run:
    """Mutable state for one CLI invocation."""

    def __init__(self, on_delta: Callable[[str], None]) -> None:
        self.on_delta = on_delta
        self.parts: list[str] = []
        self.final: str | None = None
        self.done = False
        self.error: str | None = None
        self.stderr = ""
        self.saw_partial = False
        self.usage: dict[str, int] = {}   # token counts the CLI reported (sizes only)

    def note_usage(self, usage: Any) -> None:
        if isinstance(usage, dict):
            for key, value in usage.items():
                if isinstance(value, int) and not isinstance(value, bool) and key.endswith("tokens"):
                    self.usage[key] = self.usage.get(key, 0) + value

    def text(self, delta: str) -> None:
        if delta:
            self.parts.append(delta)
            self.on_delta(delta)
