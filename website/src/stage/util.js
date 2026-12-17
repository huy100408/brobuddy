// Shared helpers: Hooke's-law springs, tone-mapping inverse, canvas textures, small maths.
import * as THREE from 'three';

export const clamp01 = (x) => (x < 0 ? 0 : x > 1 ? 1 : x);
export const lerp = (a, b, t) => a + (b - a) * t;
export const smooth = (a, b, x) => { const t = clamp01((x - a) / (b - a)); return t * t * (3 - 2 * t); };
/** 1 inside [a, b], with soft edges of width e. */
export const band = (a, b, x, e = 0.15) => smooth(a - e, a, x) * (1 - smooth(b, b + e, x));

/** Damped spring, F = -k x - c v, integrated with semi-implicit Euler in the render loop. */
export class Spring {
  constructor(x = 0, k = 120, c = 14) { this.x = x; this.v = 0; this.t = x; this.k = k; this.c = c; }
  step(dt) {
    this.v += (-this.k * (this.x - this.t) - this.c * this.v) * dt;
    this.x += this.v * dt;
    return this.x;
  }
  snap(t = this.t) { this.t = t; this.x = t; this.v = 0; return this; }
}

export class Spring3 {
  constructor(x = 0, y = 0, z = 0, k = 120, c = 14) {
    this.x = new THREE.Vector3(x, y, z); this.v = new THREE.Vector3(); this.t = this.x.clone();
    this.k = k; this.c = c;
  }
  step(dt) {
    const { x, v, t, k, c } = this;
    v.x += (-k * (x.x - t.x) - c * v.x) * dt; x.x += v.x * dt;
    v.y += (-k * (x.y - t.y) - c * v.y) * dt; x.y += v.y * dt;
    v.z += (-k * (x.z - t.z) - c * v.z) * dt; x.z += v.z * dt;
    return x;
  }
  snap() { this.x.copy(this.t); this.v.set(0, 0, 0); return this; }
}

/** Deterministic PRNG so scroll-scrubbed acts replay identically. */
export function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// Inverse of three's ACESFilmicToneMapping, so an unlit colour lands on its exact sRGB hex
// after OutputPass. Matrices are the ones in three's tonemapping_pars_fragment (column-major).
export const ACES_IN = new THREE.Matrix3().set(0.59719, 0.35458, 0.04823, 0.07600, 0.90834, 0.01566, 0.02840, 0.13383, 0.83777);
export const ACES_OUT = new THREE.Matrix3().set(1.60475, -0.53108, -0.07367, -0.10208, 1.10813, -0.00605, -0.00327, -0.07276, 1.07602);
export const ACES_IN_INV = ACES_IN.clone().invert(), ACES_OUT_INV = ACES_OUT.clone().invert();
const invFit = (y) => {
  y = Math.min(Math.max(y, 0.0005), 0.985);
  const a = 0.983729 * y - 1, b = 0.4329510 * y - 0.0245786, c = 0.238081 * y + 0.000090537;
  return (-b - Math.sqrt(Math.max(b * b - 4 * a * c, 0))) / (2 * a);
};
const fit = (v) => (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.4329510) + 0.238081);
const _v = new THREE.Vector3();
/** three's ACES curve at exposure 1, on raw r, g, b. Returns the squared error against target t. */
function acesError(r, g, b, t) {
  _v.set(r, g, b).multiplyScalar(1 / 0.6).applyMatrix3(ACES_IN);
  _v.set(fit(_v.x), fit(_v.y), fit(_v.z)).applyMatrix3(ACES_OUT);
  const c = (x) => Math.min(Math.max(x, 0), 1);
  return (c(_v.x) - t.r) ** 2 + (c(_v.y) - t.g) ** 2 + (c(_v.z) - t.b) ** 2;
}
/** Linear colour that tone-maps to `hex`. Saturated colours fall outside what ACES can reach
 *  (the exact inverse has negative channels), so those are refined by a short coordinate search. */
export function preTone(hex, exposure = 1, gain = 1) {
  const t = new THREE.Color(hex);                 // linear working space
  _v.set(t.r, t.g, t.b).applyMatrix3(ACES_OUT_INV);
  _v.set(invFit(_v.x), invFit(_v.y), invFit(_v.z)).applyMatrix3(ACES_IN_INV).multiplyScalar(0.6);
  const exact = _v.x >= 0 && _v.y >= 0 && _v.z >= 0;
  const c = [Math.max(_v.x, 0), Math.max(_v.y, 0), Math.max(_v.z, 0)];
  if (!exact) {
    let best = acesError(c[0], c[1], c[2], t);
    for (let step = 0.5; step > 0.002; step *= 0.6) {
      for (let pass = 0; pass < 4; pass++) for (let i = 0; i < 3; i++) for (const d of [1 + step, 1 / (1 + step)]) {
        const old = c[i]; c[i] = Math.max(old, 0.002) * d;
        const e = acesError(c[0], c[1], c[2], t);
        if (e < best) best = e; else c[i] = old;
      }
    }
  }
  return new THREE.Color().setRGB(c[0], c[1], c[2]).multiplyScalar(gain / exposure);
}

/** Canvas texture helper; `draw(ctx, w, h)` paints it. */
export function canvasTexture(w, h, draw, { srgb = true } = {}) {
  const c = document.createElement('canvas');
  c.width = w; c.height = h;
  draw(c.getContext('2d'), w, h);
  const tex = new THREE.CanvasTexture(c);
  if (srgb) tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 16;                                // UI sheets are seen at an angle: keep their text crisp
  return tex;
}

export const HEAD_FONT = '"Bricolage Grotesque", system-ui, sans-serif';
export const MONO_FONT = '"JetBrains Mono", ui-monospace, Menlo, monospace';

/** Rounded-rectangle Shape centred on the origin. */
export function roundedRect(w, h, r) {
  const s = new THREE.Shape(), x = -w / 2, y = -h / 2;
  r = Math.min(r, w / 2, h / 2);
  s.moveTo(x + r, y);
  s.lineTo(x + w - r, y); s.absarc(x + w - r, y + r, r, -Math.PI / 2, 0, false);
  s.lineTo(x + w, y + h - r); s.absarc(x + w - r, y + h - r, r, 0, Math.PI / 2, false);
  s.lineTo(x + r, y + h); s.absarc(x + r, y + h - r, r, Math.PI / 2, Math.PI, false);
  s.lineTo(x, y + r); s.absarc(x + r, y + r, r, Math.PI, Math.PI * 1.5, false);
  return s;
}

/** Extruded pill / rounded slab, front face at z = depth. */
export function slab(w, h, depth, r = Math.min(w, h) / 2, bevel = 0.015, seg = 8) {
  const g = new THREE.ExtrudeGeometry(roundedRect(w - bevel * 2, h - bevel * 2, r), {
    depth: Math.max(depth - bevel * 2, 0.001), bevelEnabled: bevel > 0, bevelThickness: bevel, bevelSize: bevel,
    bevelSegments: 3, curveSegments: seg,
  });
  g.translate(0, 0, bevel);
  return g;
}

export const BLOOM_LAYER = 1;
/** Marks a mesh as a light emitter for the selective bloom pass. */
export const glow = (obj) => { obj.layers.enable(BLOOM_LAYER); return obj; };
