"""Stdio MCP client. Servers come from ~/.brobuddy/mcp.json; every call is HITL-gated."""
from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
from typing import Any

from brobuddy_core.tools.claude_env import STREAM_LINE_LIMIT, child_env
from brobuddy_core.branding import data_dir

_CONFIG = data_dir() / "mcp.json"
_sessions: dict[str, "_MCPSession"] = {}
_lock = asyncio.Lock()


def load_mcp_servers(path: Path | None = None) -> dict[str, dict[str, Any]]:
    target = path or _CONFIG
    if not target.exists():
        return {}
    data = json.loads(target.read_text(encoding="utf-8"))
    servers = data.get("mcpServers") if isinstance(data, dict) else None
    if not isinstance(servers, dict):
        return {}
    clean: dict[str, dict[str, Any]] = {}
    for name, spec in servers.items():
        if not isinstance(name, str) or not name.replace("_", "").replace("-", "").isalnum():
            continue
        if not isinstance(spec, dict):
            continue
        command = spec.get("command")
        args = spec.get("args") or []
        if not isinstance(command, str) or not command.strip() or "\n" in command or "\0" in command:
            continue
        if not isinstance(args, list) or any(not isinstance(a, str) for a in args):
            continue
        env = spec.get("env") or {}
        if not isinstance(env, dict) or any(not isinstance(k, str) or not isinstance(v, str) for k, v in env.items()):
            continue
        clean[name] = {"command": command, "args": args, "env": env}
    return clean


def _public_spec(name: str, spec: dict[str, Any]) -> dict[str, Any]:
    return {"name": name, "command": spec["command"], "args": spec["args"]}


class _MCPSession:
    """MCP stdio transport: newline-delimited JSON-RPC 2.0 with request-id correlation.

    A background reader routes each response to the request with the same id; notifications and
    server-to-client requests are not replies (requests get a JSON-RPC "method not found" error),
    stdout lines that are not JSON are ignored, and every request has a timeout.
    """

    PROTOCOL_VERSION = "2024-11-05"

    def __init__(self, name: str, spec: dict[str, Any], timeout: float = 30.0) -> None:
        self.name = name
        self.spec = spec
        self.timeout = timeout
        self.proc: asyncio.subprocess.Process | None = None
        self._id = 0
        self._pending: dict[int, asyncio.Future] = {}
        self._reader: asyncio.Task | None = None
        self._write_lock = asyncio.Lock()
        self.tools: list[dict[str, Any]] = []
        self.server_info: dict[str, Any] = {}

    async def start(self) -> None:
        from brobuddy_core.tools.session import shell_env
        env = shell_env(child_env())
        env.update(self.spec["env"])  # explicit per-server settings from ~/.brobuddy/mcp.json
        env["PATH"] = os.environ.get("PATH", "/usr/bin:/bin:/opt/homebrew/bin")
        self.proc = await asyncio.create_subprocess_exec(
            self.spec["command"],
            *self.spec["args"],
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            env=env,
            limit=STREAM_LINE_LIMIT,
        )
        self._reader = asyncio.create_task(self._read_loop())
        try:
            init = await self._rpc("initialize", {
                "protocolVersion": self.PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "brobuddy", "version": "1.0.0"},
            })
            if not init.get("protocolVersion"):
                raise RuntimeError(f"MCP server '{self.name}' sent an invalid initialize result.")
            self.server_info = init.get("serverInfo") or {}
            await self._notify("notifications/initialized")
            listed = await self._rpc("tools/list", {})
            tools = listed.get("tools") or []
            self.tools = [t for t in tools if isinstance(t, dict)]
        except BaseException:
            await self.close()
            raise

    async def call(self, tool: str, arguments: dict[str, Any]) -> Any:
        return await self._rpc("tools/call", {"name": tool, "arguments": arguments or {}})

    async def close(self) -> None:
        if self._reader is not None:
            self._reader.cancel()
            await asyncio.gather(self._reader, return_exceptions=True)
            self._reader = None
        if self.proc and self.proc.returncode is None:
            self.proc.kill()
            await self.proc.wait()
        self.proc = None
        self._fail_pending(RuntimeError(f"MCP server '{self.name}' closed."))

    def _fail_pending(self, exc: Exception) -> None:
        for future in self._pending.values():
            if not future.done():
                future.set_exception(exc)
        self._pending.clear()

    async def _notify(self, method: str, params: dict[str, Any] | None = None) -> None:
        msg: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            msg["params"] = params
        await self._write(msg)

    async def _rpc(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        self._id += 1
        req_id = self._id
        future: asyncio.Future = asyncio.get_running_loop().create_future()
        self._pending[req_id] = future
        try:
            await self._write({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params})
            msg = await asyncio.wait_for(future, self.timeout)
        except asyncio.TimeoutError:
            raise RuntimeError(f"MCP {self.name} {method} timed out after {self.timeout:g}s.") from None
        finally:
            self._pending.pop(req_id, None)
        if msg.get("error") is not None:
            err = msg["error"] if isinstance(msg["error"], dict) else {}
            raise RuntimeError(f"MCP {self.name} {method} failed ({err.get('code', '?')}).")
        result = msg.get("result")
        return result if isinstance(result, dict) else {}

    async def _write(self, msg: dict[str, Any]) -> None:
        if not self.proc or not self.proc.stdin or self.proc.returncode is not None:
            raise RuntimeError(f"MCP server '{self.name}' is not running.")
        line = json.dumps(msg, separators=(",", ":"), ensure_ascii=False) + "\n"
        async with self._write_lock:
            self.proc.stdin.write(line.encode("utf-8"))
            await self.proc.stdin.drain()

    async def _read_loop(self) -> None:
        assert self.proc is not None and self.proc.stdout is not None
        try:
            while True:
                raw = await self.proc.stdout.readline()
                if not raw:
                    break
                try:
                    msg = json.loads(raw.decode("utf-8", errors="replace"))
                except ValueError:
                    continue  # stray log output on stdout
                if not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0":
                    continue
                if "method" in msg:
                    if "id" in msg:  # a server-to-client request: this client offers no methods
                        await self._write({"jsonrpc": "2.0", "id": msg["id"],
                                           "error": {"code": -32601, "message": "Method not found"}})
                    continue  # notifications are ignored
                future = self._pending.get(msg.get("id")) if isinstance(msg.get("id"), int) else None
                if future is not None and not future.done():
                    future.set_result(msg)
        except (asyncio.LimitOverrunError, ValueError, RuntimeError, ConnectionError):
            pass
        finally:
            self._fail_pending(RuntimeError(f"MCP server '{self.name}' closed."))


async def _session(name: str) -> _MCPSession:
    servers = load_mcp_servers()
    if name not in servers:
        raise RuntimeError(f"Unknown MCP server '{name}'. Add it to ~/.brobuddy/mcp.json.")
    async with _lock:
        session = _sessions.get(name)
        if session and session.proc and session.proc.returncode is None:
            return session
        if session:
            await session.close()
        session = _MCPSession(name, servers[name])
        await session.start()
        _sessions[name] = session
        return session


async def list_mcp_tools() -> dict[str, Any]:
    """List configured MCP servers and their tools. Does not print env or secrets."""
    servers = load_mcp_servers()
    listed = []
    for name, spec in servers.items():
        entry: dict[str, Any] = {**_public_spec(name, spec), "tools": [], "ok": False}
        try:
            session = await _session(name)
            entry["tools"] = [
                {"name": tool.get("name"), "description": (tool.get("description") or "")[:240]}
                for tool in session.tools
                if isinstance(tool, dict)
            ]
            entry["ok"] = True
        except Exception as exc:
            entry["error"] = str(exc)
        listed.append(entry)
    return {"ok": True, "config": str(_CONFIG), "servers": listed, "count": len(listed)}


async def call_mcp_tool(server: str, tool: str, arguments: dict[str, Any] | None = None) -> dict[str, Any]:
    """Call one tool on a configured MCP server. Side effects still go through HITL."""
    name = (server or "").strip()
    tool_name = (tool or "").strip()
    if not name or not tool_name:
        return {"ok": False, "error": "server and tool are required."}
    session = await _session(name)
    result = await session.call(tool_name, arguments or {})
    return {"ok": True, "server": name, "tool": tool_name, "result": result}


def register_mcp_tools(registry) -> None:
    registry.register(
        "list_mcp_tools",
        "List MCP servers from ~/.brobuddy/mcp.json and the tools each server exposes. Never prints credentials.",
        {"type": "object", "properties": {}},
    )(list_mcp_tools)
    registry.register(
        "call_mcp_tool",
        "Call a tool on a configured MCP server (server, tool, arguments). Requires approval.",
        {
            "type": "object",
            "properties": {
                "server": {"type": "string"},
                "tool": {"type": "string"},
                "arguments": {"type": "object"},
            },
            "required": ["server", "tool"],
        },
    )(call_mcp_tool)
