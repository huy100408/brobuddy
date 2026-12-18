// Pure pointing math for the companion (no three.js): unit-tested by pose.test.mjs.

// Ease-in-out of the point blend weight (0..1).
export const ease = (w) => w * w * (3 - 2 * w);

// Move `from` toward `to` by at most `step`.
export const approach = (from, to, step) => from + Math.sign(to - from) * Math.min(Math.abs(to - from), step);

// The "tap tap" while he waits: two quick pokes, then a rest. 0 at rest, 1 at full poke.
export const TAP = { period: 1.8, poke: 0.16, gap: 0.08 };
export function tap(t) {
  const u = ((t % TAP.period) + TAP.period) % TAP.period;
  for (const start of [0, TAP.poke + TAP.gap]) {
    const s = (u - start) / TAP.poke;
    if (s >= 0 && s <= 1) return Math.sin(Math.PI * s);
  }
  return 0;
}

// Where he looks while pointing, for the arm on `side` and the aim's world y (-1..1, up):
// `yaw` is the head's total turn toward that side (world: body turn + head, main.js splits
// it), pitch along the arm up to `maxPitch` (head bone: -x pitches the face up), a small tilt
// away from the arm, and the eye dots' screen shift toward the target (clip space, y up).
// ~32-35/25 deg: any less and a casual viewer reads the face as looking at the camera; more
// and the near eye slides onto the rim (the eye shift is mostly vertical for the same reason).
export const GAZE = { yaw: (32 * Math.PI) / 180, maxYaw: (35 * Math.PI) / 180, maxPitch: (25 * Math.PI) / 180, maxPitchDown: (20 * Math.PI) / 180, roll: 0.1, eye: 0.04 };
export function gaze(side, y) {
  const e = Math.asin(Math.max(-1, Math.min(1, y)));
  // Down: less pitch (the spine already bends) and more yaw, or he stares at his own feet.
  const pitch = 0 - Math.max(-GAZE.maxPitchDown, Math.min(GAZE.maxPitch, e * 1.2));
  return { yaw: side * Math.min(GAZE.maxYaw, GAZE.yaw * (1 + 0.2 * Math.max(0, -y))), pitch, roll: side * GAZE.roll, eyes: [side * GAZE.eye * 0.4 * Math.cos(e), Math.sin(e) * GAZE.eye * 1.8] };
}

// Body language for the arm on `side` and the aim's world y (-1..1, up), all at full blend:
// `turn` body yaw toward the target (less when pointing up, so the arm crosses in front);
// `lean` spine roll toward the target side (radians, + tips the top to viewer-left; up leans
// away instead, so the raised mitten clears the head and headphones) and `bend`
// forward toward the camera (down: bending over to show something on the desk);
// `shrug` world units the shoulder moves [out, up, forward], so the arm visibly leaves the
// shoulder instead of the chibi's short torso (up: out from under the big head instead); `twist` rolls a raised arm about its
// axis so the mitten's flat faces sideways (palm-to-camera reads as a wave). Level and down
// arms read best untwisted; more than 90 deg collapses the wrist skin.
export function stance(side, y) {
  const up = Math.max(0, y), down = Math.max(0, -y);
  return {
    turn: side * 0.32 * (1 - 0.6 * up),
    lean: -side * (0.05 - 0.2 * up + 0.16 * down),
    bend: 0.08 * down - 0.04 * up,
    shrug: [side * 0.1 * up, 0.1 - 0.06 * up, 0.04 + 0.1 * down],
    twist: -side * (Math.PI / 2) * Math.min(1, 1.6 * up) + 0, // + 0: no -0
  };
}

// Screen direction (x right, y down) from his shoulder to the target, to the world aim (y up)
// for the arm on `side` (-1 left, +1 right), with a little toward the camera so the mitten reads
// end-on. A straight arm reads as a point up to ~40 degrees either way; steeper and it becomes a
// wave (up, past the headphones) or a dangling arm (down, along the belly). Swift slides him
// sideways for steep targets (CompanionDisplay.maxTilt, 38) so this clamp rarely bites.
// Up aims also come forward, so the arm rises in front of the cheek instead of behind the head.
export const ELEVATION = { up: (42 * Math.PI) / 180, down: (-40 * Math.PI) / 180 };
export function aimVector(side, dx, dy) {
  let x = Number.isFinite(dx) ? dx : side, y = Number.isFinite(dy) ? -dy : 0;
  if (Math.hypot(x, y) < 1e-6) { x = side; y = 0; }
  const e = Math.max(ELEVATION.down, Math.min(ELEVATION.up, Math.atan2(y, Math.abs(x))));
  return [side * Math.cos(e), Math.sin(e) + 0, 0.22 + 0.2 * Math.max(0, Math.sin(e))]; // + 0: no -0
}
