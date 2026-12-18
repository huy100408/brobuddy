"""Codex (official `codex` CLI) as a text-only LLM using the user's own ChatGPT subscription.

Flags verified against `codex exec --help` / `codex features list` (codex-cli 0.173):
  exec --json                 JSONL events on stdout
  --sandbox read-only         the strictest sandbox
  --ephemeral                 no session files
  --skip-git-repo-check       we run in an empty private directory
  --ignore-user-config        ignore ~/.codex/config.toml (auth still comes from CODEX_HOME, which we never read)
  --ignore-rules              ignore execpolicy rules
  --disable shell_tool        (+ plugins, apps, browser/computer use, image generation, multi-agent, hooks,
                               goals, memories): no command execution or side tools at all
  -c web_search="disabled"    no web tool
The adapter ALSO aborts if any command/file/MCP/web item shows up in the event stream.
Prompt is sent on stdin (no `-` argument, so `--image` lists can't swallow it).
"""
from __future__ import annotations

import base64
import os
import uuid
from pathlib import Path

from brobuddy_core.providers import detect
from brobuddy_core.providers import kinds as K
from brobuddy_core.providers.cli_base import CliClient, _Run, classify

_HARMLESS_ITEMS = {"agent_message", "reasoning", "todo_list", "error", "plan"}
_DISABLE = ("shell_tool", "unified_exec", "plugins", "apps", "browser_use", "browser_use_external", "computer_use",
            "image_generation", "multi_agent", "multi_agent_v2", "hooks", "goals", "memories",
            "standalone_web_search", "js_repl", "code_mode")
_FEATURES_CACHE: dict[str, set[str]] = {}
_PREAMBLE = ("You are the language model behind a desktop assistant called BroBuddy. You have NO tools of your own: "
             "do not try to run commands, read files or browse. Answer in plain text. Follow the instructions below.")


def _codex_features(binary: str) -> set[str]:
    if binary not in _FEATURES_CACHE:
        code, out = detect._run([binary, "features", "list"], 10)
        _FEATURES_CACHE[binary] = {line.split()[0] for line in out.splitlines() if line.strip()} if code == 0 else set()
    return _FEATURES_CACHE[binary]


class CodexCliClient(CliClient):
    kind = K.CODEX_CLI
    binary_name = "codex"

    def prepare_files(self, system: str, images: list[dict], sandbox: Path) -> dict[str, Path]:
        files: dict[str, Path] = {}
        for index, image in enumerate(images[:8]):
            suffix = {"image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp", "image/gif": ".gif"}.get(
                image["media_type"], ".png")
            path = sandbox / f".img-{uuid.uuid4().hex}{suffix}"
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as handle:
                handle.write(base64.b64decode(image["data"]))
            files[f"image{index}"] = path
        return files

    def build_argv(self, binary: str, system: str, images: list[dict], files: dict[str, Path]) -> list[str]:
        argv = [binary, "exec", "--json", "--sandbox", "read-only", "--ephemeral", "--skip-git-repo-check",
                "--ignore-user-config", "--ignore-rules", "-c", 'web_search="disabled"', "-C", str(self._sandbox())]
        known = _codex_features(binary)
        for feature in (_DISABLE if known else ("shell_tool",)):
            if not known or feature in known:
                argv += ["--disable", feature]
        for key, path in files.items():
            if key.startswith("image"):
                argv += ["-i", str(path)]
        if self.model:
            argv += ["-m", self.model]
        return argv

    def stdin_bytes(self, system: str, transcript: str, images: list[dict]) -> bytes:
        return f"{_PREAMBLE}\n\n<instructions>\n{system}\n</instructions>\n\n{transcript}".encode("utf-8")

    def on_event(self, event: dict, run: _Run) -> None:
        kind = event.get("type")
        if kind in ("item.started", "item.updated", "item.completed"):
            item = event.get("item") or {}
            item_type = item.get("type")
            if item_type not in _HARMLESS_ITEMS:
                run.error = "unsafe_cli"   # command_execution, file_change, mcp_tool_call, web_search, ...
            elif item_type == "agent_message" and kind == "item.completed" and isinstance(item.get("text"), str):
                run.text(item["text"])
        elif kind == "turn.completed":
            run.done = True
            run.note_usage(event.get("usage"))
        elif kind == "turn.failed":
            run.done = True
            run.error = classify(str((event.get("error") or {}).get("message", "")), run.stderr)
        elif kind == "error":
            message = str(event.get("message", ""))
            code = classify(message)
            # Codex retries sign-in/limit errors several times; don't make the user wait for that.
            if code in ("not_signed_in", "rate_limited"):
                run.error = code
        elif kind == "thread.started" or kind == "turn.started":
            pass
