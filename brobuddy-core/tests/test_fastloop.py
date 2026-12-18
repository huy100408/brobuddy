"""Wave 5 fast loop: AX-first batched plans, verify without a model call, speeds, ticker, act while talking."""
from __future__ import annotations

import asyncio
import json

import pytest

from brobuddy_core import early_start, fastloop
from brobuddy_core.events import EventBus, ToolCallEvent, ToolResultEvent
from brobuddy_core.guide.controls import Control
from brobuddy_core.ticker import StepTicker, labels


# --- a tiny fake Mac: Safari with a search field and results ---------------------------------------

class World:
    """Fake desktop. Controls change when the fake tools act on them."""

    def __init__(self):
        self.app = "Finder"
        self.typed = ""
        self.searched = False
        self.focused = ""
        self.dead_clicks = set()  # labels whose click changes nothing
        self.move_after_first = False
        self.images = 0

    def controls(self):
        if self.app != "Safari":
            return [Control(0, "AXButton", "New Folder", 10, 10, 80, 20)]
        out = [Control(0, "AXButton", "Back", 10, 10, 30, 20), Control(0, "AXTextField", "Search", 60, 10, 300, 20),
               Control(0, "AXButton", "Go", 370, 10, 30, 20)]
        if self.searched:
            out.append(Control(0, "AXLink", f"Results for {self.typed}", 20, 80, 300, 20))
        for i, c in enumerate(out, 1):
            c.id = i
        return out

    async def perceive(self, with_image):
        if with_image:
            self.images += 1
        return fastloop.Observation(app=self.app, title=f"{self.app} window", controls=self.controls(),
                                    focused={"role": "AXTextField", "label": self.focused} if self.focused else {},
                                    image="aW1n" if with_image else None)

    def run(self, tool, args):
        if tool == "open_application":
            self.app = args["name"]
        elif tool == "mouse_click":
            label = args["target_description"]
            if label in self.dead_clicks:
                return {"status": "success"}
            if label == "Search":
                self.focused = "Search"
            elif label == "Go":
                self.searched = True
            elif label.startswith("Results"):
                self.focused = "page"
        elif tool == "type_text":
            self.typed += args["text"]
        elif tool == "press_key" and args["key"] == "return":
            self.searched = True
        return {"status": "success"}


class Gate:
    def __init__(self, world, deny=()):
        self.world, self.deny, self.checked = world, set(deny), []

    async def act(self, tool, args, info):
        self.checked.append(tool)  # every action is individually gated
        if tool in self.deny:
            return fastloop.ActResult(False, "You said no.", stop=True)
        result = self.world.run(tool, args)
        return fastloop.ActResult(result.get("status") == "success")


def scripted(*replies):
    calls = []

    async def ask(system, text, image, mime, tier):
        calls.append({"system": system, "text": text, "image": image, "tier": tier})
        return replies[min(len(calls) - 1, len(replies) - 1)]
    return ask, calls


def plan(actions, done=False, say=""):
    return json.dumps({"actions": actions, "done": done, "say": say})


def run(coro):
    return asyncio.run(coro)


# --- plan parsing --------------------------------------------------------------------------------

def test_parse_plan_validates_every_action_and_caps_the_batch():
    p = fastloop.parse_plan('sure! {"actions":[{"do":"click","id":2},{"do":"type","text":"hi"},'
                            '{"do":"key","key":"Return","modifiers":["Command"]},{"do":"scroll"}],"done":true,"say":"ok"}', 3)
    assert [a["do"] for a in p.actions] == ["click", "type", "key"]
    assert p.actions[2] == {"do": "key", "key": "return", "modifiers": ["cmd"]}
    assert p.done and p.say == "ok"
    for bad in ('{"actions":[{"do":"click","id":true}]}', '{"actions":[{"do":"rm -rf"}]}',
                '{"actions":[{"do":"key","key":"a","modifiers":["hyper"]}]}', '{"actions":[{"do":"open","app":"x;rm"}]}',
                '{"actions":[{"do":"type","text":""}]}', "no json", '{"actions":"click"}'):
        assert fastloop.parse_plan(bad, 3) is None, bad
    assert fastloop.parse_plan('{"handoff":true}', 3).handoff


@pytest.mark.parametrize("text", ["open Safari and search for cats", "click the Save button", "type hello",
                                  "BroBuddy, please press return", "mở Safari rồi tìm mèo", "bấm nút Lưu",
                                  "hãy gõ xin chào", "turn on dark mode"])
def test_ui_tasks_take_the_fast_loop(text):
    assert fastloop.looks_like_ui_task(text)


@pytest.mark.parametrize("text", ["what's the weather", "how do I open Safari?", "tell me a joke",
                                  "summarize this pdf", "tại sao trời mưa", "", "open\nSafari"])
def test_other_requests_stay_on_the_normal_loop(text):
    assert not fastloop.looks_like_ui_task(text)


def test_to_tool_clicks_the_control_centre_in_global_points():
    c = Control(3, "AXButton", "Go", 100, 50, 40, 20)
    assert fastloop.to_tool({"do": "click", "id": 3}, c) == ("mouse_click", {"x": 120, "y": 60, "target_description": "Go"})
    assert fastloop.to_tool({"do": "scroll", "dir": "down"}, None) == ("mouse_scroll", {"clicks": -5})


# --- the loop ------------------------------------------------------------------------------------

def test_open_an_app_then_act_on_what_it_shows():
    world = World()
    gate = Gate(world)
    # Ids only exist for the screen they were read from, so the planner opens Safari, then plans on it.
    ask, calls = scripted(plan([{"do": "open", "app": "Safari"}]),
                          plan([{"do": "click", "id": 2}, {"do": "type", "text": "cats"}, {"do": "key", "key": "return"}],
                               done=True, say="Here are cats."))
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, settings=fastloop.FastSettings(speed="fastest"))
    assert run(loop.run("open Safari and search for cats")) == "Here are cats."
    assert gate.checked == ["open_application", "mouse_click", "type_text", "press_key"]
    assert len(calls) == 2 and "open Safari: ok" in calls[1]["text"] and "App: Safari" in calls[1]["text"]


def test_batch_runs_back_to_back_without_extra_model_calls():
    world, settings = World(), fastloop.FastSettings(speed="default")
    world.app = "Safari"
    gate = Gate(world)
    ask, calls = scripted(plan([{"do": "click", "id": 2}, {"do": "type", "text": "cats"}, {"do": "key", "key": "return"}],
                               done=True, say="Searched."))
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, settings=settings)
    assert run(loop.run("search for cats in Safari")) == "Searched."
    assert len(calls) == 1 and gate.checked == ["mouse_click", "type_text", "press_key"]
    assert world.searched and world.typed == "cats"
    assert loop.stats.verified_without_model == 3 and calls[0]["image"] is None  # AX text only, no screenshot
    assert "[2] textfield \"Search\"" in calls[0]["text"] and calls[0]["tier"] == "normal"


def test_a_stale_control_stops_the_batch_and_replans():
    world = World()
    world.app = "Safari"
    gate = Gate(world)
    ask, calls = scripted(plan([{"do": "key", "key": "return"}, {"do": "click", "id": 4}]),
                          plan([{"do": "click", "id": 4}], done=True, say="Opened."))
    # Control 4 doesn't exist before the search: the plan's second step is refused, not guessed.
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, settings=fastloop.FastSettings())
    assert run(loop.run("search and open the first result")) == "Opened."
    assert len(calls) == 2 and "no such control" in calls[1]["text"]
    assert gate.checked == ["press_key", "mouse_click"]


def test_a_click_that_changes_nothing_goes_back_to_the_model(monkeypatch):
    monkeypatch.setattr(fastloop, "SPEEDS", {**fastloop.SPEEDS, "fastest": fastloop.Speed("light", 5, 0.05, 1, 3)})
    world = World()
    world.app = "Safari"
    world.dead_clicks = {"Go"}
    gate = Gate(world)
    ask, calls = scripted(plan([{"do": "click", "id": 3}, {"do": "click", "id": 1}]), plan([], done=True, say="Hmm."))
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, settings=fastloop.FastSettings(speed="fastest"))
    assert run(loop.run("click go then back")) == "Hmm."
    assert gate.checked == ["mouse_click"] and "nothing visibly changed" in calls[1]["text"]


def test_watcher_change_counts_as_verified():
    class Watch:
        seq = 0

        def mark(self):
            Watch.seq += 1  # a frame changed right after the action
            return Watch.seq - 1

    world = World()
    world.app = "Safari"
    world.dead_clicks = {"Go"}  # AX shows nothing new, but the screen watcher saw pixels change
    gate = Gate(world)
    ask, calls = scripted(plan([{"do": "click", "id": 3}], done=True, say="Done."))
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, watcher=Watch(), settings=fastloop.FastSettings())
    assert run(loop.run("click go")) == "Done." and len(calls) == 1


def test_denied_step_ends_the_run():
    world = World()
    world.app = "Safari"
    gate = Gate(world, deny={"press_key"})
    ask, _ = scripted(plan([{"do": "type", "text": "x"}, {"do": "key", "key": "return"}, {"do": "click", "id": 1}]))
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, settings=fastloop.FastSettings(speed="fastest"))
    with pytest.raises(fastloop.Stopped, match="You said no"):
        run(loop.run("type x and send"))
    assert gate.checked == ["type_text", "press_key"]


def test_handoff_and_screenshot_requests():
    world = World()
    world.app = "Safari"
    ask, calls = scripted('{"need_screenshot":true}', plan([], done=True, say="Seen."))
    loop = fastloop.FastLoop(world.perceive, ask, Gate(world).act, settings=fastloop.FastSettings())
    assert run(loop.run("click the red thing")) == "Seen."
    assert calls[0]["image"] is None and calls[1]["image"] == "aW1n" and loop.stats.screenshots == 1
    ask, _ = scripted('{"handoff":true}')
    with pytest.raises(fastloop.Handoff):
        run(fastloop.FastLoop(world.perceive, ask, Gate(world).act).run("open safari and tell me a joke"))


def test_thin_accessibility_attaches_a_small_screenshot():
    world = World()  # Finder: one control only
    ask, calls = scripted(plan([], done=True, say="ok"))
    run(fastloop.FastLoop(world.perceive, ask, Gate(world).act, settings=fastloop.FastSettings(speed="careful")).run("click it"))
    assert calls[0]["image"] == "aW1n"


def test_app_switch_mid_batch_stops_typing_into_the_wrong_app():
    world = World()
    world.app = "Safari"
    gate = Gate(world)

    async def act(tool, args, info):
        world.app = "Mail"  # something stole focus
        return await gate.act(tool, args, info)
    ask, calls = scripted(plan([{"do": "click", "id": 2}, {"do": "type", "text": "secret plans"}]), plan([], done=True, say="."))
    run(fastloop.FastLoop(world.perceive, ask, act, settings=fastloop.FastSettings()).run("type in safari"))
    assert gate.checked == ["mouse_click"] and "app changed to Mail" in calls[1]["text"]


@pytest.mark.parametrize("speed,batch,tier", [("careful", 1, "normal"), ("default", 3, "normal"), ("fastest", 5, "light")])
def test_speeds_change_tier_and_batch_never_the_checks(speed, batch, tier):
    world = World()
    world.app = "Safari"
    gate = Gate(world)
    steps = [{"do": "click", "id": 2}, {"do": "type", "text": "cats"}, {"do": "key", "key": "return"}]
    replies = [plan(steps[i:i + batch], done=i + batch >= len(steps), say="ok") for i in range(0, len(steps), batch)]
    ask, calls = scripted(*replies)
    loop = fastloop.FastLoop(world.perceive, ask, gate.act, settings=fastloop.FastSettings(speed=speed))
    assert run(loop.run("search cats")) == "ok"
    assert gate.checked == ["mouse_click", "type_text", "press_key"]  # one gate check per action at every speed
    assert len(calls) == -(-3 // batch) and {c["tier"] for c in calls} == {tier}
    assert f"at most {batch} actions" in calls[0]["system"]


def test_settings_ignore_bad_values():
    s = fastloop.FastSettings()
    s.configure(speed="ludicrous", enabled="yes", act_while_talking=None)
    assert (s.speed, s.enabled, s.act_while_talking) == ("default", True, True)
    s.configure(speed=" Fastest ", enabled=False, act_while_talking=False)
    assert (s.speed, s.enabled, s.act_while_talking) == ("fastest", False, False)


# --- ticker --------------------------------------------------------------------------------------

def test_ticker_labels_en_vi_and_masks_secrets():
    assert labels("open_application", {"name": "Safari"}) == ("Opening Safari", "Mở Safari")
    assert labels("type_text", {"text": "cats"}) == ("Typing \u201ccats\u201d", "Gõ \u201ccats\u201d")
    assert labels("press_key", {"key": "return"}) == ("Pressing Return", "Nhấn Return")
    assert labels("mouse_click", {"x": 1, "y": 2, "target_description": "Search"}) == ("Clicking \u201cSearch\u201d", "Bấm \u201cSearch\u201d")
    assert labels("mouse_scroll", {"clicks": -5}) == ("Scrolling down", "Cuộn xuống")
    fake_key = "sk-" + "proj-" + "x" * 40  # built at runtime so secret scanners stay quiet
    assert "sk-" not in labels("type_text", {"text": fake_key})[0]
    assert labels("web_search", {"q": "x"}) is None


def test_ticker_publishes_doing_then_done_per_run():
    async def go():
        bus, seen = EventBus(), []
        StepTicker(bus)
        bus.subscribe("action_step", lambda e: seen.append((e.step, e.state, e.label_en, e.point)))
        await bus.publish(ToolCallEvent(call_id="a", tool_name="mouse_click", args={"x": 5, "y": 6, "target_description": "Go"}, run_id="r"))
        await bus.publish(ToolResultEvent(call_id="a", tool_name="mouse_click", result={}, is_error=False, run_id="r"))
        await bus.publish(ToolCallEvent(call_id="b", tool_name="get_weather", args={}, run_id="r"))
        await bus.publish(ToolCallEvent(call_id="c", tool_name="type_text", args={"text": "hi"}, run_id="r"))
        await bus.publish(ToolResultEvent(call_id="c", tool_name="type_text", result="x", is_error=True, run_id="r"))
        return seen
    assert run(go()) == [(1, "doing", "Clicking \u201cGo\u201d", {"x": 5.0, "y": 6.0}), (1, "done", "Clicking \u201cGo\u201d", None),
                         (2, "doing", "Typing \u201chi\u201d", None), (2, "failed", "Typing \u201chi\u201d", None)]


# --- act while talking ---------------------------------------------------------------------------

class Early:
    def __init__(self, front="Finder", ok=True):
        self.calls, self.front, self.ok = [], front, ok

    async def act(self, tool, args):
        self.calls.append((tool, args["name"]))
        return self.ok

    async def frontmost(self):
        return self.front


def starter(e, **kw):
    return early_start.EarlyStarter(e.act, e.frontmost, resolve=lambda n: {"safari": "Safari", "notes": "Notes"}.get(n.casefold()), **kw)


@pytest.mark.parametrize("partial,app", [("open Safari and", "safari"), ("Open safari, then search", "safari"),
                                         ("hey brobuddy please open notes then", "notes"), ("mở Safari rồi", "safari"),
                                         ("hãy mở safari và tìm", "safari"), ("open Safari", None), ("open the", None),
                                         ("what if I open safari and", None)])
def test_partial_intent_is_clear_only_before_a_continuation(partial, app):
    assert early_start.first_app(partial) == app


def test_early_step_kept_when_final_agrees():
    async def go():
        e = Early()
        s = starter(e)
        assert await s.partial("open safari and search") == "Safari"
        assert await s.partial("open safari and search for cats") is None  # one early step per utterance
        kept = await s.final("Open Safari and search for cats.")
        return e, kept
    e, kept = run(go())
    assert e.calls == [("open_application", "Safari")] and kept == "Safari"
    assert "already opened Safari" in early_start.note("Safari", "en") and "đã mở Safari" in early_start.note("Safari", "vi")


def test_early_step_undone_when_intent_changes_or_cancelled():
    async def go(final):
        e = Early(front="Mail")
        s = starter(e)
        await s.partial("open safari and")
        await asyncio.sleep(0)
        if final is None:
            await s.cancel()
        else:
            assert await s.final(final) is None
        return e.calls
    back = [("open_application", "Safari"), ("activate_application", "Mail")]
    assert run(go("open notes and write hi")) == back
    assert run(go(None)) == back


def test_early_step_never_starts_when_busy_disabled_unknown_or_already_front():
    async def go():
        e = Early(front="Safari")
        assert await starter(Early()).partial("open safari and", busy=True) is None
        assert await starter(Early(), enabled=lambda: False).partial("open safari and") is None
        assert await starter(Early()).partial("open photoshop and") is None  # not installed
        assert await starter(e).partial("open safari and") is None  # already in front
        return e.calls
    assert run(go()) == []


# --- the agent hook (real BroBuddyAgent, fake screen / model / gate / tools) ---------------------

def make_agent(tmp_path):
    from unittest.mock import AsyncMock
    from brobuddy_core.agent import BroBuddyAgent
    from brobuddy_core.config import BroBuddyCoreConfig
    from brobuddy_core.screen import ScreenVisionPipeline
    from brobuddy_core.security.approvals import ApprovalManager
    from brobuddy_core.security.audit import AuditLogger
    from brobuddy_core.security.gatekeeper import SecurityGatekeeper
    from brobuddy_core.security.policy import SecurityPolicy
    from brobuddy_core.tools import create_default_registry
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
    bus = EventBus()
    gate = SecurityGatekeeper(SecurityPolicy(strict_mode=False), ApprovalManager(default_timeout=1),
                              AuditLogger(log_path=tmp_path / "a.jsonl"), bus)
    speech = GoogleSpeechSynthesizer()
    speech.synthesize_to_bytes = AsyncMock(return_value=b"")
    return BroBuddyAgent(BroBuddyCoreConfig(), create_default_registry(), gate, ScreenVisionPipeline(), speech, bus)


def agent_with_world(tmp_path, world, replies, deny=()):
    agent = make_agent(tmp_path)
    gated, old_loop_calls = [], []

    async def verify(tool, args, **_):
        gated.append(tool)
        return (tool not in deny), ("You said no." if tool in deny else None), dict(args)

    async def execute(tool, args, language, extra=None):
        return world.run(tool, args)

    async def bridge(messages, system_prompt=None):
        old_loop_calls.append(messages)
        return {"choices": [{"message": {"role": "assistant", "content": "normal loop answer"}}]}

    ask, calls = scripted(*replies)
    agent.gatekeeper.verify_action = verify
    agent._execute_with_progress = execute
    agent._call_bridge = bridge
    agent.fast.perception = world.perceive
    agent.fast._ask = ask
    return agent, gated, calls, old_loop_calls


def test_agent_runs_ui_commands_on_the_fast_loop(tmp_path):
    world = World()
    world.app = "Safari"
    agent, gated, calls, old = agent_with_world(tmp_path, world, [plan(
        [{"do": "click", "id": 2}, {"do": "type", "text": "cats"}, {"do": "key", "key": "return"}], done=True, say="Found cats.")])
    steps = []
    agent.event_bus.subscribe("action_step", lambda e: steps.append((e.state, e.label_en)))
    assert run(agent.execute_task("search for cats in Safari")) == "Found cats."
    assert gated == ["mouse_click", "type_text", "press_key"] and len(calls) == 1 and old == []
    assert ("doing", "Typing \u201ccats\u201d") in steps and ("done", "Pressing Return") in steps
    assert agent.fast.last_stats.model_calls == 1


def test_agent_hands_off_with_what_was_done_and_never_in_guide_mode(tmp_path):
    world = World()
    world.app = "Safari"
    agent, gated, calls, old = agent_with_world(tmp_path, world, [plan([{"do": "key", "key": "return"}]), '{"handoff":true}'])
    assert run(agent.execute_task("open Safari and summarize the page")) == "normal loop answer"
    assert "Already done on screen: press return: ok" in old[0][-1]["content"]
    agent2, gated2, calls2, old2 = agent_with_world(tmp_path, World(), [plan([], done=True, say="x")])
    assert run(agent2.execute_task("click Save", mode="guide")) == "normal loop answer" and calls2 == []
    assert run(agent2.execute_task("what is 2+2")) == "normal loop answer" and calls2 == []


def test_agent_stops_when_a_step_is_denied(tmp_path):
    world = World()
    world.app = "Safari"
    agent, gated, calls, old = agent_with_world(tmp_path, world, [plan([{"do": "type", "text": "hi"}, {"do": "key", "key": "return"}])],
                                                deny={"press_key"})
    with pytest.raises(RuntimeError, match="You said no"):
        run(agent.execute_task("type hi and send it"))
    assert old == []  # the normal loop never retries a denied step
