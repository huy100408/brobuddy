// node --test brobuddy-ios/scripts/companion3d/pose.test.mjs  (run by scripts/tests/test_companion3d_pose.py)
import test from 'node:test';
import assert from 'node:assert/strict';
import { aimVector, approach, ease, gaze, stance, tap, TAP, ELEVATION, GAZE } from './pose.js';

test('aim is level and straight out by default', () => {
  assert.deepEqual(aimVector(1), [1, 0, 0.22]);
  assert.deepEqual(aimVector(-1, 0, 0), [-1, 0, 0.22]);
  const [x, y] = aimVector(-1, -3, 0);
  assert.equal(x, -1); assert.equal(y, 0);
});

test('screen y down becomes world y up, steep aims clamp to a clear diagonal on his side', () => {
  const [ux, uy] = aimVector(1, 0.2, -1); // target above-right
  assert.ok(uy > 0 && ux > 0);
  assert.ok(Math.abs(Math.atan2(uy, ux) - ELEVATION.up) < 1e-9);
  const [dx, dy] = aimVector(-1, 0, 1); // straight down, left arm
  assert.ok(dx < 0 && dy < 0);
  assert.ok(Math.abs(Math.atan2(dy, -dx) - ELEVATION.down) < 1e-9);
  const [sx, sy] = aimVector(1, -1, 0.1); // target behind him: still his own side
  assert.ok(sx > 0 && sy < 0);
  assert.deepEqual(aimVector(1, NaN, NaN), [1, 0, 0.22]);
});

test('steep aims stay a pointing diagonal (30-45 deg), up ones come toward the camera', () => {
  for (const e of [ELEVATION.up, -ELEVATION.down]) assert.ok(e >= Math.PI / 6 && e <= Math.PI / 4);
  const [, , zUp] = aimVector(1, 0.2, -1), [, , zDown] = aimVector(1, 0.2, 1);
  assert.ok(zUp > 0.3 && zDown === 0.22);
});

test('he looks where he points: head and eyes follow side and elevation', () => {
  const level = gaze(1, 0), up = gaze(1, 0.6), down = gaze(-1, -0.6);
  assert.equal(level.pitch, 0);
  assert.ok(level.yaw > 0 && gaze(-1, 0).yaw < 0);
  assert.ok(up.pitch < 0 && down.pitch > 0); // head bone: -x pitches the face up
  assert.ok(up.eyes[0] > 0 && up.eyes[1] > 0 && down.eyes[0] < 0 && down.eyes[1] < 0);
  assert.equal(level.eyes[1], 0);
  assert.ok(Math.abs(gaze(1, 1).pitch) <= GAZE.maxPitch && Math.hypot(...gaze(1, 1).eyes) <= GAZE.eye * 2);
  assert.ok(up.roll > 0 && down.roll < 0); // tilts away from the arm
});

test('the gaze is unmistakable but keeps the face on the head: ~32-35 deg yaw, <= 25 deg pitch', () => {
  const deg = (r) => (Math.abs(r) * 180) / Math.PI;
  for (const y of [-1, -0.6, 0, 0.6, 1]) for (const s of [-1, 1]) {
    const g = gaze(s, y);
    assert.ok(deg(g.yaw) >= 30 && deg(g.yaw) <= 35 && Math.sign(g.yaw) === s);
    assert.ok(deg(g.pitch) <= 25);
    assert.equal(Math.sign(g.eyes[0]), s);
  }
  // Eyes move mostly along the vertical: sideways would push the near eye onto the rim.
  const up = gaze(1, 0.6);
  assert.ok(up.eyes[1] > Math.abs(up.eyes[0]));
});

test('stance: arm leaves the shoulder, up leans away and twists edge-on, down bends into it', () => {
  const level = stance(1, 0), up = stance(1, 0.62), down = stance(-1, -0.62);
  for (const st of [level, up, down]) assert.ok(st.shrug[1] > 0 && st.shrug[2] > 0); // raised, forward
  assert.ok(level.lean < 0 && down.lean > 0); // top toward the target side (+ = viewer-left)
  assert.ok(up.lean > 0); // raised arm: lean away so the mitten clears the head
  assert.ok(down.bend > level.bend && down.shrug[2] > level.shrug[2]); // bend over, shoulder forward
  assert.ok(up.shrug[0] > 0 && stance(-1, 0.62).shrug[0] < 0); // shoulder out from under the head
  assert.equal(level.twist, 0); assert.equal(down.twist, 0);
  assert.ok(Math.abs(up.twist) <= Math.PI / 2 + 1e-9 && up.twist < 0); // more collapses the wrist
  assert.ok(Math.abs(up.turn) < Math.abs(level.turn)); // arm crosses in front when raised
});

test('tap tap: two pokes then a rest, bounded 0..1', () => {
  const peak = (s) => tap(s + TAP.poke / 2);
  assert.ok(Math.abs(peak(0) - 1) < 1e-9);
  assert.ok(Math.abs(peak(TAP.poke + TAP.gap) - 1) < 1e-9);
  assert.equal(tap(TAP.poke + TAP.gap / 2), 0);
  assert.equal(tap(1.2), 0);
  assert.ok(Math.abs(tap(TAP.period + TAP.poke / 2) - 1) < 1e-9); // loops
  for (let t = 0; t < 4; t += 0.01) { const v = tap(t); assert.ok(v >= 0 && v <= 1); }
});

test('blend helpers', () => {
  assert.equal(approach(0, 1, 0.3), 0.3);
  assert.equal(approach(0.9, 1, 0.3), 1);
  assert.equal(approach(0.2, 0, 0.5), 0);
  assert.equal(ease(0), 0); assert.equal(ease(1), 1); assert.equal(ease(0.5), 0.5);
});
