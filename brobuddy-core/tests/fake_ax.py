"""A fake accessibility API (dict elements) with a per-call IPC cost, plus a synthetic Electron window.

``FakeAX.install(monkeypatch_setattr)`` replaces pointer's AX primitives. Every single-attribute read
costs ``latency`` seconds (busy-wait, like a cross-process AX round trip); a batched read costs one
round trip plus a small per-attribute amount. ``calls`` counts round trips.
"""
from __future__ import annotations

import time

ATTRS = {"AXRole": "role", "AXSubrole": "subrole", "AXTitle": "title", "AXDescription": "desc",
         "AXValue": "value", "AXChildren": "kids", "AXHelp": "help", "AXIdentifier": "ident"}


class FakeAX:
    def __init__(self, latency: float = 40e-6, per_attr: float = 2e-6) -> None:
        self.latency, self.per_attr, self.calls, self.value_reads = latency, per_attr, 0, []

    def _spin(self, seconds: float) -> None:
        end = time.perf_counter() + seconds
        while time.perf_counter() < end:
            pass

    def _get(self, element, attribute):
        if not isinstance(element, dict):
            return None
        if attribute == "AXValue":
            self.value_reads.append(element)
        if attribute == "AXPosition":
            return element["geo"][:2] if element.get("geo") else None
        if attribute == "AXSize":
            return element["geo"][2:] if element.get("geo") else None
        return element.get(ATTRS.get(attribute, attribute))

    def value(self, element, attribute):
        self.calls += 1
        self._spin(self.latency)
        return self._get(element, attribute)

    def point_size(self, element):
        pos, size = self.value(element, "AXPosition"), self.value(element, "AXSize")
        return (*pos, *size) if pos is not None and size is not None else None

    def attrs(self, element, names):
        self.calls += 1
        self._spin(self.latency + self.per_attr * len(names))
        return {name: self._get(element, name) for name in names}

    def install(self, setattr_) -> "FakeAX":
        from brobuddy_core.tools import pointer
        setattr_(pointer, "_ax_value", self.value)
        setattr_(pointer, "_ax_point_size", self.point_size)
        if hasattr(pointer, "_ax_attrs"):
            setattr_(pointer, "_ax_attrs", self.attrs)
        setattr_(pointer, "_display_for_point", lambda x, y: (1, 0, 0, 1440, 900) if 0 <= x < 1440 and 0 <= y < 900 else None)
        return self


def _el(role, geo, kids=(), **extra):
    return {"role": role, "geo": geo, "kids": list(kids), **extra}


def electron_window(n_messages: int = 130, all_in_view: bool = False):
    """A chat-app-like Electron window (~2,800 elements with the default size): a toolbar, a sidebar
    of rows, a scrolled message list (most of it off screen; ``all_in_view`` stacks every message in
    the visible part instead: the worst case), a composer with a private field and a closed popup
    menu."""
    W, H, top = 1440.0, 875.0, 25.0
    toolbar = _el("AXToolbar", (0, top, W, 40), [
        _el("AXButton", (10 + i * 44, top + 6, 36, 28), [_el("AXImage", (14 + i * 44, top + 10, 20, 20))],
            title=f"Tool {i}") for i in range(12)])
    rows = [_el("AXRow", (0, 70 + i * 28, 240, 28), [
        _el("AXCell", (0, 70 + i * 28, 240, 28), [_el("AXStaticText", (30, 74 + i * 28, 150, 18), value=f"Channel {i}")])])
        for i in range(60)]  # rows 29+ are below the sidebar's visible part
    sidebar = _el("AXScrollArea", (0, 65, 240, 800), [_el("AXOutline", (0, 65, 240, 60 * 28 + 10), rows)])
    messages = []
    for i in range(n_messages):
        y = top + 60 + ((i % 12) if all_in_view else (i - n_messages + 12)) * 60  # scrolled to the bottom: last 12 in view
        dx = (i // 12) * 2.0 if all_in_view else 0.0  # stacked messages stay distinct
        body = [_el("AXStaticText", (300 + dx, y + 20 + k * 6, 400, 6), value=f"line {i}.{k}") for k in range(8)]
        actions = [_el("AXButton", (1200 + dx + k * 30, y + 2, 24, 20), [_el("AXStaticText", (1204 + k * 30, y + 4, 16, 14), value=f"a{k}")],
                       desc=f"React {i}.{k}") for k in range(3)]
        link = _el("AXLink", (300 + dx, y + 2, 80, 16), [_el("AXStaticText", (300, y + 2, 80, 16), value=f"User {i}")])
        wrap = _el("AXGroup", (290, y, 1100, 58), [_el("AXGroup", (290, y, 1100, 58), body + actions + [link]),
                                                   _el("AXGroup", (0, 0, 0, 0), [_el("AXImage", (300, y, 16, 16))])])
        messages.append(wrap)
    web = _el("AXWebArea", (250, top + 50, 1190, 730), messages)
    content = _el("AXScrollArea", (250, top + 50, 1190, 730), [web])
    composer = _el("AXGroup", (250, 810, 1190, 60), [
        _el("AXTextField", (260, 820, 560, 30), desc="Message"),
        _el("AXSecureTextField", (1070, 820, 120, 30), desc="Passcode", value="hunter2"),
        _el("AXPopUpButton", (1200, 820, 100, 30), [_el("AXMenu", (1200, 850, 200, 400), [
            _el("AXMenuItem", (1200, 850 + k * 20, 200, 20), title=f"Hidden {k}") for k in range(30)])], title="Format"),
        _el("AXButton", (1310, 820, 100, 30), title="Send")])
    return _el("AXWindow", (0, top, W, H), [toolbar, _el("AXSplitGroup", (0, 65, W, 800), [sidebar, content]), composer])


def count(element) -> int:
    return 1 + sum(count(k) for k in element.get("kids") or [])
