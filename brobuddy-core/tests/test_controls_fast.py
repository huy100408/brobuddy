"""Wave 6: the numbered-controls read is batched, pruned and cached, and still finds every visible control."""
import time

import pytest

from fake_ax import FakeAX, electron_window
from brobuddy_core.guide import controls
from brobuddy_core.tools import pointer


def _read(window):
    nodes = pointer._walk({}, window)
    frame = tuple(window["geo"])
    for node in nodes:
        node["frame"] = frame
    pointer.mark_visible(nodes, frame, [])
    return controls.build_controls(nodes, cap=10_000)


def _oracle(window):
    """Every labelled actionable control the user can see: inside the window and every scroll area
    above it, not inside a closed menu, not a private field. A plain recursive read, no AX costs."""
    found = set()

    frame = tuple(window["geo"])

    def visit(el, clip, control_label, in_menu):
        x, y, w, h = el["geo"]
        role = el["role"]
        cx, cy = x + w / 2, y + h / 2
        visible = pointer._contains(frame, cx, cy) and pointer._intersects(el["geo"], clip)
        label = el.get("title") or el.get("desc")
        if role in pointer.ACTIONABLE_ROLES | {"AXRow"} and not role.startswith("AXSecure") and visible and not in_menu:
            text = label or next((k.get("value") for k in _texts(el)), None)
            if text and 0 < w <= pointer.MAX_TARGET_SIDE and 0 < h <= pointer.MAX_TARGET_SIDE:
                found.add((role, text))
        if role == "AXScrollArea":
            clip = pointer._clip(clip, el["geo"])
        for kid in el.get("kids") or []:
            visit(kid, clip, label, in_menu or role == "AXMenu")

    visit(window, frame, None, False)
    return found


def _texts(el):
    for kid in el.get("kids") or []:
        if kid["role"] == "AXStaticText":
            yield kid
        yield from _texts(kid)


@pytest.mark.parametrize("all_in_view", [False, True])
def test_same_visible_controls_with_far_fewer_round_trips(monkeypatch, all_in_view):
    window = electron_window(all_in_view=all_in_view)
    fake = FakeAX(latency=0).install(monkeypatch.setattr)
    found = {(c.role, c.label) for c in _read(window)}
    assert found == _oracle(window)
    assert ("AXButton", "Send") in found and ("AXTextField", "Message") in found and ("AXRow", "Channel 0") in found
    assert not any(label.startswith("Hidden") for _, label in found)  # closed popup menu
    assert fake.calls < (2600 if all_in_view else 700)  # the wave-5 walk made 27,646 round trips here
    secure = window["kids"][2]["kids"][1]
    assert secure not in fake.value_reads  # a private field's value is never read


def test_one_read_of_a_big_window_is_fast(monkeypatch):
    window = electron_window()
    FakeAX(latency=40e-6).install(monkeypatch.setattr)  # ~1.1 s for the wave-5 walk
    started = time.perf_counter()
    assert len(_read(window)) > 80
    assert time.perf_counter() - started < 0.3


def test_controls_win_over_plain_text_at_the_node_cap(monkeypatch):
    FakeAX(latency=0).install(monkeypatch.setattr)
    monkeypatch.setattr(pointer, "AX_NODE_CAP", 50)
    texts = [{"role": "AXImage", "geo": (10, 10 + i, 5, 5), "desc": f"pic {i}"} for i in range(200)]
    buttons = [{"role": "AXButton", "geo": (100 + i * 30, 300, 20, 20), "title": f"B{i}"} for i in range(20)]
    window = {"role": "AXWindow", "geo": (0, 0, 1000, 800), "kids": texts + buttons}
    nodes = pointer._walk({}, window)
    assert {n["title"] for n in nodes if n["role"] == "AXButton"} == {f"B{i}" for i in range(20)}


def test_partial_result_at_the_deadline(monkeypatch):
    FakeAX(latency=0).install(monkeypatch.setattr)
    clock = iter([0.0] + [0.0] * 40 + [10.0] * 10_000)
    monkeypatch.setattr(pointer.time, "monotonic", lambda: next(clock))
    window = electron_window()
    nodes = pointer._walk({}, window, deadline=5.0)
    assert 0 < len(nodes) < 50


class _Watcher:
    running, seq = True, 0


def test_cached_read_until_the_screen_watcher_sees_a_change():
    watcher = _Watcher()
    backend = controls.MacControls(watcher)
    walks = []
    node = {"role": "AXButton", "title": "Send", "x": 10.0, "y": 10.0, "width": 40.0, "height": 20.0,
            "frame": (0, 0, 800, 600), "app": "Slack"}

    def collect(scan):
        walks.append(scan)
        return [dict(node)], (0, 0, 800, 600), []

    import brobuddy_core.tools.pointer as p
    original = p._display_for_point
    p._display_for_point = lambda x, y: (1, 0, 0, 1440, 900)
    try:
        scan = (42, (0, 0, 800, 600), [])
        first, app = backend.read(scan, collect, 0.0)
        first[0].label = "changed by a caller"  # callers get copies
        again, _ = backend.read(scan, collect, 1.0)
        assert len(walks) == 1 and again[0].label == "Send" and app == "Slack" and backend.hits == 1
        watcher.seq = 1  # the screen changed
        backend.read(scan, collect, 1.5)
        backend.read((42, (0, 0, 900, 600), []), collect, 1.6)  # window resized
        backend.read((42, (0, 0, 900, 600), []), collect, 9.0)  # too old
        assert len(walks) == 4
        watcher.running = False  # no change signal: never cached
        backend.read(scan, collect, 9.1)
        backend.read(scan, collect, 9.2)
        assert len(walks) == 6
    finally:
        p._display_for_point = original
