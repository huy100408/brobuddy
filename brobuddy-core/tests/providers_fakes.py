"""Fake `claude` / `codex` executables and event builders for provider tests (no network, no real CLI)."""
from __future__ import annotations

import json
import stat
import sys
from pathlib import Path

SCRIPT = r'''#!%(python)s
import json, os, pathlib, sys, time
here = pathlib.Path(__file__).resolve().parent
sc = json.loads((here / "scenario.json").read_text())
args = sys.argv[1:]

def log(entry):
    with open(here / "calls.jsonl", "a") as handle:
        handle.write(json.dumps(entry) + "\n")

if args[:1] == ["--version"]:
    print(sc.get("version", "9.9.9 (Fake)"))
    sys.exit(0)
if args[:2] == ["auth", "status"] or args[:2] == ["login", "status"]:
    if sc.get("status_hang"):
        time.sleep(60)
    ok = sc.get("logged_in", True)
    if args[0] == "auth":
        print(json.dumps({"loggedIn": ok, "authMethod": "oauth_token"}))
    else:
        print("Logged in using ChatGPT" if ok else "Not logged in")
    sys.exit(0 if ok else 1)
if args[:2] == ["features", "list"]:
    for name in sc.get("features", ["shell_tool", "plugins", "apps", "hooks"]):
        print(f"{name:40} stable  true")
    sys.exit(0)

stdin = sys.stdin.read()
system = ""
if "--system-prompt-file" in args:
    system = pathlib.Path(args[args.index("--system-prompt-file") + 1]).read_text()
log({"argv": args, "stdin": stdin, "system": system, "env": sorted(os.environ), "cwd": os.getcwd(),
     "pid": os.getpid()})
(here / "pid").write_text(str(os.getpid()))
if sc.get("stderr"):
    print(sc["stderr"], file=sys.stderr, flush=True)
for line in sc.get("events", []):
    print(line, flush=True)
    time.sleep(sc.get("delay", 0))
if sc.get("hang"):
    time.sleep(120)
sys.exit(sc.get("exit", 0))
'''


def make_cli(directory: Path, name: str = "claude", **scenario) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / name
    path.write_text(SCRIPT % {"python": sys.executable})
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    set_scenario(directory, **scenario)
    return path


def set_scenario(directory: Path, **scenario) -> None:
    (directory / "scenario.json").write_text(json.dumps(scenario))


def calls(directory: Path) -> list[dict]:
    log = directory / "calls.jsonl"
    return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []


# ---- Claude stream-json builders -------------------------------------------------------------------------
def claude_events(text: str, *, tools=(), mcp=(), chunks: int = 2, error: str | None = None) -> list[str]:
    out = [json.dumps({"type": "system", "subtype": "init", "tools": list(tools), "mcp_servers": list(mcp),
                       "model": "fake", "permissionMode": "dontAsk"})]
    if error is not None:
        out.append(json.dumps({"type": "result", "subtype": "success", "is_error": True, "result": error}))
        return out
    step = max(1, -(-len(text) // chunks))
    for i in range(0, len(text), step):
        out.append(json.dumps({"type": "stream_event", "event": {
            "type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": text[i:i + step]}}}))
    out.append(json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}))
    out.append(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": text}))
    return out


def codex_events(text: str, *, items=()) -> list[str]:
    out = [json.dumps({"type": "thread.started", "thread_id": "t"}), json.dumps({"type": "turn.started"})]
    for item in items:
        out.append(json.dumps({"type": "item.started", "item": item}))
    out.append(json.dumps({"type": "item.completed", "item": {"id": "i1", "type": "reasoning", "text": "thinking"}}))
    out.append(json.dumps({"type": "item.completed", "item": {"id": "i2", "type": "agent_message", "text": text}}))
    out.append(json.dumps({"type": "turn.completed", "usage": {}}))
    return out


TOOLS = [{"type": "function", "function": {"name": "open_application", "description": "Open an app.",
                                           "parameters": {"type": "object", "properties": {"name": {"type": "string"}}}}},
         {"type": "function", "function": {"name": "get_date_time", "description": "Time.", "parameters": {"type": "object"}}}]
