"""Claude Code (official `claude` CLI) as a text-only LLM using the user's own subscription.

Every flag below was checked against `claude --help` (v2.1.x):
  -p / --output-format stream-json / --verbose / --include-partial-messages   non-interactive streaming
  --tools ""                    "Built-in tools to make available: \"\" for none"  -> no Bash/Edit/Read/...
  --permission-mode dontAsk     + --permission-prompts none  -> anything that would prompt is denied
  --strict-mcp-config           with no --mcp-config: no MCP servers
  --disable-slash-commands      no skills/commands
  --safe-mode                   no CLAUDE.md, plugins, hooks, custom agents
  --no-session-persistence      nothing saved to disk
  --system-prompt(-file)        replaces the default coding-agent prompt with ours
We never use --bare (it would ignore the user's subscription login) and never read ~/.claude.
"""
from __future__ import annotations

import json
import os
import uuid
from pathlib import Path

from brobuddy_core.providers import kinds as K
from brobuddy_core.providers.cli_base import CliClient, _Run, classify


class ClaudeCliClient(CliClient):
    kind = K.CLAUDE_CLI
    binary_name = "claude"

    SAFE_FLAGS = ["--tools", "", "--permission-mode", "dontAsk", "--permission-prompts", "none",
                  "--strict-mcp-config", "--disable-slash-commands", "--safe-mode", "--no-session-persistence"]

    def prepare_files(self, system: str, images: list[dict], sandbox: Path) -> dict[str, Path]:
        # System prompt goes through a private 0600 file, not argv: it can exceed per-argument limits
        # and argv is visible to other processes.
        path = sandbox / f".system-{uuid.uuid4().hex}.txt"
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(system)
        return {"system": path}

    def build_argv(self, binary: str, system: str, images: list[dict], files: dict[str, Path]) -> list[str]:
        argv = [binary, "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                *self.SAFE_FLAGS, "--system-prompt-file", str(files["system"])]
        if images:
            argv += ["--input-format", "stream-json"]
        if self.model:
            argv += ["--model", self.model]
        return argv

    def stdin_bytes(self, system: str, transcript: str, images: list[dict]) -> bytes:
        if not images:
            return transcript.encode("utf-8")
        blocks: list[dict] = [{"type": "text", "text": transcript}]
        for image in images[:8]:
            blocks.append({"type": "image", "source": {"type": "base64", "media_type": image["media_type"],
                                                         "data": image["data"]}})
        line = {"type": "user", "message": {"role": "user", "content": blocks}}
        return (json.dumps(line) + "\n").encode("utf-8")

    def on_event(self, event: dict, run: _Run) -> None:
        kind = event.get("type")
        if kind == "system" and event.get("subtype") == "init":
            # Fail closed: if the CLI reports ANY tool or MCP server, it is not the text-only LLM we asked for.
            if event.get("tools") or event.get("mcp_servers"):
                run.error = "unsafe_cli"
        elif kind == "stream_event":
            inner = event.get("event") or {}
            block = inner.get("content_block") or {}
            if inner.get("type") == "content_block_start" and block.get("type") in ("tool_use", "server_tool_use", "mcp_tool_use"):
                run.error = "unsafe_cli"
            elif inner.get("type") == "content_block_delta":
                delta = inner.get("delta") or {}
                if delta.get("type") == "text_delta" and isinstance(delta.get("text"), str):
                    run.saw_partial = True
                    run.text(delta["text"])
        elif kind == "assistant":
            content = (event.get("message") or {}).get("content") or []
            if any(isinstance(b, dict) and b.get("type") in ("tool_use", "server_tool_use", "mcp_tool_use") for b in content):
                run.error = "unsafe_cli"
            elif not run.saw_partial:
                for b in content:
                    if isinstance(b, dict) and b.get("type") == "text":
                        run.text(str(b.get("text", "")))
        elif kind == "result":
            run.done = True
            run.note_usage(event.get("usage"))
            result = event.get("result") if isinstance(event.get("result"), str) else ""
            if event.get("is_error") or str(event.get("subtype", "")).startswith("error"):
                run.error = classify(result, str(event.get("api_error_status") or ""), run.stderr)
            elif result:
                run.final = result
