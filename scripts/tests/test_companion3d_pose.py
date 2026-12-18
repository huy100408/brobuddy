"""Runs the companion point-pose math tests (node:test, no deps); skipped without node."""
import shutil
import subprocess
from pathlib import Path

import pytest

TEST = Path(__file__).resolve().parents[2] / "brobuddy-ios/scripts/companion3d/pose.test.mjs"


@pytest.mark.skipif(shutil.which("node") is None, reason="node not installed")
def test_companion_point_pose_math():
    run = subprocess.run(["node", "--test", str(TEST)], capture_output=True, text=True, timeout=60)
    assert run.returncode == 0, run.stdout[-2000:] + run.stderr[-2000:]
