// The BroBuddy rig: a sculpted designer-vinyl character, every motion spring-driven.
// rootPivot -> squashGroup -> torsoPivot -> headPivot -> leftEye, rightEye, accessorySocket
//                                        -> leftArm, rightArm            (legs hang off squashGroup)
// "left"/"right" are the viewer's sides when BroBuddy faces +Z.
import * as THREE from 'three';
import { mergeVertices, mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';
import { Spring, Spring3, clamp01, lerp, smooth, glow, canvasTexture, preTone, rng, HEAD_FONT } from './util.js';

// ACES desaturates: BEIGE_ALBEDO / ACCENT_ALBEDO are what lit surfaces need to land on the brand colours, and
// GLOW is the unlit target whose tone-mapped result keeps the accent's hue (pure #1F85FF would drift purple).
export const BEIGE = '#E6D5B7', BEIGE_ALBEDO = '#CDA97E', ACCENT_ALBEDO = '#0062EC', GLOW = '#00A0FF', WHITE = '#FAFBFD', NAVY = '#1F2A44', ACCENT = '#1F85FF', OBSIDIAN = '#080C14';

const HEAD = { rx: 0.66, ry: 0.56 };
/** Head silhouette: a squashed sphere that is fuller below the equator (chubby jaw). */
export function headRadius(y) {
  const s = Math.min(Math.max(y / HEAD.ry, -1), 1), c = Math.sqrt(1 - s * s);
  return HEAD.rx * Math.pow(c, 0.8) * (1 - 0.1 * s * c);
}
function torsoRadius(y) {
  const s = Math.min(Math.max((y - 0.54) / 0.4, -1), 1), c = Math.sqrt(1 - s * s);
  return 0.4 * Math.pow(c, 0.75) * (1 - 0.2 * s);   // pear: narrow shoulders, round belly
}

/** The head's clay bumps (chubby cheeks, fuller back); shared by anything that must hug the head. */
const sculptHead = (v) => { bump(v, 0.43, -0.2, 0.34, 0.2, 0.05); bump(v, -0.43, -0.2, 0.34, 0.2, 0.05); bump(v, 0, 0.1, -0.5, 0.4, 0.02); };
/** Point on the sculpted head at height y and azimuth a (0 = front), pushed `off` outward. */
function headPoint(y, a, off, out) {
  const r = headRadius(y);
  sculptHead(out.set(Math.sin(a) * r, y, Math.cos(a) * r));
  const l = Math.hypot(out.x, out.z) || 1;
  out.x += (out.x / l) * off; out.z += (out.z / l) * off;
  return out;
}

/** Welds lathe/capsule seams, applies a sculpt function, then rebuilds smooth normals. */
function organic(geo, sculpt) {
  geo.deleteAttribute('uv'); geo.deleteAttribute('normal');
  geo = mergeVertices(geo, 1e-4);
  if (sculpt) {
    const p = geo.attributes.position, v = new THREE.Vector3();
    for (let i = 0; i < p.count; i++) { sculpt(v.fromBufferAttribute(p, i)); p.setXYZ(i, v.x, v.y, v.z); }
  }
  geo.computeVertexNormals();
  return geo;
}
function lathe(radiusAt, y0, y1, rows, segs, sculpt) {
  const pts = [];
  for (let i = 0; i <= rows; i++) {
    const y = (y0 + y1) / 2 + ((y1 - y0) / 2) * Math.sin(-Math.PI / 2 + (Math.PI * i) / rows);
    pts.push(new THREE.Vector2(Math.max(radiusAt(y), 0), y));
  }
  return organic(new THREE.LatheGeometry(pts, segs), sculpt);
}
/** Radial clay bump centred on (cx, cy, cz). */
function bump(v, cx, cy, cz, sigma, amt) {
  const d2 = (v.x - cx) ** 2 + (v.y - cy) ** 2 + (v.z - cz) ** 2;
  const k = amt * Math.exp(-d2 / (2 * sigma * sigma)), l = Math.hypot(v.x, v.y, v.z) || 1;
  v.x += (v.x / l) * k; v.y += (v.y / l) * k; v.z += (v.z / l) * k;
}

const FRAG_PARS = /* glsl */ `
varying vec3 vObj;
uniform vec3 uColA; uniform vec3 uColB; uniform vec3 uBlush; uniform vec3 uMouth; uniform vec3 uRim;
uniform vec3 uAO; uniform float uFace; uniform float uSeam; uniform float uRimPower; uniform float uFill;`;
const FRAG_COLOR = /* glsl */ `
{
  float fw = max(fwidth(vObj.x), 1e-4) * 1.2;
  float sx = vObj.x;
  vec3 base = mix(uColA, uColB, smoothstep(-fw, fw, sx));
  base *= 1.0 - 0.16 * uSeam * exp(-pow(sx / 0.006, 2.0));
  if (uFace > 0.5 && vObj.z > 0.0) {
    vec2 q = vec2(abs(vObj.x) - 0.41, vObj.y + 0.215) / vec2(0.115, 0.072);
    base = mix(base, uBlush, 0.78 * smoothstep(1.0, 0.2, length(q)));
    vec2 m = vObj.xy - vec2(0.0, -0.108);
    float arc = smoothstep(0.016, 0.009, abs(length(m) - 0.104)) * smoothstep(-0.064, -0.074, m.y);
    base = mix(base, uMouth, arc);
    float eye = length(vec2(abs(vObj.x) - 0.262, vObj.y + 0.055));
    base *= 1.0 - 0.2 * (1.0 - smoothstep(0.066, 0.11, eye));             // soft contact shade seats the eye beads
  }
  base *= 1.0 - uAO.z * smoothstep(uAO.x, uAO.y, vObj.y);      // painted contact occlusion (neck, jaw)
  // A cool contact rim keeps the white mitten legible against the white torso.
  if (uSeam < 0.5 && vObj.y < -0.39) {
    float edge = 1.0 - saturate(dot(normalize(vViewPosition), normalize(vNormal)));
    base *= 1.0 - vec3(0.8, 0.72, 0.56) * smoothstep(0.39, 0.47, -vObj.y) * (0.12 + edge);
  }
  diffuseColor.rgb = base;
}`;
const FRAG_RIM = /* glsl */ `
{
  float fres = pow(1.0 - saturate(dot(normalize(vViewPosition), normal)), 2.6);
  totalEmissiveRadiance += uRim * fres * uRimPower;
  totalEmissiveRadiance += diffuseColor.rgb * uFill;          // self-fill: keeps the brand beige and white under the night sky
}`;

/** Glossy vinyl: MeshPhysicalMaterial + GLSL for the two-colour split, face paint and fresnel rim. */
function vinyl(colA, colB, face = 0, ao = [0, 1, 0]) {
  const m = new THREE.MeshPhysicalMaterial({ color: 0xffffff, roughness: 0.24, clearcoat: 0.55, clearcoatRoughness: 0.16 });
  const u = {
    uColA: { value: new THREE.Color(colA) }, uColB: { value: new THREE.Color(colB) },
    uBlush: { value: new THREE.Color('#EC7E7C') }, uMouth: { value: new THREE.Color('#4A2F2A') },
    uRim: { value: new THREE.Color(ACCENT) }, uFace: { value: face }, uSeam: { value: colA === colB ? 0 : 1 }, uRimPower: { value: 0.8 }, uFill: { value: 0 }, uAO: { value: new THREE.Vector3(...ao) },
  };
  m.userData.u = u;
  m.onBeforeCompile = (sh) => {
    Object.assign(sh.uniforms, u);
    sh.vertexShader = sh.vertexShader
      .replace('#include <common>', '#include <common>\nvarying vec3 vObj;')
      .replace('#include <begin_vertex>', '#include <begin_vertex>\nvObj = position;');
    sh.fragmentShader = sh.fragmentShader
      .replace('#include <common>', '#include <common>\n' + FRAG_PARS)
      .replace('#include <color_fragment>', '#include <color_fragment>\n' + FRAG_COLOR)
      .replace('#include <emissivemap_fragment>', '#include <emissivemap_fragment>\n' + FRAG_RIM);
  };
  return m;
}

const pose = (o) => ({ aR: [0, 0.42], aL: [0, -0.42], hp: 0, hr: 0, hyaw: 0, bp: 0, fl: 0, roll: 0, eyes: 'open', brow: 0, browTilt: 0, browY: 0.09,
  phones: 1, glasses: 0, stylus: 0, rings: 0, zz: 0, mask: 0, legs: 0, ...o });
/** Spring targets per state. aR/aL = [rotation.x, rotation.z] of each arm; eyes = open | happy (^ ^) | closed. */
export const POSES = {
  wave: pose({ aR: [0.3, 1.85], hr: 0.18 }),                       // the head tips away, so the raised mitten clears the ear cup                                // arm out past the headphones, where the wave is visible
  listen: pose({ aR: [-0.35, 0.55], hr: 0.2, hp: -0.05 }),         // head tilted: "go on?"
  fly: pose({ aR: [0.55, 0.95], aL: [0.55, -0.95], bp: 0.22, hp: -0.18 }),
  point: pose({ aR: [-0.1, 1.2], aL: [0.2, -0.62], stylus: 1, hyaw: 0.035, hp: 0.04, sided: 1 }),   // pen held out to the glass; mirrored when the pen is in the other mitten
  draw: pose({ aR: [-0.1, 1.52], aL: [0.2, -0.6], stylus: 1, hyaw: 0.42, hp: 0.05 }),
  hold: pose({ aR: [-0.2, 1.46], aL: [-0.22, -0.58], hr: -0.08, hyaw: 0.1 }),                     // curl the mitten around the approval card
  watch: pose({ aR: [-0.45, 0.5], aL: [-0.45, -0.5], glasses: 1, brow: 1, browY: 0.225, browTilt: 0.1, hp: -0.06 }),
  glasses: pose({ aR: [-0.55, 0.5], aL: [0, -0.55], glasses: 1, hr: -0.06, brow: 1, browY: 0.225, browTilt: 0.1 }),   // focused: level brows just over the rims
  headphones: pose({ aR: [0, 0.95], aL: [0, -0.95], rings: 1, eyes: 'happy' }),
  shield: pose({ aR: [-1.5, -0.5], aL: [-1.36, 0.55], bp: -0.08, hp: 0.04, brow: 1, browTilt: 0.42 }),   // arms crossed in front: a guard  // both mittens up and out: stop; determined brows
  paint: pose({ aR: [-0.1, 1.52], aL: [0.2, -0.6], stylus: 1, hp: 0.05 }),   // sandbox painting: face stays toward the camera
  // dozing curled up on the floor: sitting with the knees pulled in, mittens on the knees, head nodding to one side (headphones stay on)
  sleep: pose({ aR: [-0.7, 0.3], aL: [-0.7, -0.3], fl: -0.27, hr: 0.36, hp: 0.14, bp: 0.1, eyes: 'closed', zz: 1, legs: 1.25 }),
  shy: pose({ aR: [-0.5, 0.5], aL: [-0.5, -0.5], eyes: 'closed', hp: -0.08, mask: 1 }),   // act 5: blindfolded while you type
  carry: pose({ aR: [0.1, 0.3], aL: [0.55, -0.95], bp: 0.12, hp: -0.12 }),         // finale: flies in with the gift box hanging from one mitten
  cheer: pose({ aR: [0.3, 1.95], aL: [0.3, -1.95], eyes: 'happy', hp: -0.08 }),    // finale: the box pops open (mittens in front of the ear cups)
  bye: pose({ aR: [0.3, 1.85], aL: [-0.1, -1.6], hr: 0.18 }),                    // credits: waves with one mitten, holds the sign with the other
};

const PACKS = ['student', 'vex', 'dev'];

export class Buddy {
  constructor({ detail = 1 } = {}) {
    const D = (n) => Math.max(8, Math.round(n * detail));
    this.pose = 'wave';
    this.flying = false;
    this.root = new THREE.Group(); this.root.name = 'rootPivot'; this.root.rotation.order = 'ZXY';
    this.squash = new THREE.Group(); this.squash.name = 'squashGroup';
    this.torso = new THREE.Group(); this.torso.name = 'torsoPivot'; this.torso.position.y = 0.3;
    this.head = new THREE.Group(); this.head.name = 'headPivot'; this.head.position.y = 0.56;
    this.root.add(this.squash); this.squash.add(this.torso); this.torso.add(this.head);
    this.fx = new THREE.Group();          // world-space effects: stars, contact shadow
    this.pickables = [];

    // --- vinyl body -------------------------------------------------------------------------
    const matHead = vinyl(BEIGE_ALBEDO, WHITE, 1, [-0.28, -0.56, 0.3]), matTorso = vinyl(WHITE, BEIGE_ALBEDO, 0, [0.62, 0.9, 0.38]);
    const matWhite = vinyl(WHITE, WHITE, 0), matBeige = vinyl(BEIGE_ALBEDO, BEIGE_ALBEDO, 0);
    this.vinyls = [matHead, matTorso, matWhite, matBeige];

    const headGeo = lathe(headRadius, -HEAD.ry, HEAD.ry, D(48), D(72), sculptHead);
    const headMesh = new THREE.Mesh(headGeo, matHead); headMesh.position.y = 0.5; this.head.add(headMesh);
    const torsoGeo = lathe(torsoRadius, 0.14, 0.94, D(32), D(56), (v) => bump(v, 0, 0.42, 0.4, 0.24, 0.04));
    const torsoMesh = new THREE.Mesh(torsoGeo, matTorso); torsoMesh.position.y = -0.3; this.torso.add(torsoMesh);
    this.pickables.push(headMesh, torsoMesh);

    const legGeo = organic(new THREE.CapsuleGeometry(0.16, 0.12, D(8), D(24)), (v) => {
      const k = 1 + 0.16 * Math.max(-v.y, 0) / 0.22; v.x *= k; v.z *= k * 1.06;          // stumpy, wider at the foot
      if (v.y < -0.17) v.y = -0.17 + (v.y + 0.17) * 0.45;
    });
    legGeo.translate(0, -0.2, 0);
    this.legs = [-1, 1].map((s) => {
      const g = new THREE.Group(); g.position.set(0.19 * s, 0.395, 0);
      g.add(new THREE.Mesh(legGeo, s < 0 ? matWhite : matBeige));
      this.squash.add(g); return g;
    });

    // The shoulder narrows at the wrist, then flares into a softly flattened mitten.
    const L = 0.67, smax = (p, q, k) => { const h = Math.max(k - Math.abs(p - q), 0) / k; return Math.max(p, q) + h * h * k * 0.25; };
    const paddle = organic(new THREE.CapsuleGeometry(0.1, 0.42, D(18), D(32), 28), (v) => {
      const t = clamp01((0.31 - v.y) / 0.62), l = Math.hypot(v.x, v.z) || 1;                 // 0 shoulder .. 1 fingertip
      const arm = t < 0.14 ? 0.092 * Math.sqrt(Math.max(1 - ((0.14 - t) / 0.14) ** 2, 0)) : 0.092 - 0.012 * clamp01((t - 0.14) / 0.5);
      const u = (t - 0.755) / 0.245, mit = Math.abs(u) < 1 ? 0.148 * Math.pow(1 - u * u, 0.43) : 0;
      const r = t > 0.9995 ? 0 : smax(t > 0.86 ? 0 : arm, mit, 0.05);
      v.x *= r / l; v.z *= (r / l) * (1 - 0.24 * smooth(0.5, 0.72, t)); v.y = -t * L;
    });
    // A rounded thumb curls over the pen. Merge it so both hands still share one mesh per arm.
    const thumb = organic(new THREE.SphereGeometry(1, D(22), D(16)));
    // For the card, bend the elbow and roll the thumb towards the camera. The
    // palm stays behind the paper; the DOM mask follows the projecting pad.
    const grip = new THREE.Vector3(0.035, -0.56, 0.125);
    const pad = thumb.clone().scale(0.082, 0.102, 0.083).translate(...grip.toArray());
    const bent = paddle.clone(), pos = bent.attributes.position;
    for (let i = 0; i < pos.count; i++) {
      const t = -pos.getY(i) / L, bend = Math.sin(Math.PI * smooth(0, 0.84, t));
      pos.setX(i, pos.getX(i) * (1.1 + 0.16 * bend) - 0.075 * bend);
    }
    bent.computeVertexNormals();
    thumb.scale(0.103, 0.072, 0.078).rotateZ(-0.66).translate(0.132, -0.49, 0.058);
    const armGeo = mergeGeometries([paddle, thumb]);
    this.armL = new THREE.Group(); this.armL.name = 'leftArm'; this.armL.position.set(-0.315, 0.46, 0);
    this.armR = new THREE.Group(); this.armR.name = 'rightArm'; this.armR.position.set(0.315, 0.46, 0); this.armR.rotation.order = 'XZY';   // twist (y) first, about the arm's own axis
    const handL = new THREE.Mesh(armGeo, matWhite); handL.scale.x = -1;                      // mirrored: both thumbs point away from the body
    const reachGeo = armGeo.clone(), pinch = mergeGeometries([bent, pad]);
    for (const key of ['position', 'normal']) reachGeo.morphAttributes[key] = [pinch.attributes[key]];
    this.handR = new THREE.Mesh(reachGeo, matBeige);
    this.armL.add(handL); this.armR.add(this.handR);
    this.torso.add(this.armL, this.armR);
    this.hand = new THREE.Object3D(); this.hand.position.copy(grip); this.armR.add(this.hand);   // grip inside the mitten (approval card)
    this.handL = new THREE.Object3D(); this.handL.position.set(-grip.x, grip.y, grip.z); this.armL.add(this.handL);   // the credits sign

    // --- eyes: glossy obsidian beads. True spheres sunk a third into the head, so they are round from every camera
    // angle and never coplanar with the skin; the catchlights are painted in view space (always toward the viewer).
    const ER = 0.07, eyeGeo = new THREE.SphereGeometry(1, D(28), D(20));
    // Black first, gloss second: no specular or environment reflection at all (a mirror ball turns the studio lights into
    // a grey chrome eye); the gloss is the two painted catchlights plus a faint cool rim, identical in every act.
    const eyeMat = new THREE.MeshPhysicalMaterial({ color: OBSIDIAN, roughness: 0.6, specularIntensity: 0, envMapIntensity: 0 });
    eyeMat.onBeforeCompile = (sh) => {
      sh.fragmentShader = sh.fragmentShader.replace('#include <emissivemap_fragment>', /* glsl */ `#include <emissivemap_fragment>
      { vec2 q = normal.xy;
        float c1 = 1.0 - smoothstep(0.2, 0.26, length(q - vec2(-0.34, 0.4)));
        float c2 = 1.0 - smoothstep(0.075, 0.115, length(q - vec2(0.33, -0.35)));
        totalEmissiveRadiance += vec3(3.2) * max(c1, c2 * 0.9);
        totalEmissiveRadiance += vec3(0.012, 0.02, 0.045) * pow(1.0 - saturate(normal.z), 3.0);
        diffuseColor.rgb *= 0.25; }`);
    };
    const lineMat = new THREE.MeshBasicMaterial({ color: preTone('#33221E') }), arcMat = new THREE.MeshBasicMaterial({ color: 0x000000 });   // closed-eye arcs: as black as the beads
    const arcGeo = new THREE.TorusGeometry(0.072, 0.021, 10, D(24), Math.PI); arcGeo.translate(0, -0.03, 0);
    const browGeo = new THREE.CapsuleGeometry(0.019, 0.125, 4, D(10)); browGeo.rotateZ(Math.PI / 2);
    const aim = new THREE.Object3D(), out = new THREE.Vector3();
    this.eyes = [-1, 1].map((s) => {
      const x = 0.262 * s, y = -0.055, z = Math.sqrt(headRadius(y) ** 2 - x * x);
      out.set(x, y, z).normalize();
      const ball = new THREE.Mesh(eyeGeo, eyeMat); ball.name = s < 0 ? 'leftEye' : 'rightEye';
      const home = new THREE.Vector3(x, 0.5 + y, z).addScaledVector(out, ER * 0.1);       // centre just outside the skin: the outline is the bead's own limb, a circle
      ball.position.copy(home); ball.scale.setScalar(ER);
      aim.position.set(x, 0.5 + y, z); aim.lookAt(x * 2, 0.5 + y * 2, z * 2);
      // closed-eye mark: one bold arc, a smile-shaped lash line when asleep or blinking, flipped to ^ when happy
      const arc = new THREE.Mesh(arcGeo, arcMat); arc.position.set(x, 0.5 + y, z).addScaledVector(out, 0.014); arc.quaternion.copy(aim.quaternion); arc.visible = false;
      const brow = new THREE.Mesh(browGeo, lineMat); brow.quaternion.copy(aim.quaternion); brow.visible = false;
      this.head.add(ball, arc, brow);
      return { s, ball, arc, brow, home, out: out.clone(), q: aim.quaternion.clone(), top: new THREE.Vector3(x, 0.5 + y, z) };
    });

    // --- accessories ------------------------------------------------------------------------
    this.socket = new THREE.Group(); this.socket.name = 'accessorySocket'; this.socket.position.y = 0.5;
    this.head.add(this.socket);
    this.#buildHeadphones(D); this.#buildGlasses(D); this.#buildMask(D); this.#buildStylus(D); this.#buildRings(); this.#buildZzz(); this.#buildPacks(D); this.#buildFx();

    // --- springs ----------------------------------------------------------------------------
    this.pos = new Spring3(0, 0, 0, 70, 13);
    this.yaw = new Spring(0, 60, 12); this.spin = new Spring(0, 36, 8.5); this.scale = new Spring(1, 90, 15);
    this.sq = new Spring(1, 260, 13);
    this.headYaw = new Spring(0, 110, 13); this.headPitch = new Spring(0, 110, 13); this.headRoll = new Spring(0, 90, 10);
    this.bodyYaw = new Spring(0, 55, 10); this.bodyPitch = new Spring(0, 55, 10);
    this.aRx = new Spring(0, 85, 8.5); this.aRz = new Spring(0.42, 85, 8.5);
    this.aLx = new Spring(0, 85, 8.5); this.aLz = new Spring(-0.42, 85, 8.5);
    this.lookX = new Spring(0, 170, 17); this.lookY = new Spring(0, 170, 17); this.eyeOpen = new Spring(1, 900, 46);
    this.browTilt = new Spring(0, 160, 16); this.browY = new Spring(0.09, 160, 16); this.pb = new Spring(0, 260, 9); this.lean = new Spring(0, 90, 13);   // pb: headphones bounce; lean: tilt into a flight
    this.float = new Spring(0, 40, 9); this.roll = new Spring(0, 45, 10);
    this.legSwing = new Spring(0, 50, 6); this.twR = new Spring(0, 90, 12);   // twR: twist of the right arm about its own axis (palm-out wave)
    this.w = { reach: new Spring(0, 110, 18), phones: new Spring(1, 180, 14), glasses: new Spring(0, 180, 14), stylus: new Spring(0, 180, 14),
      rings: new Spring(0, 60, 12), zz: new Spring(0, 60, 12), mask: new Spring(0, 180, 14), brow: new Spring(0, 200, 18), stylusL: new Spring(0, 180, 14),
      student: new Spring(0, 170, 12), vex: new Spring(0, 170, 12), dev: new Spring(0, 170, 12) };
    this.springs = [this.yaw, this.spin, this.scale, this.sq, this.headYaw, this.headPitch, this.headRoll, this.bodyYaw,
      this.bodyPitch, this.aRx, this.aRz, this.aLx, this.aLz, this.lookX, this.lookY, this.eyeOpen, this.browTilt, this.browY, this.pb, this.lean, this.float, this.roll,
      this.legSwing, this.twR, ...Object.values(this.w)];
    this.hopY = 0; this.hopV = 0; this.hopPhase = 0; this.hopT = 0;
    this.blinkAt = 2.5; this.blinkT = 0; this.happyT = 0; this.penHand = 1; this.talking = false; this.pack = null; this.sqBias = 0; this.leanBias = 0; this.prevVy = 0;
    this.tipWorld = new THREE.Vector3(); this.handWorld = new THREE.Vector3(); this.handLWorld = new THREE.Vector3();
    this.idleT = -1; this.danceT = 0;                 // idle: seconds into the stretch / look-around loop (-1 = off); dance: seconds left
  }

  #buildHeadphones(D) {
    const navy = new THREE.MeshPhysicalMaterial({ color: NAVY, roughness: 0.42, clearcoat: 0.35, clearcoatRoughness: 0.3, emissive: '#2F4FA6', emissiveIntensity: 0 });
    this.navy = navy; this.navyRim = { value: new THREE.Color() };
    navy.onBeforeCompile = (sh) => {
      sh.uniforms.uNavyRim = this.navyRim;
      sh.fragmentShader = sh.fragmentShader.replace('#include <common>', '#include <common>\nuniform vec3 uNavyRim;')
        .replace('#include <emissivemap_fragment>', '#include <emissivemap_fragment>\ntotalEmissiveRadiance += uNavyRim * pow(1.0 - saturate(dot(normalize(vViewPosition), normal)), 2.0);');
    };
    const parts = [];
    const bandGeo = new THREE.TorusGeometry(0.735, 0.06, D(12), D(48), Math.PI);
    bandGeo.scale(1, 0.86, 1.8); bandGeo.translate(0, -0.03, 0); parts.push(bandGeo);
    const puck = [[0, -0.1], [0.19, -0.1], [0.232, -0.07], [0.245, 0], [0.228, 0.07], [0.17, 0.11], [0, 0.12]]
      .map(([r, y]) => new THREE.Vector2(r, y));
    const profile = new THREE.SplineCurve(puck).getPoints(D(28));
    profile.forEach((q, i) => { q.x = i && i < profile.length - 1 ? Math.max(q.x, 0.001) : 0; });
    for (const s of [-1, 1]) {
      const cup = new THREE.LatheGeometry(profile, D(40)); cup.rotateZ((-Math.PI / 2) * s); cup.translate(0.745 * s, -0.03, 0); parts.push(cup);
      const pad = new THREE.TorusGeometry(0.17, 0.07, D(10), D(30)); pad.rotateY(Math.PI / 2); pad.translate(0.655 * s, -0.03, 0); parts.push(pad);
    }
    this.phones = new THREE.Group();
    this.phones.add(new THREE.Mesh(mergeGeometries(parts), navy));
    // lighter ring accent on each cup; it lights up in music mode
    this.ringMat = new THREE.MeshStandardMaterial({ color: '#97A3BF', roughness: 0.35, metalness: 0.3, emissive: preTone(GLOW), emissiveIntensity: 0 });
    const rings = [-1, 1].map((s) => { const g = new THREE.TorusGeometry(0.14, 0.018, 8, D(36)); g.rotateY(Math.PI / 2); g.translate(0.855 * s, -0.03, 0); return g; });
    this.phones.add(new THREE.Mesh(mergeGeometries(rings), this.ringMat));
    this.socket.add(this.phones);
  }

  #buildGlasses(D) {
    const frame = new THREE.MeshPhysicalMaterial({ color: '#141C33', roughness: 0.18, clearcoat: 1, clearcoatRoughness: 0.08 });
    const lens = new THREE.MeshBasicMaterial({ color: preTone('#CFE4FF'), transparent: true, opacity: 0.04, depthWrite: false });   // a faint tint only: the eyes stay black behind it
    const g = new THREE.Group(), parts = [];
    const z = Math.sqrt(headRadius(-0.055) ** 2 - 0.262 ** 2) + 0.035;
    for (const s of [-1, 1]) {
      const rim = new THREE.TorusGeometry(0.14, 0.033, D(12), D(36)); rim.rotateY(0.4 * s); rim.translate(0.255 * s, -0.055, z); parts.push(rim);
      const disc = new THREE.Mesh(new THREE.CircleGeometry(0.13, D(28)), lens); disc.rotation.y = 0.4 * s; disc.position.set(0.255 * s, -0.055, z); g.add(disc);
    }
    const bridge = new THREE.TorusGeometry(0.105, 0.026, 8, D(16), Math.PI); bridge.scale(1, 0.5, 1); bridge.translate(0, -0.05, z + 0.06); parts.push(bridge);
    for (const s of [-1, 1]) {                       // temple arms: from the rim back to the ear pad
      const a = new THREE.Vector3(0.375 * s, -0.04, z - 0.045), b = new THREE.Vector3(0.6 * s, -0.035, 0.17), arm = new THREE.CylinderGeometry(0.016, 0.016, a.distanceTo(b), 6);
      arm.applyQuaternion(new THREE.Quaternion().setFromUnitVectors(new THREE.Vector3(0, 1, 0), b.clone().sub(a).normalize())); arm.translate((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2); parts.push(arm);
    }
    g.add(new THREE.Mesh(mergeGeometries(parts), frame));
    // glint: a four-point sparkle on the lens
    const star = new THREE.Shape();
    for (let i = 0; i < 8; i++) { const a = (i / 8) * Math.PI * 2, r = i % 2 ? 0.012 : 0.06; star[i ? 'lineTo' : 'moveTo'](Math.cos(a) * r, Math.sin(a) * r); }
    this.glint = glow(new THREE.Mesh(new THREE.ShapeGeometry(star), new THREE.MeshBasicMaterial({ color: new THREE.Color(3, 3, 3) })));
    this.glint.position.set(-0.47, 0.11, z + 0.03);
    g.add(this.glint);
    this.glasses = g; this.socket.add(g);
  }

  #buildMask(D) {
    // sleep-mask blindfold: BroBuddy cannot see what you type on the phone. The band is lofted from the
    // head's own surface (pillow profile, both long edges tucked just under the skin), so its outline
    // against the face is one smooth curve.
    const cols = D(72), rows = 12, y0 = -0.15, y1 = 0.065, span = 1.28, pos = [], idx = [], v = new THREE.Vector3();
    for (let j = 0; j <= rows; j++) for (let i = 0; i <= cols; i++) {
      const u = j / rows, a = (i / cols * 2 - 1) * span, end = 1 - smooth(0.8, 1, Math.abs(a) / span);   // both ends dive under the ear pads
      headPoint(y0 + (y1 - y0) * u, a, 0.042 * Math.sqrt(Math.sin(Math.PI * u)) * end - 0.008, v);
      pos.push(v.x, v.y + 0.055, v.z);
    }
    for (let j = 0; j < rows; j++) for (let i = 0; i < cols; i++) { const a = j * (cols + 1) + i, c = a + cols + 1; idx.push(a, a + 1, c, a + 1, c + 1, c); }
    const geo = new THREE.BufferGeometry();
    geo.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3)); geo.setIndex(idx); geo.computeVertexNormals();
    this.mask = new THREE.Mesh(geo, new THREE.MeshPhysicalMaterial({ color: ACCENT_ALBEDO, roughness: 0.5, clearcoat: 0.3, clearcoatRoughness: 0.4 }));
    this.mask.position.y = -0.055;
    const lash = new THREE.MeshBasicMaterial({ color: preTone('#FFFFFF', 1, 0.3) });
    for (const s of [-1, 1]) {                       // two stitched closed eyes
      const arc = new THREE.Mesh(new THREE.TorusGeometry(0.05, 0.011, 6, D(16), Math.PI), lash);
      const a = Math.asin(0.262 / headRadius(-0.055)) * s;
      headPoint(-0.055, a, 0.04, arc.position); arc.position.y += 0.055 + 0.02;
      arc.rotation.set(0, a, Math.PI); this.mask.add(arc);
    }
    this.socket.add(this.mask);
  }

  #buildStylus(D) {
    // a tiny pen gripped in the mitten: it crosses the fist at an angle, the cap pokes out behind the thumb.
    // One per hand, so BroBuddy can reach a control from whichever side leaves it in the clear.
    const barrel = new THREE.MeshPhysicalMaterial({ color: NAVY, roughness: 0.3, clearcoat: 0.7 }), ring = new THREE.MeshPhysicalMaterial({ color: '#FFFFFF', roughness: 0.3 });
    const capMat = new THREE.MeshPhysicalMaterial({ color: ACCENT_ALBEDO, roughness: 0.25, clearcoat: 0.8 });
    this.tipMat = new THREE.MeshBasicMaterial({ color: preTone(GLOW) });
    const bodyGeo = new THREE.CapsuleGeometry(0.034, 0.34, 6, D(14)), nibGeo = new THREE.ConeGeometry(0.034, 0.1, D(14)), bandGeo = new THREE.CylinderGeometry(0.038, 0.038, 0.05, D(16)), capGeo = new THREE.SphereGeometry(0.04, D(14), D(10));
    const make = (arm, side) => {
      const g = new THREE.Group(); g.position.set(0, -0.49, 0.094); g.rotation.set(0.3, 0, -0.5 * side);   // lies across the palm under the thumb, nib down toward the page
      const body = new THREE.Mesh(bodyGeo, barrel);
      const nib = glow(new THREE.Mesh(nibGeo, this.tipMat)); nib.rotation.x = Math.PI; nib.position.y = -0.25;
      const band = new THREE.Mesh(bandGeo, ring); band.position.y = -0.17;
      const cap = new THREE.Mesh(capGeo, capMat); cap.position.y = 0.205;
      g.add(body, nib, band, cap);
      // where the nib is when the pen is fully out (it pops in on a spring, so the scaled group cannot be asked)
      const tip = new THREE.Object3D(); tip.position.set(0, -0.3 * 1.3, 0).applyEuler(g.rotation).add(g.position);
      arm.add(g, tip);
      return [g, tip];
    };
    [this.stylus, this.tip] = make(this.armR, 1); [this.stylusL, this.tipL] = make(this.armL, -1);
  }

  #buildRings() {
    const geo = new THREE.TorusGeometry(1, 0.014, 6, 72);
    this.rings = [0, 1, 2].map(() => {
      const m = glow(new THREE.Mesh(geo, new THREE.MeshBasicMaterial({ color: preTone(GLOW), transparent: true, depthWrite: false })));
      m.position.z = -0.12; this.socket.add(m); return m;
    });
  }

  #buildZzz() {
    const tex = canvasTexture(128, 128, (c) => {
      c.font = `800 110px ${HEAD_FONT}`; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillStyle = '#fff'; c.fillText('z', 64, 58);
    });
    this.zzz = [0, 1, 2].map(() => {
      const s = new THREE.Sprite(new THREE.SpriteMaterial({ map: tex, color: preTone(GLOW), transparent: true, depthWrite: false }));
      this.root.add(s); return s;
    });
  }

  /** .buddy pack accessories for the sandbox: a mortarboard, a robot antenna with a gear, a floating code tag. */
  #buildPacks(D) {
    const navy = new THREE.MeshPhysicalMaterial({ color: '#141C33', roughness: 0.4, clearcoat: 0.4 }), accent = new THREE.MeshPhysicalMaterial({ color: ACCENT_ALBEDO, roughness: 0.25, clearcoat: 0.8 });
    const steel = new THREE.MeshPhysicalMaterial({ color: '#AEB7C9', metalness: 0.9, roughness: 0.28 });
    const top = 0.68;                                   // just above the headband
    const student = new THREE.Group(); student.position.y = top;
    const skull = new THREE.CylinderGeometry(0.3, 0.34, 0.16, D(28)); skull.translate(0, 0.02, 0);
    const board = new THREE.BoxGeometry(0.92, 0.045, 0.92); board.rotateY(Math.PI / 4); board.translate(0, 0.12, 0);
    student.add(new THREE.Mesh(mergeGeometries([skull, board]), navy));
    const cord = new THREE.CylinderGeometry(0.012, 0.012, 0.3, 6); cord.translate(0.46, -0.03, 0.18);
    const tuft = new THREE.SphereGeometry(0.05, D(12), D(8)); tuft.scale(1, 1.5, 1); tuft.translate(0.46, -0.2, 0.18);
    const knob = new THREE.SphereGeometry(0.04, D(12), D(8)); knob.translate(0, 0.15, 0);
    student.add(new THREE.Mesh(mergeGeometries([cord, tuft, knob]), accent)); student.rotation.set(-0.08, 0, 0.06);
    const vex = new THREE.Group(); vex.position.y = top - 0.05;
    const mast = new THREE.CylinderGeometry(0.02, 0.028, 0.34, 8); mast.translate(0, 0.17, 0);
    const teeth = [new THREE.TorusGeometry(0.15, 0.05, 8, D(28))];
    for (let i = 0; i < 8; i++) { const b = new THREE.BoxGeometry(0.075, 0.09, 0.09); b.translate(0, 0.21, 0); b.rotateZ((i / 8) * Math.PI * 2); teeth.push(b); }
    this.gear = new THREE.Mesh(mergeGeometries(teeth), accent); this.gear.position.set(-1.12, -0.5, 0.3); this.gear.scale.setScalar(1.25);
    vex.add(new THREE.Mesh(mast, steel), this.gear);
    const bulb = glow(new THREE.Mesh(new THREE.SphereGeometry(0.06, D(14), D(10)), new THREE.MeshBasicMaterial({ color: preTone('#FF4B4B') }))); bulb.position.y = 0.37; vex.add(bulb);
    const dev = new THREE.Sprite(new THREE.SpriteMaterial({ color: preTone(ACCENT), transparent: true, depthWrite: false, map: canvasTexture(256, 128, (c) => {
      c.font = `800 92px ${HEAD_FONT}`; c.textAlign = 'center'; c.textBaseline = 'middle'; c.fillStyle = '#fff'; c.fillText('</>', 128, 66);
    }) }));
    dev.position.set(1.02, 0.62, 0.3);
    this.packs = { student, vex, dev };
    for (const g of Object.values(this.packs)) { g.visible = false; this.socket.add(g); }
  }

  #buildFx() {
    // soft contact shadow: drawn by the floor shader (world.js) from this ellipse, see `shadow` in update()
    this.shadow = new THREE.Vector4(0, 0, 1, 1); this.shadowAlpha = 0.85;      // x, z, half-width, half-depth

    // click burst: 30 instanced stars
    const star = new THREE.Shape();
    for (let i = 0; i < 10; i++) { const a = (i / 10) * Math.PI * 2 + Math.PI / 2, r = i % 2 ? 0.042 : 0.1; star[i ? 'lineTo' : 'moveTo'](Math.cos(a) * r, Math.sin(a) * r); }
    const geo = new THREE.ExtrudeGeometry(star, { depth: 0.03, bevelEnabled: true, bevelThickness: 0.008, bevelSize: 0.008, bevelSegments: 1 });
    geo.center();
    const N = 30;
    this.stars = glow(new THREE.InstancedMesh(geo, new THREE.MeshBasicMaterial(), N));
    this.stars.frustumCulled = false;
    const tints = [preTone('#FFC94A'), preTone(GLOW), preTone('#FFFFFF', 1, 0.4)];
    this.starState = Array.from({ length: N }, (_, i) => {
      this.stars.setColorAt(i, tints[i % 3]);
      return { p: new THREE.Vector3(), v: new THREE.Vector3(), life: 0, axis: new THREE.Vector3(), w: 0 };
    });
    this.starsAlive = false;
    this.rand = rng(7);
    this.fx.add(this.stars);
    this.#writeStars();
  }

  setPose(name) { if (POSES[name]) this.pose = name; }
  /** Sandbox .buddy pack: 'student' | 'vex' | 'dev' | null. */
  setPack(name) { this.pack = this.packs[name] ? name : null; }
  /** Happy ^ ^ eyes for a moment (click, pet, approval). */
  smile(sec = 1.1) { this.happyT = Math.max(this.happyT, sec); }

  /** Click/tap: squash 0.78 -> stretch 1.18 hop, damped landing, 360° spin, star burst. */
  hop() {
    if (this.hopPhase) return;
    this.hopPhase = 1; this.hopT = 0; this.sq.t = 0.78; this.smile();
  }
  /** Petting: a happy wiggle (no hop, so it can repeat while the pointer strokes him). */
  pet() { this.smile(1.4); this.headRoll.v += (this.rand() < 0.5 ? -1 : 1) * 2.4; this.sq.v -= 1.3; this.pb.v -= 0.5; }
  /** The "bro" easter egg: a little dance with a spin. */
  dance(sec = 4) { this.danceT = sec; this.spin.t = Math.PI * 2; this.smile(sec); }

  /** Star burst, from BroBuddy's chest or from `at` (world space). */
  burst(at = null) {
    const r = this.rand, o = this.root.position, s = at ? 1 : this.root.scale.x;
    for (const st of this.starState) {
      const a = r() * Math.PI * 2, e = 0.15 + r() * 1.2, sp = (2.4 + r() * 3.4) * s;
      st.v.set(Math.cos(a) * Math.cos(e) * sp, Math.sin(e) * sp + 1.2, Math.sin(a) * Math.cos(e) * sp * 0.8);
      if (at) st.p.copy(at); else st.p.set(o.x, o.y + 0.9 * s, o.z);
      st.p.addScaledVector(st.v, 0.05);
      st.axis.set(r() - 0.5, r() - 0.5, r() - 0.5).normalize(); st.w = 4 + r() * 9; st.life = 0.75 + r() * 0.35; st.size = (0.5 + r() * 0.7) * s;
    }
    this.starsAlive = true;
  }

  #writeStars(dt = 0) {
    const m = _m, q = _q, sc = _s; let alive = false;
    this.starState.forEach((st, i) => {
      if (st.life > 0) {
        alive = true; st.life -= dt;
        st.v.y -= 7.5 * dt; st.v.multiplyScalar(1 - Math.min(1.8 * dt, 1)); st.p.addScaledVector(st.v, dt);
        const k = Math.sin(clamp01(st.life / 0.9) * Math.PI * 0.5) * st.size;
        q.setFromAxisAngle(st.axis, st.life * st.w); sc.setScalar(Math.max(k, 0));
      } else sc.setScalar(0);
      m.compose(st.p, q, sc); this.stars.setMatrixAt(i, m);
    });
    this.stars.instanceMatrix.needsUpdate = true;
    this.starsAlive = alive;
  }

  /** look: cursor direction in -1..1 relative to BroBuddy on screen. */
  update(dt, t, look) {
    const p = POSES[this.pose], w = this.w;
    const left = p.sided && this.penHand < 0, hyaw = left ? -p.hyaw : p.hyaw;
    let aRx = left ? p.aL[0] : p.aR[0], aRz = left ? -p.aL[1] : p.aR[1], aLx = left ? p.aR[0] : p.aL[0], aLz = left ? -p.aR[1] : p.aL[1], hr = p.hr, hp = p.hp, sqT = 1 + Math.sin(t * 2.1) * 0.012, bob = 0;
    if (this.pose === 'shield') { aRx += Math.sin(t * 3) * 0.04; aLx += Math.sin(t * 3 + 1) * 0.04; }
    if (this.pose === 'wave') { aRz += Math.sin(t * 9) * 0.24; hr += Math.sin(t * 9 + 0.6) * 0.035; }
    else if (this.pose === 'bye') { aRz += Math.sin(t * 8) * 0.32; hr += Math.sin(t * 8 + 0.6) * 0.04; }   // goodbye: a bigger, palm-out wave
    else if (this.pose === 'headphones') {
      const beat = Math.sin(t * Math.PI * 3.8);
      hp += beat * 0.1; hr += Math.sin(t * Math.PI * 1.9) * 0.08; aRz += beat * 0.16; aLz -= beat * 0.16; sqT = 1 - Math.max(beat, 0) * 0.04;
    } else if (this.pose === 'sleep') sqT = 1 + Math.sin(t * 1.3) * 0.03;                 // slow breathing, resting on the floor
    if (this.flying) bob += Math.sin(t * 2.6) * 0.03;
    let lkx = look.x, lky = look.y, yawn = false;
    if (this.danceT > 0) {                            // "bro": bounce on the beat, mittens pump in turn
      this.danceT -= dt;
      const beat = Math.sin(t * Math.PI * 4.4);
      hp += beat * 0.1; hr = Math.sin(t * Math.PI * 2.2) * 0.22; aRz = beat > 0 ? 0.5 + beat * 1.75 : 0.5; aLz = beat < 0 ? -0.5 + beat * 1.75 : -0.5; aRx = aLx = -0.55;   // raise-the-roof, one mitten at a time
      sqT = 1 - Math.abs(beat) * 0.06; bob += Math.abs(beat) * 0.07;
    } else if (this.idleT >= 0 && !p.stylus && p.eyes === 'open' && !this.flying) {
      // nobody around: a big stretch with a yawn, then a slow look round, then back to waiting
      const k = this.idleT % 10;
      if (k < 2.4) {
        const u = Math.sin(Math.PI * clamp01(k / 2.4));
        aRz = lerp(aRz, 2.2, u); aLz = lerp(aLz, -2.2, u); aRx = lerp(aRx, -0.6, u); aLx = lerp(aLx, -0.6, u);   // up and forward: clear of the ear cups
        hp -= 0.28 * u; sqT += 0.07 * u; yawn = u > 0.35;
      } else if (k > 3 && k < 7.5) { const u = (k - 3) / 4.5; lkx = Math.sin(u * Math.PI * 2) * 0.95; lky = 0.25 * Math.sin(u * Math.PI * 4); }
    }

    // follow-through: the arms lag behind whatever the head and body just did
    const vel = this.pos.v, drag = clampAbs(vel.x * 0.07 + this.headYaw.v * 0.05 + this.spin.v * 0.035, 0.7);
    const lift = clampAbs(-(vel.y + this.hopV) * 0.07, 0.8);
    this.aRz.t = aRz - drag + lift; this.aLz.t = aLz - drag - lift;
    const ay = vel.y + this.hopV; this.pb.v -= clampAbs((ay - this.prevVy) * 0.2, 1.2); this.prevVy = ay;   // headphones lag behind every jolt
    this.aRx.t = aRx + clampAbs(vel.z * 0.07 + this.headPitch.v * 0.05, 0.6); this.aLx.t = aLx + clampAbs(vel.z * 0.07 + this.headPitch.v * 0.05, 0.6);

    const asleep = p.eyes === 'closed';
    // The gaze leads while flying and drawing; don't add a second full turn on top of the body yaw.
    const turn = this.pose === 'point' || this.pose === 'fly' ? 0.2 : 0.42;
    this.headYaw.t = hyaw + (asleep ? 0 : lkx * turn); this.headPitch.t = hp - (asleep ? 0 : lky * 0.24); this.headRoll.t = hr;
    this.bodyYaw.t = asleep ? 0 : lkx * 0.16; this.bodyPitch.t = p.bp;
    this.lookX.t = lkx; this.lookY.t = lky;
    this.float.t = p.fl; this.roll.t = p.roll;
    w.reach.t = this.pose === 'hold' ? 1 : 0;
    w.phones.t = p.phones; w.glasses.t = Math.max(p.glasses, this.pack === 'dev' ? 1 : 0); w.stylus.t = p.stylus && !left ? 1 : 0; w.stylusL.t = p.stylus && left ? 1 : 0; w.rings.t = Math.max(p.rings, this.talking || this.danceT > 0 ? 1 : 0); w.zz.t = p.zz; w.mask.t = p.mask;
    w.brow.t = p.brow; this.browTilt.t = p.browTilt; this.browY.t = p.browY;
    w.student.t = this.pack === 'student' ? 1 : 0; w.vex.t = this.pack === 'vex' ? 1 : 0; w.dev.t = this.pack === 'dev' ? 1 : 0;
    if (this.talking) hp += Math.sin(t * 11) * 0.03;
    this.legSwing.t = p.legs || (this.flying ? 0.35 + Math.sin(t * 2.6) * 0.12 : 0);

    // blink every 3-5 s; expressions swap the bead for an arc, they never squash it
    this.blinkAt -= dt;
    if (this.blinkAt < 0) { this.blinkT = 0.13; this.blinkAt = 3 + this.rand() * 2; }
    this.blinkT -= dt; this.happyT -= dt;
    const mood = p.eyes !== 'open' ? p.eyes : this.happyT > 0 ? 'happy' : this.blinkT > 0 || yawn ? 'closed' : 'open';
    this.eyeOpen.t = mood === 'open' ? 1 : 0;

    // hop state machine: anticipation squash -> ballistic stretch -> damped landing
    if (this.hopPhase === 1) {
      this.hopT += dt;
      if (this.hopT > 0.13) { this.hopPhase = 2; this.hopV = 4.3; this.sq.t = 1.18; this.burst(); }   // straight up: the face stays to the camera
    } else if (this.hopPhase === 2) {
      this.hopV -= 16 * dt; this.hopY += this.hopV * dt;
      if (this.hopV < 0) this.sq.t = 1.06;
      if (this.hopY <= 0) { this.hopY = 0; this.hopV = 0; this.hopPhase = 0; this.sq.v -= 5.5; }
    }
    if (!this.hopPhase) this.sq.t = sqT + this.sqBias;
    this.sqBias = 0;
    if (this.spin.t > 6 && Math.abs(this.spin.x - this.spin.t) < 0.002 && Math.abs(this.spin.v) < 0.01) this.spin.snap(0);

    // integrate (two substeps keep the stiff springs stable on slow frames)
    const h = dt / 2;
    for (let i = 0; i < 2; i++) { this.pos.step(h); for (const s of this.springs) s.step(h); }

    // apply to the rig
    const { root, squash, torso, head } = this, sc = Math.max(this.scale.x, 0.01);
    root.position.copy(this.pos.x); root.position.y += this.hopY * sc;
    this.lean.t = this.leanBias; this.leanBias = 0;
    root.rotation.set(clampAbs(vel.z * 0.05, 0.4), this.yaw.x + this.spin.x, clampAbs(-vel.x * 0.05, 0.4) + this.lean.x);
    root.scale.setScalar(sc);
    const s = Math.max(this.sq.x, 0.4), inv = 1 / Math.sqrt(s);
    squash.scale.set(inv, s, inv); squash.rotation.z = this.roll.x;
    squash.position.set(this.roll.x * 0.52, this.float.x + bob, 0);
    torso.rotation.set(this.bodyPitch.x, this.bodyYaw.x, 0);
    head.rotation.set(this.headPitch.x, this.headYaw.x - this.bodyYaw.x * 0.5, this.headRoll.x);
    this.handR.morphTargetInfluences[0] = clamp01(w.reach.x);
    this.armR.scale.y = 1 + w.reach.x * 0.28;
    this.twR.t = this.pose === 'bye' ? Math.PI : 0;     // thumb toward the head, flat mitten to the camera: an open wave, not a thumbs-up
    this.armR.rotation.set(this.aRx.x, this.twR.x, this.aRz.x); this.armL.rotation.set(this.aLx.x, 0, this.aLz.x);
    this.legs[0].rotation.x = -this.legSwing.x; this.legs[1].rotation.x = -this.legSwing.x * 0.8;
    this.legs[0].rotation.z = -this.legSwing.x * 0.5; this.legs[1].rotation.z = this.legSwing.x * 0.5;   // knees fall outward when sitting

    const lx = this.lookX.x, ly = this.lookY.x, eo = clamp01(this.eyeOpen.x), bw = clamp01(w.brow.x), masked = w.mask.x > 0.5;
    for (const e of this.eyes) {
      e.ball.visible = eo > 0.12 && !masked;
      e.ball.position.set(e.home.x + lx * 0.02, e.home.y + ly * 0.015, e.home.z);
      e.ball.scale.setScalar(0.07 * (0.6 + 0.4 * eo));                                   // uniform: always a circle
      e.arc.visible = eo < 0.5 && !masked;
      if (e.arc.visible) { e.arc.quaternion.copy(e.q); if (mood !== 'happy') e.arc.rotateZ(Math.PI); }
      e.brow.visible = bw > 0.05 && !masked;
      if (e.brow.visible) {
        e.brow.position.copy(e.top).addScaledVector(e.out, 0.085); e.brow.position.y += this.browY.x;
        e.brow.quaternion.copy(e.q); e.brow.rotateZ(e.s * this.browTilt.x); e.brow.scale.setScalar(bw);
      }
    }

    // accessories pop in and out on their springs
    const ph = clamp01(w.phones.x * 1.02);
    this.phones.visible = ph > 0.02; this.phones.scale.setScalar(Math.max(w.phones.x, 0.001)); this.phones.position.y = (1 - ph) * 0.5 + clampAbs(this.pb.x, 0.09);
    this.phones.rotation.x = clampAbs(this.pb.x, 0.09) * -0.8;
    for (const k of PACKS) { const g = this.packs[k], v = w[k].x; g.visible = v > 0.02; if (k === 'dev') g.scale.set(0.62 * v, 0.31 * v, 1); else g.scale.setScalar(Math.max(v, 0.001)); }
    this.gear.rotation.z = t * 1.4; this.packs.dev.position.y = 0.62 + Math.sin(t * 2.1) * 0.05;
    this.ringMat.emissiveIntensity = clamp01(w.rings.x) * (1.2 + 0.6 * Math.sin(t * Math.PI * 3.8));
    this.glasses.visible = w.glasses.x > 0.02; this.glasses.scale.setScalar(Math.max(w.glasses.x, 0.001));
    this.glint.scale.setScalar(0.3 + 0.3 * Math.abs(Math.sin(t * 2.2))); this.glint.rotation.z = t * 0.8;
    this.mask.visible = w.mask.x > 0.02; this.mask.scale.set(1, Math.max(w.mask.x, 0.001), 1);
    this.stylus.visible = w.stylus.x > 0.02; this.stylus.scale.setScalar(Math.max(w.stylus.x, 0.001) * 1.3);
    this.stylusL.visible = w.stylusL.x > 0.02; this.stylusL.scale.setScalar(Math.max(w.stylusL.x, 0.001) * 1.3);
    const rw = clamp01(w.rings.x);
    this.rings.forEach((r, i) => {
      const ph2 = (t * 0.55 + i / 3) % 1;
      r.visible = rw > 0.02; r.scale.setScalar(0.78 + ph2 * 0.95); r.material.opacity = (1 - ph2) * 0.9 * rw;
    });
    const zw = clamp01(w.zz.x);
    this.zzz.forEach((z, i) => {
      const ph2 = (t * 0.28 + i / 3) % 1;
      z.visible = zw > 0.02;
      z.position.set(-0.5 - ph2 * 0.55 + Math.sin(ph2 * 5 + i) * 0.04, 1.45 + ph2 * 1.0, 0.35);
      z.scale.setScalar((0.16 + ph2 * 0.26) * zw); z.material.opacity = Math.min(Math.sin(ph2 * Math.PI) * 2.6, 1) * zw;
    });

    // contact shadow follows the feet, softening with height
    // (a negative float is BroBuddy sitting down: full-strength shadow)
    const hgt = (this.hopY + Math.max(this.float.x, 0) + Math.max(root.position.y - this.hopY * sc, 0)) / Math.max(sc, 0.2);
    const sh = sc * (1.9 + hgt * 0.5);
    this.shadow.set(root.position.x + this.roll.x * 0.52 * sc, root.position.z, sh * 0.46, sh * 0.5);
    this.shadowAlpha = (0.85 - Math.min(this.float.x, 0)) / (1 + hgt * 1.4 + hgt * hgt * 1.2);   // high flights barely mark the floor

    if (this.starsAlive) this.#writeStars(dt);
    root.updateWorldMatrix(true, true); (left ? this.tipL : this.tip).getWorldPosition(this.tipWorld); this.hand.getWorldPosition(this.handWorld); this.handL.getWorldPosition(this.handLWorld);
  }

  /** Jump every spring to its target (reduced-motion stills). */
  settle() { this.pos.snap(); for (const s of this.springs) s.snap(); }
}

const _m = new THREE.Matrix4(), _q = new THREE.Quaternion(), _s = new THREE.Vector3();
const clampAbs = (x, m) => (x > m ? m : x < -m ? -m : x);
