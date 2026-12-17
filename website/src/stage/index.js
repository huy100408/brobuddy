// The stage: renderer, selective bloom, the scroll story and the one gsap.ticker loop that
// drives Lenis, the springs and both composers.
import * as THREE from 'three';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import { ShaderPass } from 'three/addons/postprocessing/ShaderPass.js';
import gsap from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import Lenis from 'lenis';
import { Buddy, GLOW } from './buddy.js';
import { World, CUT, DEMO_T } from './world.js';
import { Spring, BLOOM_LAYER, clamp01, lerp, smooth } from './util.js';

const V = (x, y, z) => new THREE.Vector3(x, y, z);
// Camera flight: [story value, position, look-at, field of view]. Each act has its own camera language: a push-in on the
// demo, a high three-quarter on the drawing, a dive THROUGH the window (the cut at 4.5 hides behind the white of the pane),
// a low portrait lens on the approval card, a flat long lens on the macro "blueprint".
const FLIGHT = {
  // wide: the scene keeps to the right 60% of the frame; the headline owns the left
  wide: [[0, [0, 1.2, 7.3], [0, 1.5, 0], 35], [1, [2.9, 3.0, 12.0], [-1.6, 2.3, -1.2], 35], [2, [2.6, 2.95, 11.0], [-1.1, 2.5, -1.4], 35],
    [3, [5.78, 3.84, 9.49], [-1.98, 2.25, -0.14], 35], [4, [3.73, 3.28, 10.6], [-1.91, 2.15, -0.54], 35], [4.3, [0.4, 2.85, 3.6], [-0.45, 2.55, -1.6], 46], [CUT, [-0.4, 2.6, -0.5], [-0.45, 2.55, -1.6], 60],
    [CUT, [1.1, 1.4, 4.4], [1.6, 1.36, 0.4], 30], [5, [-1.2, 1.3, 8.3], [1.0, 1.3, 0.3], 30], [6, [-0.6, 1.5, 8.5], [1.05, 1.32, 0.3], 30],
    [7, [3.34, 1.94, 10.31], [0.15, 1.22, -0.25], 35], [8, [2.23, 2.26, 10.88], [0.03, 1.27, -0.34], 35], [9, [-6.5, 1.52, 6.45], [-0.89, 1.3, -1.25], 35], [10, [-4.5, 1.95, 7.93], [-1.09, 1.4, -0.87], 35],
    [11, [-2.5, 2.2, 13.4], [-2.5, 1.95, -1.6], 31], [12, [-2.25, 2.3, 12.7], [-2.25, 2.0, -1.6], 31], [13, [-1.9, 1.95, 8.2], [-1.9, 1.0, 0], 35],
    // finale: a high wide shot for the delivery, settling low and close on the open box; the credits push in on BroBuddy
    [14, [-1.0, 2.6, 10.4], [-1.0, 1.45, 0], 35], [15, [-1.3, 2.55, 8.6], [-1.3, 1.25, 0.2], 35], [16, [-1.3, 1.65, 8.5], [-1.3, 1.2, 0.2], 34]],
  // tall (phones): headline on top, scene in the lower half, so the camera rides higher
  tall: [[0, [0, 0.95, 8.2], [0, 0.8, 0], 44], [1, [1.2, 4.9, 16.4], [0, 4.4, -1.4], 44], [2, [1.0, 4.8, 16.8], [0, 4.4, -1.4], 44],
    [3, [1.2, 4.9, 16.4], [0, 4.1, -1.4], 44], [4, [1.0, 4.8, 16.8], [0, 4.1, -1.4], 44], [4.3, [0.4, 3.1, 5], [0.25, 2.55, -1.6], 50], [CUT, [0.3, 2.6, -0.5], [0.25, 2.55, -1.6], 62],
    [CUT, [0, 1.4, 4], [0, 1.4, 0.4], 36], [5, [-0.3, 2.9, 9.8], [0, 2.95, 0.3], 44], [6, [0.3, 3.0, 10], [0, 3.0, 0.3], 44],
    [7, [4.9, 4.4, 14.4], [1.85, 3.3, -0.5], 44], [8, [4.3, 4.8, 15], [1.75, 3.4, -0.6], 44], [9, [-3.2, 4.0, 12.6], [0.4, 3.7, -0.3], 44], [10, [-2.2, 4.3, 13.4], [0.4, 3.8, -0.3], 44],
    [11, [1.2, 4.9, 16.6], [0, 4.2, -1.4], 44], [12, [1.0, 4.8, 17], [0, 4.2, -1.4], 44], [13, [0, 3.9, 11.2], [0, 3.5, 0], 44],
    [14, [0.1, 3.9, 12.8], [0.1, 3.3, 0], 44], [15, [0.1, 4.15, 11.4], [0.1, 3.65, 0.3], 44], [16, [-0.45, 3.1, 10.6], [-0.45, 2.6, 0.3], 44]],
};
const STILLS = [0, 1.96, 3.93, 5.6, 7.93, 9.93, 11.97, 13, 15, 16];           // one settled frame per act (reduced motion, rail jumps)
const PINNED = [['act-find', 1.7], ['act-draw', 1.3], ['act-ask', 1], ['act-iphone', 1.2], ['act-shield', 1.2], ['act-learn', 1.5]];
const actOf = (s) => (s < 0.5 ? 0 : s < 2.5 ? 1 : s < 4.3 ? 2 : s < 4.9 ? -1 : s < 6.5 ? 3 : s < 8.5 ? 4 : s < 10.5 ? 5 : s < 12.5 ? 6 : s < 13.5 ? 7 : s < 15.5 ? 8 : 9);   // 8: download finale, 9: credits   // -1: mid-dive, no copy

export async function start({ canvas, reduced = false }) {
  const lite = matchMedia('(max-width: 760px), (pointer: coarse)').matches || (navigator.deviceMemory || 8) <= 4;
  const renderer = new THREE.WebGLRenderer({ canvas, antialias: false, alpha: false, stencil: false, powerPreference: 'high-performance' });
  renderer.debug.onShaderError = (gl, program, vs, fs) => console.error('shader error', gl.getShaderInfoLog(vs), gl.getShaderInfoLog(fs));
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1;
  // Quality tier: pixel ratio capped at 2 (1.5 on phones) and by a pixel budget, so a 4K or Retina canvas costs about the
  // same as a 1440p one. The frame-time monitor below walks the cap down to 1.25 when frames run longer than 20 ms.
  let dpr = 1, cap = lite ? 1.5 : 2, msaaLow = false, dprFixed = null, samples = -1;
  const pixelRatioFor = (w, h) => dprFixed ?? Math.max(0.75, Math.min(window.devicePixelRatio || 1, cap, Math.sqrt((lite ? 2.2e6 : 4.2e6) / (w * h))));

  // canvas text needs the web fonts; never wait longer than 2.5 s for them
  await Promise.race([
    Promise.all([document.fonts.load('800 100px "Bricolage Grotesque"', 'BROUDYz123'), document.fonts.load('700 100px "JetBrains Mono"', '~/.ssh123')]),
    new Promise((r) => setTimeout(r, 2500)),
  ]).catch(() => {});

  const scene = new THREE.Scene();
  const pmrem = new THREE.PMREMGenerator(renderer);
  const envRT = pmrem.fromScene(new RoomEnvironment(), 0.04);
  scene.environment = envRT.texture;
  const hemi = new THREE.HemisphereLight('#E4EFFF', '#C2CEE0', 0.5);
  const key = new THREE.DirectionalLight('#FFF3E0', 2.4); key.position.set(3.5, 6, 5);
  const rim = new THREE.DirectionalLight(GLOW, 1.6); rim.position.set(-4, 3, -5);
  const keyDay = new THREE.Color('#FFF3E0'), keyNight = new THREE.Color('#C6D4FF');
  scene.add(hemi, key, rim);

  const camera = new THREE.PerspectiveCamera(35, 1, 0.1, 80);
  const buddy = new Buddy({ detail: lite ? 0.62 : 1 });
  const world = new World({ lite, detail: lite ? 0.62 : 1 });
  scene.add(world.group, buddy.root, buddy.fx);
  buddy.scale.x = 0.05;

  // ---- selective bloom: emitters render alone (everything else black) at reduced size, get
  // blurred, and are mixed back over the full-resolution MSAA frame before tone mapping.
  const bloomLayers = new THREE.Layers(); bloomLayers.set(BLOOM_LAYER);
  const dark = new THREE.MeshBasicMaterial({ color: 0x000000 });
  const darkList = [], hideList = [];
  scene.traverse((o) => {
    if (!(o.isMesh || o.isSprite || o.isLine)) return;
    if (bloomLayers.test(o.layers)) return;
    if (o.userData.solid) darkList.push(o);
    else if (o.userData.noBloom || o.isSprite || o.material.transparent || o.material.transmission > 0) hideList.push(o); else darkList.push(o);
  });
  const size = new THREE.Vector2(2, 2);
  const bloomComposer = new EffectComposer(renderer);
  bloomComposer.renderToScreen = false;
  bloomComposer.addPass(new RenderPass(scene, camera));
  const bloomPass = new UnrealBloomPass(size, 1, 0.62, 0);
  bloomComposer.addPass(bloomPass);
  const composer = new EffectComposer(renderer, new THREE.WebGLRenderTarget(2, 2, { type: THREE.HalfFloatType, samples: 4 }));
  composer.addPass(new RenderPass(scene, camera));
  // One final pass: mix the glow in, then ACES tone mapping and sRGB (the two includes). Doing it
  // in a single pass means the MSAA buffer is resolved exactly once per frame.
  const mixPass = new ShaderPass(new THREE.ShaderMaterial({
    uniforms: { baseTexture: { value: null }, bloomTexture: { value: bloomPass.renderTargetsHorizontal[0].texture }, uGain: { value: 1 }, uTint: { value: 0.5 },
      uCover: { value: 0 }, uIris: { value: -1 }, uAspect: { value: 1.6 } },
    vertexShader: 'varying vec2 vUv; void main(){ vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }',
    fragmentShader: /* glsl */ `
      uniform sampler2D baseTexture; uniform sampler2D bloomTexture; uniform float uGain; uniform float uTint; uniform float uCover; uniform float uIris; uniform float uAspect; varying vec2 vUv;
      void main(){
        vec3 base = texture2D(baseTexture, vUv).rgb, glow = texture2D(bloomTexture, vUv).rgb * uGain;
        // on a bright sky pure addition washes out, so the halo also tints what is behind it
        float a = clamp(dot(glow, vec3(0.3333)) * uTint, 0.0, 0.5);
        gl_FragColor = vec4(base * (1.0 - a) + glow, 1.0);
        #include <tonemapping_fragment>
        #include <colorspace_fragment>
        // the dive: the window's white swallows the frame, then an iris opens on the next act (display space, after tone mapping)
        if (uCover > 0.001) {
          float r = length((vUv - 0.5) * vec2(uAspect, 1.0));
          float ring = (1.0 - smoothstep(0.0, 0.022, abs(r - uIris))) * step(0.0, uIris) * (1.0 - smoothstep(0.35, 0.95, uIris));   // the ink ring thins out as it opens
          float shut = max(smoothstep(uIris - 0.015, uIris + 0.015, r), ring);
          gl_FragColor.rgb = mix(gl_FragColor.rgb, mix(vec3(0.957, 0.976, 1.0), vec3(0.122, 0.522, 1.0), ring), uCover * shut);
        }
      }`,
  }), 'baseTexture');
  composer.addPass(mixPass);
  let bloomOn = true;

  // ---- camera: two splines, split at the dive cut
  let tall = false, legs = [], fovShown = 0;
  const camPos = V(), camTgt = V(), parX = new Spring(0, 28, 9), parY = new Spring(0, 28, 9);
  /** Camera position, target and field of view for story value s. */
  function camAt(s) {
    const leg = legs[s < CUT ? 0 : 1], ks = leg.s; let i = 0;
    while (i < ks.length - 2 && s > ks[i + 1]) i++;
    const f = clamp01((s - ks[i]) / (ks[i + 1] - ks[i])), u = (i + f) / (ks.length - 1);
    leg.pos.getPoint(u, camPos); leg.tgt.getPoint(u, camTgt);
    return lerp(leg.fov[i], leg.fov[i + 1], f);
  }
  function resize() {
    const w = canvas.clientWidth || innerWidth, h = canvas.clientHeight || innerHeight;
    tall = w / h < 0.8;
    dpr = pixelRatioFor(w, h);
    const msaa = msaaLow ? 2 : 4;                    // 4x MSAA on the composer target; 2x only once the frame-time monitor has stepped in
    if (msaa !== samples) { samples = msaa; for (const rt of [composer.renderTarget1, composer.renderTarget2]) { rt.samples = msaa; rt.dispose(); } }
    const f = tall ? FLIGHT.tall : FLIGHT.wide, cut = f.findIndex((k, i) => i && k[0] === CUT && f[i - 1][0] === CUT);
    legs = [f.slice(0, cut), f.slice(cut)].map((keys) => ({ s: keys.map((k) => k[0]), fov: keys.map((k) => k[3]),
      pos: new THREE.CatmullRomCurve3(keys.map((k) => V(...k[1])), false, 'centripetal'), tgt: new THREE.CatmullRomCurve3(keys.map((k) => V(...k[2])), false, 'centripetal') }));
    camera.aspect = w / h; fovShown = 0; mixPass.uniforms.uAspect.value = w / h;
    renderer.setPixelRatio(dpr); renderer.setSize(w, h, false);
    composer.setPixelRatio(dpr); composer.setSize(w, h);
    bloomComposer.setPixelRatio(dpr * (lite ? 0.4 : 0.5)); bloomComposer.setSize(w, h);
    // hero wordmark: sized to the frustum at its depth and parked with its baseline just above the headband,
    // so no letter is ever behind BroBuddy's head
    const d = f[0][1][2] - world.typeGroup.position.z, vh = 2 * d * Math.tan(THREE.MathUtils.degToRad(f[0][3] / 2));
    const em = world.layoutType(vh * camera.aspect * (tall ? 0.86 : 0.88), tall, vh * (tall && h < 760 ? 0.165 : 0.2));
    world.typeGroup.position.y = (tall ? 2.84 : 2.76) + em * (world.capEm / 2 + (tall ? 0.4 : 0));
    world.tall = tall; world.groundU.uH.value = h * dpr;
    world.lock.position.set(tall ? 2.1 : -0.82, tall ? 0.55 : -0.35, 0.42);   // a clear patch of the sheet in each layout
    layoutDom();
  }
  // DOM measurements the loop needs (never read layout per frame)
  const rail = document.querySelector('.rail'), railLinks = rail ? [...rail.querySelectorAll('a')] : [], railOn = rail?.querySelector('.rail-on');
  const posesBox = document.querySelector('.poses'), packRow = document.querySelector('.pack-row');
  const questions = document.querySelector('#act-find .say');
  let railTops = [], chipBox = null;
  function layoutDom() {
    railTops = railLinks.map((a) => a.offsetTop + a.offsetHeight / 2);
    chipBox = null;
    if (tall) {
      // On phones the nib sits at 47% of the frame. Leave air above the headband.
      const space = innerHeight * 0.47 - questions.offsetTop - questions.offsetHeight - 10;
      world.pointScale = THREE.MathUtils.clamp(space / (innerHeight * 0.102), 0.96, 1.14);
    }
    for (const t of tags) t.w = 0;
  }
  const tags = [];
  resize();
  new ResizeObserver(resize).observe(canvas);

  // ---- scroll story
  gsap.registerPlugin(ScrollTrigger);
  const story = { f: 0, s: 0 };
  let lenis = null, keys = [[0, 0], [1, 16]], maxScroll = 1, settle = 0;
  const pins = {};
  function measure() {
    maxScroll = Math.max(ScrollTrigger.maxScroll(window), 1);
    const cred = document.getElementById('act-credits').getBoundingClientRect().top + window.scrollY, sb = pins['act-sandbox'], dl = pins['act-download'];
    keys = [[0, 0]];
    PINNED.forEach(([id], i) => keys.push([pins[id].start, i * 2 + 1], [pins[id].end, i * 2 + 2]));
    // the sandbox holds still while it is pinned; the finale scrubs the delivery (13 -> 14) and the opening (14 -> 15); the credits close at 16
    keys.push([sb.start, 13], [sb.end, 13], [dl.start, 14], [dl.end, 15], [Math.max(Math.min(cred, maxScroll), dl.end + 1), 16], [maxScroll + 2, 16]);
  }
  function storyAt(y) {
    let i = 0; while (i < keys.length - 2 && y > keys[i + 1][0]) i++;
    const [y0, s0] = keys[i], [y1, s1] = keys[i + 1];
    return lerp(s0, s1, clamp01((y - y0) / Math.max(y1 - y0, 1)));
  }
  if (reduced) {
    // no smoothing, no pins, no scrub: each act is a settled still that crossfades in
    document.querySelectorAll('.act').forEach((el, i) => ScrollTrigger.create({
      trigger: el, start: 'top 55%', end: 'bottom 55%',
      onToggle: (self) => {
        if (!self.isActive || story.s === STILLS[i]) return;
        canvas.style.opacity = 0;
        setTimeout(() => { story.s = STILLS[i]; settle = 150; canvas.style.opacity = 1; }, 180);
      },
    }));
  } else {
    lenis = new Lenis({ autoRaf: false, lerp: 0.11, anchors: true });
    lenis.on('scroll', ScrollTrigger.update);
    for (const [id, len] of [...PINNED, ['act-sandbox', 0.6], ['act-download', 1.5]]) pins[id] = ScrollTrigger.create({ trigger: '#' + id, start: 'top top', end: () => '+=' + Math.round(innerHeight * len), pin: true });
    gsap.to(story, { f: 1, ease: 'none', scrollTrigger: { start: 0, end: 'max', scrub: 0.8 } });
    ScrollTrigger.addEventListener('refresh', measure);
    ScrollTrigger.refresh();
  }
  gsap.ticker.lagSmoothing(0);

  // ---- pointer, click-hop, the demo, sandbox controls
  const root = document.documentElement;
  const pointer = new THREE.Vector2(), look = new THREE.Vector2(), ray = new THREE.Raycaster(), plane = new THREE.Plane(V(0, 0, 1), -0.9), winPlane = new THREE.Plane();
  const tmp = V(), off = V(), nrm = V();
  let userPose = 'wave', paint = false, moved = false, actShown = -1;
  const sfx = (name) => document.dispatchEvent(new CustomEvent('brobuddy:sfx', { detail: name }));
  /** The app-window control under the pointer (the demo act only). */
  function controlUnderPointer() {
    if (actShown !== 1 || !world.win.visible || !world.app.visible) return null;
    ray.setFromCamera(pointer, camera);
    winPlane.setFromNormalAndCoplanarPoint(nrm.set(0, 0, 1).transformDirection(world.win.matrixWorld), tmp.setFromMatrixPosition(world.win.matrixWorld));
    if (!ray.ray.intersectPlane(winPlane, tmp)) return null;
    world.win.worldToLocal(tmp);
    return world.controlAt(tmp.x, tmp.y);
  }
  // idle: after 8 s with no input BroBuddy stretches, yawns and looks round (wave pose only; never with reduced motion)
  let lastInput = 0, petDist = 0, petAt = 0, overBuddy = false;
  const wake = () => { lastInput = time; };
  for (const ev of ['pointerdown', 'keydown', 'wheel', 'touchstart', 'scroll']) addEventListener(ev, wake, { passive: true });
  addEventListener('pointermove', (e) => {
    const x = (e.clientX / innerWidth) * 2 - 1, y = 1 - (e.clientY / innerHeight) * 2;
    if (overBuddy) petDist += Math.abs(x - pointer.x) + Math.abs(y - pointer.y);   // stroking him: distance travelled over the vinyl
    pointer.set(x, y); moved = true; lastInput = time;
  }, { passive: true });
  addEventListener('pointerdown', (e) => {
    pointer.set((e.clientX / innerWidth) * 2 - 1, 1 - (e.clientY / innerHeight) * 2);
    if (e.target.closest && e.target.closest('a,button,input,label,dialog,.dock,.top,.card3d')) return;
    ray.setFromCamera(pointer, camera);
    if (!paint && ray.intersectObjects(buddy.pickables, false).length) return hop();
    const c = controlUnderPointer();
    if (c) ask(c.id);
  });
  function hop() {
    buddy.hop(); sfx('pop');
    if (world.dome.visible) world.hitDome(tmp.set(Math.random() - 0.5, 0.8, 0.6));
  }
  const poseButtons = [...document.querySelectorAll('[data-pose]')], paintButton = document.querySelector('[data-paint]');
  function setPose(name) {
    userPose = name; setPaint(false); sfx(name === 'shield' ? 'chime' : 'pop');
    poseButtons.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.pose === name)));
  }
  function setPaint(on) {
    paint = on; chipBox = null;
    document.documentElement.classList.toggle('painting', on);
    if (paintButton) paintButton.setAttribute('aria-pressed', String(on));
    if (on) { poseButtons.forEach((b) => b.setAttribute('aria-pressed', 'false')); world.trail.clear(); }
    else poseButtons.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.pose === userPose)));
  }
  poseButtons.forEach((b) => b.addEventListener('click', () => setPose(b.dataset.pose)));
  if (paintButton) paintButton.addEventListener('click', () => setPaint(!paint));
  document.querySelector('[data-hop]')?.addEventListener('click', hop);
  addEventListener('keydown', (e) => { if (e.key === 'Escape' && paint) setPaint(false); });

  // "Where is the button?": three question chips (keyboard and mouse), or a click on any control in the 3D window
  const bubble = document.getElementById('ask-q'), askButtons = [...document.querySelectorAll('[data-ask]')];
  const repeat = document.getElementById('repeat-question');
  let demoText = '', demoChars = -1;
  const inLang = (el) => (el.querySelector(`[lang="${root.lang === 'vi' ? 'vi' : 'en'}"]`) || el).textContent;
  function demoLabel() {
    const c = world.demo.c, chip = askButtons.find((b) => b.dataset.ask === c.id);
    demoText = chip ? inLang(chip) : root.lang === 'vi' ? `${c.vi} ở đâu?` : `Where's ${c.en}?`;
    demoChars = -1;
    repeat.setAttribute('aria-label', (root.lang === 'vi' ? 'Hỏi lại: ' : 'Ask again: ') + demoText);
    if (chip && document.activeElement === chip) repeat.focus({ preventScroll: true });
    askButtons.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.ask === c.id)));
  }
  function ask(id) {
    if (!world.playDemo(id, story.s, reduced)) return;
    demoLabel(); sfx('pop');
    if (reduced) settle = 120;                        // reduced motion: BroBuddy is simply there, the circle already drawn
  }
  repeat.addEventListener('click', () => ask(world.demo.c.id));
  askButtons.forEach((b) => b.addEventListener('click', () => ask(b.dataset.ask)));
  demoLabel();
  document.addEventListener('brobuddy:lang', () => { world.relabel(); demoLabel(); layoutDom(); });
  if (root.lang === 'vi') world.relabel();
  // page-level events from main.js (approval card, .buddy packs, "Hear BroBuddy")
  document.addEventListener('brobuddy:approval', (e) => {
    world.askState = e.detail;
    tagCard.w = 0; // the response and the question have different heights
    if (e.detail === 'approved') { buddy.hop(); buddy.smile(2.2); } else if (e.detail === 'denied') { buddy.headPitch.v += 7; buddy.sq.v -= 1.4; }
  });
  document.addEventListener('brobuddy:pack', (e) => { buddy.setPack(e.detail); buddy.sq.v -= 2; buddy.smile(0.9); sfx('pop'); });
  document.addEventListener('brobuddy:talk', (e) => { buddy.talking = !!e.detail; });
  // the "bro" easter egg and a download that really started (both from main.js)
  document.addEventListener('brobuddy:dance', () => { if (reduced) buddy.smile(3); else buddy.dance(4.2); });
  document.addEventListener('brobuddy:cheer', () => {
    buddy.smile(2.5); if (!reduced) buddy.hop();
    if (world.emblem.visible) world.emblem.getWorldPosition(tmp), buddy.burst(tmp);
  });

  const stage = {
    camera, buddy, pointer,
    /** Sends BroBuddy somewhere. With `tip`, (x, y, z) is where the pen tip must be. */
    direct(pose, x, y, z, yaw, scale, flying, tip = false) {
      buddy.setPose(pose); buddy.flying = flying; buddy.yaw.t = yaw; buddy.scale.t = scale;
      if (tip) {
        off.subVectors(buddy.tipWorld, buddy.root.position);
        // Keep the entire rig in front of the editor. Slide the nib along its camera ray
        // so it still touches the projected ink, even when the far hand turns away.
        if (pose === 'point' || pose === 'fly') {
          const lift = Math.max(0, world.win.position.z + scale + off.z - z);
          const f = lift / (camera.position.z - z);
          x += (camera.position.x - x) * f; y += (camera.position.y - y) * f; z += lift;
        }
        buddy.pos.t.set(x - off.x, Math.max(y - off.y, 0), z - off.z); buddy.pos.k = 150; buddy.pos.c = 24;
      } else { buddy.pos.t.set(x, y, z); buddy.pos.k = 70; buddy.pos.c = 13; }
    },
    sandbox(w) {
      if (!paint) { w.trail.life = 0.7; return stage.direct(userPose, 0, 0, 0, 0, 1, false); }
      // the copy and chips own their corner: while painting, BroBuddy is steered round it (beside it on wide screens, below it on phones)
      if (!chipBox) { const a = posesBox.getBoundingClientRect(), b = packRow.getBoundingClientRect(); chipBox = { right: Math.max(a.right, b.right) + 270, bottom: b.bottom + 70 }; }
      const px = (pointer.x + 1) * 0.5 * innerWidth, py = Math.max((1 - pointer.y) * 0.5 * innerHeight, innerHeight * 0.4), inside = px < chipBox.right && py < chipBox.bottom;   // (never so high that the head meets the top bar)
      look.set(inside && !tall ? (chipBox.right / innerWidth) * 2 - 1 : pointer.x, 1 - ((inside && tall ? chipBox.bottom + innerHeight * 0.16 : py) / innerHeight) * 2);
      ray.setFromCamera(look, camera);
      if (ray.ray.intersectPlane(plane, tmp)) {
        tmp.x = THREE.MathUtils.clamp(tmp.x, -5, 5); tmp.y = THREE.MathUtils.clamp(tmp.y, 0.7, 4.6);
        stage.direct('paint', tmp.x, tmp.y, tmp.z, 0.1, 0.8, true, true);   // body and head stay three-quarter to the camera
      }
      w.trail.life = 6;
      if (buddy.stylus.visible && buddy.w.stylus.x > 0.9) w.trail.push(buddy.tipWorld, w.t);
    },
  };

  // ---- HTML that follows the 3D scene: frosted tags pinned to 3D anchors (vector.project -> translate3d)
  const counter = document.getElementById('blocked'), counterNum = counter?.querySelector('b'), card = document.getElementById('approval');
  /** el follows `anchor`; ax/ay = which point of the element sits on it (0..1). Kept inside the viewport. */
  function tag(el, anchor, ax = 0.5, ay = 1) { const t = { el, anchor, ax, ay, w: 0, h: 0, x: -1, y: -1, on: false }; if (el) tags.push(t); return t; }
  const tagFound = tag(document.getElementById('found'), world.foundAnchor, 0.5, 0), tagSecure = tag(document.getElementById('tag-secure'), world.streamAnchor);
  const tagMacro = tag(document.getElementById('tag-macro'), world.macroAnchor, 0.5, 0), tagCounter = tag(counter, world.counterAnchor, 0.5, 0.5);
  const cardAnchor = V(), tagCard = tag(card, cardAnchor, 0, 1), cardTilt = new Spring(0, 90, 8);
  function place(t, on, dx = 0, dy = 0) {
    if (!t.el) return;
    if (on !== t.on) { t.on = on; t.el.classList.toggle('on', on); t.x = -1; }
    if (!on) return;
    if (!t.w) { t.w = t.el.offsetWidth; t.h = t.el.offsetHeight; }
    tmp.copy(t.anchor).project(camera);
    const x = THREE.MathUtils.clamp((tmp.x + 1) * 0.5 * innerWidth + dx - t.w * t.ax, 10, Math.max(innerWidth - t.w - 10, 10));
    const y = THREE.MathUtils.clamp((1 - tmp.y) * 0.5 * innerHeight + dy - t.h * t.ay, 64, Math.max(innerHeight - t.h - 84, 64));
    if (Math.abs(x - t.x) < 0.2 && Math.abs(y - t.y) < 0.2 && t !== tagCard) return;
    t.x = x; t.y = y;
    t.el.style.transform = t === tagCard ? `translate3d(${x.toFixed(1)}px, ${y.toFixed(1)}px, 0) rotate(${cardTilt.x.toFixed(2)}deg)` : `translate3d(${x.toFixed(1)}px, ${y.toFixed(1)}px, 0)`;
  }
  let finShown = null, nightShown = null, blockedShown = -1, macroShown = '', handX = 0;
  const railSpring = new Spring(0, 230, 15);
  function syncDom(s, dt) {
    const act = actOf(s);
    if (act !== actShown) {
      actShown = act; root.dataset.act = act; if (act !== 7 && paint) setPaint(false);
      railLinks.forEach((a, i) => { if (i === act) a.setAttribute('aria-current', 'true'); else a.removeAttribute('aria-current'); });
      if (act !== 1) canvas.style.cursor = '';
    }
    const finOpen = s > 14.55;                          // the download buttons come up with the box lid
    if (finOpen !== finShown) { finShown = finOpen; root.classList.toggle('fin-open', finOpen); }
    const night = world.dark > 0.5;
    if (night !== nightShown) { nightShown = night; root.classList.toggle('night', night); }
    // act rail: the active pill rides a spring between the dots and stretches with its own speed
    if (railOn && act >= 0) {
      railSpring.t = railTops[act] || 0;
      if (Math.abs(railSpring.x - railSpring.t) > 0.05 || Math.abs(railSpring.v) > 0.5) {
        railSpring.step(Math.min(dt, 0.034));
        railOn.style.transform = `translate3d(0, ${railSpring.x.toFixed(1)}px, 0) scaleY(${(1 + Math.min(Math.abs(railSpring.v) * 0.004, 1.6)).toFixed(3)})`;
      }
    }
    // the demo: the question types itself, then the answer lands beside the pin
    const u = world.demoU;
    if (bubble && u >= 0) {
      const n = Math.round(demoText.length * clamp01((u - DEMO_T.T_TYPE[0]) / (DEMO_T.T_TYPE[1] - DEMO_T.T_TYPE[0])));
      if (n !== demoChars) { demoChars = n; bubble.textContent = demoText.slice(0, n); bubble.parentNode.classList.toggle('typing', n > 0 && n < demoText.length); }
    }
    if (moved) {
      moved = false;
      if (act === 1 && !lite) canvas.style.cursor = controlUnderPointer() ? 'pointer' : '';
      else if (act >= 0 && !paint) {                  // petting: hovering him shows a grab hand; a few strokes make him happy
        ray.setFromCamera(pointer, camera);
        const over = ray.intersectObjects(buddy.pickables, false).length > 0;
        if (over !== overBuddy) { overBuddy = over; canvas.style.cursor = over ? 'grab' : ''; petDist = 0; }
        if (over && petDist > 0.35 && time - petAt > 0.5) { petDist = 0; petAt = time; buddy.pet(); sfx('pet'); }
      }
    }
    tagFound.ax = world.foundBelow ? 0.5 : world.foundRight ? 0 : 1;
    tagFound.ay = world.foundBelow ? 0 : 0.5;
    const pinGap = THREE.MathUtils.clamp(innerHeight * 0.04, 26, 64);
    place(tagFound, act === 1 && u >= DEMO_T.T_DONE, world.foundBelow ? 0 : world.foundRight ? pinGap : -pinGap);
    place(tagSecure, act === 4 && world.streamOn);
    const mp = world.macroP, ms = mp > 0.93 ? 'saved' : mp > 0.5 ? 'replay' : 'watch';
    if (tagMacro.el && ms !== macroShown) { macroShown = ms; tagMacro.el.dataset.state = ms; tagMacro.w = 0; }
    place(tagMacro, act === 6 && mp > 0.04);
    // Rotate the card about its contact with the thumb, not its bottom corner.
    const cardOn = act === 3 && s > 4.97;
    if (cardOn) { cardTilt.t = THREE.MathUtils.clamp((buddy.handWorld.x - handX) / Math.max(dt, 0.004) * -9, -9, 9) - 2.5; cardTilt.step(Math.min(dt, 0.034)); }
    handX = buddy.handWorld.x;
    tagCard.ax = tall ? 0.5 : 0;
    if (tall) cardAnchor.copy(buddy.root.position).y += 2.18 * buddy.root.scale.x; else cardAnchor.copy(buddy.handWorld);   // phones: held overhead
    tagCard.ay = tall ? 1 : 0.6;
    place(tagCard, cardOn);
    const show = s > 8.95 && s < 10.4;
    if (show && world.blocked !== blockedShown) { blockedShown = world.blocked; counterNum.textContent = String(blockedShown).padStart(2, '0'); }
    place(tagCounter, show);
    if (world.chime) { world.chime = false; sfx('chime'); }
  }

  // ---- the loop
  let time = 0, late = 0, ema = 16.7, cpu = 0, frames = 0, running = true, forceS = null, side = true;
  function frame(dt) {
    time += dt;
    if (forceS !== null) story.s = forceS; else if (!reduced) story.s = storyAt(story.f * maxScroll);
    const s = story.s, n = world.night;
    // On squarer laptops leave room beside the editor for the pointing pose.
    const fit = tall ? 1 : Math.max(1, 1.6 / camera.aspect);
    const fov = camAt(s) * (1 + (fit - 1) * smooth(0, 1, s) * (1 - smooth(2, 3, s)));
    if (Math.abs(fov - fovShown) > 0.01) { fovShown = fov; camera.fov = fov; camera.updateProjectionMatrix(); }
    parX.t = pointer.x; parY.t = pointer.y; parX.step(dt); parY.step(dt);
    camera.position.set(camPos.x + parX.x * 0.3 + Math.sin(time * 0.31) * 0.04, camPos.y + parY.x * 0.16 + Math.sin(time * 0.43) * 0.03, camPos.z);
    camera.lookAt(camTgt);
    camera.updateMatrixWorld();

    world.update(dt, time, s, stage);
    buddy.idleT = !reduced && buddy.pose === 'wave' && time - lastInput > 8 ? time - lastInput - 8 : -1;
    // scroll velocity: BroBuddy stretches a little while the page flies past, and squashes back when it stops
    if (lenis) buddy.sqBias = Math.min(Math.abs(lenis.velocity) * 0.0018, 0.08);
    // where BroBuddy looks: the cursor, unless the scene is directing its eyes
    tmp.copy(buddy.root.position); tmp.y += 1.3 * buddy.root.scale.x; tmp.project(camera);
    look.set(THREE.MathUtils.clamp((pointer.x - tmp.x) * 1.3, -1, 1), THREE.MathUtils.clamp((pointer.y - tmp.y) * 1.3, -1, 1));
    if (world.gaze.z > 0) { look.x = lerp(look.x, world.gaze.x, world.gaze.z); look.y = lerp(look.y, world.gaze.y, world.gaze.z); }
    if ((s < CUT) !== side) { side = s < CUT; buddy.pos.snap(); buddy.yaw.snap(); buddy.scale.snap(); }      // the dive is a cut: nobody flies across it
    buddy.update(dt, time, look);
    world.afterBuddy(stage, s, time);

    scene.environmentIntensity = lerp(1, 0.34, n);
    hemi.intensity = lerp(0.5, 0.22, n); key.intensity = lerp(2.4, 1.15, n); key.color.lerpColors(keyDay, keyNight, n); rim.intensity = lerp(1.6, 3.4, n);
    for (const m of buddy.vinyls) { m.userData.u.uRimPower.value = lerp(0.8, 1.6, n); m.userData.u.uFill.value = n * 0.55; }
    buddy.navyRim.value.setRGB(0.12, 0.45, 1).multiplyScalar(lerp(0.2, 2.2, n)); buddy.navy.emissiveIntensity = n * 0.75;   // the headband keeps an edge against a night sky
    world.groundU.uShadow.value.copy(buddy.shadow); world.groundU.uShadowA.value = buddy.shadowAlpha;
    // The flight ribbon's additive halo otherwise bleaches the vinyl and turns black eyes blue.
    // (same for the finale: the emblem's halo would tint his happy ^ ^ arcs navy)
    mixPass.uniforms.uGain.value = bloomOn && world.demoU < 0 && !(s > 14.45 && s < 15.9) ? lerp(0.9, 1.1, n) : 0;
    mixPass.uniforms.uTint.value = lerp(0.55, 0.1, n);
    // dive: white closes in before the cut, an iris opens after it
    const mu = mixPass.uniforms;
    if (s > 4.2 && s < 5 && !reduced) { mu.uCover.value = s < CUT ? smooth(4.24, 4.41, s) : 1; mu.uIris.value = s < CUT ? -1 : smooth(4.52, 4.9, s) * 1.45; } else mu.uCover.value = 0;
  }
  function render() {
    if (mixPass.uniforms.uGain.value) {
      for (const o of hideList) { o.userData.v = o.visible; o.visible = false; }
      for (const o of darkList) { o.userData.m = o.material; o.material = dark; }
      bloomComposer.render();
      for (const o of hideList) o.visible = o.userData.v;
      for (const o of darkList) o.material = o.userData.m;
    }
    composer.render();
  }
  function tick(t, deltaMs) {
    if (!running || document.hidden) return;
    const t0 = performance.now();
    if (lenis) lenis.raf(t * 1000);
    const dt = Math.min(deltaMs / 1000, 0.05);
    if (settle) { for (; settle > 0; settle--) frame(1 / 60); buddy.settle(); }
    frame(dt);
    syncDom(story.s, dt);
    render();
    // adaptive pixel ratio: when more than ~15% of recent frames run longer than 20 ms, walk the cap 2.0 -> 1.25 in
    // quarter steps. Only sustained trouble (30%) goes further: MSAA 4 -> 2, then bloom off. One-off hitches (tab
    // switch, GC, first upload of an act's textures) never reach either threshold.
    frames++;
    ema += (deltaMs - ema) * 0.05; cpu += (performance.now() - t0 - cpu) * 0.05;
    late += ((deltaMs > 20 ? 1 : 0) - late) * 0.03;
    if (frames > 120 && late > 0.15) {
      if (cap > 1.25 && dpr > 1.25) { cap = Math.max(1.25, Math.min(cap, dpr) - 0.25); late = 0; frames = 40; resize(); }
      else if (late > 0.3) { late = 0; frames = 40; if (!msaaLow) { msaaLow = true; resize(); } else bloomOn = false; }
    }
  }

  // compile every program up front, including props that are hidden until their act: no hitch on first appearance
  const asleep = []; scene.traverse((o) => { if (!o.visible) { asleep.push(o); o.visible = true; } });
  await renderer.compileAsync(scene, camera).catch(() => {});
  for (const o of asleep) o.visible = false;
  gsap.ticker.add(tick);
  root.classList.add('webgl-ready');

  // free GPU memory when the page goes away; a bfcache restore gets a clean reload
  function dispose() {
    running = false; gsap.ticker.remove(tick);
    ScrollTrigger.getAll().forEach((t) => t.kill()); lenis?.destroy();
    scene.traverse((o) => {
      o.geometry?.dispose();
      for (const m of [o.material ?? []].flat()) { for (const v of Object.values(m)) if (v?.isTexture) v.dispose(); m.dispose(); }
    });
    envRT.dispose(); pmrem.dispose(); composer.dispose(); bloomComposer.dispose(); dark.dispose(); renderer.dispose();
  }
  addEventListener('pagehide', dispose, { once: true });
  addEventListener('pageshow', (e) => { if (e.persisted) location.reload(); });

  /** Scroll offset at which the story reaches value v (inverse of storyAt). */
  function yFor(v) { let i = 0; while (i < keys.length - 2 && v > keys[i + 1][1]) i++; const [y0, s0] = keys[i], [y1, s1] = keys[i + 1]; return lerp(y0, y1, clamp01((v - s0) / Math.max(s1 - s0, 1e-6))); }
  // act rail: jump to an act's settled frame
  railLinks.forEach((a, i) => a.addEventListener('click', (e) => {
    e.preventDefault();
    if (lenis) lenis.scrollTo(yFor(STILLS[i]), { duration: 1.5, lock: false }); else document.querySelector(a.getAttribute('href'))?.scrollIntoView();
  }));

  const api = { buddy, world, renderer, story, setPose, setPaint, hop, ask, get tier() { return { lite, dpr: +dpr.toFixed(2), cap, samples, bloomOn, tall }; }, get fps() { return +(1000 / ema).toFixed(1); }, get cpuMs() { return +cpu.toFixed(2); },
    /** Debug: pin the story value, edit camera keys, project a world point to CSS pixels. */
    debug: { FLIGHT, STILLS, camera, resize, setS(v) { forceS = v; }, yFor,
      project(x, y, z) { const p = V(x, y, z).project(camera); return [Math.round((p.x + 1) * 0.5 * innerWidth), Math.round((1 - p.y) * 0.5 * innerHeight)]; } },
    /** Debug/profiling: override the quality tier at runtime. */
    quality(o = {}) {
      if (o.dpr) dprFixed = o.dpr;
      if (o.bloom !== undefined) bloomOn = o.bloom;
      resize();
      if (o.samples !== undefined) { samples = o.samples; for (const rt of [composer.renderTarget1, composer.renderTarget2]) { rt.samples = samples; rt.dispose(); } }
    } };
  window.__bb = api;
  return api;
}
