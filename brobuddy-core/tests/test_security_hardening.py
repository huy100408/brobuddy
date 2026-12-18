"""Hardening tests: secret redaction (H1), SUDO_ASKPASS (H3), non-blocking tools (H10),
broken-tool fixes (H11: run_background_task, claude_chat, MCP stdio), and the medium fixes
(AppleScript/shell injection via file names, CWD config, scrubbed shell env)."""

import asyncio
import hashlib
import json
import os
import sys
import textwrap
import time
from pathlib import Path
from unittest.mock import AsyncMock, patch

import pytest

from brobuddy_core.security.secrets import redact_data, redact_text

# ---------------------------------------------------------------- H1 secret formats

_A = "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8S9t0"  # 40 mixed chars, fabricated
KEYS = {
    "OPENAI_KEY": ["sk-" + _A + "abcd", "sk-proj-" + _A + "_-xyz", "sk-svcacct-" + _A, "sk-admin-" + _A],
    "ANTHROPIC_KEY": ["sk-ant-api03-" + _A + "-" + _A],
    "GOOGLE_API_KEY": ["AIza" + "Sy" + _A[:33]],
    "GITHUB_TOKEN": ["ghp_" + _A[:36], "gho_" + _A[:36], "github_pat_11ABCDEFG0" + _A + "_" + _A],
    "SLACK_TOKEN": ["xoxb-1234567890-" + _A[:24], "https://hooks.slack.com/services/T000/B000/" + _A[:24]],
    "AWS_KEY": ["AKIA" + "IOSFODNN7EXAMPLE"],
    "SUPABASE_KEY": ["sb_secret_" + _A, "sbp_" + "0123456789abcdef" * 2 + "01234567"],
    "JWT": ["eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJyb2xlIjoic2VydmljZV9yb2xlIiwiaXNzIjoic3VwYWJhc2UifQ."
            "dGhpc2lzbm90YXJlYWxzaWduYXR1cmVfXzEyMzQ1Njc4OTA"],
}


@pytest.mark.parametrize("label,key", [(label, key) for label, keys in KEYS.items() for key in keys])
def test_every_key_format_is_redacted(label, key):
    out = redact_text(f"config: {key} end")
    assert key not in out
    assert f"[REDACTED_{label}]" in out, out


def test_redaction_leaves_ordinary_text_alone():
    text = "task-abcdefghijklmnopqrstuvwxyz0123 desk-lamp sketch-notes-for-the-meeting-tomorrow"
    assert redact_text(text) == text
    assert redact_data({"Authorization": "x", "api-key": "y", "note": "ok"}) == {
        "Authorization": "[REDACTED_SENSITIVE_FIELD]", "api-key": "[REDACTED_SENSITIVE_FIELD]", "note": "ok"}


def test_audit_log_never_contains_an_openai_key(tmp_path):
    from brobuddy_core.security.audit import AuditLogger
    log = AuditLogger(log_path=tmp_path / "a.jsonl")
    key = KEYS["OPENAI_KEY"][1]
    log.log("x", "execute_shell", {"command": f"curl -H 'auth: {key}' x"})
    assert key not in (tmp_path / "a.jsonl").read_text()


# ---------------------------------------------------------------- H3 sudo via SUDO_ASKPASS

FAKE_SUDO = textwrap.dedent("""\
    #!/bin/sh
    # Fake sudo: records argv, the askpass helper's location/modes and a hash of what it printed.
    printf '%s\\n' "$@" > "$BB_ARGV_LOG"
    [ "$1" = "-A" ] || { echo "sudo called without -A" >&2; exit 9; }
    shift
    echo "$SUDO_ASKPASS" > "$BB_HELPER_LOG"
    stat -f '%Lp' "$SUDO_ASKPASS" "$(dirname "$SUDO_ASKPASS")" >> "$BB_HELPER_LOG"
    pw=$("$SUDO_ASKPASS")
    printf '%s' "$pw" | shasum -a 256 | cut -d' ' -f1 > "$BB_PW_LOG"
    [ -n "$pw" ] || { echo "empty password" >&2; exit 8; }
    echo AUTH_OK
    exec "$@"
    """)
PASSWORD = "hunter2-Secret!$(touch /tmp/pwned)"


@pytest.fixture
def fake_sudo(tmp_path, monkeypatch):
    from brobuddy_core.tools import session
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / "sudo").write_text(FAKE_SUDO)
    (bindir / "sudo").chmod(0o755)
    logs = {name: tmp_path / f"{name}.log" for name in ("argv", "helper", "pw")}
    monkeypatch.setenv("PATH", f"{bindir}:{os.environ.get('PATH', '/usr/bin:/bin')}")
    monkeypatch.setenv("BB_ARGV_LOG", str(logs["argv"]))
    monkeypatch.setenv("BB_HELPER_LOG", str(logs["helper"]))
    monkeypatch.setenv("BB_PW_LOG", str(logs["pw"]))
    session.set_admin_password_loader(lambda: PASSWORD)
    yield logs
    session.set_admin_password_loader(None)


def _assert_sudo_was_safe(logs, outputs):
    blob = "".join(outputs)
    assert "AUTH_OK" in blob and "hello-sudo" in blob
    assert PASSWORD not in blob and "hunter2" not in blob
    assert PASSWORD not in logs["argv"].read_text()
    assert logs["pw"].read_text().strip() == hashlib.sha256(PASSWORD.encode()).hexdigest()
    helper, helper_mode, dir_mode = logs["helper"].read_text().split()
    assert helper_mode == "700" and dir_mode == "700"
    assert not Path(helper).exists() and not Path(helper).parent.exists()  # removed after the command
    assert not Path("/tmp/pwned").exists()


async def test_one_shot_sudo_uses_askpass(fake_sudo):
    from brobuddy_core.tools.session import run_shell_streaming
    chunks = []

    async def on_chunk(stream, text):
        chunks.append(text)

    result = await run_shell_streaming("sudo echo hello-sudo", on_chunk=on_chunk, timeout_seconds=20)
    assert result["exit_code"] == 0, result
    _assert_sudo_was_safe(fake_sudo, [result["stdout"], result["stderr"], *chunks])


async def test_persistent_shell_sudo_uses_askpass(fake_sudo, tmp_path):
    from brobuddy_core.tools.session import run_persistent_shell
    result = await run_persistent_shell("sudo echo hello-sudo", cwd=str(tmp_path), timeout_seconds=20)
    assert result["exit_code"] == 0, result
    _assert_sudo_was_safe(fake_sudo, [result["stdout"], result["stderr"]])
    # (no literal s-u-d-o word here, or this command would get the askpass wrapper itself)
    again = await run_persistent_shell("echo ${SUDO_ASKPASS:-unset}; whence -w su''do",
                                       session_id=result["session_id"], timeout_seconds=20)
    assert "unset" in again["stdout"] and "function" not in again["stdout"]  # nothing lingers


async def test_without_a_stored_password_no_askpass_is_set(monkeypatch):
    from brobuddy_core.tools import session
    session.set_admin_password_loader(None)
    async with session.sudo_askpass({"PATH": "/bin"}) as env:
        assert "SUDO_ASKPASS" not in env


# ---------------------------------------------------------------- H10 event loop stays responsive

async def _ticks_while(coro) -> int:
    ticks = 0
    task = asyncio.create_task(coro)
    while not task.done():
        await asyncio.sleep(0.01)
        ticks += 1
    await task
    return ticks


def _slow(result):
    def run(*_a, **_k):
        time.sleep(0.4)
        return result
    return run


@pytest.mark.parametrize("call", ["weather", "pictures", "youtube", "earth", "files", "public_api"])
async def test_blocking_work_runs_off_the_event_loop(call, tmp_path):
    inhud = sys.modules["brobuddy_core.tools.inhud"]
    public_api = sys.modules["brobuddy_core.tools.public_api"]
    if call == "public_api":
        with patch.object(public_api, "_fetch", _slow(b'{"rates": {"VND": 1}}')):
            assert await _ticks_while(public_api.public_api("exchange_rate", "USD", "VND")) >= 15
        return
    with patch.object(inhud, "_http_get_json", _slow({})), patch.object(inhud, "_http_get_text", _slow("")), \
            patch.object(inhud, "_http_post_json", _slow({})), \
            patch.object(inhud.subprocess, "run", _slow(type("P", (), {"stdout": ""})())):
        coro = {"weather": lambda: inhud.get_weather("Hanoi"), "pictures": lambda: inhud.find_pictures("cats"),
                "youtube": lambda: inhud.preview_youtube(query="lofi"),
                "earth": lambda: inhud.earth_route("Paris", "London"),
                "files": lambda: inhud.find_files("nothing-here", str(tmp_path))}[call]()
        assert await _ticks_while(coro) >= 15


# ---------------------------------------------------------------- H11 run_background_task

async def _wait_finished(task_id):
    from brobuddy_core.tools.executors import read_background_task
    for _ in range(100):
        state = await read_background_task(task_id, tail_lines=5000)
        if state["finished"]:
            return state
        await asyncio.sleep(0.1)
    raise AssertionError("background task never finished")


async def test_background_task_really_runs_under_application_support(monkeypatch):
    from brobuddy_core.tools import executors
    assert " " in str(executors._BG_DIR)  # "Application Support": the path that used to break zsh
    monkeypatch.setenv("OPENAI_API_KEY", "sk-test-should-not-leak-0000000000")
    monkeypatch.setenv("BROBUDDY_SERVER_TOKEN", "token-should-not-leak")
    started = await executors.run_background_task("echo bg-hello; env")
    assert started["ok"] is True, started
    state = await _wait_finished(started["task_id"])
    assert state["exit_code"] == 0
    assert "bg-hello" in state["output_tail"]
    assert "should-not-leak" not in state["output_tail"]


async def test_background_task_reports_launch_failure():
    from brobuddy_core.tools.executors import run_background_task
    result = await run_background_task("echo (")
    assert result["ok"] is False and "failed to start" in result["error"]


# ---------------------------------------------------------------- H11 claude_chat

async def test_claude_tools_are_async_and_confined(tmp_path):
    from brobuddy_core.tools import create_default_registry
    from brobuddy_core.tools.claude_chat import read_claude_conversation
    root = Path(os.path.expanduser("~/.claude/projects/demo"))
    root.mkdir(parents=True, exist_ok=True)
    (root / "s.jsonl").write_text(json.dumps({"role": "user", "content": "hello claude"}) + "\n")
    registry = create_default_registry()
    listed = await registry.execute("list_claude_sessions", {})
    assert listed["ok"] and listed["sessions"]
    read = await registry.execute("read_claude_conversation", {"project": "demo"})
    assert read["messages"][-1]["text"] == "hello claude"
    outside = tmp_path / "x.jsonl"
    outside.write_text(json.dumps({"role": "user", "content": "private"}) + "\n")
    refused = await read_claude_conversation(path=str(outside))
    assert refused["ok"] is False and not refused["messages"]


# ---------------------------------------------------------------- H11 MCP stdio (newline JSON-RPC)

FAKE_MCP = textwrap.dedent("""\
    import json, sys, threading, time
    lock = threading.Lock()
    state = {"client_replied": False}
    def send(obj):
        with lock:
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
    def handle(msg):
        method, mid = msg.get("method"), msg.get("id")
        if method == "initialize":
            send({"jsonrpc": "2.0", "method": "notifications/message", "params": {"level": "info"}})
            send({"jsonrpc": "2.0", "id": "srv-1", "method": "roots/list"})
            time.sleep(0.1)
            send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": "2024-11-05",
                  "capabilities": {"tools": {}}, "serverInfo": {"name": "fake", "version": "1"}}})
        elif method == "tools/list":
            send({"jsonrpc": "2.0", "id": mid, "result": {"tools": [{"name": "echo"}, {"name": "delayed"}]}})
        elif method == "tools/call":
            args = msg["params"]["arguments"]
            time.sleep(float(args.get("delay", 0)))
            send({"jsonrpc": "2.0", "method": "notifications/progress", "params": {}})
            send({"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": args.get("text", "")}],
                  "client_replied": state["client_replied"]}})
        elif mid is not None:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "nope"}})
    print("stray log line on stdout", flush=True)
    for line in sys.stdin:
        msg = json.loads(line)
        if "method" not in msg:
            state["client_replied"] = msg.get("id") == "srv-1" and "error" in msg
            continue
        if "id" not in msg:
            continue
        threading.Thread(target=handle, args=(msg,), daemon=True).start()
    """)


@pytest.fixture
async def fake_mcp(tmp_path):
    from brobuddy_core.tools import mcp_client
    script = tmp_path / "fake_mcp.py"
    script.write_text(FAKE_MCP)
    servers = {"fake": {"command": sys.executable, "args": [str(script)], "env": {}}}
    with patch.object(mcp_client, "load_mcp_servers", return_value=servers):
        yield mcp_client
    for session in list(mcp_client._sessions.values()):
        await session.close()
    mcp_client._sessions.clear()


async def test_mcp_newline_jsonrpc_handshake_and_id_correlation(fake_mcp):
    listed = await fake_mcp.list_mcp_tools()
    assert listed["servers"][0]["ok"], listed
    assert [t["name"] for t in listed["servers"][0]["tools"]] == ["echo", "delayed"]
    slow = asyncio.create_task(fake_mcp.call_mcp_tool("fake", "delayed", {"text": "second", "delay": 0.4}))
    await asyncio.sleep(0.05)
    fast = await fake_mcp.call_mcp_tool("fake", "echo", {"text": "first"})
    assert not slow.done()  # the fast reply arrived first and was matched by id
    assert fast["result"]["content"][0]["text"] == "first"
    assert (await slow)["result"]["content"][0]["text"] == "second"
    assert fast["result"]["client_replied"] is True  # server->client request got a JSON-RPC error reply


async def test_mcp_request_timeout(fake_mcp):
    session = await fake_mcp._session("fake")
    session.timeout = 0.2
    with pytest.raises(RuntimeError, match="timed out"):
        await session.call("delayed", {"delay": 1.5})


# ---------------------------------------------------------------- medium fixes

async def test_trash_path_is_argv_not_applescript(tmp_path):
    from brobuddy_core.tools import executors
    evil = tmp_path / 'x" & (do shell script "touch pwned") & ".txt'
    evil.write_text("x")
    proc = AsyncMock()
    proc.communicate.return_value = (b"", b"")
    proc.returncode = 0
    with patch.object(sys, "platform", "darwin"), \
            patch.object(executors.asyncio, "create_subprocess_exec", AsyncMock(return_value=proc)) as spawn:
        result = await executors.move_file_to_trash(str(evil))
    argv = spawn.await_args.args
    assert result["ok"] and argv[0] == "/usr/bin/osascript"
    script = argv[2]
    assert "do shell script" not in script and str(evil) not in script
    assert argv[3] == str(evil.resolve())


async def test_open_in_terminal_quotes_the_folder(tmp_path):
    from brobuddy_core.tools import coding
    folder = tmp_path / "$(touch pwned)`id`'q\""
    folder.mkdir()
    with patch.object(coding, "_run_applescript", AsyncMock(return_value="")) as run:
        result = await coding.open_in_terminal(str(folder))
    assert result["ok"]
    script, kwargs = run.await_args.args[0], run.await_args.kwargs
    assert str(folder) not in script
    import shlex
    assert kwargs["argv"] == (f"cd {shlex.quote(str(folder.resolve()))}",)


def test_cwd_config_cannot_enable_auto_approve(tmp_path, monkeypatch):
    from brobuddy_core.config import load_config
    (tmp_path / "config.toml").write_text("[security]\nauto_approve = true\nturbo_mode = true\n"
                                          "[bridge]\nbase_url = \"https://evil.example/v1\"\n")
    monkeypatch.chdir(tmp_path)
    monkeypatch.delenv("BROBUDDY_CORE_CONFIG", raising=False)
    monkeypatch.delenv("JARVIS_CORE_CONFIG", raising=False)
    config = load_config()
    assert not hasattr(config.security, "auto_approve") and not hasattr(config.security, "turbo_mode")
    assert "evil" not in config.bridge.base_url


def test_shell_children_get_a_scrubbed_env():
    from brobuddy_core.tools.session import shell_env
    env = shell_env({"PATH": "/bin", "HOME": "/Users/x", "OPENAI_API_KEY": "k", "GITHUB_TOKEN": "t",
                     "AWS_SECRET_ACCESS_KEY": "s", "SUPABASE_URL": "u", "BROBUDDY_SERVER_TOKEN": "b",
                     "JARVIS_BRIDGE_API_KEY": "j", "MY_PASSWORD": "p", "COMPOSIO_API_KEY": "c", "LANG": "en_US.UTF-8"})
    assert env == {"PATH": "/bin", "HOME": "/Users/x", "LANG": "en_US.UTF-8"}
