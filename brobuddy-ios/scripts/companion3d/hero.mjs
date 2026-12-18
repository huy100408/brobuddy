// README / website hero: BroBuddy points at a dialog's Export button (ink ring + "Click Export"),
// the cursor comes in and clicks it, he cheers, swooshes off, swooshes back and points again.
// The loop starts and ends on the same pointing frame (no crossfade needed). Deterministic
// frames of the real companion page, then ffmpeg.
//   PLAYWRIGHT_DIR=... node render_frames.mjs hero.mjs 640
// Env: HERO_OUT (default <repo>/docs/assets), HERO_FRAMES (default a temp dir).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const here = path.dirname(new URL(import.meta.url).pathname);
const out = process.env.HERO_OUT || path.resolve(here, '../../../docs/assets');
const frames = process.env.HERO_FRAMES || fs.mkdtempSync(path.join(os.tmpdir(), 'brobuddy-hero-'));
// The stage is laid out in app points and shown zoomed in on the dialog, so he fills ~27% of the
// width at his real size next to a real-size button.
const FPS = 25, SIDE = 128, ZOOM = 2.4, VW = 640 / ZOOM, VH = 400 / ZOOM;
const ANCHOR = [0.184, 0.596], CLEAR = 6;  // CompanionDisplay.fallbackAnchors[-1], .clearance

// Export dialog (pt), its Export button and the ink ring around it: GuideInk.ring + squircle,
// drawn starting next to his hand.
const WIN = { x: 16, y: 18, w: 158, h: 96 };
const button = { x: WIN.x + WIN.w - 10 - 48, y: WIN.y + WIN.h - 10 - 20, w: 48, h: 20 };
const ringOf = (r) => {
  const k = 2 ** (1 / 4.5), w = r.w / 2, h = r.h / 2;
  const hw = Math.max(k * Math.max(w - 4, 0) + 2, w + 3, 10), hh = Math.max(k * Math.max(h - 4, 0) + 2, h + 3, 10);
  return { x: r.x + w - hw, y: r.y + h - hh, w: hw * 2, h: hh * 2 };
};
const ring = ringOf(button);
const ink = (() => {
  const cx = button.x + button.w / 2, cy = button.y + button.h / 2, e = 2 / 4.5, pts = [];
  for (let i = 0; i <= 97; i++) {
    const t = i / 90, a = t * 2 * Math.PI - 0.6, c = Math.cos(a), s = Math.sin(a);
    const wob = 1 + 0.015 * Math.sin(3 * a + 1) + 0.008 * Math.sin(5 * a) + (1.5 * Math.max(t - 0.85, 0) / 0.23) / Math.max(ring.w, ring.h) * 2;
    pts.push(`${(cx + ring.w / 2 * wob * Math.sign(c) * Math.abs(c) ** e).toFixed(2)},${(cy + ring.h / 2 * wob * Math.sign(s) * Math.abs(s) ** e).toFixed(2)}`);
  }
  return 'M' + pts.join('L');
})();
// Stand right of the button, mitten tip CLEAR pt outside the ring (CompanionDisplay.pointing).
const tip = { x: ring.x + ring.w + CLEAR, y: button.y + button.h / 2 };
const landing = { x: tip.x - ANCHOR[0] * SIDE, y: tip.y - ANCHOR[1] * SIDE };
// He leaves up and to the right and comes back the same way.
const offOut = { x: VW + 6, y: -SIDE * 0.85 }, offIn = { x: VW - 4, y: -SIDE * 0.9 };
// The cursor comes down from the top straight-ish to Export (a gentle arc, clear of Cancel and of
// the label under the button), and leaves off the bottom edge once the label is gone.
const click = { x: button.x + button.w * 0.5, y: button.y + button.h * 0.86 }, curFrom = { x: 60, y: -22 }, curTo = { x: 70, y: VH + 4 };
const curCtl = { x: 130, y: 30 };

// Four-point sparkle, unit size.
const star = 'M0,-1 C.12,-.12 .12,-.12 1,0 C.12,.12 .12,.12 0,1 C-.12,.12 -.12,.12 -1,0 C-.12,-.12 -.12,-.12 0,-1Z';
// Below and right of the button (degrees, y down): clear of the dialog's text.
const SPARKS = [[8, 0.9], [52, 1.1], [98, 0.85], [142, 1]];

const STAGE = `<!doctype html><html><head><meta charset="utf-8"><style>
*{box-sizing:border-box}html,body{margin:0;width:640px;height:400px;overflow:hidden;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif}
#z{position:absolute;left:0;top:0;width:${VW}px;height:${VH}px;transform:scale(${ZOOM});transform-origin:0 0;overflow:hidden;
  background:radial-gradient(120% 100% at 15% 0%,#F4F9FF 0%,#CBE4FF 72%,#B7D8FB 100%)}
.win{position:absolute;left:${WIN.x}px;top:${WIN.y}px;width:${WIN.w}px;height:${WIN.h}px;border-radius:9px;background:#fff;overflow:hidden;
  box-shadow:0 0 0 .5px rgba(11,18,33,.18),0 10px 24px rgba(11,18,33,.16),0 2px 5px rgba(11,18,33,.08)}
.bar{height:20px;display:flex;align-items:center;padding:0 8px;gap:4.5px}
.bar i{width:7.5px;height:7.5px;border-radius:50%;display:block}.bar b{flex:1;text-align:center;font-size:8.5px;font-weight:600;color:#3A4150;margin-right:30px}
.thumb{position:absolute;left:10px;top:26px;width:42px;height:42px;border-radius:4px;overflow:hidden;background:linear-gradient(160deg,#FFE9C7,#FFD1C2);box-shadow:0 0 0 .5px rgba(0,0,0,.1)}
.sun{position:absolute;left:23px;top:6px;width:12px;height:12px;border-radius:50%;background:#FFB648}
.hill{position:absolute;left:-8px;top:27px;width:40px;height:30px;border-radius:50%;background:#8FD0A4}.hill.b{left:18px;top:30px;background:#6DBE8A}
.row{position:absolute;left:62px;width:86px;height:16px;display:flex;align-items:center;justify-content:space-between;font-size:7.5px;color:#5B6372}
.pop{width:48px;height:14px;border-radius:4px;background:#F1F3F6;box-shadow:0 0 0 .5px rgba(0,0,0,.08);color:#3A4150;font-size:7.5px;font-weight:500;display:flex;align-items:center;padding:0 5px}
.btn{position:absolute;height:${button.h}px;border-radius:5px;font-size:8.5px;font-weight:600;display:flex;align-items:center;justify-content:center}
#cancel{left:${button.x - WIN.x - 52}px;top:${button.y - WIN.y}px;width:46px;background:#F1F3F6;color:#3A4150;box-shadow:0 0 0 .5px rgba(0,0,0,.08)}
#export{left:${button.x - WIN.x}px;top:${button.y - WIN.y}px;width:${button.w}px;background:#1F85FF;color:#fff}
#export.down{background:#0E66D0;transform:scale(.95)}#export.done{background:#22A55B}
svg{position:absolute;left:0;top:0;overflow:visible}
#pill{position:absolute;padding:2.5px 7px;border-radius:99px;background:#0B6BE0;color:#fff;font:600 8px -apple-system,system-ui;white-space:nowrap;opacity:0;
  box-shadow:0 2px 5px rgba(11,107,224,.25)}
#buddy{position:absolute;width:${SIDE}px;height:${SIDE}px;transform-origin:50% 62%}
#cur{position:absolute;width:13px;height:19px}
</style></head><body><div id="z">
<div class="win"><div class="bar"><i style="background:#FF5F57"></i><i style="background:#FEBC2E"></i><i style="background:#28C840"></i><b>Export Poster</b></div>
<div class="thumb"><div class="sun"></div><div class="hill"></div><div class="hill b"></div></div>
<div class="row" style="top:28px">Format<span class="pop">PNG</span></div>
<div class="row" style="top:48px">Size<span class="pop">Large</span></div>
<div class="btn" id="cancel">Cancel</div><div class="btn" id="export">Export</div></div>
<svg width="${VW}" height="${VH}"><g id="trail"></g>
<path id="ink-w" d="${ink}" fill="none" stroke="rgba(255,255,255,.9)" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round"/>
<path id="ink" d="${ink}" fill="none" stroke="#1F85FF" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>
<div id="pill">Click Export</div>
<img id="buddy" alt="">
<svg width="${VW}" height="${VH}"><g id="sparks"></g></svg>
<svg id="cur" viewBox="0 0 15 22"><path d="M1 1v17l4.2-4 2.9 6.6 2.7-1.2-2.8-6.4h6z" fill="#111" stroke="#fff" stroke-width="1.3" stroke-linejoin="round"/></svg>
</div><script>
const L = document.getElementById('ink').getTotalLength();
for (const id of ['ink', 'ink-w']) { const p = document.getElementById(id); p.style.strokeDasharray = L; p.style.strokeDashoffset = L; }
const pill = document.getElementById('pill');
pill.style.left = (${button.x + button.w / 2} - pill.offsetWidth / 2) + 'px';
window.set = async (s) => {
  for (const id of ['ink', 'ink-w']) { const p = document.getElementById(id); p.style.strokeDashoffset = L * (1 - s.ink); p.style.opacity = s.inkA; }
  pill.style.opacity = s.pill; pill.style.top = (${WIN.y + WIN.h + 5} + (1 - s.pill) * 3) + 'px';
  const b = document.getElementById('buddy');
  b.style.left = s.bx + 'px'; b.style.top = s.by + 'px'; b.style.transform = 'rotate(' + s.tilt + 'deg)';
  b.src = s.png; await b.decode();
  document.getElementById('trail').innerHTML = s.trail;
  document.getElementById('sparks').innerHTML = s.sparks;
  const c = document.getElementById('cur'); c.style.left = s.cx + 'px'; c.style.top = s.cy + 'px'; c.style.opacity = s.cA;
  const x = document.getElementById('export'); x.className = 'btn' + (s.down ? ' down' : s.done ? ' done' : ''); x.textContent = s.done ? '✓ Done' : 'Export';
};
</script></body></html>`;

const ease = (t) => (t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t));
const clamp01 = (t) => Math.min(1, Math.max(0, t));
const lerp = (a, b, t) => a + (b - a) * t;
const span = (t, a, b) => ease((t - a) / (b - a));
const bez = (p0, c, p1, e) => ({ x: (1 - e) ** 2 * p0.x + 2 * (1 - e) * e * c.x + e * e * p1.x, y: (1 - e) ** 2 * p0.y + 2 * (1 - e) * e * c.y + e * e * p1.y });
// Swoosh out: accelerate up and away. Swoosh in: a low swoop that brakes onto the spot.
const flyOut = (u) => bez(landing, { x: landing.x + 30, y: landing.y + 10 }, offOut, clamp01(u) ** 2);
const flyIn = (u) => bez(offIn, { x: landing.x + 62, y: landing.y - 12 }, landing, 1 - (1 - clamp01(u)) ** 3);
// The cursor starts at once (no static opening hold); the ring draws quickly only once he is
// fully pointing again (the point blend takes 0.28 s after landing).
const T = { cursor: [0.0, 0.8], click: 0.9, leave: [1.15, 1.7], cheer: 0.96, out: [2.0, 2.45], reset: 2.5, in: [2.55, 3.2], ink: [3.5, 3.72], pill: [3.62, 3.85], end: 4.12 };

export default async ({ buddy, browser }) => {
  const stage = await browser.newPage({ viewport: { width: 640, height: 400 }, deviceScaleFactor: 2 });
  await stage.setContent(STAGE);
  await buddy('setPaused(true)');
  const n = Math.round(T.end * FPS);
  let state = '';
  const go = async (s, js) => { if (state !== s) { state = s; for (const c of js) await buddy(c); } };
  // The timeline's commands for time t (point, cheer, swoosh out/in, land and point again).
  const drive = async (t) => {
    if (t < T.cheer) await go('point', ['point(-1, -1, 0)']);
    else if (t < T.out[0]) await go('cheer', ['point(0)', "play('08_celebrating')"]);
    else if (t < T.out[1]) { await go('out', ["play('01_idle_normal')", 'setMoving(true)']); return [flyOut((t - T.out[0]) / (T.out[1] - T.out[0])), true]; }
    else if (t < T.in[0]) { await go('away', ['setMoving(false)']); return [offOut, false]; }
    else if (t < T.in[1]) { await go('in', ['setMoving(true)']); return [flyIn((t - T.in[0]) / (T.in[1] - T.in[0])), true]; }
    else await go('point', ['setMoving(false)', 'point(-1, -1, 0)']); // same state as t = 0: no call at the wrap
    return [landing, false];
  };
  // Pre-roll one whole cycle with the same commands, so the page is in exactly the state of the
  // last frame (clip phase, point blend, tap) and the loop needs no crossfade.
  for (let i = 0; i < n; i++) { await drive(i / FPS); await buddy.frame(1 / FPS); }
  let prev = landing;
  const trail = [];
  // One frame past the end (t = T.end) must equal frame 0: checked below, then dropped.
  for (let i = 0; i <= n; i++) {
    const t = i / FPS;
    const [pos, flying] = await drive(t);
    const png = 'data:image/png;base64,' + (await buddy.frame(1 / FPS)).toString('base64');
    // Motion cues (on top of the page's flight squash): lean into the flight and a tapered swoosh.
    const vx = pos.x - prev.x;
    prev = pos;
    trail.push(flying ? { x: pos.x + SIDE / 2, y: pos.y + SIDE * 0.55 } : null);
    if (!flying) trail.length = 0; else if (trail.length > 12) trail.shift();
    // One tapered streak: zero width at the tail, his body's width at him.
    const pts = trail.filter(Boolean);
    let trailSvg = '';
    if (pts.length > 2) {
      const side = (sign, width) => pts.map((p, k) => {
        const q = pts[Math.min(k + 1, pts.length - 1)], o = pts[Math.max(k - 1, 0)];
        const dx = q.x - o.x, dy = q.y - o.y, l = Math.hypot(dx, dy) || 1, w = width * (k / (pts.length - 1)) ** 1.3;
        return `${(p.x - (dy / l) * w * sign).toFixed(1)},${(p.y + (dx / l) * w * sign).toFixed(1)}`;
      });
      // Brand blue body with a white core: reads on the pale sky backdrop.
      const band = (width, fill) => `<polygon points="${side(1, width).join(' ')} ${side(-1, width).reverse().join(' ')}" fill="${fill}"/>`;
      trailSvg = band(26, 'url(#swoosh)') + band(8, 'url(#swooshCore)');
      const a = pts[0], b = pts[pts.length - 1];
      trailSvg = `<defs><linearGradient id="swoosh" gradientUnits="userSpaceOnUse" x1="${a.x}" y1="${a.y}" x2="${b.x}" y2="${b.y}">` +
        '<stop offset="0" stop-color="#CBE4FF" stop-opacity="0"/><stop offset=".4" stop-color="#5FA8FF" stop-opacity=".7"/><stop offset="1" stop-color="#1F85FF" stop-opacity=".95"/></linearGradient>' +
        `<linearGradient id="swooshCore" gradientUnits="userSpaceOnUse" x1="${a.x}" y1="${a.y}" x2="${b.x}" y2="${b.y}">` +
        '<stop offset=".2" stop-color="#fff" stop-opacity="0"/><stop offset="1" stop-color="#fff" stop-opacity=".9"/></linearGradient></defs>' + trailSvg;
    }
    const sparkT = (t - T.click) / 0.65;
    let sparks = '';
    if (sparkT > 0 && sparkT < 1) {
      const cx = button.x + button.w / 2, cy = button.y + button.h / 2, r = 27 + 14 * (1 - (1 - sparkT) ** 3);
      const size = 8 * Math.min(1, 0.7 + sparkT * 4) * (1 - 0.4 * sparkT), op = 1 - span(sparkT, 0.65, 1);
      for (const [deg, k] of SPARKS) {
        const a = (deg * Math.PI) / 180;
        sparks += `<path d="${star}" transform="translate(${(cx + Math.cos(a) * r * k).toFixed(2)},${(cy + Math.sin(a) * r * k).toFixed(2)}) scale(${(size * k).toFixed(2)})" fill="#FFC83D" stroke="#fff" stroke-width="${(0.25 / Math.max(0.3, k)).toFixed(2)}" opacity="${op.toFixed(2)}"/>`;
      }
    }
    // Ring and label: on at the start, gone at the click, drawn again (fading in once) after he lands.
    const off = t >= T.click ? 1 : 0, redo = t >= T.reset; // the click takes ring and label away at once
    const cur = bez(curFrom, curCtl, click, ease(clamp01((t - T.cursor[0]) / (T.cursor[1] - T.cursor[0]))));
    const gone = ease(clamp01((t - T.leave[0]) / (T.leave[1] - T.leave[0]))); // then off the bottom edge, clear of "Done"
    const s = {
      png, bx: pos.x, by: pos.y, tilt: flying ? Math.max(-14, Math.min(14, vx * 1.1)) : 0,
      trail: trailSvg, sparks,
      // inkA 0 until it draws: the round line cap would leave a dot at the start.
      ink: redo ? span(t, T.ink[0], T.ink[1]) : 1, inkA: redo ? (t > T.ink[0] ? 1 : 0) : 1 - off,
      pill: redo ? span(t, T.pill[0], T.pill[1]) : 1 - off,
      cx: lerp(cur.x, curTo.x, gone), cy: lerp(cur.y, curTo.y, gone),
      cA: t >= T.cursor[0] && t < T.leave[1] ? 1 : 0,
      down: t >= T.click && t < T.click + 0.12, done: t >= T.click + 0.12 && t < T.reset,
    };
    await stage.evaluate((v) => window.set(v), s);
    const file = path.join(frames, `f${String(i).padStart(4, '0')}.png`);
    await stage.screenshot({ path: file });
  }
  await stage.close();
  const seam = path.join(frames, `f${String(n).padStart(4, '0')}.png`);
  const same = fs.readFileSync(seam).equals(fs.readFileSync(path.join(frames, 'f0000.png')));
  fs.unlinkSync(seam);
  console.log('loop seam', same ? 'identical' : 'DIFFERS');
  fs.mkdirSync(out, { recursive: true });
  const src = ['-y', '-loglevel', 'error', '-framerate', String(FPS), '-i', path.join(frames, 'f%04d.png')];
  execFileSync('ffmpeg', [...src, '-vf',
    'scale=640:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=256:stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle',
    '-loop', '0', path.join(out, 'brobuddy-hero.gif')]);
  execFileSync('ffmpeg', [...src, '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '20', '-preset', 'slow',
    '-movflags', '+faststart', path.join(out, 'brobuddy-hero.mp4')]);
  for (const f of ['brobuddy-hero.gif', 'brobuddy-hero.mp4']) console.log(f, fs.statSync(path.join(out, f)).size, 'bytes');
  console.log('frames', frames, n);
};
