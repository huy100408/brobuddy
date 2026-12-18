"""scripts/bench_fastloop.py runs every task on both loops and the fast loop needs fewer model calls."""
import asyncio
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location("bench_fastloop", Path(__file__).resolve().parents[1] / "bench_fastloop.py")
bench = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bench)


def test_fast_loop_beats_the_old_loop_on_every_task_without_skipping_gate_checks():
    for name, (_app, steps) in bench.TASKS.items():
        old = asyncio.run(bench.run_task(name, fast=False))
        new = asyncio.run(bench.run_task(name, fast=True, speed="default"))
        assert old["ok"] and new["ok"], name
        assert new["calls"] < old["calls"] and new["sim"] < old["sim"], name
        assert new["gated"] == len(steps), name  # one gatekeeper check per action
