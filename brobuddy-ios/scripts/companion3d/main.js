// BroBuddy desktop companion: the real rigged GLB in a transparent WKWebView.
// Offline only: every file comes from the app's brobuddy3d:// scheme handler.
import {
  WebGLRenderer, Scene, OrthographicCamera, AnimationMixer, PMREMGenerator, DirectionalLight,
  HemisphereLight, Vector3, Quaternion, Mesh, PlaneGeometry, MeshBasicMaterial, CanvasTexture,
  SRGBColorSpace, NeutralToneMapping, SkinnedMesh, BackSide, Euler, Vector2,
} from 'three';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { DRACOLoader } from 'three/examples/jsm/loaders/DRACOLoader.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import { approach, aimVector, ease, gaze, stance, tap } from './pose.js';

const post = (m) => window.webkit?.messageHandlers?.buddy?.postMessage(m);
const canvas = document.querySelector('canvas');
const renderer = new WebGLRenderer({ canvas, alpha: true, antialias: true, powerPreference: 'low-power' });
renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
renderer.setClearColor(0x000000, 0);
renderer.outputColorSpace = SRGBColorSpace;
// Khronos PBR Neutral keeps the baked beige/white atlas close to its authored colour;
// ACES would grey the white half and shift the beige.
renderer.toneMapping = NeutralToneMapping;
renderer.toneMappingExposure = 0.92;

const scene = new Scene();
const pmrem = new PMREMGenerator(renderer);
scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
scene.environmentIntensity = 0.48;
pmrem.dispose();
const key = new DirectionalLight(0xfff3e6, 1.35); // broad warm key, upper front-left
key.position.set(-4, 6, 7);
const rim = new DirectionalLight(0xdfe9ff, 1.7); // cool side-back rim: edges and headphones read on dark wallpapers
rim.position.set(5, 3.5, -3.5);
scene.add(key, rim, new HemisphereLight(0xffffff, 0xd9d0c5, 0.55));

// Square ortho framings from BroBuddy.md: wide (±2.45) for prop layouts, tighter for standing
// clips so he reads at desktop size. The camera eases between them on clip changes.
const WIDE = { r: 2.45, look: 1.92 }, TIGHT = { r: 2.05, look: 1.62 };
// The cheer jumps and its spark pops above his head: a little wider so neither is cut off.
const CHEER = { r: 2.3, look: 1.92 };
const camera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 50);
let frameFrom = TIGHT, frameTo = TIGHT, frameT = 1;
function frameCamera(dt) {
  frameT = reduced ? 1 : Math.min(1, frameT + dt / 0.35);
  const e = frameT * frameT * (3 - 2 * frameT);
  const r = frameFrom.r + (frameTo.r - frameFrom.r) * e, look = frameFrom.look + (frameTo.look - frameFrom.look) * e;
  camera.left = -r; camera.right = r; camera.top = r; camera.bottom = -r;
  camera.updateProjectionMatrix();
  camera.position.set(0, look + 0.73, 8);
  camera.lookAt(0, look, 0);
}

// Soft contact shadow under the feet. The camera looks down only ~5°, so a ground plane would
// collapse to a 2 pt sliver: use a camera-facing ellipse just behind the legs instead, centred on
// the floor line so the feet sit in it. Peak alpha 0.65 stays under the hit-mask threshold (0.67).
const shadowCanvas = Object.assign(document.createElement('canvas'), { width: 128, height: 32 });
const g = shadowCanvas.getContext('2d');
g.setTransform(1, 0, 0, 0.25, 0, 0);
// Wide soft falloff plus a tight contact core right under the soles (combined alpha <= 0.6).
for (const [r, a0, a1] of [[64, 0.3, 0.16], [28, 0.5, 0.34]]) {
  const grad = g.createRadialGradient(64, 64, 0, 64, 64, r);
  grad.addColorStop(0, `rgba(28,28,34,${a0})`);
  grad.addColorStop(0.55, `rgba(28,28,34,${a1})`);
  grad.addColorStop(1, 'rgba(28,28,34,0)');
  g.fillStyle = grad;
  g.fillRect(0, 0, 128, 128);
}
const shadow = new Mesh(new PlaneGeometry(1.7, 0.42),
  new MeshBasicMaterial({ map: new CanvasTexture(shadowCanvas), transparent: true, depthWrite: false }));
shadow.position.set(0, -0.04, -0.3);
shadow.renderOrder = -1;
scene.add(shadow);

const PROPS = [
  ['OakDesk', [4, 5, 11]], ['Footstool', [4, 5, 6, 11]], ['Notebook', [4]], ['CodeStudio', [5]],
  ['Frames', [5]], ['Latte', [6, 11]], ['Aroma', [6]], ['Cloud', [7]], ['Duvet', [7]],
  ['Eureka', [8]], ['Kleenex', [10]], ['Dew', [10]],
];
const STANDING = new Set([1, 2, 3, 8, 9]); // only these may crossfade (props would cut through)
const CHARACTER = new Set(['BroBuddy', 'Dome', 'Expression', 'Marshmallow', 'Mittens', 'Headphones']);

// 1 px soft ink edge (inverted hull) on the vinyl body so the white half reads on white windows.
// Shares geometry, skeleton and morph influences with the original: no extra skinning on the CPU.
function addOutline(mesh) {
  const mat = new MeshBasicMaterial({ color: 0x2b2f38, side: BackSide, transparent: true, opacity: 0.32, depthWrite: true });
  mat.onBeforeCompile = (shader) => {
    shader.vertexShader = shader.vertexShader.replace('#include <begin_vertex>',
      '#include <begin_vertex>\n  transformed += normalize(objectNormal) * 0.018;');
  };
  const hull = new SkinnedMesh(mesh.geometry, mat);
  hull.bind(mesh.skeleton, mesh.bindMatrix);
  hull.morphTargetInfluences = mesh.morphTargetInfluences;
  hull.morphTargetDictionary = mesh.morphTargetDictionary;
  hull.frustumCulled = false;
  hull.userData.outline = true;
  hull.name = mesh.name + ' outline';
  mesh.parent.add(hull);
}

let buddy, mixer, clips, action, current = '';
let paused = true, reduced = false, fps = 24, timer = 0, last = 0, frames = 0, lastMask = '';
let pointDir = 0, pointSide = 1, pointW = 0, arms = {}, head, spine, headFwd;
let moving = false, squash = 0, squashV = 0;

function setProps(n) {
  for (const [name, on] of PROPS) {
    const node = buddy.getObjectByName(name);
    if (node) node.visible = on.includes(n);
  }
}

// Point pose, applied on top of the clip each frame: the arm on the target's side straightens
// and its chord shoulder->hand aims at the target, the other arm relaxes down, the body turns a
// quarter toward it and the head looks along. three's PropertyMixer only writes a value when the
// clip's value changed, so constant tracks would keep our edits: `advance` undoes them first.
const a = new Vector3(), b = new Vector3(), c = new Vector3(), d = new Vector3(), q = new Quaternion(), pq = new Quaternion();
const ID = new Quaternion(), reach = new Vector3(1, 1.14, 1), mittenAim = new Vector3(0.86, 1.45, 0.86), headQ = new Quaternion(), headE = new Euler();
const yAxis = new Vector3(0, 1, 0), edits = [], eyeShift = { value: new Vector2() };
const keep = (v) => { edits.push([v, v.clone()]); return v; };
function advance(dt) {
  for (let i = edits.length - 1; i >= 0; i--) edits[i][0].copy(edits[i][1]);
  edits.length = 0;
  mixer.update(dt);
}
function aim(arm, dir, w) {
  keep(arm.root.quaternion);
  for (let i = 0; i < 2; i++) {
    arm.root.updateWorldMatrix(true, true);
    arm.root.getWorldPosition(a);
    arm.tip.getWorldPosition(b);
    q.setFromUnitVectors(b.sub(a).normalize(), dir);
    arm.root.parent.getWorldQuaternion(pq);
    const local = pq.clone().invert().multiply(q).multiply(pq).multiply(arm.root.quaternion);
    arm.root.quaternion.slerp(local, w);
  }
}
function pose(side, dir, w, poke) {
  buddy.rotation.set(0, 0, 0);
  buddy.position.set(0, 0, 0);
  eyeShift.value.set(0, 0);
  const arm = arms[side], other = arms[-side];
  if (!arm || w <= 0) return;
  // Body turns toward the target and the spine leans/bends into it (feet stay planted); the
  // head makes up the rest of a 32-35 deg turn and looks along the arm.
  const look = gaze(side, dir.y), st = stance(side, dir.y);
  buddy.rotation.y = st.turn * w;
  if (spine) keep(spine.quaternion).multiply(q.setFromEuler(headE.set(st.bend * w, 0, st.lean * w)));
  if (head) {
    keep(head.quaternion).multiply(headQ.setFromEuler(headE.set(look.pitch * w, (look.yaw - st.turn) * w, look.roll * w)));
    // The idle clip turns his head a few degrees on its own: settle the world yaw on the gaze
    // so both sides look the same and the head holds still while he waits.
    head.updateWorldMatrix(true, false);
    c.copy(headFwd).applyQuaternion(head.getWorldQuaternion(headQ));
    head.quaternion.multiply(headQ.setFromAxisAngle(yAxis, (look.yaw - Math.atan2(c.x, c.z)) * w));
  }
  eyeShift.value.set(look.eyes[0] * w, look.eyes[1] * w);
  // Straight arm at its rest length: the clip's curl and stretch read as a wave and would swing
  // the hand ±5 pt around the ring.
  for (const bone of arm.chain) {
    keep(bone.quaternion).slerp(ID, w);
    keep(bone.position).lerp(bone.userData.rest, w);
  }
  // Rubber-hose reach: a little longer while pointing, and the mitten stretches along the aim
  // into a blunt pointer (no finger bones: the owner's mitten stays a mitten), turned so its
  // flat faces sideways.
  keep(arm.root.scale).lerp(b.copy(reach).multiplyScalar(1 + 0.15 * Math.max(0, dir.y)), w);
  keep(arm.tip.scale).lerp(b.copy(mittenAim).multiply(c.set(1 - 0.12 * Math.max(0, dir.y), 1 + 0.15 * Math.max(0, dir.y), 1 - 0.12 * Math.max(0, dir.y))), w);
  // Spread along the chain: all of it on the wrist pinches the skin into a candy wrapper.
  q.setFromAxisAngle(yAxis, (st.twist * w) / arm.chain.length);
  for (const bone of arm.chain) bone.quaternion.multiply(q);
  // Shoulder shrug (world out/up/toward the camera) and the tap tap poke along the aim, both
  // moved in the arm root's parent space.
  arm.root.parent.updateWorldMatrix(true, false);
  arm.root.parent.getWorldQuaternion(pq).invert();
  arm.root.parent.getWorldScale(a);
  d.set(...st.shrug).addScaledVector(dir, 0.09 * poke).applyQuaternion(pq).divide(a).multiplyScalar(w);
  keep(arm.root.position).add(d);
  // Pin the shoulder where the landing was measured: the idle sway would swing the hand ±4 pt
  // around the ring; the body sways behind a steady hand instead. (Poke excluded: it moves
  // the hand, not the body.)
  const ref = shoulders[side];
  if (ref) {
    arm.root.updateWorldMatrix(true, false);
    arm.root.getWorldPosition(a);
    b.copy(dir).multiplyScalar(0.09 * poke * w);
    buddy.position.set((ref.x - a.x) * w + b.x, (ref.y - a.y) * w + b.y, 0);
  }
  aim(arm, dir, w);
  if (other) aim(other, d.set(-side * 0.28, -1, 0.12).normalize(), 0.55 * w);
}

let tapT = 0;
const shoulders = {}; // world shoulder per side, averaged over the idle loop by measureTip
const aimDir = new Vector3(1, 0, 0.22).normalize(), aimWant = aimDir.clone();
function step(dt) {
  frameCamera(dt);
  advance(dt);
  pointW = reduced ? (pointDir ? 1 : 0) : approach(pointW, pointDir ? 1 : 0, dt / 0.28);
  if (pointDir) aimDir.lerp(aimWant, reduced ? 1 : Math.min(1, dt * 9)).normalize();
  // Pokes only once fully pointing, never under Reduce Motion.
  tapT = pointW === 1 && !reduced ? tapT + dt : 0;
  pose(pointSide, aimDir, ease(pointW), tapT > 0.4 ? tap(tapT - 0.4) : 0);
  // Flight squash-and-stretch on a soft spring (Reduce Motion: none).
  const goal = moving && !reduced ? 1 : 0;
  for (let t = dt; t > 0; t -= 1 / 120) {
    const h = Math.min(t, 1 / 120);
    squashV += ((goal - squash) * 260 - squashV * 19) * h;
    squash += squashV * h;
  }
  if (reduced) { squash = goal; squashV = 0; }
  buddy.scale.set(1 + 0.08 * squash, 1 - 0.08 * squash, 1 + 0.08 * squash);
  renderer.render(scene, camera);
}

function project(obj) {
  obj.getWorldPosition(a).project(camera);
  return [(a.x + 1) / 2, (1 - a.y) / 2];
}

// Coarse alpha grid (32x32) for click-through hit testing on the Swift side.
const N = 32;
let pixels;
function mask() {
  const gl = renderer.getContext();
  const w = gl.drawingBufferWidth, h = gl.drawingBufferHeight;
  if (!pixels || pixels.length !== w * h * 4) pixels = new Uint8Array(w * h * 4);
  gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
  return { w, h, alpha: (x, y) => pixels[((h - 1 - y) * w + x) * 4 + 3] };
}
function sendMask() {
  const m = mask();
  let grid = '';
  for (let gy = 0; gy < N; gy++) for (let gx = 0; gx < N; gx++) {
    let hit = 0;
    for (let y = Math.floor(gy * m.h / N); !hit && y < Math.floor((gy + 1) * m.h / N); y += 2)
      for (let x = Math.floor(gx * m.w / N); x < Math.floor((gx + 1) * m.w / N); x += 2)
        if (m.alpha(x, y) > 172) { hit = 1; break; } // character only: shadow and outline stay click-through
    grid += hit;
  }
  if (grid !== lastMask) post({ type: 'mask', n: N, grid });
  lastMask = grid;
}

// Window-normalised (0..1, y down) tip of the pointing hand: the hand joint, pushed sideways to
// the last opaque pixel of the rendered silhouette, so the anchor is the visible nub tip.
function measureTip(side) {
  const saved = { dir: pointDir, side: pointSide, w: pointW, aim: aimDir.clone(), want: aimWant.clone(), t: tapT };
  aimWant.set(...aimVector(side)).normalize();
  aimDir.copy(aimWant);
  pointDir = side; pointSide = side; pointW = 1;
  // Average over the idle loop: the body sways, the landing should split the difference.
  const samples = [], at = new Vector3();
  shoulders[side] = undefined;
  for (let k = 0; k < 8; k++) {
    action.time = action.getClip().duration * k / 8;
    advance(0);
    pose(side, aimDir, 1, 0);
    at.add(arms[side].root.getWorldPosition(b));
    renderer.render(scene, camera);
    const tip = project(arms[side].tip);
    const m = mask();
    // Horizontal extreme of the mitten: the landing puts this point level with the marker's side.
    let best = tip;
    for (let s = 0; s < 0.25; s += 0.002) {
      const p = [tip[0] + side * s, tip[1]];
      const x = Math.round(p[0] * m.w), y = Math.round(p[1] * m.h);
      if (x < 0 || y < 0 || x >= m.w || y >= m.h || m.alpha(x, y) < 64) break;
      best = p;
    }
    samples.push(best);
  }
  action.time = 0;
  shoulders[side] = at.divideScalar(samples.length);
  pointDir = saved.dir; pointSide = saved.side; pointW = saved.w; tapT = saved.t;
  aimDir.copy(saved.aim); aimWant.copy(saved.want);
  pose(pointSide, aimDir, ease(pointW), 0);
  const mean = (i) => samples.reduce((t, p) => t + p[i], 0) / samples.length;
  return [mean(0), mean(1)];
}

function frame(now) {
  const dt = last ? Math.min(0.1, (now - last) / 1000) : 0;
  last = now;
  step(dt);
  // readPixels is a synchronous GPU round trip; every 3 s is plenty for hover hit-testing.
  if (++frames % (fps * 3) === 0) sendMask();
  schedule();
}
function schedule() {
  clearTimeout(timer);
  if (paused || reduced || !mixer) return;
  // Plain timer, no requestAnimationFrame: a pending rAF keeps WebKit's 60 Hz display link
  // running between our frames. Drawing the canvas schedules exactly one compositing update.
  timer = setTimeout(() => frame(performance.now()), Math.max(0, 1000 / fps - (performance.now() - last)));
}
function still() { // Reduce Motion / paused-and-changed: one calm frame
  if (!mixer) return;
  if (action) action.time = 0;
  step(0);
  sendMask();
}

const api = {
  play(name) {
    if (!clips || name === current || !clips.has(name)) return;
    const n = Number(name.slice(0, 2)), prev = Number(current.slice(0, 2));
    const next = mixer.clipAction(clips.get(name));
    setProps(n);
    const want = n === 8 ? CHEER : STANDING.has(n) ? TIGHT : WIDE;
    if (want !== frameTo) { frameFrom = { r: camera.right, look: camera.position.y - 0.73 }; frameTo = want; frameT = 0; }
    if (action && !reduced && STANDING.has(n) && STANDING.has(prev)) {
      next.reset().play();
      action.crossFadeTo(next, 0.25, false);
    } else {
      mixer.stopAllAction();
      next.reset().play();
    }
    action = next;
    current = name;
    if (reduced || paused) still();
  },
  // side: arm toward -1 (viewer left) / +1 (right), 0 to lower it. dx, dy: optional screen
  // direction (y down) from his shoulder to the target; default straight out on that side.
  point(side, dx, dy) {
    pointDir = side === -1 || side === 1 ? side : 0;
    if (pointDir) { pointSide = pointDir; aimWant.set(...aimVector(pointDir, dx, dy)).normalize(); }
    if (reduced || paused) still();
  },
  setMoving(value) { moving = !!value; },
  setOutline(value) { scene.traverse((o) => { if (o.userData.outline) o.visible = !!value; }); },
  setPaused(value) {
    paused = !!value;
    last = 0;
    if (!paused) schedule();
  },
  setFPS(value) { fps = Math.max(1, Math.min(30, value | 0)); schedule(); },
  setReduced(value) {
    reduced = !!value;
    if (reduced) still(); else { last = 0; schedule(); }
  },
  dispose() {
    paused = true;
    clearTimeout(timer);
    mixer?.stopAllAction();
    scene.traverse((o) => {
      o.geometry?.dispose();
      for (const m of [].concat(o.material || [])) { for (const v of Object.values(m)) v?.isTexture && v.dispose(); m.dispose(); }
    });
    scene.environment?.dispose();
    renderer.dispose();
    renderer.forceContextLoss();
  },
};
// Release check: pixels drawn by anything that is not the character, per frame of a clip, with
// the visibility map applied ("mapped") and with every prop forced visible ("parked": relies only
// on the clip's near-zero scale parking), plus an 08 -> 01 crossfade.
api.audit = () => {
  const props = buddy.children.filter((o) => !CHARACTER.has(o.name) && !o.userData.outline);
  const roots = props.map((o) => o.name);
  const count = () => {
    shadow.visible = false; // the shadow is ours, not a prop: compare character vs character+props
    renderer.render(scene, camera);
    const a = mask(); const full = new Uint8Array(pixels);
    const vis = props.map((o) => o.visible);
    props.forEach((o) => { o.visible = false; });
    renderer.render(scene, camera);
    mask();
    props.forEach((o, i) => { o.visible = vis[i]; });
    shadow.visible = true;
    let n = 0;
    // Any visible change, including props drawn in front of the character.
    for (let i = 0; i < full.length; i += 4) {
      if (Math.abs(full[i + 3] - pixels[i + 3]) > 8 ||
          Math.abs(full[i] - pixels[i]) + Math.abs(full[i + 1] - pixels[i + 1]) + Math.abs(full[i + 2] - pixels[i + 2]) > 24) n++;
    }
    return n;
  };
  const run = (name, force) => {
    current = ''; api.play(name);
    if (force) props.forEach((o) => { o.visible = true; });
    const frames = Math.round(action.getClip().duration * 24);
    let worst = 0, at = -1;
    for (let f = 0; f <= frames; f++) {
      action.time = f / 24; advance(0);
      const n = count();
      if (n > worst) { worst = n; at = f; }
    }
    return { frames: frames + 1, worst, at };
  };
  const result = { roots, idle: run('01_idle_normal', false), idleParked: run('01_idle_normal', true) };
  for (const name of clips.keys()) result[name] = run(name, false).worst;
  current = ''; api.play('08_celebrating');
  advance(1);
  api.play('01_idle_normal');
  let fade = 0;
  for (let k = 0; k < 12; k++) { advance(1 / 24); fade = Math.max(fade, count()); }
  result.crossfade08to01 = fade;
  current = ''; api.play('01_idle_normal'); still(); schedule();
  return JSON.stringify(result);
};
// Headless renders (render_frames.mjs): advance exactly `dt` seconds and return the frame.
api.frame = (dt) => { step(dt); return canvas.toDataURL('image/png'); };
// ...and where the pointing arm's shoulder and hand joint are (window-normalised, y down).
api.probe = () => {
  const f = head && headFwd.clone().applyQuaternion(head.getWorldQuaternion(new Quaternion()));
  const deg = (r) => Math.round(r * 1800 / Math.PI) / 10;
  return { shoulder: project(arms[pointSide].root), hand: project(arms[pointSide].tip), head: head && project(head),
    gaze: f && { yaw: deg(Math.atan2(f.x, f.z)), pitch: deg(Math.asin(f.y)) } };
};
window.BroBuddy = api;

addEventListener('resize', () => {
  renderer.setSize(innerWidth, innerHeight, false);
  if (mixer && (reduced || paused)) still();
});
renderer.setSize(innerWidth, innerHeight, false);

const draco = new DRACOLoader().setDecoderPath('./').setDecoderConfig({ type: 'wasm' });
new GLTFLoader().setDRACOLoader(draco).loadAsync('./BroBuddy.glb').then((asset) => {
  draco.dispose();
  buddy = asset.scene;
  buddy.traverse((node) => { if (node.isSkinnedMesh) node.frustumCulled = false; });
  // Eyes (ink + catchlight of the Expression mesh) slide toward the target in screen space: the
  // dots are flat decals on the face, so a small shift reads as a glance. The catchlight
  // material is shared with the notebook prop: give the face its own copy.
  buddy.getObjectByName('Expression')?.traverse((o) => {
    if (!o.isMesh || !/^(Ink|Porcelain)/.test(o.material.name)) return;
    o.material = o.material.clone();
    o.material.userData.eyes = true;
    // Own shader program: the patched onBeforeCompile source is the same for every material.
    o.material.customProgramCacheKey = () => 'brobuddy-eyes';
  });
  // View-space Fresnel rim, strongest on dark surfaces (headphones), so the silhouette survives
  // dark wallpapers without brightening the white vinyl. Shader-only: no extra draw calls.
  const rimmed = new Set();
  buddy.traverse((o) => {
    for (const m of [].concat(o.material || [])) {
      if (!m.isMeshStandardMaterial || rimmed.has(m)) continue;
      rimmed.add(m);
      m.onBeforeCompile = (shader) => {
        if (m.userData.eyes) {
          shader.uniforms.bbEye = eyeShift;
          shader.vertexShader = 'uniform vec2 bbEye;\n' + shader.vertexShader.replace('#include <project_vertex>',
            '#include <project_vertex>\n  gl_Position.xy += bbEye * gl_Position.w;');
        }
        shader.fragmentShader = shader.fragmentShader.replace('#include <opaque_fragment>',
          'float bbRim = pow(1.0 - saturate(dot(normal, normalize(vViewPosition))), 3.0);\n' +
          'outgoingLight += vec3(0.62, 0.70, 0.86) * bbRim * 0.9 * (1.0 - dot(diffuseColor.rgb, vec3(0.3333)));\n' +
          '#include <opaque_fragment>');
      };
    }
  });
  for (const name of ['Dome', 'Marshmallow', 'Mittens']) {
    const node = buddy.getObjectByName(name);
    const meshes = [];
    node?.traverse((o) => { if (o.isSkinnedMesh) meshes.push(o); });
    meshes.forEach(addOutline);
  }
  scene.add(buddy);
  buddy.updateMatrixWorld(true);
  // Viewer-left (-1) / viewer-right (+1) arm, decided from where each shoulder actually is.
  for (const s of ['L', 'R']) {
    const root = buddy.getObjectByName('arm_' + s), tip = buddy.getObjectByName('arm_' + s + '_06');
    const chain = [1, 2, 3, 4, 5, 6].map((i) => buddy.getObjectByName(`arm_${s}_0${i}`)).filter(Boolean);
    for (const bone of chain) bone.userData.rest = bone.position.clone();
    if (root && tip) arms[Math.sign(root.getWorldPosition(new Vector3()).x) || 1] = { root, tip, chain };
  }
  head = buddy.getObjectByName('head');
  spine = buddy.getObjectByName('spine');
  // The head's local forward (toward the camera at rest): probe() reports where he looks.
  if (head) headFwd = new Vector3(0, 0, 1).applyQuaternion(head.getWorldQuaternion(new Quaternion()).invert());
  mixer = new AnimationMixer(buddy);
  clips = new Map(asset.animations.map((c) => [c.name, c]));
  api.play('01_idle_normal');
  frameCamera(1);
  const anchors = { left: measureTip(-1), right: measureTip(1) };
  step(0);
  post({ type: 'ready', clips: [...clips.keys()], anchors });
  sendMask();
  if (reduced) still(); else schedule();
}).catch((error) => post({ type: 'error', message: String(error).slice(0, 200) }));
