#!/usr/bin/env python3
"""Numbered-controls screen read on a synthetic ~2,800-element Electron window (fake AX API, no screen).

Each AX round trip costs 40 us (busy-wait; calibrated so the wave-5 walk of this window takes about
the ~1.1 s measured live), a batched read (AXUIElementCopyMultipleAttributeValues) one round trip
plus 2 us per attribute. Prints round trips, walked nodes, controls found and the time of one read
(walk + visibility + numbering). Usage: scripts/bench_controls.py [--runs N] [--latency SECONDS]

Measured on this window (median of 5):
  before (wave 5, a728d6f: 9-10 reads per element)  27,646 round trips  1,121 ms  (all in view: 1,127 ms)
  after  (batched, pruned, labelled controls leaf)       521 round trips     32 ms  (all in view: 2,512 / 160 ms)
The controls lost are only ones the user cannot see (scrolled under the toolbar, a closed popup
menu, sidebar rows below the fold); tests/test_controls_fast.py checks the visible set is identical.
A cached read (screen watcher saw no change) costs one window scan.
"""
from __future__ import annotations

import argparse
import statistics
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "brobuddy-core" / "src"), str(ROOT / "brobuddy-core" / "tests")]

from fake_ax import FakeAX, count, electron_window  # noqa: E402
from brobuddy_core.guide import controls  # noqa: E402
from brobuddy_core.tools import pointer  # noqa: E402


def read(window):
    """One cold numbered-controls read (what MacControls.snapshot does, minus the window scan)."""
    nodes = pointer._walk({}, window)
    frame = tuple(window["geo"])
    for node in nodes:
        node["frame"] = frame
    pointer.mark_visible(nodes, frame, [])
    return nodes, controls.build_controls(nodes, cap=10_000)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--latency", type=float, default=40e-6)
    parser.add_argument("--all-in-view", action="store_true", help="worst case: nothing scrolled away")
    args = parser.parse_args()
    window = electron_window(all_in_view=args.all_in_view)
    fake = FakeAX(latency=args.latency).install(setattr)
    times, nodes, found = [], [], []
    for _ in range(args.runs):
        fake.calls = 0
        started = time.perf_counter()
        nodes, found = read(window)
        times.append(time.perf_counter() - started)
    print(f"elements in window : {count(window)}")
    print(f"AX round trips     : {fake.calls}")
    print(f"nodes kept         : {len(nodes)}")
    print(f"controls numbered  : {len(found)}")
    print(f"read time (median) : {statistics.median(times) * 1000:.0f} ms  (min {min(times) * 1000:.0f} ms, {args.runs} runs)")


if __name__ == "__main__":
    main()
