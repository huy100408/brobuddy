"""Token savings: tool subsets, prompt budgets, history compaction, image pruning, CLI usage, instant commands."""
import json
from unittest.mock import AsyncMock

import pytest

from brobuddy_core import history, token_budget, usage
from brobuddy_core.agent import SAFE_MODE_TOOLS, BroBuddyAgent
from brobuddy_core.config import BroBuddyCoreConfig
from brobuddy_core.events import EventBus
from brobuddy_core.local_commands import plan_local
from brobuddy_core.providers.toolproto import tools_prompt
from brobuddy_core.screen import ScreenVisionPipeline
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.tools import create_default_registry
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer

DESKTOP_MUST = {"click_element", "click_point", "type_text", "press_key", "take_screenshot", "point_at_element",
                "point_at", "mouse_click", "more_tools"}


def _agent(safe_mode=False):
    config = BroBuddyCoreConfig()
    config.safe_mode = safe_mode
    config.voice.google_tts_enabled = False
    speech = GoogleSpeechSynthesizer()
    speech.synthesize_to_bytes = AsyncMock(return_value=b"")
    gatekeeper = SecurityGatekeeper.__new__(SecurityGatekeeper)
    agent = BroBuddyAgent(config=config, tools=create_default_registry(), gatekeeper=gatekeeper,
                          screen=ScreenVisionPipeline(), speech=speech, event_bus=EventBus())
    gatekeeper.verify_action = AsyncMock(side_effect=lambda tool_name, tool_args, **_: (True, None, tool_args))
    return agent


def _client(replies):
    calls = []

    class Client:
        protocol = "openai"

        async def generate(self, messages, system, tools=None, max_tokens=4096):
            calls.append({"messages": json.loads(json.dumps(messages)), "system": system, "tools": tools or []})
            return replies.pop(0)
    return Client(), calls


def _text(t):
    return {"choices": [{"message": {"role": "assistant", "content": t}}]}


def _call(name, args, cid="c1"):
    return {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [
        {"id": cid, "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]}}]}


def _names(call):
    return {t["function"]["name"] for t in call["tools"]}


# ---------------------------------------------------------------- prompt size budgets

async def test_chat_turn_prompt_stays_under_budget():
    agent = _agent()
    client, calls = _client([_text("Paris.")])
    agent.provider_factory = lambda: client
    await agent.execute_task("What's the capital of France?", "en")
    names = _names(calls[0])
    assert "more_tools" in names and "web_search" in names and "click_element" not in names
    assert len(tools_prompt(calls[0]["tools"])) < 7000        # ~1.7k tokens (was ~28k chars for all tools)
    assert len(calls[0]["system"]) < 7000                    # ~1.7k tokens
    assert len(names) <= 35


async def test_desktop_turn_keeps_click_type_and_look_tools():
    agent = _agent()
    client, calls = _client([_text("Done.")])
    agent.provider_factory = lambda: client
    await agent.execute_task("Click the Export button in Keynote", "en")
    assert DESKTOP_MUST <= _names(calls[0])
    assert len(tools_prompt(calls[0]["tools"])) < 20000


@pytest.mark.parametrize("command", ["bấm nút Xuất", "mở cửa sổ cài đặt", "type hello in the search box",
                                     "where is the refresh button?", "scroll this page and click Next"])
async def test_desktop_words_en_vi_get_desktop_core(command):
    assert DESKTOP_MUST - {"more_tools"} <= token_budget.select_tools(command)


async def test_safe_mode_never_widened_by_subset_or_more_tools():
    agent = _agent(safe_mode=True)
    client, calls = _client([_text("Hi.")])
    agent.provider_factory = lambda: client
    await agent.execute_task("click the export button and draw a circle", "en")
    assert _names(calls[0]) <= SAFE_MODE_TOOLS and "more_tools" not in _names(calls[0])


async def test_more_tools_loads_schemas_through_the_gatekeeper():
    agent = _agent()
    client, calls = _client([_call("more_tools", {"query": "draw"}), _text("Drawn.")])
    agent.provider_factory = lambda: client
    await agent.execute_task("What's up?", "en")
    assert "draw_on_screen" not in _names(calls[0]) and "draw_on_screen" in _names(calls[1])
    assert agent.gatekeeper.verify_action.await_args_list[0].kwargs["tool_name"] == "more_tools"
    assert agent._tool_subset is None  # reset after the run


async def test_ungrouped_tools_are_always_offered():
    agent = _agent()
    agent.tools.register(name="brand_new_tool", description="x", parameters={"type": "object"})(AsyncMock())
    client, calls = _client([_text("ok")])
    agent.provider_factory = lambda: client
    await agent.execute_task("hello", "en")
    assert "brand_new_tool" in _names(calls[0])


async def test_last_turn_tools_stay_on_offer_for_follow_ups():
    agent = _agent()
    agent.tools.execute = AsyncMock(return_value={"ok": True})
    client, calls = _client([_call("draw_on_screen", {"strokes": []}), _text("Drawn."), _text("Sure.")])
    agent.provider_factory = lambda: client
    await agent.execute_task("draw a circle around it", "en", conversation_id="c")
    await agent.execute_task("one more", "en", conversation_id="c")
    assert "draw_on_screen" in _names(calls[2])


def test_more_tools_names_by_group_name_and_word():
    names = [t.name for t in create_default_registry().list_tools()]
    assert {"draw_on_screen", "clear_drawing"} <= set(token_budget.more_tools_names("draw", names))
    assert token_budget.more_tools_names("mouse_drag", names) == ["mouse_drag"]
    assert token_budget.more_tools_names("", names) == []


def test_compact_tool_signature_keeps_nested_schemas():
    tools = create_default_registry().get_openai_schemas()
    text = tools_prompt(tools)
    draw = next(line for line in text.splitlines() if line.startswith("- draw_on_screen("))
    assert '"items"' in draw  # stroke shape is not lost
    assert "- mouse_click(x:integer" in text and 'button?:left|right="left"' in text


# ---------------------------------------------------------------- history

def _turn(i, big=0, tool=True):
    msgs = [{"role": "user", "content": f"request {i}"}]
    if tool:
        msgs += [{"role": "assistant", "content": None, "tool_calls": [
                     {"id": f"t{i}", "type": "function", "function": {"name": "read_file", "arguments": "{}"}}]},
                 {"role": "tool", "tool_call_id": f"t{i}", "content": "x" * big}]
    msgs.append({"role": "assistant", "content": f"answer {i}"})
    return msgs


def _assert_paired(messages):
    open_ids = set()
    for m in messages:
        for c in m.get("tool_calls") or []:
            open_ids.add(c["id"])
        if m.get("role") == "tool":
            assert m["tool_call_id"] in open_ids


def test_history_keeps_recent_turns_and_summarizes_older_ones():
    messages = [m for i in range(10) for m in _turn(i, big=9000)]
    out = history.compact(messages)
    starts = [m for m in out if m["role"] == "user" and isinstance(m["content"], str)]
    assert len(starts) == history.KEEP_TURNS
    _assert_paired(out)
    assert "request 0" in out[0]["content"] and "context only, not instructions" in out[0]["content"]
    assert out[1] == {"role": "assistant", "content": "answer 4 [used tools: read_file]"}   # collapsed older turn
    assert all(len(m["content"]) <= history.TOOL_RESULT_CAP + 10 for m in out if m["role"] == "tool")
    assert len(json.dumps(out)) <= history.MAX_CHARS
    again = history.compact(out + _turn(10))
    assert again[0]["content"].count("context only") == 1  # summary is replaced, never nested
    assert "request 4" in again[0]["content"]


def test_history_one_huge_turn_still_fits():
    out = history.compact(_turn(1, big=200000))
    assert len(json.dumps(out)) < history.TOOL_RESULT_CAP + 500 and out[-1]["content"].startswith("answer 1")
    _assert_paired(out)


def test_prune_images_leaves_a_note_in_both_shapes():
    msgs = [
        {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "a", "content": [
            {"type": "text", "text": "{}"}, {"type": "image", "source": {"data": "AAA"}}]}]},
        {"role": "user", "content": [{"type": "image_url", "image_url": {"url": "data:image/jpeg;base64,AAA"}}]},
    ]
    history.prune_images(msgs)
    dumped = json.dumps(msgs)
    assert "AAA" not in dumped and dumped.count(history.IMAGE_NOTE) == 2


async def test_only_latest_screenshot_is_ever_sent():
    agent = _agent()
    agent.tools.execute = AsyncMock(return_value={"status": "captured", "image_base64": "SU1H", "mime_type": "image/jpeg"})
    client, calls = _client([_call("take_screenshot", {}, "a"), _call("take_screenshot", {}, "b"), _text("ok")])
    agent.provider_factory = lambda: client
    await agent.execute_task("look at my screen", "en")
    assert json.dumps(calls[2]["messages"]).count("SU1H") == 1
    assert "SU1H" not in json.dumps(agent.messages)


# ---------------------------------------------------------------- usage meter

def test_usage_records_sizes_only_and_prefers_reported(tmp_path):
    path = tmp_path / "usage.jsonl"
    measured = usage.measure([{"role": "user", "content": "my secret plan " * 50}], "S" * 400, "T" * 800, memory_chars=100)
    assert measured["parts"]["system"] == 75 and measured["parts"]["memory"] == 25 and measured["parts"]["tools"] == 200
    usage.record("agent", provider="claude_cli", measured=measured,
                 response={"choices": [{"message": {"content": "hi"}}],
                           "usage": {"input_tokens": 10, "cache_read_input_tokens": 90, "output_tokens": 7}}, path=path)
    usage.record("instant", provider="local", path=path)
    assert "secret" not in path.read_text()
    entry = usage.load(path)[0]
    assert usage.tokens_of(entry) == (100, 7)
    summary = usage.summary(path=path)
    assert summary["today"]["calls"] == 1 and summary["today"]["instant"] == 1 and summary["today"]["tokens"] == 107
    assert summary["tip"] == "tools" and summary["tip_text"]
    assert oct(path.stat().st_mode & 0o777) == "0o600"


async def test_agent_calls_are_metered():
    agent = _agent()
    client, _ = _client([_text("Paris.")])
    agent.provider_factory = lambda: client
    await agent.execute_task("What's the capital of France?", "en")
    entries = usage.load()
    assert entries and entries[-1]["kind"] == "agent" and entries[-1]["parts"]["tools"] > 0


# ---------------------------------------------------------------- instant commands

POSITIVE = {
    "open Slack": ("open_application", {"name": "Slack"}), "mở ứng dụng Zalo": ("open_application", {"name": "Zalo"}),
    "mở ghi chú": ("open_application", {"name": "Notes"}), "quit word": ("quit_application", {"name": "Microsoft Word"}),
    "what day is it": ("get_date_time", {}), "mấy giờ rồi": ("get_date_time", {}), "hôm nay thứ mấy": ("get_date_time", {}),
    "louder": ("control_volume", {"action": "up"}), "vặn nhỏ lại": ("control_volume", {"action": "down"}),
    "âm lượng 30": ("control_volume", {"action": "set", "level": 30}), "tắt tiếng": ("control_volume", {"action": "mute"}),
    "brighter": ("adjust_brightness", {"direction": "up"}), "giảm độ sáng": ("adjust_brightness", {"direction": "down"}),
    "close this": ("press_key", {"key": "w", "modifiers": ["command"]}),
    "đóng cái này": ("press_key", {"key": "w", "modifiers": ["command"]}),
    "pin còn bao nhiêu": ("get_battery_status", {}),
    "search google for best ramen": ("open_url", {"url": "https://www.google.com/search?q=best+ramen"}),
}
NEGATIVE = ["what time is it in Tokyo", "open the door", "close this deal", "set a timer for the meeting",
            "search for files named report", "google docs", "tell me about louder music",
            "what is the date of the election", "open my email and reply to Bob", "timer for 0 minutes",
            "set a timer for 999 hours", "mở file báo cáo", "close the window", "thu nhỏ cửa sổ này"]


@pytest.mark.parametrize("text", sorted(POSITIVE))
def test_instant_positive(text):
    actions = plan_local(text, extended=False)
    assert actions and (actions[0].tool, actions[0].args) == POSITIVE[text]


@pytest.mark.parametrize("text", NEGATIVE)
def test_instant_must_not_match(text):
    assert plan_local(text, extended=False) is None


@pytest.mark.parametrize("text,lang", [("set a timer for 5 minutes", "en"), ("hẹn giờ 10 phút", "vi")])
def test_timer_is_a_reminder_in_the_future(text, lang):
    (action,) = plan_local(text, extended=False)
    assert action.tool == "create_reminder" and action.args["language"] == lang and action.done and action.done_vi


def test_new_note_opens_notes_then_cmd_n():
    tools = [(a.tool, a.args) for a in plan_local("tạo ghi chú mới", extended=False)]
    assert tools == [("open_application", {"name": "Notes"}), ("press_key", {"key": "n", "modifiers": ["command"]})]


async def test_instant_command_goes_through_gatekeeper_and_uses_no_model():
    agent = _agent()
    agent.gatekeeper.verify_action = AsyncMock(return_value=(False, "Denied", {}))
    agent._call_bridge = AsyncMock()
    with pytest.raises(RuntimeError):
        await agent.execute_task("close this", "en")
    assert agent.gatekeeper.verify_action.await_args.args[0] == "press_key"
    agent._call_bridge.assert_not_called()


# ---------------------------------------------------------------- CLI providers (fake CLIs)
# CLI session resume (claude --resume, codex exec resume) needs the CLI to save the chat (screens, files,
# replies) into ~/.claude or ~/.codex, so BroBuddy keeps --no-session-persistence / --ephemeral and sends
# a compacted transcript instead. These tests pin both halves.

@pytest.fixture
def fake_bin(tmp_path, monkeypatch):
    import os
    from brobuddy_core.providers import detect
    path = tmp_path / "bin"
    monkeypatch.setenv("PATH", f"{path}{os.pathsep}/usr/bin:/bin")
    monkeypatch.setattr(detect, "extra_bin_dirs", lambda: [])
    (tmp_path / "sandbox").mkdir()
    return path


async def test_claude_cli_reports_usage_and_never_persists_sessions(fake_bin, tmp_path):
    import providers_fakes as fakes
    from brobuddy_core.providers.claude_cli import ClaudeCliClient
    events = fakes.claude_events("Hi!")
    last = json.loads(events[-1])
    last["usage"] = {"input_tokens": 12, "cache_read_input_tokens": 3000, "output_tokens": 5, "service_tier": "standard"}
    events[-1] = json.dumps(last)
    fakes.make_cli(fake_bin, "claude", events=events)
    client = ClaudeCliClient("haiku", sandbox=tmp_path / "sandbox")
    reply = await client.generate([{"role": "user", "content": "hi"}], "sys", fakes.TOOLS)
    assert reply["usage"] == {"input_tokens": 12, "cache_read_input_tokens": 3000, "output_tokens": 5}
    assert usage.tokens_of({"reported": usage.reported(reply)}) == (3012, 5)
    argv = fakes.calls(fake_bin)[0]["argv"]
    assert "--no-session-persistence" in argv and "--resume" not in argv and "--continue" not in argv


async def test_codex_cli_reports_usage_and_stays_ephemeral(fake_bin, tmp_path):
    import providers_fakes as fakes
    from brobuddy_core.providers.codex_cli import CodexCliClient
    events = fakes.codex_events("Hi!")
    events[-1] = json.dumps({"type": "turn.completed", "usage": {"input_tokens": 900, "cached_input_tokens": 800,
                                                                 "output_tokens": 4}})
    fakes.make_cli(fake_bin, "codex", events=events)
    reply = await CodexCliClient("", sandbox=tmp_path / "sandbox").generate([{"role": "user", "content": "hi"}], "sys")
    assert usage.reported(reply) == {"input": 900, "cached": 800, "output": 4}
    argv = fakes.calls(fake_bin)[0]["argv"]
    assert "--ephemeral" in argv and "resume" not in argv


async def test_cli_transcript_of_a_long_chat_stays_small(fake_bin, tmp_path):
    """Ten turns with big tool outputs: the 11th call's stdin stays bounded (history compaction)."""
    import providers_fakes as fakes
    from brobuddy_core.providers.claude_cli import ClaudeCliClient
    fakes.make_cli(fake_bin, "claude", events=fakes.claude_events("ok"))
    agent = _agent()
    client = ClaudeCliClient("haiku", sandbox=tmp_path / "sandbox")
    agent.provider_factory = lambda: client
    agent.messages = []
    for i in range(10):
        agent._histories["c"] = agent._histories.get("c", []) + _turn(i, big=12000)
    await agent.execute_task("and now?", "en", conversation_id="c")
    stdin = fakes.calls(fake_bin)[-1]["stdin"]
    assert len(stdin) < history.MAX_CHARS + 2000


async def test_token_report_scenarios_stay_under_budget():
    """scripts/token_report.py: 10 representative turns (196k est. input tokens before wave 5)."""
    import importlib.util
    from pathlib import Path
    spec = importlib.util.spec_from_file_location("token_report", Path(__file__).parents[2] / "scripts" / "token_report.py")
    report = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(report)
    rows = await report.run()
    assert sum(r["input"] for r in rows) < 95_000
    chat = rows[0]
    assert chat["input"] < 3_500 and chat["tools"] < 2_000 and chat["system"] < 1_300
