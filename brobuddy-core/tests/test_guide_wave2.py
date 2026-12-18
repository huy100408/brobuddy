"""Wave 2 'guide': mode allowlist, screen watcher, numbered controls, decision helper, walkthroughs, recipes."""
import asyncio
import base64
import io

import pytest

from brobuddy_core.events import EventBus
from brobuddy_core.guide import controls as C
from brobuddy_core.guide import decision as D
from brobuddy_core.guide import modes
from brobuddy_core.guide import recipes as R
from brobuddy_core.guide import walkthrough as W
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import ActionSeverity, PolicyEvaluation, SecurityPolicy
from brobuddy_core import screen_watch as SW


# --- guide mode is a hard allowlist in the gatekeeper -------------------------------------------

def gate(tmp_path):
    bus = EventBus()
    cards = []
    bus.subscribe("security_approval_required", lambda e: cards.append(e))
    g = SecurityGatekeeper(SecurityPolicy(), ApprovalManager(default_timeout=0.2),
                           AuditLogger(log_path=tmp_path / "audit.jsonl"), bus)
    return g, cards


@pytest.mark.asyncio
@pytest.mark.parametrize("tool,args", [
    ("click_element", {"query": "Send"}), ("click_point", {"x": 1, "y": 1}), ("type_text", {"text": "hi"}),
    ("press_key", {"key": "return"}), ("execute_shell", {"command": "ls"}), ("write_file", {"path": "/tmp/x", "content": "x"}),
    ("run_macro", {"name": "m"}), ("open_application", {"name": "Safari"}), ("mouse_click", {"x": 1, "y": 1}),
])
async def test_guide_mode_refuses_every_acting_tool_without_prompting(tmp_path, tool, args):
    g, cards = gate(tmp_path)
    with modes.run_mode("guide"):
        ok, reason, _ = await g.verify_action(tool, args)
    assert not ok and reason == modes.GUIDE_REFUSAL and cards == []


@pytest.mark.asyncio
async def test_guide_mode_allows_look_and_point_tools_through_normal_policy(tmp_path):
    g, _ = gate(tmp_path)
    with modes.run_mode("guide"):
        ok, reason, _ = await g.verify_action("take_screenshot", {})
        assert ok and reason is None
        ok, _, _ = await g.verify_action("point_at_element", {"query": "Export"})
        assert ok


@pytest.mark.asyncio
async def test_act_mode_unchanged_and_mode_does_not_leak_out_of_its_run(tmp_path):
    g, _ = gate(tmp_path)
    with modes.run_mode("guide"):
        assert modes.current_mode() == "guide"
    assert modes.current_mode() == "act"
    ok, _, _ = await g.verify_action("get_date_time", {})
    assert ok


@pytest.mark.asyncio
async def test_preview_mode_refuses_without_handler_and_handler_never_skips_approval(tmp_path):
    g, cards = gate(tmp_path)
    g.preview_handler = None  # no preview module: acting tools are refused like guide
    with modes.run_mode("preview"):
        ok, reason, _ = await g.verify_action("execute_shell", {"command": "ls"})
        assert not ok and reason == modes.PREVIEW_REFUSAL

        async def okayed(tool, args):
            return True
        g.preview_handler = okayed
        ok, _, _ = await g.verify_action("execute_shell", {"command": "rm -rf /tmp/x"})  # still asks a human
    assert not ok and len(cards) == 1

    async def boom(tool, args):
        raise RuntimeError
    g.preview_handler = boom
    with modes.run_mode("preview"):
        ok, reason, _ = await g.verify_action("type_text", {"text": "x"})
    assert not ok and reason == modes.PREVIEW_REFUSAL


def test_mode_store_per_chat_and_validation():
    store = modes.ModeStore()
    assert store.get("") == "act" and store.status_mode() == "act"
    store.set("chat", "GUIDE")
    assert store.get("chat") == "guide" and store.get("") == "act"
    store.active = "preview"
    assert store.status_mode() == "preview"
    with pytest.raises(ValueError):
        store.set("", "drive")
    assert modes.GUIDE_TOOLS.isdisjoint({"click_element", "click_point", "type_text", "press_key", "execute_shell",
                                         "write_file", "run_macro", "open_application", "mouse_click"})


# --- screen watcher -----------------------------------------------------------------------------

def img(level, box=None):
    from PIL import Image, ImageDraw
    im = Image.new("RGB", (960, 600), (level, level, level))
    if box:
        ImageDraw.Draw(im).rectangle(box, fill=(255, 255, 255))
    return im


def test_frame_diff_finds_the_changed_region():
    a, b = SW.thumbnail(img(10)), SW.thumbnail(img(10, (100, 100, 300, 200)))
    mag, bbox = SW.frame_diff(a, b)
    assert mag > SW.THRESHOLD and bbox is not None
    region = SW._to_global(bbox, (1000.0, 50.0, 960.0, 600.0))
    assert 1080 <= region["x"] <= 1110 and 140 <= region["y"] <= 160
    assert SW.frame_diff(a, SW.thumbnail(img(10)))[0] == 0


@pytest.mark.asyncio
async def test_watcher_emits_one_capture_pair_per_session_and_reports_changes():
    from brobuddy_core import screen_events
    bus = EventBus()
    seen = []
    bus.subscribe("screen_capture", lambda e: seen.append(e.phase))
    changes = []
    bus.subscribe("screen_changed", lambda e: changes.append(e.region))
    screen_events.set_screen_event_bus(bus)
    frames = iter([img(10)] * 3 + [img(10, (0, 0, 480, 300))] * 50)
    watcher = SW.ScreenWatcher(lambda: (next(frames), (0.0, 0.0, 960.0, 600.0)), bus=bus, fps=10)
    try:
        await watcher.acquire("a")
        await watcher.acquire("b")  # second owner: no second "start"
        mark = watcher.mark()
        change = await watcher.wait_change(mark, 3)
        assert change and change["region"]["x"] < 10 and changes
        await watcher.release("a")
        assert watcher.running
        await watcher.release("b")
        assert not watcher.running
        assert await watcher.wait_change(watcher.mark(), 0.05) is None
    finally:
        screen_events.set_screen_event_bus(None)
    assert seen == ["start", "end"]


# --- numbered controls --------------------------------------------------------------------------

def node(role, title, x, y, w=60, h=20, **kw):
    return {"role": role, "subrole": "", "title": title, "description": None, "help": None, "identifier": None,
            "x": x, "y": y, "width": w, "height": h, "control": None, "path": f"AXWindow/{x}/{y}", **kw}


def test_build_controls_reading_order_skips_sensitive_hidden_and_caps():
    row = node("AXRow", None, 10, 200, 200, 22)
    text = node("AXStaticText", "Appearance", 20, 202, control=row)
    nodes = [node("AXButton", "Save", 300, 40), node("AXButton", "Open", 100, 42),
             node("AXTextField", "Password", 100, 80), node("AXSecureTextField", "", 100, 120),
             node("AXButton", "Hidden", 100, 160, rejected=True), node("AXGroup", "Pane", 0, 0, 500, 500), row, text]
    got = C.build_controls(nodes)
    assert [(c.id, c.label) for c in got] == [(1, "Open"), (2, "Save"), (3, "Appearance")]
    assert "[1] button \"Open\"" in C.format_controls(got)
    many = [node("AXButton", f"B{i}", i * 3, 10) for i in range(200)]
    assert len(C.build_controls(many)) == C.CAP


def test_recheck_refuses_moved_or_relabelled_controls_and_find_uses_descriptors():
    picked = C.Control(1, "AXButton", "Send", 100, 100, 60, 20, "AXWindow/0/3")
    assert C.recheck(picked, [C.Control(4, "AXButton", "Send", 102, 101, 60, 20, "AXWindow/0/3")]).id == 4
    assert C.recheck(picked, [C.Control(4, "AXButton", "Send", 140, 100, 60, 20, "AXWindow/0/3")]) is None
    assert C.recheck(picked, [C.Control(4, "AXButton", "Delete", 100, 100, 60, 20, "AXWindow/0/3")]) is None
    fresh = [C.Control(1, "AXButton", "Send", 5, 5, 9, 9, "AXWindow/1"), C.Control(2, "AXButton", "Send", 9, 9, 9, 9, "AXWindow/2")]
    assert C.find({"role": "AXButton", "label": "send", "path": "AXWindow/2"}, fresh).id == 2
    assert C.find({"role": "AXButton", "label": "Send", "path": "AXWindow/9"}, fresh) is None  # ambiguous
    assert C.find({"role": "AXButton", "label": "Send", "path": ""}, fresh[:1]).id == 1


GEOM = {"origin_x": 0, "origin_y": 0, "screen_width": 1000, "screen_height": 500, "image_width": 500, "image_height": 250}


@pytest.mark.asyncio
async def test_best_guess_is_labelled_and_verified_by_hit_test():
    async def hit(gx, gy):
        assert (gx, gy) == (200.0, 100.0)
        return {"labels": ["Export"], "role": "AXButton", "sensitive": False}
    got = await C.best_guess(GEOM, [100, 50], "guess", hit)
    assert got["confidence"] == "best_guess" and got["label"] == "Export"

    async def private(gx, gy):
        return {"labels": ["Password"], "sensitive": True}
    assert await C.best_guess(GEOM, [100, 50], "x", private) is None
    assert await C.best_guess(GEOM, [900, 50], "x", hit) is None


def test_marks_are_drawn_on_the_models_copy_only():
    from PIL import Image
    buf = io.BytesIO()
    Image.new("RGB", (500, 250), (0, 0, 0)).save(buf, "JPEG")
    original = base64.b64encode(buf.getvalue()).decode()
    marked = C.mark_image(original, [C.Control(7, "AXButton", "Go", 200, 100, 40, 20)], GEOM)
    assert marked != original
    pixel = Image.open(io.BytesIO(base64.b64decode(marked))).getpixel((103, 54))
    assert pixel[0] > 150  # pink tag at the control's top-left in image pixels


# --- decision helper ----------------------------------------------------------------------------

@pytest.mark.asyncio
async def test_decider_backends_timeouts_cache_and_heuristics():
    calls = []

    async def slow(q, ctx):
        await asyncio.sleep(1)
        return False

    async def yes(q, ctx):
        calls.append(q)
        return True
    decider = D.Decider([("slow", slow), ("tier", yes)], timeout=0.05)
    got = await decider.ask("step_done", {"instruction": "x"})
    assert got.answer is True and got.source == "tier"
    assert (await decider.ask("step_done", {"instruction": "x"})).source == "cache" and calls == ["step_done"]
    assert (await D.Decider([]).ask("step_done", {"clicked_target": True})).answer is True
    assert (await D.Decider([]).ask("for_me", {"text": "Hey BroBuddy, what time is it"})).answer is True
    assert (await D.Decider([]).ask("for_me", {"text": "mom, dinner?"})).answer is None
    with pytest.raises(ValueError):
        await decider.ask("make_safe", {})
    assert D.parse_answer('sure {"answer": false}') is False and D.parse_answer("garbage") is None


@pytest.mark.asyncio
async def test_decider_can_only_add_caution():
    async def no(q, ctx):
        return False
    decider = D.Decider([("m", no)])
    assert await decider.more_caution("plan_stale", {"x": 1}, baseline=True) is True  # a "no" can't remove it
    assert await decider.more_caution("plan_stale", {"click_changed_nothing": True}, baseline=False) is True
    critical = PolicyEvaluation(ActionSeverity.CRITICAL, True, "x", requires_human=True)
    assert D.escalate(critical, False).requires_human and critical.severity == ActionSeverity.CRITICAL
    safe = PolicyEvaluation(ActionSeverity.SAFE, False, "read")
    D.escalate(safe, True)
    assert safe.requires_human and safe.severity == ActionSeverity.DANGEROUS
    safe2 = PolicyEvaluation(ActionSeverity.SAFE, False, "read")
    assert not D.escalate(safe2, False).requires_human and safe2.severity == ActionSeverity.SAFE


@pytest.mark.asyncio
async def test_ollama_backend_skips_when_no_small_model(monkeypatch):
    from brobuddy_core.providers import detect
    monkeypatch.setattr(detect, "probe_ollama", lambda url, t=1.0: [("llama3.3:70b", 40_000_000_000)])
    assert await D.ollama_backend()("step_done", {}) is None
    assert await D.ollama_backend("http://example.com:11434", model="tiny")("step_done", {}) is None  # loopback only


# --- saved walkthroughs -------------------------------------------------------------------------

WALK = {"goal": "turn on dark mode", "app": "System Settings", "bundle_id": "com.apple.systempreferences",
        "steps": [{"instruction": "Click Appearance", "control": {"role": "AXRow", "label": "Appearance", "path": "AXWindow/0/1"}},
                  {"instruction": "Type sk-abcdefghijklmnopqrstuvwxyz0123456789 in Password",
                   "control": {"role": "AXSecureTextField", "label": "Password", "path": "AXWindow/2"}},
                  {"instruction": "Pick Dark", "control": {"role": "AXButton", "label": "Dark", "path": "../../etc"}}]}


def test_recipes_are_redacted_capped_and_retired_after_two_misses(tmp_path):
    store = R.RecipeStore(tmp_path)
    recipe = R.build(WALK, "Dark mode")
    assert recipe["steps"][1]["control"] is None and "sk-abcdefghij" not in recipe["steps"][1]["instruction"]
    assert recipe["steps"][2]["control"]["path"] == ""
    meta = store.save(recipe)
    assert meta["steps"] == 3 and store.list()[0]["id"] == recipe["id"]
    assert (tmp_path / f"{recipe['id']}.json").stat().st_mode & 0o777 == 0o600
    assert store.record_miss(recipe["id"]) is False and store.load(recipe["id"])["misses"] == 1
    assert store.record_miss(recipe["id"]) is True and store.list() == []
    with pytest.raises(FileNotFoundError):
        store.load("../../etc/passwd")
    long = dict(WALK, steps=WALK["steps"][:1] * 30)
    assert len(R.build(long)["steps"]) == R.MAX_STEPS
    with pytest.raises(ValueError):
        R.build({"goal": "x", "steps": []})


# --- walkthrough engine -------------------------------------------------------------------------

class FakeBackend:
    def __init__(self, controls):
        self.controls = controls
        self.snaps = 0

    async def snapshot(self, with_image=True):
        self.snaps += 1
        return C.Snapshot(controls=list(self.controls), image_base64="x" if with_image else None,
                          geometry=GEOM, app="Settings", bundle_id="com.apple.systempreferences")

    async def hit_test(self, gx, gy):
        return {"labels": ["Thing"], "role": "AXButton", "sensitive": False}

    def pointer_for(self, target):
        return {"x": target["point"]["x"], "y": target["point"]["y"]}


def collect(bus):
    events = []
    for name in ("walkthrough_step", "walkthrough_done", "walkthrough_abandoned", "walkthrough_back"):
        bus.subscribe(name, lambda e: events.append(e))
    return events


async def until(events, kind, count=1, timeout=3):
    for _ in range(int(timeout / 0.01)):
        if sum(e.event_type == kind for e in events) >= count:
            return [e for e in events if e.event_type == kind]
        await asyncio.sleep(0.01)
    raise AssertionError(f"no {kind}: {[e.event_type for e in events]}")


BUTTONS = [C.Control(1, "AXRow", "Appearance", 10, 100, 200, 22, "AXWindow/0/1"),
           C.Control(2, "AXButton", "Dark", 300, 100, 60, 20, "AXWindow/0/2")]


@pytest.mark.asyncio
async def test_walkthrough_steps_advance_back_done_and_save(tmp_path):
    bus = EventBus()
    events = collect(bus)
    plan = iter([{"control": 1, "instruction": "Click Appearance"}, {"control": 2, "instruction": "Pick Dark"},
                 {"control": 1, "instruction": "Click Appearance"}, {"control": 2, "instruction": "Pick Dark"},
                 {"done": True, "summary": "Dark mode is on."}])
    picks = []

    async def pick(req):
        picks.append(req)
        return next(plan)
    engine = W.WalkthroughEngine(bus, FakeBackend(BUTTONS), pick, store=R.RecipeStore(tmp_path))
    walk_id = await engine.start("turn on dark mode")
    step = (await until(events, "walkthrough_step"))[0]
    assert step.target["confidence"] == "confirmed" and step.target["label"] == "Appearance" and step.target["pointer"]
    assert step.step == 1 and step.total_max == 12
    assert not await engine.advance(walk_id, step.generation - 1)  # stale generation ignored
    assert not await engine.advance(walk_id, step.generation, "user_click", 900, 900)  # click off target
    assert await engine.advance(walk_id, step.generation, "user_click", 50, 110)
    step2 = (await until(events, "walkthrough_step", 2))[1]
    assert step2.step == 2 and step2.generation > step.generation and picks[1].history == ["Click Appearance"]
    assert await engine.back(walk_id, step2.generation)
    await until(events, "walkthrough_back")
    step3 = (await until(events, "walkthrough_step", 3))[2]
    assert step3.step == 1
    await engine.advance(walk_id, step3.generation)
    step4 = (await until(events, "walkthrough_step", 4))[3]
    await engine.advance(walk_id, step4.generation)
    done = (await until(events, "walkthrough_done"))[0]
    assert done.steps == 2 and done.can_save and done.summary == "Dark mode is on."
    saved = engine.save(walk_id, "Dark mode")
    assert saved["steps"] == 2
    with pytest.raises(FileNotFoundError):
        engine.save(walk_id)  # only once


@pytest.mark.asyncio
async def test_late_model_answer_cannot_reopen_a_stopped_walkthrough(tmp_path):
    bus = EventBus()
    events = collect(bus)
    release = asyncio.Event()

    async def slow_pick(req):
        await release.wait()
        return {"control": 1, "instruction": "late"}
    engine = W.WalkthroughEngine(bus, FakeBackend(BUTTONS), slow_pick, store=R.RecipeStore(tmp_path))
    walk_id = await engine.start("x")
    await asyncio.sleep(0.05)
    assert await engine.stop(walk_id)
    release.set()
    await asyncio.sleep(0.05)
    assert [e.event_type for e in events] == ["walkthrough_abandoned"] and events[0].reason == "stopped"
    assert engine.walk is None and not await engine.stop(walk_id)


@pytest.mark.asyncio
async def test_step_cap_timeout_stale_control_and_best_guess(tmp_path):
    bus = EventBus()
    events = collect(bus)

    async def forever(req):
        return {"control": None, "point": [100, 50], "label": "Thing", "instruction": "Do it"}
    engine = W.WalkthroughEngine(bus, FakeBackend(BUTTONS), forever, store=R.RecipeStore(tmp_path))
    walk_id = await engine.start("x")
    for n in range(1, 13):
        step = (await until(events, "walkthrough_step", n))[-1]
        assert step.target["confidence"] == "best_guess"
        await engine.advance(walk_id, step.generation)
    abandoned = (await until(events, "walkthrough_abandoned"))[0]
    assert abandoned.reason == "step_limit"

    # A control that moved between the pick and the pointing is never pointed at.
    backend = FakeBackend(BUTTONS)
    original = backend.snapshot

    async def moving(with_image=True):
        snap = await original(with_image)
        if not with_image:
            snap.controls = [C.Control(1, "AXRow", "Appearance", 10, 300, 200, 22, "AXWindow/0/1")]
        return snap
    backend.snapshot = moving

    async def pick(req):
        return {"control": 1, "instruction": "Click Appearance"}
    events.clear()
    engine = W.WalkthroughEngine(bus, backend, pick, store=R.RecipeStore(tmp_path), idle_timeout=0.2)
    await engine.start("x")
    step = (await until(events, "walkthrough_step"))[0]
    assert step.target is None  # stale twice: instruction only, no pointer at the old spot
    assert (await until(events, "walkthrough_abandoned"))[0].reason == "timeout"


@pytest.mark.asyncio
async def test_screen_change_near_target_advances_via_decider(tmp_path):
    bus = EventBus()
    events = collect(bus)

    class Watcher:
        seq = 0

        def __init__(self):
            self.owners = set()

        async def acquire(self, owner):
            self.owners.add(owner)

        async def release(self, owner):
            self.owners.discard(owner)

        def mark(self):
            return self.seq

        async def wait_change(self, since, timeout):
            await asyncio.sleep(0.05)
            self.seq += 1
            return {"seq": self.seq, "magnitude": 9, "region": {"x": 0, "y": 90, "width": 400, "height": 40}}

    async def yes(q, ctx):
        assert q == "step_done" and ctx["changed_near_target"]
        return True
    plan = iter([{"control": 1, "instruction": "Click Appearance"}, {"done": True}])

    async def pick(req):
        return next(plan)
    watcher = Watcher()
    engine = W.WalkthroughEngine(bus, FakeBackend(BUTTONS), pick, watcher=watcher, decider=D.Decider([("m", yes)]),
                                 store=R.RecipeStore(tmp_path), settle=0)
    await engine.start("x")
    assert (await until(events, "walkthrough_done"))[0].steps == 1
    await asyncio.sleep(0.02)
    assert watcher.owners == set()


@pytest.mark.asyncio
async def test_saved_replay_points_without_model_and_falls_back_on_a_miss(tmp_path):
    store = R.RecipeStore(tmp_path)
    recipe = R.build({"goal": "dark", "steps": [
        {"instruction": "Click Appearance", "control": {"role": "AXRow", "label": "Appearance", "path": "AXWindow/0/1"}},
        {"instruction": "Pick Midnight", "control": {"role": "AXButton", "label": "Midnight", "path": "AXWindow/0/9"}}]})
    store.save(recipe)
    bus = EventBus()
    events = collect(bus)
    hints = []

    async def pick(req):
        hints.append(req.hint)
        return {"control": 2, "instruction": "Pick Dark"}
    engine = W.WalkthroughEngine(bus, FakeBackend(BUTTONS), pick, store=store)
    walk_id = await engine.run_saved(recipe["id"])
    step = (await until(events, "walkthrough_step"))[0]
    assert step.source == "saved" and hints == []
    await engine.advance(walk_id, step.generation)
    step2 = (await until(events, "walkthrough_step", 2))[1]
    assert step2.source == "live" and hints == ["Pick Midnight"]
    await engine.advance(walk_id, step2.generation)
    done = (await until(events, "walkthrough_done"))[0]
    assert not done.can_save and store.load(recipe["id"])["misses"] == 1


def test_parse_choice_is_strict():
    assert W.parse_choice('ok {"done": false, "control": 3, "instruction": "Click it"}') == {
        "done": False, "control": 3, "point": None, "label": "", "instruction": "Click it"}
    assert W.parse_choice('{"done": false, "control": true, "point": [1, 2, 3]}')["control"] is None
    assert W.parse_choice("nope") == {}
    assert W.parse_choice('{"done": true, "summary": "ok"}') == {"done": True, "summary": "ok"}


# --- agent integration --------------------------------------------------------------------------

def make_agent(tmp_path):
    from unittest.mock import AsyncMock
    from brobuddy_core.agent import BroBuddyAgent
    from brobuddy_core.config import BroBuddyCoreConfig
    from brobuddy_core.tools import create_default_registry
    from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
    from brobuddy_core.screen import ScreenVisionPipeline

    class MockScreenPipeline(ScreenVisionPipeline):
        pass
    bus = EventBus()
    g = SecurityGatekeeper(SecurityPolicy(strict_mode=False, auto_approve_reads=True), ApprovalManager(default_timeout=1),
                           AuditLogger(log_path=tmp_path / "a.jsonl"), bus)
    speech = GoogleSpeechSynthesizer()
    speech.synthesize_to_bytes = AsyncMock(return_value=b"")
    agent = BroBuddyAgent(BroBuddyCoreConfig(), create_default_registry(), g, MockScreenPipeline(), speech, bus)
    agent.guide.store = R.RecipeStore(tmp_path / "wt")
    return agent


def scripted(agent, calls):
    replies = iter(calls)
    seen = []

    async def bridge(messages, system_prompt=None):
        seen.append((messages, system_prompt, [t["function"]["name"] for t in agent._tool_schemas("openai")]))
        name, args = next(replies)
        if name is None:
            return {"choices": [{"message": {"role": "assistant", "content": args}}]}
        return {"choices": [{"message": {"role": "assistant", "content": "", "tool_calls": [
            {"id": "c1", "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]}}]}
    agent._call_bridge = bridge
    return seen


import json  # noqa: E402


@pytest.mark.asyncio
async def test_agent_in_guide_mode_hides_and_refuses_acting_tools(tmp_path, monkeypatch):
    agent = make_agent(tmp_path)
    seen = scripted(agent, [("click_element", {"query": "Send"}), (None, "Point only, Sir.")])
    clicked = []
    monkeypatch.setattr(agent.tools.get_tool("click_element"), "handler", lambda **kw: clicked.append(kw))
    statuses = []
    agent.event_bus.subscribe("agent_status", lambda e: statuses.append(modes.STORE.status_mode()))
    answer = await agent.execute_task("click send", mode="guide")
    assert answer == "Point only, Sir." and clicked == []
    _, prompt, tools = seen[0]
    assert "GUIDE MODE" in prompt and "click_element" not in tools and "point_at_element" in tools and "guide_me" in tools
    result = seen[1][0][-1]["content"]
    assert modes.GUIDE_REFUSAL in result
    assert "guide" in statuses and modes.STORE.active is None and modes.current_mode() == "act"


@pytest.mark.asyncio
async def test_click_that_changes_nothing_is_reported_to_the_planner(tmp_path, monkeypatch):
    agent = make_agent(tmp_path)

    class Still:
        owners = set()

        async def acquire(self, owner):
            self.owners.add(owner)

        async def release(self, owner):
            self.owners.discard(owner)

        def mark(self):
            return 0

        async def wait_change(self, since, timeout):
            return None
    agent.screen_watcher = Still()

    async def click(**kw):
        return {"status": "clicked", "x": 1, "y": 1}
    monkeypatch.setattr(agent.tools.get_tool("click_point"), "handler", click)
    from brobuddy_core.security.approvals import ApprovalDecisionType

    async def approve(event):  # the person approves the click card
        await agent.gatekeeper.approvals.resolve_request(event.request_id, ApprovalDecisionType.APPROVE)
    agent.event_bus.subscribe("security_approval_required", approve)
    seen = scripted(agent, [("click_point", {"x": 1, "y": 1, "label": "Go"}), (None, "Done.")])
    await agent.execute_task("click go")
    assert "didn't change anything" in seen[1][0][-1]["content"]
    assert agent.screen_watcher.owners == set()  # released when the run ends


@pytest.mark.asyncio
async def test_guide_me_tool_refuses_without_computer_access_and_starts_otherwise(tmp_path):
    agent = make_agent(tmp_path)
    agent.config.computer_use_enabled = False
    got = await agent.tools.execute("guide_me", {"goal": "dark mode"})
    assert got["status"] == "error" and "Computer access" in got["error"]
    agent.config.computer_use_enabled = True
    agent.config.safe_mode = True
    assert (await agent.tools.execute("guide_me", {"goal": "x"}))["status"] == "error"
    agent.config.safe_mode = False
    bus_events = []
    agent.event_bus.subscribe("walkthrough_step", lambda e: bus_events.append(e))
    agent.guide.backend = FakeBackend(BUTTONS)

    async def gen(system, text, image, mime="image/jpeg"):
        assert '[1] row "Appearance"' in text and image  # numbered controls + the model's screenshot copy
        return '{"done": false, "control": 1, "instruction": "Click Appearance"}'
    agent.guide.generate = gen
    agent.guide._engine = None
    started = await agent.tools.execute("guide_me", {"goal": "dark mode"})
    assert started["status"] == "started"
    await until(bus_events, "walkthrough_step")
    await agent.guide.stop_all()


def test_reply_text_handles_both_protocols():
    from brobuddy_core.guide.runtime import reply_text
    assert reply_text({"content": [{"type": "text", "text": "a"}, {"type": "tool_use"}]}) == "a"
    assert reply_text({"choices": [{"message": {"content": "b"}}]}) == "b"
    assert reply_text({"choices": [{"message": {"content": [{"text": "c"}]}}]}) == "c"


@pytest.mark.asyncio
async def test_changes_far_from_the_target_never_call_the_model(tmp_path):
    asked = []

    async def model(q, ctx):
        asked.append(ctx)
        return True
    engine = W.WalkthroughEngine(EventBus(), FakeBackend(BUTTONS), None, decider=D.Decider([("m", model)]),
                                 store=R.RecipeStore(tmp_path), settle=0)
    target = C.control_target(BUTTONS[1])
    far = {"seq": 1, "magnitude": 5, "region": {"x": 900, "y": 900, "width": 10, "height": 10}}
    assert not await engine._step_done(target, "Pick Dark", far)
    assert asked == []
    assert await engine._step_done(None, "Scroll down", far)  # instruction-only step: the model decides
    assert not await engine._step_done(None, "Scroll down", dict(far, seq=2))  # throttled
    assert len(asked) == 1
