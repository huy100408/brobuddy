"""
Streaming shell sessions for BroBuddy Core.

PersistentShell keeps one long-lived bash/zsh process per session id so
commands share cwd, env, and history. run_shell_streaming executes a
one-shot command and streams stdout/stderr chunks to an async callback,
which the agent channel forwards into collapsible Terminal UI cards.
"""

from __future__ import annotations

import asyncio
import contextlib
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import uuid
from typing import Any, AsyncIterator, Awaitable, Callable, Dict, List, Optional

_SESSIONS: Dict[str, "PersistentShell"] = {}
_ADMIN_PASSWORD_LOADER: Optional[Callable[[], Optional[str]]] = None


def set_admin_password_loader(loader: Optional[Callable[[], Optional[str]]]) -> None:
    """Set the Mac administrator password loader callback."""
    global _ADMIN_PASSWORD_LOADER
    _ADMIN_PASSWORD_LOADER = loader


def get_admin_password() -> Optional[str]:
    """Retrieve the Mac administrator password if configured."""
    if _ADMIN_PASSWORD_LOADER is not None:
        try:
            return _ADMIN_PASSWORD_LOADER()
        except Exception:
            return None
    return None


# Secrets never reach shell children: API keys, tokens, Supabase and BroBuddy/JARVIS settings.
_SECRET_ENV = re.compile(r"(_KEY|_TOKEN|_SECRET|_PASSWORD|_PASSWD|_CREDENTIALS?)$|SECRET|PASSWORD|API_KEY|PRIVATE_KEY|"
                         r"^(SUPABASE_|BROBUDDY_|JARVIS_|ANTHROPIC_|CLAUDE_CODE_|OPENAI_|COMPOSIO_|FISH_|AWS_|"
                         r"GITHUB_TOKEN|GH_TOKEN|NPM_TOKEN|HF_TOKEN)", re.IGNORECASE)
_SUDO_WORD = re.compile(r"\bsudo\b")


def shell_env(base: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """Minimal environment for shell children: the parent's env minus every secret-looking variable."""
    source = os.environ if base is None else base
    env = {k: v for k, v in source.items() if not _SECRET_ENV.search(k) and k != "SUDO_ASKPASS"}
    env.setdefault("PATH", "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin")
    return env


_ASKPASS_HELPER = """#!/bin/sh
# BroBuddy SUDO_ASKPASS helper: asks the BroBuddy process for the admin password over a private
# socket at call time. The password is never stored in this file, in argv or in the environment.
exec {python} -I -S -c 'import socket,sys
s=socket.socket(socket.AF_UNIX);s.settimeout(30);s.connect(sys.argv[1]);b=b""
while True:
    c=s.recv(4096)
    if not c:break
    b+=c
sys.stdout.buffer.write(b)' {socket}
"""


@contextlib.asynccontextmanager
async def sudo_askpass(env: Dict[str, str], password_override: Optional[str] = None) -> AsyncIterator[Dict[str, str]]:
    """Yield ``env`` with SUDO_ASKPASS pointing at a 0700 helper in a private 0700 temp dir.

    The helper fetches the password from this process (Keychain loader, called at request time)
    over a 0600 Unix socket; it is served at most 3 times (sudo retries) and the directory is
    removed when the command ends. Without a configured password, ``env`` is yielded unchanged.
    """
    if password_override is None and _ADMIN_PASSWORD_LOADER is None:
        yield env
        return
    folder = tempfile.mkdtemp(prefix="bbap-")  # mode 0700
    if len(os.path.join(folder, "s")) > 100:  # AF_UNIX path limit (104 on macOS)
        os.rmdir(folder)
        folder = tempfile.mkdtemp(prefix="bbap-", dir="/tmp")
    sock_path = os.path.join(folder, "s")
    served = 0

    async def serve(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        nonlocal served
        try:
            if served < 3:
                served += 1
                secret = password_override if password_override is not None else await asyncio.to_thread(get_admin_password)
                if secret:
                    writer.write(secret.encode("utf-8") + b"\n")
                    await writer.drain()
        finally:
            writer.close()

    server = await asyncio.start_unix_server(serve, path=sock_path)
    try:
        os.chmod(sock_path, 0o600)
        helper = os.path.join(folder, "askpass")
        fd = os.open(helper, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o700)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(_ASKPASS_HELPER.format(python=shlex.quote(sys.executable), socket=shlex.quote(sock_path)))
        yield {**env, "SUDO_ASKPASS": helper}
    finally:
        server.close()
        await server.wait_closed()
        shutil.rmtree(folder, ignore_errors=True)


# Every `sudo` in the command asks the helper (-A) instead of a terminal or stdin.
_SUDO_FUNCTION = 'unalias sudo 2>/dev/null; sudo() { command sudo -A "$@"; }\n'


class PersistentShell:
    """A long-lived interactive shell process (bash/zsh)."""

    def __init__(self, shell_bin: str, cwd: str) -> None:
        self.shell_bin = shell_bin
        self.cwd = cwd
        self.proc: Optional[asyncio.subprocess.Process] = None
        self.session_id = uuid.uuid4().hex[:12]

    async def start(self) -> None:
        if self.proc is not None and self.proc.returncode is None:
            return
        self.proc = await asyncio.create_subprocess_exec(
            self.shell_bin, "-i",
            cwd=self.cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            env=shell_env(),
        )

    async def run(self, command: str, timeout_seconds: float = 60.0, on_chunk: Optional[Callable[[str, str], Awaitable[None]]] = None) -> Dict[str, Any]:
        """Run a command inside the persistent shell and capture combined output."""
        await self.start()
        assert self.proc is not None and self.proc.stdin is not None and self.proc.stdout is not None
        tag = f"__BROBUDDY_DONE_{uuid.uuid4().hex}__:"
        marker = tag + "$?"
        if not _SUDO_WORD.search(command):
            self.proc.stdin.write(f"{command}\necho {marker}\n".encode("utf-8"))
            await self.proc.stdin.drain()
            return await self._collect(tag, timeout_seconds, on_chunk)
        async with sudo_askpass({}) as extra:
            if "SUDO_ASKPASS" in extra:
                # Only the helper's path goes into the session; the password never does.
                script = (f"export SUDO_ASKPASS={shlex.quote(extra['SUDO_ASKPASS'])}\n{_SUDO_FUNCTION}{command}\n"
                          "__bb_rc=$?; unset -f sudo; unset SUDO_ASKPASS; (exit $__bb_rc)\n")
            else:
                script = f"{command}\n"
            self.proc.stdin.write(f"{script}echo {marker}\n".encode("utf-8"))
            await self.proc.stdin.drain()
            return await self._collect(tag, timeout_seconds, on_chunk)

    async def _collect(self, tag: str, timeout_seconds: float,
                       on_chunk: Optional[Callable[[str, str], Awaitable[None]]]) -> Dict[str, Any]:
        assert self.proc is not None and self.proc.stdout is not None
        output_lines: List[str] = []
        exit_code = 0
        try:
            async with asyncio.timeout(timeout_seconds):
                while True:
                    raw = await self.proc.stdout.readline()
                    if not raw:
                        break
                    line = raw.decode("utf-8", errors="replace").rstrip("\n")
                    if tag in line:  # an interactive prompt may precede it on the same line
                        try:
                            exit_code = int(line.split(tag, 1)[1].strip())
                        except (ValueError, IndexError):
                            exit_code = 0
                        break
                    output_lines.append(line)
                    if on_chunk is not None:
                        try:
                            await on_chunk("stdout", line + "\n")
                        except Exception:
                            pass
        except TimeoutError:
            return {
                "status": "timeout",
                "exit_code": -1,
                "stdout": "\n".join(output_lines),
                "stderr": f"Command timed out after {timeout_seconds} seconds.",
                "session_id": self.session_id,
            }
        output = "\n".join(output_lines)
        return {
            "status": "completed" if exit_code == 0 else "error",
            "exit_code": exit_code,
            "stdout": output,
            "stderr": "",
            "session_id": self.session_id,
        }

    async def close(self) -> None:
        if self.proc is not None and self.proc.returncode is None:
            try:
                self.proc.terminate()
                await asyncio.wait_for(self.proc.wait(), timeout=3)
            except (TimeoutError, ProcessLookupError):
                try:
                    self.proc.kill()
                except ProcessLookupError:
                    pass
        self.proc = None


async def get_or_create_session(session_id: Optional[str], cwd: Optional[str]) -> PersistentShell:
    """Fetch an existing persistent shell or create a new one."""
    if session_id and session_id in _SESSIONS:
        return _SESSIONS[session_id]
    shell_bin = "/bin/zsh" if os.path.exists("/bin/zsh") else "/bin/bash"
    resolved_cwd = os.path.expanduser(cwd) if cwd else os.getcwd()
    shell = PersistentShell(shell_bin, resolved_cwd)
    await shell.start()
    _SESSIONS[shell.session_id] = shell
    return shell


async def run_persistent_shell(
    command: str,
    session_id: Optional[str] = None,
    timeout_seconds: float = 60.0,
    cwd: Optional[str] = None,
    on_chunk: Optional[Callable[[str, str], Awaitable[None]]] = None,
) -> Dict[str, Any]:
    """Execute a command inside a persistent shell session."""
    if sys.platform == "win32":  # no persistent PowerShell session: each command runs on its own
        result = await run_shell_streaming(command, on_chunk=on_chunk, timeout_seconds=timeout_seconds, cwd=cwd)
        return {**result, "session_id": session_id}
    shell = await get_or_create_session(session_id, cwd)
    return await shell.run(command, timeout_seconds, on_chunk=on_chunk)


async def run_shell_streaming(
    command: str,
    on_chunk: Optional[Callable[[str, str], Awaitable[None]]] = None,
    timeout_seconds: float = 60.0,
    cwd: Optional[str] = None,
    admin_password: Optional[str] = None,
) -> Dict[str, Any]:
    """Run a command and stream stdout/stderr chunks to on_chunk(stream, text)."""
    resolved_cwd = os.path.expanduser(cwd) if cwd else os.getcwd()
    shell_bin = "/bin/zsh" if os.path.exists("/bin/zsh") else "/bin/bash"
    if sys.platform == "win32":
        from brobuddy_core.tools.windows import shell_argv
        return await _stream(shell_argv(command), resolved_cwd, shell_env(), on_chunk, timeout_seconds)
    if not _SUDO_WORD.search(command):
        return await _stream([shell_bin, "-c", command], resolved_cwd, shell_env(), on_chunk, timeout_seconds)
    async with sudo_askpass(shell_env(), admin_password) as env:
        final_command = (_SUDO_FUNCTION + command) if "SUDO_ASKPASS" in env else command
        return await _stream([shell_bin, "-c", final_command], resolved_cwd, env, on_chunk, timeout_seconds)


async def _stream(argv: List[str], cwd: str, env: Dict[str, str],
                  on_chunk: Optional[Callable[[str, str], Awaitable[None]]], timeout_seconds: float) -> Dict[str, Any]:
    proc = await asyncio.create_subprocess_exec(
        *argv,
        cwd=cwd,
        stdin=subprocess.DEVNULL,  # never the server's stdin; sudo uses the askpass helper
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
    )
    assert proc.stdout is not None and proc.stderr is not None

    stdout_parts: List[str] = []
    stderr_parts: List[str] = []

    async def _drain(stream: asyncio.StreamReader, name: str, sink: List[str]) -> None:
        while True:
            chunk = await stream.read(4096)
            if not chunk:
                break
            text = chunk.decode("utf-8", errors="replace")
            sink.append(text)
            if on_chunk is not None:
                try:
                    await on_chunk(name, text)
                except Exception:
                    pass

    try:
        async with asyncio.timeout(timeout_seconds):
            await asyncio.gather(
                _drain(proc.stdout, "stdout", stdout_parts),
                _drain(proc.stderr, "stderr", stderr_parts),
            )
            await proc.wait()
    except TimeoutError:
        try:
            proc.kill()
            await proc.communicate()
        except ProcessLookupError:
            pass
        return {
            "status": "timeout",
            "exit_code": -1,
            "stdout": "".join(stdout_parts),
            "stderr": f"Command timed out after {timeout_seconds} seconds.",
        }

    stdout_str = "".join(stdout_parts)
    stderr_str = "".join(stderr_parts)
    return {
        "status": "completed" if proc.returncode == 0 else "error",
        "exit_code": proc.returncode,
        "stdout": stdout_str,
        "stderr": stderr_str,
    }
