// Everything around BroBuddy: sky dome, floor, kinetic type, and the props of the eight acts.
// All act animation is a pure function of the story value `s`, so scroll scrubbing replays it exactly; springs add
// the bounce on top. Story map: 0 hero | 1-2 "where is the button?" | 3-4 screen drawing | 4.5 dive through the window |
// 5-6 approval card | 7-8 iPhone Secure Input | 9-10 injection firewall | 11-12 watch-and-learn macros | 13 sandbox.
import * as THREE from 'three';
import { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
import { Spring, clamp01, lerp, smooth, rng, preTone, canvasTexture, slab, roundedRect, glow, HEAD_FONT, MONO_FONT, ACES_IN, ACES_OUT, ACES_IN_INV, ACES_OUT_INV } from './util.js';
import { ACCENT, ACCENT_ALBEDO, GLOW, NAVY } from './buddy.js';

const V = (x, y, z) => new THREE.Vector3(x, y, z);
const _a = V(), _b = V(), _c = V(), _d = V(), _w = V(), _m = new THREE.Matrix4(), _q = new THREE.Quaternion(), _s = V(), _e = new THREE.Euler();
const basicVert = 'varying vec2 vUv; void main(){ vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }';
// finale lanes (wide | tall): where BroBuddy lands, where the gift box rests, where he fetches it from (off frame, top right)
const FIN = { home: V(0.05, 0, 0.3), gift: V(1.55, 0, 0.55), homeT: V(-0.4, 0, 0.5), giftT: V(0.95, 0, 0.75), off: V(6.8, 2.9, -1.5), hover: 1.15 };
const backOut = (x) => 1 + 2.70158 * (x - 1) ** 3 + 1.70158 * (x - 1) ** 2;
export const CUT = 4.5;                               // the camera dives through the window here; everything snaps behind the white

// One palette per act (art direction): zenith, horizon, floor, night (lighting), contact shadow, dark (light-on-dark HTML ink)
const DAY = ['#D3E7FF', '#F4F9FF', '#FFFFFF', 0, '#868C9C', 0], PERI = ['#C2CEFF', '#EBEDFF', '#FBFBFF', 0, '#8A8CA4', 0], WARM = ['#FFD09A', '#FFEED6', '#FFFAF1', 0, '#A39685', 0],
  MINT = ['#BDEADB', '#ECFAF5', '#FFFFFF', 0, '#84968F', 0], NIGHT = ['#04070F', '#0B1221', '#131D3A', 1, '#060A17', 1], BLUE = ['#0A3DA6', '#1A5CCF', '#2A70E0', 0.4, '#0B2F86', 1];
const SKY_KEYS = [[0, '#9CC9FA', '#CBE4FF', '#E3F0FF', 0, '#6C7488', 0], [1, ...DAY], [2.4, ...DAY], [3, ...PERI], [4.44, ...PERI], [4.56, ...WARM], [6.2, ...WARM], [7, ...MINT], [8.25, ...MINT],
  [9, ...NIGHT], [10.1, ...NIGHT], [11, ...BLUE], [12.25, ...BLUE], [13, '#BBDCFF', '#EAF4FF', '#F8FBFF', 0, '#828999', 0], [13.6, '#BBDCFF', '#EAF4FF', '#F8FBFF', 0, '#828999', 0],
  [14.6, '#9FCBFF', '#E4F1FF', '#FAFCFF', 0, '#7F8899', 0], [15.3, '#9FCBFF', '#E4F1FF', '#FAFCFF', 0, '#7F8899', 0], [16, ...WARM]]
  .map(([s, top, hor, ground, night, shade, dark]) => ({ s, top: preTone(top), hor: preTone(hor), ground: preTone(ground), night, dark, shade: new THREE.Color(shade) }));   // shade stays display-referred

// "Where is the button?" timeline (fractions of the act): the question types, BroBuddy reacts, flies, inks the loop, pins it.
const T_TYPE = [0.03, 0.24], T_REACT = 0.27, T_FLY = [0.31, 0.56], T_INK = [0.58, 0.8], T_PIN = 0.82, T_DONE = 0.88;
export const DEMO_T = { T_TYPE, T_DONE };
// The app window's controls (window-local centre, size): each one can be asked for and circled.
export const CTRL = [
  { id: 'undo', x: -1.5, y: 1.53, w: 0.36, h: 0.36, en: 'Undo', vi: 'Hoàn tác' }, { id: 'redo', x: -0.94, y: 1.53, w: 0.36, h: 0.36, en: 'Redo', vi: 'Làm lại' },
  { id: 'share', x: 1.02, y: 1.53, w: 0.74, h: 0.36, en: 'Share', vi: 'Chia sẻ' }, { id: 'export', x: 2.25, y: 1.53, w: 0.9, h: 0.36, en: 'Export', vi: 'Xuất' },
  { id: 'size', x: 2.0, y: 0.36, w: 1.46, h: 0.4, en: 'Font size', vi: 'Cỡ chữ' }, { id: 'dark', x: 2.48, y: -0.14, w: 0.52, h: 0.34, en: 'Dark Mode', vi: 'Chế độ tối' },
  { id: 'colour', x: 2.0, y: -0.78, w: 1.46, h: 0.36, en: 'Colour', vi: 'Màu' }, { id: 'opacity', x: 2.0, y: -1.42, w: 1.46, h: 0.3, en: 'Opacity', vi: 'Độ mờ' },
  { id: 'zoom', x: -0.38, y: -1.59, w: 1.2, h: 0.32, en: 'Zoom', vi: 'Thu phóng' },
];
const ctrl = (id) => CTRL.find((c) => c.id === id);
/** Which mitten holds the pen: BroBuddy comes at a control from the side that leaves it (and its neighbours) in the clear. */
const penSide = (c, tall) => ((tall ? c.x < -0.5 : c.x > 0.5) ? -1 : 1);
// The cursor rests beside Zoom, Dark Mode and Export. Keep both passes and the pins
// on one route through the gutters, not through the text printed on each control.
const MACRO = [V(-0.86, 0.2), V(0.55, ctrl('zoom').y), V(0.87, ctrl('dark').y), V(ctrl('export').x + 0.13, 1.05)];
const ROUTE = [
  new THREE.CubicBezierCurve3(MACRO[0], V(0.68, 0.42), V(0.45, -0.56), MACRO[1]),
  new THREE.CubicBezierCurve3(MACRO[1], V(0.98, -1.62), V(0.97, -0.76), MACRO[2]),
  new THREE.CubicBezierCurve3(MACRO[2], V(0.72, 1.72), V(1.34, 1.16), MACRO[3]),
];
const HOME = [-2.3, -1.5, 1.1];                       // where BroBuddy hovers and listens (window-local)

// Draw act timings (fractions of the pinned scroll).
const T_LASSO0 = 0.14, T_LASSO1 = 0.54, T_PINS = [0.62, 0.72, 0.82];
const PINS = [[-1.76, 0.84], [-0.7, 0.38], [0.34, -0.84]];         // sidebar item, password field, and the lassoed button
const TARGET = [0.95, -1.05], SECOND = [-0.8, -1.05], FIELD = [0.45, 0.38], REST = [2.2, 0.95];
// Shield act: payload i hits the barrier at HIT0 + i * HIT_STEP.
const PAYLOADS = 10, SHARDS = 8, HIT0 = 0.17, HIT_STEP = 0.077, FLIGHT = 0.15;
const DOME_C = V(0.5, 0, -0.2), DOME_R = 2.9, VAULT = V(1.45, 2.2, -0.9);

/** Single-pass glass: no transmission buffer, the fresnel term only drives opacity (clear face-on, milky at grazing angles). */
function glass(color, a0, a1) {
  const m = new THREE.MeshPhysicalMaterial({ color, roughness: 0.12, transparent: true, depthWrite: false, clearcoat: 1, clearcoatRoughness: 0.06 });
  m.onBeforeCompile = (sh) => {
    sh.fragmentShader = sh.fragmentShader.replace('#include <color_fragment>', `#include <color_fragment>
      diffuseColor.a = mix(${a0.toFixed(3)}, ${a1.toFixed(3)}, pow(1.0 - saturate(dot(normalize(vViewPosition), normalize(vNormal))), 2.5));`);
  };
  m.customProgramCacheKey = () => `glass${a0}-${a1}`;
  return m;
}

/** A pen stroke lying in a window's plane: a flat ribbon with pressure-tapered ends, revealed along its length. */
class Stroke {
  constructor(n, material, dash = 0) {
    this.n = n; this.pos = new Float32Array((n + 1) * 6);
    const g = new THREE.BufferGeometry(), idx = [];
    g.setAttribute('position', new THREE.BufferAttribute(this.pos, 3));
    for (let i = 0; i < n; i++) { const a = i * 2, gap = dash && i % dash >= dash * 0.55; idx.push(a, gap ? a : a + 2, gap ? a : a + 1, a + 1, gap ? a + 1 : a + 2, gap ? a + 1 : a + 3); }
    g.setIndex(idx); g.setDrawRange(0, 0);
    this.mesh = new THREE.Mesh(g, material); this.mesh.frustumCulled = false; this.mesh.visible = false;
  }
  /** fn(u, out) is the centre line (local x, y) for u in 0..1. Called when the target changes, never per frame. */
  shape(fn, width, z = 0.16) {
    const p = this.pos, n = this.n;
    for (let i = 0; i <= n; i++) {
      const u = i / n;
      fn(Math.max(u - 0.5 / n, 0), _a); fn(Math.min(u + 0.5 / n, 1), _b); fn(u, _c);
      const dx = _b.x - _a.x, dy = _b.y - _a.y, l = Math.hypot(dx, dy) || 1;
      const w = width * (0.3 + 0.7 * Math.min(1, u * 10, (1 - u) * 16)) * (1 + 0.16 * Math.sin(u * 23));
      const nx = (-dy / l) * w, ny = (dx / l) * w, o = i * 6;
      p[o] = _c.x + nx; p[o + 1] = _c.y + ny; p[o + 2] = z; p[o + 3] = _c.x - nx; p[o + 4] = _c.y - ny; p[o + 5] = z;
    }
    this.mesh.geometry.attributes.position.needsUpdate = true;
  }
  reveal(f) { this.mesh.visible = f > 0.004; if (this.mesh.visible) this.mesh.geometry.setDrawRange(0, Math.floor(clamp01(f) * this.n) * 6); }
}

/** Camera-facing glowing ribbon fed with world-space points; old points fade out. */
export class Ribbon {
  constructor(max, width, color, soft = false) {
    this.max = max; this.width = width; this.soft = soft; this.pts = []; this.free = []; this.life = 1;
    const g = new THREE.BufferGeometry();
    this.pos = new Float32Array(max * 6); this.fade = new Float32Array(max * 2);
    g.setAttribute('position', new THREE.BufferAttribute(this.pos, 3).setUsage(THREE.DynamicDrawUsage));
    g.setAttribute('aFade', new THREE.BufferAttribute(this.fade, 1).setUsage(THREE.DynamicDrawUsage));
    const idx = [];
    for (let i = 0; i < max - 1; i++) { const a = i * 2; idx.push(a, a + 1, a + 2, a + 1, a + 3, a + 2); }
    g.setIndex(idx); g.setDrawRange(0, 0);
    this.mesh = glow(new THREE.Mesh(g, new THREE.ShaderMaterial({
      transparent: true, depthWrite: false, side: THREE.DoubleSide, uniforms: { uColor: { value: color }, uSoft: { value: soft } },
      vertexShader: `attribute float aFade; varying float vFade, vAcross;
        void main(){
          vFade = aFade;
          vAcross = (gl_VertexID % 2 == 0) ? -1.0 : 1.0;
          gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
        }`,
      // Keep the stylus ink opaque on the HDR sky; feather only the flight wake.
      fragmentShader: `uniform vec3 uColor; uniform bool uSoft; varying float vFade, vAcross;
        void main(){
          float edge = 1.0 - smoothstep(0.0, 1.0, abs(vAcross));
          // Compensate for the white editor's HDR range without a hard alpha cutoff.
          float alpha = uSoft ? 1.0 - pow(1.0 - edge * vFade, 3.5) : step(0.02, vFade);
          gl_FragColor = vec4(uColor, alpha);
        }`,
    })));
    this.mesh.frustumCulled = false;
  }
  push(p, t) {
    const last = this.pts[this.pts.length - 1];
    if (last && last.p.distanceToSquared(p) < 0.0009) return;
    const node = this.pts.length >= this.max ? this.pts.shift() : this.free.pop() || { p: V(), t: 0 };
    node.p.copy(p); node.t = t; this.pts.push(node);
  }
  clear() { while (this.pts.length) this.free.push(this.pts.pop()); this.mesh.geometry.setDrawRange(0, 0); }
  update(camera, t) {
    const pts = this.pts;
    while (pts.length && t - pts[0].t > this.life) this.free.push(pts.shift());
    const n = pts.length, g = this.mesh.geometry;
    if (n < 2) { g.setDrawRange(0, 0); return; }
    for (let i = 0; i < n; i++) {
      const p = pts[i].p, age = clamp01((t - pts[i].t) / this.life);
      _a.subVectors(pts[Math.min(i + 1, n - 1)].p, pts[Math.max(i - 1, 0)].p);
      _b.subVectors(camera.position, p); _c.crossVectors(_a, _b).normalize();
      const along = i / (n - 1);
      const w = this.width * (this.soft ? Math.sqrt(along) : Math.min(1, (n - 1 - i) * 0.5 + 0.15) * (1 - age * age));
      const o = i * 6;
      this.pos[o] = p.x + _c.x * w; this.pos[o + 1] = p.y + _c.y * w; this.pos[o + 2] = p.z + _c.z * w;
      this.pos[o + 3] = p.x - _c.x * w; this.pos[o + 4] = p.y - _c.y * w; this.pos[o + 5] = p.z - _c.z * w;
      this.fade[i * 2] = this.fade[i * 2 + 1] = this.soft ? smooth(0, 0.8, along) * (1 - smooth(0.84, 1, along)) * (1 - age) : 1 - age * age * age;
    }
    g.attributes.position.needsUpdate = true; g.attributes.aFade.needsUpdate = true;
    g.setDrawRange(0, (n - 1) * 6);
  }
}

export class World {
  constructor({ lite = false, detail = 1 } = {}) {
    this.lite = lite; this.D = (n) => Math.max(6, Math.round(n * detail));
    this.group = new THREE.Group();
    this.night = 0; this.blocked = 0; this.t = 0;
    this.glowCol = preTone(GLOW);
    this.glowMat = new THREE.MeshBasicMaterial({ color: this.glowCol });
    this.#sky(); this.#type(); this.#window(); this.#app(); this.#phone(); this.#shield(); this.#finale();
    this.trail = new Ribbon(lite ? 220 : 420, 0.06, this.glowCol);
    this.wake = new Ribbon(32, 0.19, preTone('#449AFF'), true);            // the little slipstream behind a flying BroBuddy
    this.group.add(this.trail.mesh, this.wake.mesh);
    this.counterAnchor = V(DOME_C.x, DOME_R + 0.55, DOME_C.z);
    this.ink = V(); this.inkOn = false;
    this.dark = 0; this.gaze = V();                                         // gaze: x, y in -1..1 and a weight; overrides the cursor
    this.demo = { c: ctrl('export'), u: 0, auto: false, s0: 0, flying: false };
    this.demoU = -1; this.macroP = -1; this.askState = 'ask';
    this.foundAnchor = V(); this.macroAnchor = V(); this.streamAnchor = V(); this.home = V();
    this.loopFn = (u, out) => this.#loopAt(this.demo.c, u, out);
    this.#markControl(this.demo.c);
  }

  // ---------------------------------------------------------------------------------- sky + floor
  #sky() {
    const k = SKY_KEYS[0];
    this.skyU = {
      uTop: { value: k.top.clone() }, uHor: { value: k.hor.clone() }, uGround: { value: k.ground.clone() },
      uCloud: { value: preTone('#FDFEFF') }, uStar: { value: new THREE.Color(1.6, 1.8, 2.4) }, uGlow: { value: preTone('#1B2D66') },
      uNight: { value: 0 }, uTime: { value: 0 },
    };
    this.sky = new THREE.Mesh(new THREE.SphereGeometry(1, 32, 20), new THREE.ShaderMaterial({
      side: THREE.BackSide, depthWrite: false, uniforms: this.skyU,
      vertexShader: 'varying vec3 vDir; void main(){ vDir = position; gl_Position = (projectionMatrix * vec4(mat3(viewMatrix) * position, 1.0)).xyww; }',
      fragmentShader: /* glsl */ `
        varying vec3 vDir;
        uniform vec3 uTop, uHor, uGround, uCloud, uStar, uGlow; uniform float uNight, uTime;
        float hash(vec2 p){ return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
        float noise(vec2 p){ vec2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
          return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y); }
        float fbm(vec2 p){ float a = 0.5, s = 0.0; for (int i = 0; i < 4; i++) { s += a * noise(p); p = p * 2.03 + 7.1; a *= 0.5; } return s; }
        void main(){
          vec3 d = normalize(vDir); float h = d.y;
          vec3 col = mix(uHor, uTop, smoothstep(0.0, 0.7, h));
          col = mix(col, uGround, smoothstep(0.0, -0.35, h));
          vec2 cp = d.xz / (abs(h) + 0.3) * 1.2 + vec2(uTime * 0.012, 0.0);
          float cloud = smoothstep(0.42, 0.95, fbm(cp)) * smoothstep(0.03, 0.35, h) * (1.0 - min(uNight * 2.5, 1.0));
          col = mix(col, uCloud, cloud * 0.2);
          vec2 sp = vec2(atan(d.z, d.x) * 60.0, h * 90.0), id = floor(sp);
          float star = step(0.975, hash(id)) * smoothstep(0.11, 0.0, length(fract(sp) - 0.5)) * (0.55 + 0.45 * sin(uTime * 2.0 + hash(id + 3.0) * 20.0));
          col += uStar * star * uNight * smoothstep(0.03, 0.25, h);
          col += uGlow * uNight * exp(-abs(h) * 6.0);
          gl_FragColor = vec4(col, 1.0);
        }`,
    }));
    this.sky.frustumCulled = false; this.sky.renderOrder = 10; this.sky.userData.noBloom = true;
    this.group.add(this.sky);

    // BroBuddy's contact shadow is painted here, not as a blended quad. The frame is linear HDR until the final
    // pass and the day floor sits far above 1.0 with a strong blue skew, so the shadow is mixed in display
    // space (tone-map, mix, inverse tone-map): any HDR-space blend turns the penumbra into a saturated blue glow.
    this.groundU = { uColor: this.skyU.uGround, uDot: { value: preTone('#B9D6FB') }, uNight: this.skyU.uNight, uH: { value: 900 },
      uShade: { value: k.shade.clone() }, uShadow: { value: new THREE.Vector4(0, 0, 1, 1) }, uShadowA: { value: 0 },
      uAin: { value: ACES_IN }, uAout: { value: ACES_OUT }, uAinInv: { value: ACES_IN_INV }, uAoutInv: { value: ACES_OUT_INV } };
    this.ground = new THREE.Mesh(new THREE.CircleGeometry(18, 64), new THREE.ShaderMaterial({
      transparent: true, depthWrite: false, uniforms: this.groundU,
      vertexShader: 'varying vec3 vW; void main(){ vec4 w = modelMatrix * vec4(position, 1.0); vW = w.xyz; gl_Position = projectionMatrix * viewMatrix * w; }',
      fragmentShader: /* glsl */ `
        varying vec3 vW; uniform vec3 uColor, uDot, uShade; uniform vec4 uShadow; uniform float uNight, uH, uShadowA;
        uniform mat3 uAin, uAout, uAinInv, uAoutInv;
        // three's ACESFilmicToneMapping at exposure 1, and its inverse (same maths as preTone in util.js)
        vec3 aces(vec3 c){ c = uAin * (c / 0.6); c = (c * (c + 0.0245786) - 0.000090537) / (c * (0.983729 * c + 0.4329510) + 0.238081); return clamp(uAout * c, 0.0, 1.0); }
        vec3 unAces(vec3 y){ y = clamp(uAoutInv * y, 0.0005, 0.985);
          vec3 a = 0.983729 * y - 1.0, b = 0.4329510 * y - 0.0245786, c = 0.238081 * y + 0.000090537;
          return max(uAinInv * ((-b - sqrt(max(b * b - 4.0 * a * c, 0.0))) / (2.0 * a)), 0.0) * 0.6; }
        void main(){
          float r = length(vW.xz) / 18.0;
          float rr = length(vW.xz) / 1.6, w = fwidth(rr) * 1.5;
          float rings = smoothstep(0.03 + w, 0.03 - w * 0.2, abs(fract(rr) - 0.5)) * (1.0 - smoothstep(0.1, 0.45, r)) * smoothstep(1.0, 1.7, rr * 1.6)   // (no ring hugging the feet: it read as a halo round the contact shadow)
            * smoothstep(0.1, 0.2, gl_FragCoord.y / uH);          // rings fade out before the bottom edge, where the dock floats
          vec3 col = mix(uColor, mix(uDot, uDot * 0.3 + vec3(0.03, 0.07, 0.2), uNight), rings * 0.32);
          float d = length((vW.xz - uShadow.xy) / uShadow.zw);
          float sh = (smoothstep(1.0, 0.1, d) * 0.55 + pow(smoothstep(0.55, 0.0, d), 1.5) * 0.45) * uShadowA;
          float sw = min(sh * 1.1, 1.0);
          if (sw > 0.003) col = unAces(mix(aces(col), uShade, sw));
          // (opaque where the shadow is: the bright sky colour behind the floor must not leak through it)
          gl_FragColor = vec4(col, mix((1.0 - smoothstep(0.2, 1.0, r)) * 0.92, 1.0, sw));
        }`,
    }));
    this.ground.rotation.x = -Math.PI / 2; this.ground.renderOrder = 1;
    this.group.add(this.ground);
  }

  // ---------------------------------------------------------------------- kinetic BROBUDDY type
  #type() {
    const word = 'BROBUDDY', uniq = [...new Set(word)], cols = 3, cw = 682, ch = 512, px = 500, adv = {};
    const tex = canvasTexture(2048, 1024, (c) => {
      c.font = `800 ${px}px ${HEAD_FONT}`; c.textAlign = 'center'; c.textBaseline = 'alphabetic'; c.fillStyle = '#fff';
      const cap = c.measureText('B').actualBoundingBoxAscent;
      this.capEm = cap / px;
      uniq.forEach((g, i) => {
        adv[g] = c.measureText(g).width / px + 0.03;          // a little tracking: the heavy caps must not touch
        c.fillText(g, ((i % cols) + 0.5) * cw, Math.floor(i / cols) * ch + ch / 2 + cap / 2);
      });
    }, { srgb: false });
    const geos = {};
    uniq.forEach((g, i) => {
      const geo = new THREE.PlaneGeometry(cw / px, ch / px), uv = geo.attributes.uv, col = i % cols, row = Math.floor(i / cols);
      for (let j = 0; j < uv.count; j++) uv.setXY(j, ((col + uv.getX(j)) * cw) / 2048, 1 - ((row + 1 - uv.getY(j)) * ch) / 1024);
      geos[g] = geo;
    });
    this.typeGroup = new THREE.Group(); this.typeGroup.position.set(0, 1.5, -3.4);
    this.typeMats = [['#FFFFFF', 1], ['#8DBAF4', 0.95]].map(([hex, o]) => {
      const m = new THREE.MeshBasicMaterial({ map: tex, transparent: true, depthWrite: false, color: preTone(hex) });
      m.userData.base = o; return m;
    });
    this.letters = [...word].map((g, i) => ({
      g, i, adv: adv[g], x: 0, y: 0, em: 1, sy: new Spring(-5, 55, 8), sr: new Spring(0, 40, 6),
      meshes: this.typeMats.map((m, j) => { const mesh = new THREE.Mesh(geos[g], m); mesh.renderOrder = -3 - j; this.typeGroup.add(mesh); return mesh; }),
    }));
    this.group.add(this.typeGroup);
    this.layoutType(9.5, false);
  }

  /** Fit the word into `fitW` x `fitH` world units; two rows on portrait screens. Returns the em size. */
  layoutType(fitW, twoRows, fitH = Infinity) {
    const rows = twoRows ? [[0, 3], [3, 8]] : [[0, 8]];
    const widths = rows.map(([a, b]) => this.letters.slice(a, b).reduce((w, l) => w + l.adv, 0));
    const em = Math.min(fitW / Math.max(...widths), fitH / (this.capEm + (twoRows ? 0.8 : 0)));
    rows.forEach(([a, b], r) => {
      let x = -widths[r] / 2;
      for (const l of this.letters.slice(a, b)) {
        l.x = (x + l.adv / 2) * em; l.y = (twoRows ? (r ? -0.4 : 0.4) : 0) * em; l.em = em; x += l.adv;
      }
    });
    this.typeFit = fitW;
    return em;
  }

  #updateType(dt, t, s, pointer) {
    // the wordmark belongs to act 1 only: it lifts away on the first scroll and never comes back
    const exit = smooth(0.06, 0.95, s), lift = exit * exit, vis = 1 - smooth(0.45, 0.9, s);
    this.typeGroup.visible = vis > 0.01;
    if (!this.typeGroup.visible) return;
    const cx = pointer.x * this.typeFit * 0.5;
    for (const m of this.typeMats) m.opacity = m.userData.base * vis;
    for (const l of this.letters) {
      const near = Math.exp(-(((l.x - cx) / (2.4 * l.em)) ** 2));
      l.sy.t = (t > 0.15 + l.i * 0.07 ? 0 : -5) + near * 0.025 * l.em + lift * (8 + l.i * 0.9);
      l.sr.t = lift * 0.5 * (l.i % 2 ? 1 : -1);
      l.sy.step(dt); l.sr.step(dt);
      l.meshes.forEach((mesh, j) => {            // j = 1 is the soft extruded shadow behind the face
        mesh.position.set(l.x + j * 0.025 * l.em, l.y + l.sy.x - j * 0.04 * l.em, -j * 0.3);
        mesh.rotation.z = l.sr.x; mesh.scale.setScalar(l.em);
      });
    }
  }

  // ------------------------------------------- the glass macOS window: one frame, two screens (app | Wi-Fi sheet)
  #window() {
    const D = this.D, W = 6, H = 3.8, g = new THREE.Group();
    this.win = g; g.position.set(0, 2.45, -1.6);
    const pane = new THREE.Mesh(slab(W, H, 0.1, 0.26, 0.02, D(12)), glass('#A9CCFF', 0.5, 0.97));
    pane.position.z = -0.1; pane.userData.noBloom = true; g.add(pane);

    const mk = this.mk = (color, o = {}) => new THREE.MeshPhysicalMaterial({ color, roughness: 0.3, clearcoat: 0.45, clearcoatRoughness: 0.2, ...o });
    this.white = mk('#FFFFFF');
    const put = (list, geo, x, y, z = 0) => { geo.translate(x, y, z); list.push(geo); return list; };
    const frame = [];
    const bezel = roundedRect(W + 0.1, H + 0.1, 0.3); bezel.holes.push(roundedRect(W - 0.05, H - 0.05, 0.24));
    put(frame, new THREE.ExtrudeGeometry(bezel, { depth: 0.14, bevelEnabled: false, curveSegments: D(12) }), 0, 0, -0.12);
    put(frame, slab(W - 0.04, 0.6, 0.04, 0.06), 0, H / 2 - 0.3);                         // title bar: a header strip fused with the frame, not a loose pill
    g.add(new THREE.Mesh(mergeGeometries(frame), this.white));
    ['#F0453A', '#F5A800', '#1FB43A'].forEach((c, i) => {
      const dot = new THREE.Mesh(new THREE.SphereGeometry(0.1, D(16), D(10)), mk(c));
      dot.scale.z = 0.5; dot.position.set(-W / 2 + 0.42 + i * 0.3, H / 2 - 0.33, 0.05); g.add(dot);
    });
    // numbered pins (shared by every screen)
    const badgeGeo = new THREE.CylinderGeometry(0.24, 0.24, 0.09, D(40)); badgeGeo.rotateX(Math.PI / 2);
    this.pinKit = { badge: badgeGeo, rim: new THREE.TorusGeometry(0.24, 0.026, 8, D(40)), num: new THREE.PlaneGeometry(0.37, 0.37), ring: new THREE.RingGeometry(0.88, 1, D(56)),
      badgeMat: new THREE.MeshBasicMaterial({ color: preTone(ACCENT) }), rimMat: this.white, tex: {} };   // unlit: a glossy flat disc mirrors the sky and washes out
    // canvas UI helpers: window-local units -> pixels
    this.uiW = this.lite ? 1536 : 2048; this.uiH = Math.round(this.uiW * H / W);
    this.pen2d = (c) => {
      const k = this.uiW / W, X = (x) => (x + W / 2) * k, Y = (y) => (H / 2 - y) * k;
      return { k, X, Y,
        text(str, x, y, size, color, weight = 700, align = 'left', font = HEAD_FONT) { c.font = `${weight} ${size * k}px ${font}`; c.fillStyle = color; c.textAlign = align; c.fillText(str, X(x), Y(y)); },
        rr(x, y, w, h, r) { c.beginPath(); c.roundRect(X(x - w / 2), Y(y + h / 2), w * k, h * k, r * k); },      // centred rounded rect
        dot(x, y, r) { c.beginPath(); c.arc(X(x), Y(y), r * k, 0, 7); } };
    };
    this.uiMat = (tex) => new THREE.MeshBasicMaterial({ map: tex, transparent: true, depthWrite: false, color: new THREE.Color(1.5, 1.5, 1.5) });

    // ---- screen B: the "join Wi-Fi" sheet (acts: screen drawing, Secure Input)
    const wifi = this.wifi = new THREE.Group(); g.add(wifi);
    const white = [];
    put(white, slab(1.36, H - 0.92, 0.03, 0.16), -2.2, -0.36);                               // sidebar
    put(white, slab(4.36, H - 0.92, 0.025, 0.16), 0.74, -0.36);                              // the sheet itself: text sits on white, not on tinted glass
    put(white, slab(1.7, 0.5, 0.05, 0.14), FIELD[0], FIELD[1]);                              // password field
    put(white, slab(1.15, 0.42, 0.08), SECOND[0], SECOND[1]);                                // secondary button
    wifi.add(new THREE.Mesh(mergeGeometries(white), this.white));
    const target = new THREE.Mesh(slab(1.3, 0.44, 0.1), new THREE.MeshBasicMaterial({ color: preTone(ACCENT) }));   // unlit: stays brand blue from every angle, the white label stays readable
    target.position.set(TARGET[0], TARGET[1], 0); wifi.add(target);

    const uiDraw = (c) => {
      const { k, X, Y, text, rr } = this.pen2d(c);
      const T = document.documentElement.lang === 'vi'
        ? { side: ['Wi-Fi', 'Bluetooth', 'Mạng', 'Riêng tư'], head: 'Kết nối “Studio”', pass: 'MẬT KHẨU', hint: 'Nhập mật khẩu để kết nối mạng này.', keep: 'Ghi nhớ mạng này', no: 'Hủy', yes: 'Kết nối' }
        : { side: ['Wi-Fi', 'Bluetooth', 'Network', 'Privacy'], head: 'Join “Studio”', pass: 'PASSWORD', hint: 'Enter the password to join this network.', keep: 'Remember this network', no: 'Cancel', yes: 'Join' };
      c.clearRect(0, 0, this.uiW, this.uiH); c.textBaseline = 'middle';
      text('Wi-Fi', 0, H / 2 - 0.33, 0.18, '#0B1221', 800, 'center');
      c.fillStyle = 'rgba(31,133,255,.16)'; rr(-2.2, 0.84, 1.16, 0.34, 0.1); c.fill();
      T.side.forEach((str, i) => {
        c.fillStyle = i ? '#8FA6CC' : '#1F85FF'; c.beginPath(); c.arc(X(-2.6), Y(0.84 - i * 0.4), 0.06 * k, 0, 7); c.fill();
        text(str, -2.46, 0.83 - i * 0.4, 0.165, '#0B1221', i ? 700 : 800);
      });
      text(T.head, -0.4, 1.06, 0.23, '#0B1221', 800);
      text(T.pass, -0.4, 0.77, 0.14, '#0B1221', 700, 'left', MONO_FONT);
      c.strokeStyle = '#1F85FF'; c.lineWidth = 0.028 * k; rr(FIELD[0], FIELD[1], 1.7, 0.5, 0.14); c.stroke();   // focused field
      c.fillStyle = '#1F85FF'; c.fillRect(X(FIELD[0] - 0.74), Y(FIELD[1] + 0.13), 0.022 * k, 0.26 * k);          // caret
      text(T.hint, -0.4, -0.1, 0.15, '#0B1221', 700);
      c.strokeStyle = '#5E7399'; c.lineWidth = 0.02 * k; rr(-0.33, -0.4, 0.14, 0.14, 0.035); c.stroke();
      text(T.keep, -0.17, -0.4, 0.15, '#0B1221', 700);
      c.strokeStyle = '#B4C4DF'; c.lineWidth = 0.016 * k; rr(SECOND[0], SECOND[1], 1.15, 0.42, 0.21); c.stroke();
      text(T.no, SECOND[0], SECOND[1] - 0.005, 0.16, '#0B1221', 800, 'center');
      text(T.yes, TARGET[0], TARGET[1] - 0.005, 0.175, '#FFFFFF', 800, 'center');
      return [...T.side, T.head, T.hint, T.keep, T.no, T.yes].join('');
    };
    const uiTex = canvasTexture(this.uiW, this.uiH, uiDraw);
    this.uiPaint = () => { const used = uiDraw(uiTex.image.getContext('2d')); uiTex.needsUpdate = true; return used; };
    const ui = new THREE.Mesh(new THREE.PlaneGeometry(W, H), this.uiMat(uiTex));
    ui.position.z = 0.112; ui.userData.noBloom = true; wifi.add(ui);

    // secure-input dots that arrive from the phone
    const dotGeo = new THREE.SphereGeometry(0.075, D(16), D(10)), dotMat = mk(NAVY, { roughness: 0.2 });
    this.fieldDots = Array.from({ length: 6 }, (_, i) => {
      const m = new THREE.Mesh(dotGeo, dotMat); m.position.set(FIELD[0] + (i - 2.5) * 0.25, FIELD[1], 0.1); m.userData.s = new Spring(0, 260, 14); wifi.add(m); return m;
    });
    this.fieldLocal = V(FIELD[0], FIELD[1], 0.15);

    // lasso: a hand-drawn loop around the target button, revealed by drawRange
    const loop = [];
    for (let i = 0; i <= 56; i++) {
      const u = i / 56, a = 2.5 - u * Math.PI * 2 * 1.13, k = 1 + 0.045 * Math.sin(a * 3 + 1) + u * 0.07;
      loop.push(V(TARGET[0] + Math.cos(a) * 0.9 * k, TARGET[1] + Math.sin(a) * 0.45 * k, 0.16));
    }
    this.lassoCurve = new THREE.CatmullRomCurve3(loop);
    this.lassoSeg = D(180); this.lassoRad = 8;
    this.lasso = glow(new THREE.Mesh(new THREE.TubeGeometry(this.lassoCurve, this.lassoSeg, 0.034, this.lassoRad, false), this.glowMat));
    this.lasso.geometry.setDrawRange(0, 0); wifi.add(this.lasso);
    this.pins = PINS.map(([x, y], i) => this.#pin(i + 1, wifi, x, y));

    // padlock that closes over the Mac screen during Secure Input
    const lock = new THREE.Group(); lock.position.set(-0.95, -0.35, 0.42);
    const body = new THREE.Mesh(slab(0.86, 0.66, 0.28, 0.17, 0.05, D(10)), mk(ACCENT_ALBEDO, { roughness: 0.08, clearcoat: 1, clearcoatRoughness: 0.03, envMapIntensity: 1.7 })); body.position.z = -0.14;
    const holeMat = new THREE.MeshBasicMaterial({ color: preTone('#FFFFFF') });
    const hole = new THREE.Mesh(new THREE.CircleGeometry(0.075, D(24)), holeMat); hole.position.set(0, 0.03, 0.145);
    const slot = new THREE.Mesh(new THREE.PlaneGeometry(0.055, 0.17), holeMat); slot.position.set(0, -0.08, 0.145);
    const arc = new THREE.TorusGeometry(0.24, 0.062, D(12), D(32), Math.PI); arc.translate(-0.24, 0.3, 0);
    const legA = new THREE.CylinderGeometry(0.062, 0.062, 0.3, D(14)); legA.translate(0, 0.15, 0);
    const legB = new THREE.CylinderGeometry(0.062, 0.062, 0.3, D(14)); legB.translate(-0.48, 0.15, 0);
    this.shackle = new THREE.Mesh(mergeGeometries([arc, legA, legB]), new THREE.MeshPhysicalMaterial({ color: '#F2F5FA', metalness: 1, roughness: 0.07, clearcoat: 1, clearcoatRoughness: 0.03 }));
    this.shackle.position.set(0.24, 0.3, 0);       // pivots on its right leg
    this.lockRing = glow(new THREE.Mesh(this.pinKit.ring, new THREE.MeshBasicMaterial({ color: this.glowCol, transparent: true, depthWrite: false, opacity: 0 })));
    lock.add(body, hole, slot, this.shackle, this.lockRing);
    this.lock = lock; this.lockIn = new Spring(0, 150, 13); this.lockShut = new Spring(0, 260, 11); this.lockAge = 9; this.lockWas = false;
    wifi.add(lock);

    this.winIn = new Spring(0, 42, 9); this.markIn = new Spring(0, 120, 14); this.flip = new Spring(0, 70, 17);
    this.group.add(g);
  }

  /** A numbered badge that drops onto the glass with a shockwave ring. */
  #pin(n, parent, x, y, size = 1) {
    const kit = this.pinKit, pin = new THREE.Group(); pin.position.set(x, y, 0.1);
    kit.tex[n] ??= canvasTexture(128, 128, (c) => {
      c.font = `700 100px ${MONO_FONT}`; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillStyle = c.strokeStyle = '#fff'; c.lineWidth = 6; c.lineJoin = 'round';
      c.strokeText(String(n), 64, 68); c.fillText(String(n), 64, 68);                       // heavy mono numeral (a 1 with a foot): it is read at 20 px, at an angle
    }, { srgb: false });
    const num = new THREE.Mesh(kit.num, new THREE.MeshBasicMaterial({ transparent: true, depthWrite: false, color: preTone('#FFFFFF'), map: kit.tex[n] })); num.position.z = 0.05;
    const badge = new THREE.Mesh(kit.badge, kit.badgeMat), rim = new THREE.Mesh(kit.rim, kit.rimMat); rim.position.z = 0.03;
    pin.add(badge, rim, num);
    const ring = glow(new THREE.Mesh(kit.ring, new THREE.MeshBasicMaterial({ color: this.glowCol, transparent: true, depthWrite: false, opacity: 0 })));
    ring.position.set(x, y, 0.07); parent.add(pin, ring);
    return { pin, ring, size, on: false, z: 2, vz: 0, scale: new Spring(0, 200, 13), age: 9 };
  }
  #stepPin(pn, on, dt) {
    if (on && !pn.on) { pn.z = 1.9; pn.vz = -2; }
    pn.on = on; pn.scale.t = on ? 1 : 0;
    const sc = pn.scale.step(dt);
    if (on) {                                             // falls onto the glass and bounces
      pn.vz -= 26 * dt; pn.z += pn.vz * dt;
      if (pn.z < 0) { pn.z = 0; if (pn.vz < -1.2) { if (pn.age > 1) pn.age = 0; pn.vz *= -0.42; } else pn.vz = 0; }
    }
    pn.pin.visible = sc > 0.02; pn.pin.scale.setScalar(Math.max(sc, 0.001) * pn.size); pn.pin.position.z = 0.22 + pn.z;
    pn.age += dt; const ra = clamp01(pn.age / 0.7);
    pn.ring.visible = ra < 1 && on; pn.ring.scale.setScalar((0.2 + ra * 0.75) * pn.size); pn.ring.material.opacity = (1 - ra) * 0.9;
  }
  #movePin(pn, x, y) { pn.pin.position.x = x; pn.pin.position.y = y; pn.ring.position.set(x, y, 0.07); }

  // ---- screen A: a small poster editor with real controls ("where is the button?", watch-and-learn)
  #app() {
    const D = this.D, W = 6, H = 3.8, app = this.app = new THREE.Group(), parts = [];
    const put = (geo, x, y, z = 0) => { geo.translate(x, y, z); parts.push(geo); };
    put(slab(1.0, H - 0.92, 0.03, 0.16), -2.38, -0.36);                                      // pages
    put(slab(1.74, H - 0.92, 0.03, 0.16), 2.0, -0.36);                                       // inspector
    put(slab(1.62, 2.2, 0.07, 0.08), -0.38, -0.3);                                           // the poster, lifted off the glass
    for (const id of ['undo', 'redo', 'share', 'export', 'zoom']) { const c = ctrl(id); put(slab(c.w, c.h, 0.08), c.x, c.y); }
    app.add(new THREE.Mesh(mergeGeometries(parts), this.white));

    const draw = (c) => {
      const { k, X, Y, text, rr, dot } = this.pen2d(c), vi = document.documentElement.lang === 'vi', L = (o) => (vi ? o.vi : o.en);
      const INK = '#0B1221', SUB = '#33415F', LINE = '#B4C4DF', BLUE = '#1F85FF';
      c.clearRect(0, 0, this.uiW, this.uiH); c.textBaseline = 'middle'; c.lineCap = c.lineJoin = 'round';
      text('Poster', 0, 1.57, 0.17, '#1B2540', 800, 'center');
      // toolbar: undo / redo arrows, Share, Export
      for (const [id, dir] of [['undo', -1], ['redo', 1]]) {
        const b = ctrl(id);
        c.strokeStyle = LINE; c.lineWidth = 0.016 * k; rr(b.x, b.y, b.w, b.h, 0.18); c.stroke();
        c.strokeStyle = INK; c.lineWidth = 0.028 * k; c.beginPath();
        for (let i = 0; i <= 20; i++) { const a = -0.9 + (i / 20) * 3.5, px = X(b.x - dir * Math.cos(a) * 0.075), py = Y(b.y - 0.012 + Math.sin(a) * 0.075); if (i) c.lineTo(px, py); else c.moveTo(px, py); }
        c.stroke();                                                                          // arc from lower right, over the top, to the left; head on the left end
        const hx = b.x - dir * Math.cos(2.6) * 0.075, hy = b.y - 0.012 + Math.sin(2.6) * 0.075;
        c.beginPath(); c.moveTo(X(hx + dir * 0.012), Y(hy + 0.075)); c.lineTo(X(hx), Y(hy)); c.lineTo(X(hx - dir * 0.075), Y(hy + 0.012)); c.stroke();
      }
      for (const id of ['share', 'export']) {
        const b = ctrl(id);
        c.strokeStyle = LINE; c.lineWidth = 0.016 * k; rr(b.x, b.y, b.w, b.h, 0.18); c.stroke();
        text(L(b), b.x + (id === 'export' ? 0.1 : 0), b.y - 0.005, 0.16, INK, 800, 'center');
      }
      const ex = ctrl('export');                                                            // export glyph: arrow leaving a tray
      c.strokeStyle = INK; c.lineWidth = 0.026 * k; c.beginPath();
      c.moveTo(X(ex.x - 0.29), Y(ex.y - 0.09)); c.lineTo(X(ex.x - 0.29), Y(ex.y + 0.09)); c.moveTo(X(ex.x - 0.35), Y(ex.y + 0.035)); c.lineTo(X(ex.x - 0.29), Y(ex.y + 0.095)); c.lineTo(X(ex.x - 0.23), Y(ex.y + 0.035)); c.stroke();
      // pages
      text(vi ? 'TRANG' : 'PAGES', -2.74, 0.9, 0.11, INK, 700, 'left', MONO_FONT);
      ['#CFE3FF', '#FFE3C2', '#D4F1E3', '#E6DFFF'].forEach((col, i) => {
        const y = 0.5 - i * 0.58;
        c.fillStyle = col; rr(-2.3, y, 0.66, 0.44, 0.07); c.fill();
        if (!i) { c.strokeStyle = BLUE; c.lineWidth = 0.03 * k; rr(-2.3, y, 0.74, 0.52, 0.1); c.stroke(); }
        text(String(i + 1), -2.79, y, 0.11, INK, 700, 'left', MONO_FONT);
        c.fillStyle = 'rgba(11,18,33,.22)'; rr(-2.36, y - 0.1, 0.36, 0.045, 0.02); c.fill();
      });
      // the poster
      const sky = c.createLinearGradient(0, Y(0.7), 0, Y(-0.25)); sky.addColorStop(0, '#1F85FF'); sky.addColorStop(1, '#7DBBFF');
      c.fillStyle = sky; rr(-0.38, 0.22, 1.38, 0.92, 0.07); c.fill();
      c.fillStyle = '#FFD166'; dot(-0.02, 0.38, 0.17); c.fill();
      c.fillStyle = '#FFFFFF'; c.beginPath(); c.ellipse(X(-0.62), Y(-0.24), 0.52 * k, 0.3 * k, 0, Math.PI, 0); c.fill();
      c.fillStyle = '#E6D5B7'; c.beginPath(); c.ellipse(X(0), Y(-0.24), 0.36 * k, 0.2 * k, 0, Math.PI, 0); c.fill();
      text(vi ? 'Ngày hội' : 'Open Day', -1.06, -0.48, 0.2, INK, 800);
      c.fillStyle = '#C9D4E6'; for (let i = 0; i < 3; i++) { rr(-0.38 - (i === 2 ? 0.3 : 0), -0.72 - i * 0.14, i === 2 ? 0.78 : 1.38, 0.05, 0.025); c.fill(); }
      c.fillStyle = BLUE; rr(-0.82, -1.2, 0.5, 0.17, 0.085); c.fill();
      const z = ctrl('zoom');
      c.strokeStyle = LINE; c.lineWidth = 0.016 * k; rr(z.x, z.y, z.w, z.h, 0.16); c.stroke();
      text('−', z.x - 0.4, z.y, 0.18, SUB, 700, 'center'); text('100%', z.x, z.y - 0.005, 0.15, INK, 700, 'center', MONO_FONT); text('+', z.x + 0.4, z.y, 0.18, SUB, 700, 'center');
      // inspector
      text(vi ? 'VĂN BẢN' : 'TEXT', 1.27, 0.965, 0.11, INK, 700, 'left', MONO_FONT);
      const sz = ctrl('size'), dk = ctrl('dark'), co = ctrl('colour'), op = ctrl('opacity');
      text(L(sz), 1.27, 0.75, 0.155, INK, 800);
      c.strokeStyle = LINE; c.lineWidth = 0.018 * k; rr(sz.x, sz.y, sz.w, sz.h, 0.12); c.stroke();
      text('24 pt', sz.x - 0.6, sz.y - 0.005, 0.15, INK, 700, 'left', MONO_FONT);
      c.beginPath(); c.moveTo(X(sz.x + 0.05), Y(sz.y + 0.2)); c.lineTo(X(sz.x + 0.05), Y(sz.y - 0.2)); c.moveTo(X(sz.x + 0.39), Y(sz.y + 0.2)); c.lineTo(X(sz.x + 0.39), Y(sz.y - 0.2)); c.stroke();
      text('−', sz.x + 0.22, sz.y, 0.18, SUB, 700, 'center'); text('+', sz.x + 0.56, sz.y, 0.18, SUB, 700, 'center');
      text(L(dk), 1.27, dk.y - 0.005, 0.14, INK, 800);
      c.fillStyle = '#C3CEE2'; rr(dk.x, dk.y, 0.48, 0.3, 0.15); c.fill();
      c.fillStyle = '#FFFFFF'; dot(dk.x - 0.09, dk.y, 0.115); c.fill();
      text(L(co), 1.27, -0.455, 0.145, INK, 800);
      [BLUE, '#E6D5B7', '#1F2A44', '#F0453A'].forEach((col, i) => {
        c.fillStyle = col; dot(1.44 + i * 0.37, co.y, 0.13); c.fill();
        if (!i) { c.strokeStyle = BLUE; c.lineWidth = 0.02 * k; dot(1.44, co.y, 0.175); c.stroke(); }
      });
      text(L(op), 1.27, -1.11, 0.145, INK, 800); text('80%', 2.73, -1.14, 0.15, INK, 700, 'right', MONO_FONT);
      c.strokeStyle = '#C3CEE2'; c.lineWidth = 0.05 * k; c.beginPath(); c.moveTo(X(1.3), Y(op.y)); c.lineTo(X(2.7), Y(op.y)); c.stroke();
      c.strokeStyle = BLUE; c.beginPath(); c.moveTo(X(1.3), Y(op.y)); c.lineTo(X(2.42), Y(op.y)); c.stroke();
      c.fillStyle = '#FFFFFF'; c.strokeStyle = BLUE; c.lineWidth = 0.028 * k; dot(2.42, op.y, 0.085); c.fill(); c.stroke();
      return CTRL.map(L).join('') + 'Ngày hội VĂN BẢN TRANG';
    };
    const tex = canvasTexture(this.uiW, this.uiH, draw);
    this.appPaint = () => { const used = draw(tex.image.getContext('2d')); tex.needsUpdate = true; return used; };
    const ui = new THREE.Mesh(new THREE.PlaneGeometry(W, H), this.uiMat(tex));
    // Mip filtering thins small canvas glyphs against the bright HDR panel. Restore ink
    // coverage before blending, without a second UI pass or a higher-resolution texture.
    ui.material.onBeforeCompile = (sh) => {
      sh.fragmentShader = sh.fragmentShader.replace('#include <map_fragment>',
        '#include <map_fragment>\ndiffuseColor.a = smoothstep(0.025, 0.64, diffuseColor.a);');
    };
    ui.position.z = 0.112; ui.userData.noBloom = true; app.add(ui);

    // ink: the hand-drawn loop of the demo, the ghost trail BroBuddy watches, and its replay
    const inkMat = new THREE.MeshBasicMaterial({ color: preTone(ACCENT), side: THREE.DoubleSide });   // exact brand blue, no bloom: ink, not neon
    this.loop = new Stroke(D(150), inkMat);
    this.leader = new Stroke(28, inkMat);
    this.ghostLine = new Stroke(D(180), new THREE.MeshBasicMaterial({ color: preTone('#FFFFFF'), side: THREE.DoubleSide, transparent: true, opacity: 0.85, depthWrite: false }), 6);
    this.replayLine = new Stroke(D(180), inkMat);
    this.ghostLine.shape((u, out) => this.#macroAt(u, out, true), 0.022, 0.15);
    this.replayLine.shape((u, out) => this.#macroAt(u, out, true), 0.026, 0.165);
    app.add(this.loop.mesh, this.leader.mesh, this.ghostLine.mesh, this.replayLine.mesh);
    this.demoPin = this.#pin(1, app, 0, 0, 0.86);
    this.macroPins = MACRO.slice(1).map((c, i) => this.#pin(i + 1, app, c.x, c.y, 0.66));
    this.macroRings = MACRO.slice(1).map((c) => {
      const r = new THREE.Mesh(this.pinKit.ring, new THREE.MeshBasicMaterial({ color: preTone('#FFFFFF'), transparent: true, depthWrite: false, opacity: 0 }));
      r.position.set(c.x, c.y, 0.14); r.userData.age = 9; r.visible = false; app.add(r); return r;
    });
    // the ghost cursor: the classic arrow, white with a navy keyline
    const arrow = new THREE.Shape();
    [[0, 0], [0, -0.3], [0.07, -0.235], [0.122, -0.35], [0.168, -0.328], [0.118, -0.215], [0.215, -0.215]].forEach(([x, y], i) => arrow[i ? 'lineTo' : 'moveTo'](x, y));
    const face = new THREE.Mesh(new THREE.ShapeGeometry(arrow), new THREE.MeshBasicMaterial({ color: preTone('#FFFFFF'), transparent: true, opacity: 0.95, depthWrite: false }));
    const line = new THREE.Mesh(new THREE.ShapeGeometry(arrow), new THREE.MeshBasicMaterial({ color: preTone(NAVY), transparent: true, opacity: 0.9, depthWrite: false }));
    line.scale.setScalar(1.24); line.position.set(-0.02, 0.035, -0.004); face.renderOrder = 4; line.renderOrder = 3;
    this.cursor = new THREE.Group(); this.cursor.add(line, face); this.cursor.visible = false; app.add(this.cursor);
    this.win.add(app);
  }

  #markControl(c) {
    this.loop.shape(this.loopFn, 0.03); this.loopTall = this.tall;
    // On wide screens, sit above the toolbar on the side opposite the pen.
    if (c.y > 1 && !this.tall) this.#movePin(this.demoPin, c.x + penSide(c, false) * 0.26, 2.18);
    else if (c.y > 1) this.#movePin(this.demoPin, c.x + (c.id === 'export' ? 0.39 : 0), 0.94);
    else this.#movePin(this.demoPin, c.id === 'zoom' ? 0.66 : 0.83, c.y);
    // The inspector has no label-free space beside its pin. Run a hairline down the gutter.
    this.foundBelow = this.tall || c.y < 1;
    this.foundRight = !this.foundBelow && penSide(c, false) > 0;
    const pin = this.demoPin.pin.position;
    if (this.foundBelow && !this.tall) this.leader.shape((u, p) => p.set(pin.x, lerp(pin.y, -2.16, u), 0), 0.009);
  }
  /** A soft rectangle: bow out around the corners, close exactly, then flick past the join. */
  #loopAt(c, u, out) {
    const a = -0.58 - u * Math.PI * 2.12, x = Math.cos(a), y = Math.sin(a);
    const k = 1 + 0.024 * Math.sin(3 * a + c.x) + 0.012 * Math.cos(5 * a);
    const rx = c.w / 2 + (c.w < 0.5 ? 0.06 : 0.13), ry = c.h / 2 + (c.y > 1 ? 0.108 : 0.066);
    const bow = c.w > 1 ? 0.41 : 0.21;
    return out.set(c.x + penSide(c, this.tall) * rx * x * (1 + bow * y * y) * k,
      c.y + ry * y * (1 + bow * x * x) * k - (c.y < 0 ? 0.034 : 0.065) * smooth(0.95, 1, u), 0.16);
  }
  /** Point on the macro path for x in 0..1 (three legs, each a soft bow; the cursor rests on every stop unless `linear`). */
  #macroAt(x, out, linear = false) {
    const seg = Math.min(Math.floor(x * 3), 2), r = x * 3 - seg;
    ROUTE[seg].getPoint(linear ? r : smooth(0.1, 0.9, r), out);
    out.z = 0.16; return out;
  }
  /** Fraction of the macro path drawn when the cursor is at x. */
  #macroF(x) { const seg = Math.min(Math.floor(x * 3), 2); return (seg + smooth(0.1, 0.9, x * 3 - seg)) / 3; }

  /** The app-window control under a window-local point, if any. */
  controlAt(x, y) { return CTRL.find((c) => Math.abs(x - c.x) < c.w / 2 + 0.06 && Math.abs(y - c.y) < c.h / 2 + 0.06) || null; }
  /** Start the "where is it?" demo for a control: BroBuddy flies there and circles it. */
  playDemo(id, s, instant = false) {
    const c = ctrl(id), d = this.demo;
    if (!c) return null;
    d.c = c; d.auto = true; d.u = instant ? 1 : 0; d.s0 = s;
    this.#markControl(c);
    return c;
  }

  // ------------------------------------------------------------------------------------ the iPhone
  #phone() {
    const D = this.D, g = new THREE.Group();
    const body = new THREE.Mesh(slab(1.08, 2.2, 0.12, 0.215, 0.035, D(12)), new THREE.MeshPhysicalMaterial({ color: '#A9A49B', metalness: 1, roughness: 0.42 }));
    body.position.z = -0.06;
    // lit screen: bright gradient, the masked field, keyboard; "Sent securely" pops in once the dots have left
    const rr = (c, x, y, ww, hh, r) => { c.beginPath(); c.roundRect(x, y, ww, hh, r); };
    const tex = canvasTexture(512, 1096, (c, w, h) => {
      const bg = c.createLinearGradient(0, 0, 0, h); bg.addColorStop(0, '#2259D4'); bg.addColorStop(0.5, '#163E9E'); bg.addColorStop(1, '#0D1F52');
      c.fillStyle = bg; c.fillRect(0, 0, w, h);
      const halo = c.createRadialGradient(256, 230, 10, 256, 230, 380); halo.addColorStop(0, 'rgba(170,215,255,.32)'); halo.addColorStop(1, 'rgba(170,215,255,0)');
      c.fillStyle = halo; c.fillRect(0, 0, w, h);
      c.strokeStyle = '#fff'; c.lineWidth = 12; c.lineCap = 'round';                          // lock glyph
      c.beginPath(); c.arc(256, 186, 30, Math.PI, 0); c.stroke();
      c.fillStyle = '#fff'; rr(c, 212, 186, 88, 70, 16); c.fill();
      c.textAlign = 'center'; c.font = `800 58px ${HEAD_FONT}`; c.fillText('Secure Input', 256, 342);
      rr(c, 52, 384, 408, 104, 32); c.fill();                                                 // the field and its dots
      c.fillStyle = '#0B1221'; for (let i = 0; i < 6; i++) { c.beginPath(); c.arc(126 + i * 52, 436, 13, 0, 7); c.fill(); }
      c.fillStyle = 'rgba(255,255,255,.2)';
      for (let r = 0; r < 4; r++) { const n = [10, 9, 7, 1][r], kw = r === 3 ? 250 : 40, x0 = 256 - (n * (kw + 8) - 8) / 2;
        for (let k = 0; k < n; k++) { rr(c, x0 + k * (kw + 8), 690 + r * 66, kw, 54, 11); c.fill(); } }
      c.fillStyle = '#fff'; rr(c, 196, 968, 120, 60, 30); c.fill();
      c.strokeStyle = '#1F85FF'; c.lineWidth = 7; c.lineJoin = 'round'; c.beginPath(); c.moveTo(256, 1014); c.lineTo(256, 984); c.moveTo(242, 996); c.lineTo(256, 982); c.lineTo(270, 996); c.stroke();
    });
    const sentDraw = (c, w, h) => {
      c.clearRect(0, 0, w, h);
      const label = document.documentElement.lang === 'vi' ? 'Đã gửi an toàn' : 'Sent securely';
      c.font = `800 44px ${HEAD_FONT}`; c.textAlign = 'left'; c.textBaseline = 'middle';
      const tw = c.measureText(label).width, x0 = (w - tw - 62) / 2;
      c.fillStyle = '#fff'; rr(c, x0 - 26, 14, tw + 62 + 52, 100, 50); c.fill();
      c.fillStyle = '#1F85FF'; c.beginPath(); c.arc(x0 + 22, 64, 24, 0, 7); c.fill();
      c.strokeStyle = '#fff'; c.lineWidth = 7; c.lineCap = c.lineJoin = 'round'; c.beginPath(); c.moveTo(x0 + 11, 65); c.lineTo(x0 + 19, 73); c.lineTo(x0 + 34, 56); c.stroke();
      c.fillStyle = '#0B1221'; c.fillText(label, x0 + 62, 67);
    };
    const sentTex = canvasTexture(512, 128, sentDraw);
    /** Repaints canvas labels after a language switch. */
    this.relabel = () => {
      const paint = () => { this.uiPaint(); this.appPaint(); sentDraw(sentTex.image.getContext('2d'), 512, 128); sentTex.needsUpdate = true; this.signPaint(); };
      // Vietnamese glyphs live in their own font subset, which canvas text does not fetch by itself
      Promise.all([500, 600, 700, 800].map((w) => document.fonts.load(`${w} 40px ${HEAD_FONT}`, this.uiPaint() + this.appPaint() + 'Đã gửi an toàn'))).then(paint, paint);
    };
    const sg = new THREE.ShapeGeometry(roundedRect(0.98, 2.1, 0.17), D(10)), uv = sg.attributes.uv;
    for (let i = 0; i < uv.count; i++) uv.setXY(i, uv.getX(i) / 0.98 + 0.5, uv.getY(i) / 2.1 + 0.5);
    const screen = new THREE.Mesh(sg, new THREE.MeshBasicMaterial({ map: tex, color: new THREE.Color(1.7, 1.7, 1.7) })); screen.position.z = 0.062;
    const edge = glow(new THREE.Mesh(new THREE.ShapeGeometry(roundedRect(1.006, 2.126, 0.183), D(10)), this.glowMat)); edge.position.z = 0.0605;   // backlight bleeding round the panel
    const island = new THREE.Mesh(slab(0.3, 0.09, 0.012), new THREE.MeshBasicMaterial({ color: '#020306' })); island.position.set(0, 0.9, 0.062);
    this.sent = new THREE.Mesh(new THREE.PlaneGeometry(0.92, 0.23), new THREE.MeshBasicMaterial({ map: sentTex, transparent: true, depthWrite: false, color: new THREE.Color(1.7, 1.7, 1.7) }));
    this.sent.position.set(0, -0.06, 0.066); this.sent.userData.s = new Spring(0, 220, 14);
    const cover = new THREE.Mesh(new THREE.ShapeGeometry(roundedRect(1.0, 2.12, 0.18), D(10)), glass('#FFFFFF', 0.0, 0.55)); cover.position.z = 0.07; cover.userData.noBloom = true;   // front glass
    g.add(body, edge, screen, island, this.sent, cover);
    g.rotation.set(-0.05, -0.62, 0); g.scale.setScalar(1.28);
    this.phone = g; this.phoneIn = new Spring(0, 46, 9);
    this.group.add(g);

    this.orbCount = 14;
    this.orbs = glow(new THREE.InstancedMesh(new THREE.SphereGeometry(0.075, 14, 10), this.glowMat, this.orbCount));
    this.orbs.frustumCulled = false; this.group.add(this.orbs);
    this.stream = new THREE.QuadraticBezierCurve3(V(), V(2.9, 4.9, 0.7), V());
  }

  // ------------------------------------------------------------ firewall: vault, payloads, hex forcefield
  #shield() {
    const D = this.D, r = rng(42);
    const vault = new THREE.Group(); vault.position.copy(VAULT);
    vault.add(new THREE.Mesh(new RoundedBoxGeometry(1.05, 1.05, 1.05, 4, 0.13), new THREE.MeshPhysicalMaterial({ color: '#16264F', metalness: 0.4, roughness: 0.25, clearcoat: 1, emissive: preTone('#0E2A66'), emissiveIntensity: 0.6 })));
    const labelTex = canvasTexture(512, 256, (c) => {
      c.font = `700 118px ${MONO_FONT}`; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillStyle = '#fff'; c.fillText('~/.ssh', 256, 132);
    }, { srgb: false });
    const labelMat = new THREE.MeshBasicMaterial({ map: labelTex, color: preTone('#E4F0FF'), transparent: true, depthWrite: false });
    // one label, on the face that looks at the camera, inside the flat of the rounded face (side copies read clipped)
    const pl = new THREE.Mesh(new THREE.PlaneGeometry(0.8, 0.4), labelMat); pl.position.z = 0.532; vault.add(pl);
    this.vault = vault; this.vaultIn = new Spring(0, 60, 10);
    this.vaultLight = new THREE.PointLight(ACCENT, 0, 7, 1.6); this.vaultLight.position.copy(VAULT);
    this.group.add(vault, this.vaultLight);

    // spiky payload cubes
    const parts = [new THREE.BoxGeometry(0.44, 0.44, 0.44)];
    for (const [x, y, z] of [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]]) {
      const cone = new THREE.ConeGeometry(0.1, 0.2, 6); cone.translate(0, 0.31, 0);
      cone.applyQuaternion(_q.setFromUnitVectors(V(0, 1, 0), V(x, y, z))); parts.push(cone);
    }
    const red = new THREE.MeshStandardMaterial({ color: '#E8102E', emissive: preTone('#D80E28'), emissiveIntensity: 0.32, roughness: 0.4 });
    const redFlat = new THREE.MeshBasicMaterial({ color: preTone('#F0142F') });
    this.payloads = new THREE.InstancedMesh(mergeGeometries(parts), red, PAYLOADS);
    const streakGeo = new THREE.CylinderGeometry(0.01, 0.12, 1, 8, 1, true); streakGeo.translate(0, -0.5, 0);
    this.streaks = glow(new THREE.InstancedMesh(streakGeo, new THREE.MeshBasicMaterial({ color: preTone('#FF3049'), transparent: true, opacity: 0.3, depthWrite: false }), PAYLOADS));
    this.shards = glow(new THREE.InstancedMesh(new THREE.TetrahedronGeometry(1, 0), redFlat, PAYLOADS * SHARDS));
    const ray = new THREE.Ray(), sphere = new THREE.Sphere(DOME_C, DOME_R);
    this.shots = Array.from({ length: PAYLOADS }, (_, i) => {
      const az = 0.15 + ((i * 0.618) % 1) * 1.9, el = 0.2 + r() * 0.65;     // from behind and above, away from the camera
      const dir = V(Math.sin(az) * Math.cos(el), Math.sin(el), Math.cos(az) * Math.cos(el));
      const start = VAULT.clone().addScaledVector(dir, 10), hit = V();
      ray.set(start, dir.clone().negate()); ray.intersectSphere(sphere, hit);
      const out = hit.clone().sub(DOME_C).normalize();
      return { start, hit, dir: dir.clone().negate(), out, at: HIT0 + i * HIT_STEP, axis: V(r() - 0.5, r() - 0.5, r() - 0.5).normalize(),
        bits: Array.from({ length: SHARDS }, () => ({ v: out.clone().multiplyScalar(0.9).add(V(r() - 0.5, r() - 0.2, r() - 0.5).multiplyScalar(2.2)), ax: V(r() - 0.5, r() - 0.5, r() - 0.5).normalize(), sz: 0.09 + r() * 0.12 })) };
    });
    for (const m of [this.payloads, this.streaks, this.shards]) { m.frustumCulled = false; this.group.add(m); }

    // hexagonal forcefield dome
    this.domeU = { uTime: { value: 0 }, uHitPoint: { value: V(0, 1, 0) }, uHitIntensity: { value: 0 }, uOpacity: { value: 0 },
      uColor: { value: preTone('#4C9DFF') }, uHot: { value: new THREE.Color(1.6, 2.4, 3.6) } };
    this.dome = new THREE.Mesh(new THREE.SphereGeometry(1, D(64), D(24), 0, Math.PI * 2, 0, Math.PI / 2), new THREE.ShaderMaterial({
      transparent: true, depthWrite: false, side: THREE.DoubleSide, uniforms: this.domeU,
      vertexShader: /* glsl */ `varying vec3 vP; varying vec3 vN; varying vec3 vView;
        void main(){ vP = position; vN = normalMatrix * normal; vec4 mv = modelViewMatrix * vec4(position, 1.0); vView = -mv.xyz; gl_Position = projectionMatrix * mv; }`,
      fragmentShader: /* glsl */ `
        varying vec3 vP; varying vec3 vN; varying vec3 vView;
        uniform float uTime, uHitIntensity, uOpacity; uniform vec3 uHitPoint, uColor, uHot;
        vec4 hexCoords(vec2 uv){ const vec2 r = vec2(1.0, 1.7320508); vec2 h = r * 0.5;
          vec2 a = mod(uv, r) - h, b = mod(uv - h, r) - h; vec2 gv = dot(a, a) < dot(b, b) ? a : b; return vec4(gv, uv - gv); }
        float hexDist(vec2 p){ p = abs(p); return max(dot(p, normalize(vec2(1.0, 1.7320508))), p.x); }
        void main(){
          vec3 n = normalize(vP);
          vec4 hc = hexCoords(n.xz / (1.0 + n.y) * 8.0);              // stereographic = conformal: cells stay hexagonal
          float hd = hexDist(hc.xy), w = fwidth(hd) * 1.5;
          float edge = smoothstep(0.455 - w, 0.5, hd);
          float cell = fract(sin(dot(hc.zw, vec2(12.9898, 78.233))) * 43758.5453);
          float pulse = 0.5 + 0.5 * sin(uTime * 1.7 + cell * 6.2831);
          float d = distance(n, normalize(uHitPoint)), age = 1.0 - uHitIntensity;
          float ring = exp(-pow((d - age * 2.1) / 0.17, 2.0)) * uHitIntensity;
          float flash = exp(-d * d * 6.0) * uHitIntensity * uHitIntensity;
          float fres = pow(1.0 - abs(dot(normalize(vView), normalize(vN))), 2.2);
          float hot = clamp(ring + flash, 0.0, 1.0);
          float a = edge * (0.42 + 0.3 * pulse) + 0.03 + cell * 0.06 * pulse + fres * 0.3 + hot * (0.4 + edge * 0.5);
          a *= gl_FrontFacing ? 0.13 : 1.0;
          gl_FragColor = vec4(mix(uColor, uHot, hot), clamp(a * smoothstep(0.0, 0.1, n.y) * uOpacity, 0.0, 1.0));
        }`,
    }));
    this.dome.frustumCulled = false; this.dome.renderOrder = 6;
    this.hitFlash = glow(new THREE.Mesh(new THREE.SphereGeometry(1, 16, 12), new THREE.MeshBasicMaterial({ color: new THREE.Color(1.2, 2.2, 4), transparent: true, depthWrite: false })));
    this.hitFlash.visible = false; this.group.add(this.hitFlash);
    this.domeIn = new Spring(0, 70, 9); this.domeR = new Spring(DOME_R, 60, 12);
    this.group.add(this.dome);
  }

  hitDome(localDir) { this.domeU.uHitPoint.value.copy(localDir).normalize(); this.domeU.uHitIntensity.value = 1; }

  /** Where the stylus tip should be for draw progress p (window-local -> world). */
  #inkAt(p, out) {
    if (p <= T_LASSO1) this.lassoCurve.getPointAt(clamp01((p - T_LASSO0) / (T_LASSO1 - T_LASSO0)), out);
    else {
      const stops = [[T_LASSO1, null], ...PINS.map((q, i) => [T_PINS[i], q]), [0.92, REST], [2, REST]];
      this.lassoCurve.getPointAt(1, _a);
      let k = 1; while (k < stops.length - 1 && p > stops[k][0]) k++;
      const from = stops[k - 1][1], to = stops[k][1], f = smooth(stops[k - 1][0] + 0.02, stops[k][0], p);
      const fx = from ? from[0] : _a.x, fy = from ? from[1] : _a.y;
      out.set(lerp(fx, to[0], f), lerp(fy, to[1], f), 0.16 + Math.sin(f * Math.PI) * 0.45);
    }
    return this.win.localToWorld(out);
  }

  /** Points BroBuddy's eyes at a world position instead of the cursor (w = how firmly). */
  #lookAt(stage, p, w = 1) {
    _c.copy(p).project(stage.camera); _d.copy(stage.buddy.root.position); _d.y += 1.3 * stage.buddy.root.scale.x; _d.project(stage.camera);
    this.gaze.set(THREE.MathUtils.clamp((_c.x - _d.x) * 2.4, -1, 1), THREE.MathUtils.clamp((_c.y - _d.y) * 2.4, -1, 1), w);
  }

  /** "Where is the button?": listen, react, fly an arc to the control, ink the loop, step back. u = demo progress. */
  #directFind(stage, dt, t, u, sc) {
    const { buddy } = stage, d = this.demo, c = d.c, win = this.win, side = penSide(c, this.tall), yaw = 0.21 * side;
    buddy.penHand = side;
    win.localToWorld(this.home.set(this.tall ? -1.75 : HOME[0], HOME[1], HOME[2]));
    const fly = clamp01((u - T_FLY[0]) / (T_FLY[1] - T_FLY[0]));
    if (u < T_FLY[0]) {
      stage.direct(u > T_TYPE[0] ? 'listen' : 'wave', this.home.x, this.home.y, this.home.z, 0.3, sc, true);
      if (u > T_TYPE[1]) { win.localToWorld(_a.set(c.x, c.y, 0.2)); this.#lookAt(stage, _a); } else if (u > T_TYPE[0]) this.gaze.set(-0.85, 0.3, 1);   // reads the question, then spots the answer
      if (u > T_REACT) buddy.sqBias = -0.2;                                    // anticipation: crouch before take-off
    } else if (fly < 1) {
      // spring-carried arc: the pen hand travels a quadratic Bezier, the springs add lag and overshoot
      const f = fly * fly * (3 - 2 * fly);
      _d.subVectors(buddy.tipWorld, buddy.root.position);
      _a.copy(this.home).add(_d); win.localToWorld(this.#loopAt(c, 0, _b)); _b.z += 0.25;
      _c.addVectors(_a, _b).multiplyScalar(0.5); _c.y += 0.8; _c.z += 1.0;
      const k0 = (1 - f) * (1 - f), k1 = 2 * (1 - f) * f, k2 = f * f;
      stage.direct('fly', _a.x * k0 + _c.x * k1 + _b.x * k2, _a.y * k0 + _c.y * k1 + _b.y * k2, _a.z * k0 + _c.z * k1 + _b.z * k2, yaw * f, sc, true, true);
      buddy.pos.k = 52; buddy.pos.c = 9;
      const arc = Math.sin(f * Math.PI);
      buddy.sqBias = 0.26 * arc;                                               // stretch along the flight
      buddy.leanBias = (_b.x > _a.x ? -0.42 : 0.42) * arc;                     // and lean into it
      // slipstream: the stretch of the arc just flown, rebuilt every frame so a paused scroll still shows it
      this.wake.clear();
      for (let i = 0; i <= 24; i++) {
        const age = 1 - i / 24, g = f - 0.32 * age;
        if (g < 0.25) continue; // leave the thumbnail rail clear on take-off
        const h0 = (1 - g) * (1 - g), h1 = 2 * (1 - g) * g, h2 = g * g;
        _w.set(_a.x * h0 + _c.x * h1 + _b.x * h2 - _d.x, _a.y * h0 + _c.y * h1 + _b.y * h2 - _d.y + 0.8 * sc, _a.z * h0 + _c.z * h1 + _b.z * h2 - _d.z);
        _w.y += 0.11 * Math.sin(age * Math.PI) * arc;
        this.wake.push(_w, t - age * 0.6);
      }
      win.localToWorld(_a.set(c.x, c.y, 0.2)); this.#lookAt(stage, _a);
    } else if (u < T_DONE) {
      const g = clamp01((u - T_INK[0]) / (T_INK[1] - T_INK[0]));
      win.localToWorld(this.#loopAt(c, g, this.ink)); this.inkOn = g > 0 && g < 1;
      stage.direct('point', this.ink.x, this.ink.y, this.ink.z, yaw, sc, true, true);
      this.#lookAt(stage, this.ink, 0.8);
    } else {                                                                   // found it: step back so the circle is in the clear, and look at you
      const above = this.tall ? c.id !== 'zoom' : c.y > 1 && c.id !== 'export';
      if (above) {  // over the bar, clear of neighbouring controls
        win.localToWorld(_a.set(c.y > 1 ? c.x - side * (c.w / 2 + 0.22) : 1.62, this.tall ? 2.08 : 2.01, 0.4));
      } else {
        win.localToWorld(_a.set(c.x - side * (c.w / 2 + 0.18), c.y - c.h / 2 - 0.3, 0.4));
      }
      // Enlarge only the settled overhead pose; the pen still needs room to draw.
      const pointScale = above ? (this.tall ? this.pointScale : 0.7) : sc;
      stage.direct('point', _a.x, _a.y, _a.z, yaw * 0.7, pointScale, true, true);
      buddy.pos.k = 60; buddy.pos.c = 12;
    }
    if (fly >= 1 && d.flying) buddy.sq.v -= 3.2;                               // landing wobble
    d.flying = fly > 0 && fly < 1;
    if (u >= T_DONE) this.gaze.set(0, 0, 1);
    // Follow the pin's landing spot, not its bounce.
    const pin = this.demoPin.pin.position;
    this.app.localToWorld(this.foundAnchor.set(this.tall ? 0 : pin.x, this.foundBelow ? -2.15 : pin.y, 0.2));
  }

  /** Watch-and-learn: a ghost cursor does a 3-step task while BroBuddy watches, then BroBuddy replays it. p = act progress. */
  #directLearn(stage, p) {
    const { buddy } = stage, win = this.win, watch = p < 0.5, done = p >= 0.93;
    // Conduct the replay from the margin. The raised pen and gaze follow the moving
    // ink without dragging the whole body through the inspector or the completed pins.
    const progress = clamp01((p - (watch ? 0.06 : 0.54)) / 0.36);
    this.#macroAt(progress, this.ink);
    const lift = watch || done ? 0 : (this.ink.y - MACRO[1].y) * 0.27;
    const pose = done ? 'wave' : watch ? 'watch' : 'point';
    if (this.tall) stage.direct(pose, -0.7, win.position.y + 2, win.position.z + 1.2, 0.08, 0.82, true);
    else stage.direct(pose, win.position.x - 3.88, 0.14 + lift, win.position.z + 1.2, 0.12, 0.94, true);
    if (!done) { win.localToWorld(this.ink); this.#lookAt(stage, this.ink, 0.75); }
    else if (!this.macroDone) buddy.smile(1.6);
    this.macroDone = done;
    win.localToWorld(this.macroAnchor.set(this.tall ? 0 : 0.55, -2.16, 0.3));
  }

  /** s: story value. Returns nothing; reads/writes buddy targets through `stage`. */
  // ------------------------------------------- finale: the gift box, the download emblem inside it, the credits sign
  #finale() {
    const D = this.D, g = new THREE.Group(); g.visible = false; this.gift = g; this.finPrev = 0;
    const blue = this.mk(ACCENT_ALBEDO, { roughness: 0.2, clearcoat: 1, clearcoatRoughness: 0.06 }), ribbon = this.mk('#FFFFFF', { roughness: 0.35 });
    const body = new THREE.Mesh(new RoundedBoxGeometry(0.9, 0.72, 0.9, 3, 0.07), blue); body.position.y = 0.36;
    const bands = new THREE.Mesh(mergeGeometries([new THREE.BoxGeometry(0.925, 0.722, 0.17), new THREE.BoxGeometry(0.17, 0.722, 0.925)]), ribbon); bands.position.y = 0.36;
    // the lid is hinged on its back edge, so it swings open toward the back (and never hides the emblem)
    const lid = new THREE.Group(), inner = new THREE.Group(); lid.position.set(0, 0.72, -0.5); inner.position.z = 0.5; lid.add(inner); this.lid = lid;
    const lb = [new THREE.BoxGeometry(1.01, 0.144, 0.18), new THREE.BoxGeometry(0.18, 0.144, 1.01)].map((b) => b.translate(0, 0.07, 0));
    const loop = (s) => { const t = new THREE.TorusGeometry(0.15, 0.045, D(8), D(24)); t.scale(1, 0.72, 0.55); t.rotateZ(0.5 * s); t.translate(0.16 * s, 0.24, 0); return t; };
    const knot = new THREE.SphereGeometry(0.07, D(12), D(8)); knot.translate(0, 0.18, 0);
    const lidBox = new THREE.Mesh(new RoundedBoxGeometry(1.0, 0.14, 1.0, 3, 0.05), blue); lidBox.position.y = 0.07;
    // the inside of the lid is pale, so once it swings back it reads as an open lid, not a second box
    const lining = new THREE.Mesh(new THREE.PlaneGeometry(0.9, 0.9), new THREE.MeshBasicMaterial({ color: preTone('#8EC0FF') })); lining.rotation.x = Math.PI / 2; lining.position.y = -0.002;
    inner.add(lidBox, lining, new THREE.Mesh(mergeGeometries([...lb, loop(1), loop(-1), knot]), ribbon));
    // open: a deep blue mouth with a glowing rim, and a soft beam of light rising out of it
    const light = new THREE.Group(); this.giftLight = light; light.position.y = 0.727;
    const mouth = new THREE.Mesh(new THREE.PlaneGeometry(0.78, 0.78), new THREE.MeshBasicMaterial({ color: preTone('#0B3C9E') })); mouth.rotation.x = -Math.PI / 2;
    const rim = glow(new THREE.Mesh(new THREE.RingGeometry(0.36, 0.4, 4, 1), new THREE.MeshBasicMaterial({ color: preTone('#CFE8FF', 1, 1.6) }))); rim.rotation.set(-Math.PI / 2, 0, Math.PI / 4); rim.scale.set(1.36, 1.36, 1); rim.position.y = 0.002;
    const beamGeo = new THREE.CylinderGeometry(0.66, 0.36, 1.05, D(24), 1, true); beamGeo.translate(0, 0.525, 0);   // flares wider than the emblem, so it reads round it
    // soft volumetric look: alpha falls off toward the silhouette (view-facing walls only) and toward the top
    const beam = new THREE.Mesh(beamGeo, new THREE.ShaderMaterial({ transparent: true, depthWrite: false, side: THREE.DoubleSide, uniforms: { uCol: { value: preTone('#4FA3FF', 1, 1.15) } },
      vertexShader: 'varying vec2 vUv; varying vec3 vN; varying vec3 vV; void main(){ vUv = uv; vec4 mv = modelViewMatrix * vec4(position, 1.0); vN = normalize(normalMatrix * normal); vV = normalize(-mv.xyz); gl_Position = projectionMatrix * mv; }',
      fragmentShader: 'uniform vec3 uCol; varying vec2 vUv; varying vec3 vN; varying vec3 vV; void main(){ float y = clamp(vUv.y, 0.0, 1.0); float face = pow(abs(dot(normalize(vN), normalize(vV))), 1.1); gl_FragColor = vec4(uCol, 0.78 * face * (1.0 - 0.8 * y) * smoothstep(0.0, 0.08, 1.0 - y)); }' }));
    beam.userData.noBloom = true; beam.renderOrder = 7;   // after the (transparent) floor, which would otherwise paint over it
    light.add(mouth, rim, beam); this.beam = beam;
    g.add(body, bands, lid, light);
    // the emblem: a glossy white disc with a blue download arrow, ringed in light
    const em = new THREE.Group(); this.emblem = em;
    const disc = new THREE.Mesh(slab(0.86, 0.86, 0.12, 0.43, 0.03, D(24)), this.mk('#FFFFFF', { clearcoat: 1, clearcoatRoughness: 0.05 })); disc.position.z = -0.06;
    const a = new THREE.Shape(); [[0.07, 0.28], [0.07, 0.03], [0.19, 0.03], [0, -0.16], [-0.19, 0.03], [-0.07, 0.03], [-0.07, 0.28]].forEach(([x, y], i) => a[i ? 'lineTo' : 'moveTo'](x, y));
    const arrowGeo = new THREE.ExtrudeGeometry(a, { depth: 0.04, bevelEnabled: true, bevelThickness: 0.015, bevelSize: 0.015, bevelSegments: 2 }), tray = slab(0.44, 0.07, 0.055, 0.035); tray.translate(0, -0.26, 0);
    const arrow = new THREE.Mesh(mergeGeometries([arrowGeo, tray]), blue); arrow.position.z = 0.055;
    this.emRing = glow(new THREE.Mesh(new THREE.TorusGeometry(0.52, 0.027, 12, 96), this.glowMat));   // thick enough not to shimmer on phones
    em.add(disc, arrow, this.emRing); em.visible = false;
    // the credits sign: "made by Brian", held on a stick in the free mitten
    const sign = new THREE.Group(); this.sign = sign; sign.visible = false;
    const stick = new THREE.Mesh(new THREE.CylinderGeometry(0.024, 0.024, 0.96, 8), this.mk('#C89B6A', { roughness: 0.6, clearcoat: 0 })); stick.position.y = 0.08;   // pokes out below the fist
    const back = new THREE.Mesh(slab(0.96, 0.5, 0.04, 0.09, 0.012), this.mk('#1F85FF', { roughness: 0.3 })); back.position.set(0, 0.74, -0.05);
    const signTex = canvasTexture(512, 256, () => {});
    this.signPaint = () => {
      const c = signTex.image.getContext('2d'), vi = document.documentElement.lang === 'vi';
      c.clearRect(0, 0, 512, 256); c.fillStyle = '#fff'; c.beginPath(); c.roundRect(4, 4, 504, 248, 44); c.fill();
      c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillStyle = '#0B1221'; c.font = `800 ${vi ? 52 : 60}px ${HEAD_FONT}`; c.fillText(vi ? 'sản phẩm của' : 'made by', 256, 70);
      c.fillStyle = '#0B1221'; c.font = `800 100px ${HEAD_FONT}`; c.fillText('Brian', 232, 174);
      const w = c.measureText('Brian').width, hx = 232 + w / 2 + 44, hy = 166;          // a heart drawn as a path: no emoji font needed
      c.fillStyle = '#1F85FF'; c.beginPath(); c.moveTo(hx, hy + 26); c.bezierCurveTo(hx - 44, hy - 4, hx - 22, hy - 40, hx, hy - 16); c.bezierCurveTo(hx + 22, hy - 40, hx + 44, hy - 4, hx, hy + 26); c.fill();
      signTex.needsUpdate = true;
    };
    this.signPaint();
    const face = new THREE.Mesh(new THREE.PlaneGeometry(0.92, 0.46), new THREE.MeshBasicMaterial({ map: signTex, transparent: true, depthWrite: false, color: new THREE.Color(1.6, 1.6, 1.6) })); face.position.set(0, 0.74, 0.004);
    sign.add(stick, back, face);
    this.group.add(g, em, sign);
  }

  /** s 13.5 -> 16: BroBuddy fetches a gift box, sets it down, it pops open on the download emblem; then he waves goodbye with a sign. */
  #directFinale(stage, s, dt, t) {
    const { buddy, camera } = stage, tall = this.tall, g = this.gift, em = this.emblem, sc = tall ? 0.86 : 1;
    const home = tall ? FIN.homeT : FIN.home, rest = tall ? FIN.giftT : FIN.gift;
    const fly = clamp01((s - 13.5) / 0.75), toss = clamp01((s - 14.25) / 0.25), open = clamp01((s - 14.5) / 0.45);
    // off to fetch it (13.5-13.8), back in with the box hanging from a mitten, hover beside the landing spot, drop it, land (14.5)
    const hover = FIN.hover * sc;
    if (fly < 0.4) { const u = smooth(0, 0.4, fly); _a.set(lerp(0, FIN.off.x, u), lerp(0, FIN.off.y, u), lerp(0, FIN.off.z, u)); }
    else { const u = smooth(0.4, 1, fly); _a.lerpVectors(FIN.off, home, u); _a.y += hover * u; }
    _a.y -= hover * smooth(14.3, 14.5, s);
    const pose = s < 13.8 ? 'fly' : s < 14.3 ? 'carry' : s < 14.5 ? 'wave' : s < 15.5 ? 'cheer' : 'bye';
    stage.direct(pose, _a.x, _a.y, _a.z, s < 14.3 ? 0 : -0.18, sc, s < 14.45);
    const gone = tall ? smooth(15.5, 15.8, s) : 0;    // narrow screens: the box bows out in the credits (no room beside the sign)
    g.visible = fly >= 0.4 && gone < 0.98; g.scale.setScalar(sc * (1 - gone));
    if (s >= 14.25) {                                   // let go: a short toss onto its landing spot, a quarter turn and a little bounce
      _b.set(home.x + 0.45 * sc, hover + (0.15 - 1.02) * sc, home.z + 0.05);
      const f = toss * toss;                            // falls: gravity
      g.position.lerpVectors(_b, rest, smooth(0, 1, toss)); g.position.y = lerp(_b.y, rest.y, f) + Math.sin(Math.PI * toss) * 0.35 + Math.abs(Math.sin(clamp01((s - 14.5) / 0.12) * Math.PI)) * 0.06 * (s < 14.62 ? 1 : 0);
      g.rotation.set(0, (1 - smooth(0, 1, toss)) * -1.2 - 0.25, 0);
    }
    const shut = smooth(15.5, 15.9, s);                // credits: the emblem sinks back in and the lid closes on a tidy gift
    // the lid pops up with a spin and hovers over the box, tipped toward the camera (bow showing); the beam fills the gap
    const lu = open * (1 - shut), e = backOut(lu), lid = this.lid, lidUp = (tall ? 2.0 : 2.35) * e;
    lid.position.set(0, 0.72 + lidUp + Math.sin(t * 1.5) * 0.04 * e, -0.5); lid.rotation.set(0.3 * e, (1 - e) * 3.2 + Math.sin(t * 0.7) * 0.25 * e, Math.sin(t * 1.3) * 0.06 * e);
    this.giftLight.visible = open > 0.02 && shut < 0.95;
    this.beam.scale.y = Math.max(lidUp / 1.05, 0.01);
    em.visible = g.visible && open > 0.2 && shut < 0.98;
    if (em.visible) {
      const r = backOut(clamp01((open - 0.2) / 0.8)) * (1 - shut);
      em.position.set(rest.x, rest.y + (0.45 + (tall ? 1.45 : 1.65) * r) * sc + Math.sin(t * 1.6) * 0.05 * r, rest.z + 0.15);
      em.rotation.set(0, Math.sin(t * 0.9) * 0.3 + Math.atan2(camera.position.x - rest.x, camera.position.z - rest.z) * 0.8, 0);
      em.scale.setScalar(Math.max(0.3 + 0.7 * r, 0.001) * sc);
      this.emRing.scale.setScalar(1 + 0.04 * Math.sin(t * 3));
      if (s < 15.5) { em.getWorldPosition(_c); this.#lookAt(stage, _c); }
    }
    if (s >= 14.62 && this.finPrev < 14.62 && s < 15.4) { em.getWorldPosition(_c); buddy.burst(_c); buddy.smile(1.8); this.chime = true; }   // the pop (forward only)
    this.finPrev = s;
  }
  /** Props that ride on BroBuddy, placed after his rig has moved this frame (no one-frame lag behind the mittens). */
  afterBuddy(stage, s, t) {
    if (s < 13.5) return;
    const { buddy, camera } = stage, g = this.gift;
    if (s < 14.25) {                                    // hanging by its bow from the right mitten
      const k = buddy.root.scale.x;
      g.position.copy(buddy.handWorld); g.position.y -= 1.02 * k; g.rotation.set(0, Math.sin(t * 2.6) * 0.12, 0);
    }
    // credits: the sign comes up in the free mitten
    const sv = smooth(15.45, 15.85, s);
    this.sign.visible = sv > 0.01;
    if (this.sign.visible) {
      const k = buddy.root.scale.x;
      // the pole runs through the fist: the grip point sits at the mitten's front pad, so step back to its middle (thumb stays in front)
      this.sign.position.copy(buddy.handLWorld); this.sign.position.z -= 0.09 * k;
      this.sign.scale.setScalar(Math.max(sv, 0.001) * k);
      this.sign.rotation.set(0, Math.atan2(camera.position.x - this.sign.position.x, camera.position.z - this.sign.position.z) * 0.85, 0.58 + Math.sin(t * 1.4) * 0.04);   // tilted outward, clear of the ear cup
    }
  }

  update(dt, t, s, stage) {
    const { camera, buddy, pointer } = stage;
    this.t = t; this.gaze.z = 0;
    if (this.loopTall !== this.tall) this.#markControl(this.demo.c);   // re-ink for the other hand without restarting playback
    const pDraw = clamp01(s - 3), pPhone = clamp01(s - 7), pShield = clamp01(s - 9);
    const find = s > 0.5 && s < 2.5, learn = s > 10.5 && s < 12.55;

    // sky palette
    let i = 0; while (i < SKY_KEYS.length - 2 && s > SKY_KEYS[i + 1].s) i++;
    const A = SKY_KEYS[i], B = SKY_KEYS[i + 1], f = smooth(A.s, B.s, s), u = this.skyU;
    u.uTop.value.lerpColors(A.top, B.top, f); u.uHor.value.lerpColors(A.hor, B.hor, f); u.uGround.value.lerpColors(A.ground, B.ground, f); this.groundU.uShade.value.lerpColors(A.shade, B.shade, f);
    this.night = lerp(A.night, B.night, f); this.dark = lerp(A.dark, B.dark, f); u.uNight.value = this.night; u.uTime.value = t;

    this.#updateType(dt, t, s, pointer);

    // ---- the demo clock: scroll-scrubbed, or free-running after the visitor picks a question
    const d = this.demo;
    if (d.auto) { if (!find || Math.abs(s - d.s0) > 0.3) d.auto = false; else d.u = Math.min(d.u + dt / 5.4, 1); }
    this.demoU = find ? (d.auto ? d.u : clamp01(s - 1)) : -1;
    this.macroP = learn ? clamp01(s - 11) : -1;

    // ---- window: one frame; the screen flips between the poster app and the Wi-Fi sheet while it is edge-on
    this.winIn.t = (s > 0.42 && s < CUT) || (s > 6.45 && s < 8.5) || (s > 10.45 && s < 12.55) ? 1 : 0;
    if (s >= CUT && s < 6.3) this.winIn.snap(0); else if (s > 4.15 && s < CUT) this.winIn.snap(1);     // the dive never sees it slide away
    const wi = this.winIn.step(dt), win = this.win;
    win.visible = wi > 0.01;
    this.flip.t = s < 2.5 || s > 9.5 ? 0 : 1;
    if (!win.visible) this.flip.snap();
    const fl = clamp01(this.flip.step(dt));
    this.app.visible = fl < 0.5; this.wifi.visible = !this.app.visible;
    if (win.visible) {
      win.position.y = 2.45 + (this.tall ? 0 : 0.38 * smooth(6.3, 7, s) * (1 - smooth(8.6, 9, s))) - (1 - wi) * 6.5;
      win.rotation.set(-0.07 + (1 - wi) * 0.7, (fl < 0.5 ? fl : fl - 1) * Math.PI, 0); win.scale.setScalar(0.72 + 0.28 * wi);
      win.updateMatrixWorld(true);
    }
    if (win.visible && this.wifi.visible) {
      this.markIn.t = s < 4.65 ? 1 : 0; const mk = clamp01(this.markIn.step(dt));
      const lu = clamp01((pDraw - T_LASSO0) / (T_LASSO1 - T_LASSO0)) * (s >= 3 ? 1 : 0);
      this.lasso.visible = mk > 0.02 && lu > 0;
      this.lasso.geometry.setDrawRange(0, Math.floor(lu * this.lassoSeg) * this.lassoRad * 6);
      this.lasso.scale.setScalar(0.6 + 0.4 * mk);
      this.pins.forEach((pn, k) => this.#stepPin(pn, s >= 3 && pDraw >= T_PINS[k] && mk > 0.5, dt));

      // ---- lock + field dots (Secure Input)
      this.lockIn.t = s > 7.05 && s < 8.5 ? 1 : 0; const li = this.lockIn.step(dt);
      const shut = s > 7 && pPhone > 0.4;
      this.lockShut.t = shut ? 1 : 0; const ls = this.lockShut.step(dt);
      if (shut && !this.lockWas) this.lockAge = 0;
      this.lockWas = shut; this.lockAge += dt;
      this.lock.visible = li > 0.02; this.lock.scale.setScalar(Math.max(li, 0.001));
      this.lock.rotation.y = Math.sin(t * 0.9) * 0.12 + (1 - li) * 2;
      this.shackle.position.y = 0.3 + (1 - ls) * 0.2; this.shackle.rotation.y = (1 - clamp01(ls)) * -0.95;
      const la = clamp01(this.lockAge / 0.8);
      this.lockRing.visible = la < 1 && shut; this.lockRing.scale.setScalar(0.4 + la * 1.3); this.lockRing.material.opacity = (1 - la) * 0.9;
      const typed = s > 7 && s < 8.5 ? Math.floor(clamp01((pPhone - 0.42) / 0.3) * 6.001) : 0;
      this.fieldDots.forEach((dot, k) => { dot.userData.s.t = k < typed ? 1 : 0; const v = dot.userData.s.step(dt); dot.visible = v > 0.02; dot.scale.setScalar(Math.max(v, 0.001)); });
    }
    if (win.visible && this.app.visible) {
      // ---- demo ink + pin
      const du = this.demoU;
      this.loop.reveal(find ? clamp01((du - T_INK[0]) / (T_INK[1] - T_INK[0])) : 0);
      this.#stepPin(this.demoPin, find && du >= T_PIN, dt);
      this.leader.reveal(find && this.foundBelow && !this.tall ? (du - T_PIN) / (T_DONE - T_PIN) : 0);
      // ---- macro: ghost cursor, its dashed trail, click ripples, the replay line and its numbered steps
      const p = this.macroP, qw = clamp01((p - 0.06) / 0.36), qr = clamp01((p - 0.54) / 0.36);
      this.ghostLine.reveal(learn ? this.#macroF(qw) : 0); this.replayLine.reveal(learn ? this.#macroF(qr) : 0);
      this.cursor.visible = learn && p > 0.02 && p < 0.52;
      if (this.cursor.visible) { this.#macroAt(qw, this.cursor.position); this.cursor.position.z = 0.2; this.cursor.scale.setScalar(0.88 - 0.15 * Math.sin(qw * 3 * Math.PI) ** 12); }
      this.macroRings.forEach((r, k) => {
        const hit = learn && this.#macroF(qw) >= (k + 1) / 3 - 0.004;
        if (hit && !r.userData.hit) r.userData.age = 0;
        r.userData.hit = hit; r.userData.age += dt;
        const ra = clamp01(r.userData.age / 0.6);
        r.visible = ra < 1 && hit; r.scale.setScalar(0.1 + ra * 0.16); r.material.opacity = (1 - ra) * 0.95;
      });
      this.macroPins.forEach((pn, k) => this.#stepPin(pn, learn && this.#macroF(qr) >= (k + 1) / 3 - 0.004, dt));
    }

    // ---- iPhone + orb stream
    this.phoneIn.t = s > 6.45 && s < 8.5 ? 1 : 0;
    const pi = this.phoneIn.step(dt), phone = this.phone;
    phone.visible = pi > 0.01;
    let orbsOn = false;
    if (phone.visible) {
      phone.position.set(this.tall ? 3.95 : 4.3, 2.0 - (1 - pi) * 6 + Math.sin(t * 1.1) * 0.05, 0.5);
      phone.rotation.z = Math.sin(t * 0.8) * 0.025 + (1 - pi) * 0.5;
      phone.updateMatrixWorld(true);
      this.sent.userData.s.t = s > 7 && pPhone > 0.74 ? 1 : 0;
      const sv = this.sent.userData.s.step(dt); this.sent.visible = sv > 0.02; this.sent.scale.setScalar(Math.max(sv, 0.001));
      if (win.visible && s > 7 && pPhone > 0.26) {
        orbsOn = true;
        phone.localToWorld(this.stream.v0.set(0, 1.05, 0.1)); win.localToWorld(this.stream.v2.copy(this.fieldLocal));
        const flow = clamp01((pPhone - 0.26) / 0.1) * (1 - smooth(0.94, 1, pPhone));
        for (let k = 0; k < this.orbCount; k++) {
          const uu = (pPhone * 3.2 + t * 0.12 + k / this.orbCount) % 1;
          this.stream.getPoint(uu, _a);
          _a.x += Math.sin(t * 3 + k * 1.7) * 0.04; _a.y += Math.cos(t * 2.6 + k) * 0.04;
          _s.setScalar((0.5 + Math.sin(uu * Math.PI) * 0.7) * flow);
          this.orbs.setMatrixAt(k, _m.compose(_a, _q.identity(), _s));
        }
        this.orbs.instanceMatrix.needsUpdate = true;
        this.stream.getPoint(0.5, this.streamAnchor); this.streamAnchor.y += 0.35;
      }
    }
    this.orbs.visible = orbsOn; this.streamOn = orbsOn && pPhone > 0.4;

    // ---- vault, payloads, shards
    this.vaultIn.t = s > 8.7 && s < 10.55 ? 1 : 0;
    const vi = this.vaultIn.step(dt), act = vi > 0.01;
    this.vault.visible = act; this.payloads.visible = this.streaks.visible = this.shards.visible = act && s >= 9;
    this.vaultLight.intensity = clamp01(vi) * 9;
    let blocked = 0;
    if (act) {
      this.vault.position.set(VAULT.x, VAULT.y + Math.sin(t * 1.2) * 0.08 - (1 - vi) * 3, VAULT.z);
      this.vault.rotation.set(Math.sin(t * 0.5) * 0.08, -0.72 + Math.sin(t * 0.4) * 0.22, 0); this.vault.scale.setScalar(Math.max(vi, 0.001));
      this.shots.forEach((sh, k) => {
        const uu = (pShield - (sh.at - FLIGHT)) / FLIGHT, flying = this.payloads.visible && uu > 0 && uu < 1;
        if (flying) {
          _a.lerpVectors(sh.start, sh.hit, uu);
          this.payloads.setMatrixAt(k, _m.compose(_a, _q.setFromAxisAngle(sh.axis, t * 5 + k), _s.setScalar(1.25)));
          _q.setFromUnitVectors(_b.set(0, 1, 0), sh.dir); _s.set(1, 1.2 + uu * 2.2, 1);
          this.streaks.setMatrixAt(k, _m.compose(_a, _q, _s));
        } else { _s.setScalar(0); _m.compose(sh.hit, _q.identity(), _s); this.payloads.setMatrixAt(k, _m); this.streaks.setMatrixAt(k, _m); }
        const tau = (pShield - sh.at) / 0.13, burst = this.payloads.visible && tau > 0 && tau < 1;
        if (pShield >= sh.at) blocked++;
        sh.bits.forEach((bit, j) => {
          if (burst) {
            _a.copy(sh.hit).addScaledVector(bit.v, tau * 0.75); _a.y -= tau * tau * 0.5;
            _m.compose(_a, _q.setFromAxisAngle(bit.ax, tau * 9 + j), _s.setScalar(bit.sz * (1 - tau * tau)));
          } else _m.compose(sh.hit, _q.identity(), _s.setScalar(0));
          this.shards.setMatrixAt(k * SHARDS + j, _m);
        });
      });
      this.payloads.instanceMatrix.needsUpdate = this.streaks.instanceMatrix.needsUpdate = this.shards.instanceMatrix.needsUpdate = true;
      if (blocked > this.blocked && s >= 9 && s < 10.2) {
        const sh = this.shots[blocked - 1];
        this.hitDome(sh.out); buddy.sq.v -= 1.6; this.flash = 1; this.chime = true;
      }
    }
    this.blocked = s >= 9 && s < 10.6 ? blocked : 0;

    // ---- forcefield dome: the firewall act, or around BroBuddy in the sandbox shield pose
    const story = s > 8.85 && s < 10.45, solo = !story && buddy.pose === 'shield' && s > 12.5;
    this.domeIn.t = story || solo ? 1 : 0; this.domeR.t = solo ? 1.75 : DOME_R;
    const di = this.domeIn.step(dt), dr = this.domeR.step(dt);
    this.dome.visible = di > 0.01;
    if (this.dome.visible) {
      if (solo) this.dome.position.set(buddy.root.position.x, 0, buddy.root.position.z); else if (story) this.dome.position.copy(DOME_C);
      this.dome.scale.setScalar(dr * (0.6 + 0.4 * di));
      const du = this.domeU; du.uTime.value = t; du.uOpacity.value = clamp01(di) * lerp(2.2, 1, this.night);   // needs more ink on a bright sky
      du.uHitIntensity.value = Math.max(du.uHitIntensity.value - dt * 1.15, 0);
      const hi = du.uHitIntensity.value, sc = this.dome.scale.x;
      this.hitFlash.visible = hi > 0.02;
      this.hitFlash.position.copy(du.uHitPoint.value).multiplyScalar(sc).add(this.dome.position);
      this.hitFlash.scale.setScalar(0.1 + (1 - hi) * 0.5); this.hitFlash.material.opacity = hi * hi;
    } else this.hitFlash.visible = false;

    // ---- BroBuddy direction (strict lanes: never behind the act's copy)
    this.inkOn = false;
    if (!find) buddy.penHand = 1;
    if (s < 0.5) stage.direct('wave', 0, 0, 0, 0, 1, false);
    else if (s < 2.5) this.#directFind(stage, dt, t, this.demoU, this.tall ? 0.99 : 0.84);
    else if (s < CUT) {
      if (s >= 3 && pDraw > 0.9 && !this.tall) {           // marks are down: pen away, hover beside them and wave
        this.win.localToWorld(this.ink.set(1.95, 0.3, 0.9));
        stage.direct('wave', this.ink.x, this.ink.y, this.ink.z, 0.25, 0.9, true);
      } else {
        this.#inkAt(s < 3 ? 0 : pDraw, this.ink); this.inkOn = true;
        stage.direct('draw', this.ink.x, this.ink.y, this.ink.z, 0.8, this.tall ? 0.62 : 0.9, true, true);
      }
      if (s >= 3 && pDraw > T_LASSO0 && pDraw < 0.9 && buddy.stylus.visible) this.trail.push(buddy.tipWorld, t);
      this.trail.life = 0.7;
    } else if (s < 6.5) {
      // Reserve the card's width on short laptops: clamping only the HTML would pull it off the thumb.
      const room = (innerWidth / 2 - 338) / innerHeight;
      const x = this.tall ? 0 : Math.min(1.6, room * 4.2 - 0.1);
      stage.direct(s > 4.92 ? 'hold' : 'wave', x, 0, 0.4, this.tall ? 0 : -0.12, 1, false);
    }
    else if (s < 8.55) stage.direct(pPhone > 0.24 ? 'shy' : 'glasses', 2.66, 0, 2.1, 0.3, 0.8, false);
    else if (s < 10.5) stage.direct(s > 8.8 ? 'shield' : 'wave', this.tall ? -0.55 : -1.45, 0, this.tall ? 0.6 : 1.1, -0.6, 0.88, false);   // left of the vault, never under it
    else if (s < 12.5) this.#directLearn(stage, clamp01(s - 11));
    else if (s < 13.5) stage.sandbox(this);
    else this.#directFinale(stage, s, dt, t);
    if (s < 13.5) { this.gift.visible = this.emblem.visible = this.sign.visible = false; this.finPrev = s; }
    this.trail.update(camera, t); this.wake.life = 0.65; this.wake.update(camera, t);
  }
}
