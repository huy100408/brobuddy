// README GIF frames: the real 3D BroBuddy (companion page, deterministic frames) over the app's real
// SwiftUI cards (snapshot harness PNGs). Run by build.py through render_frames.mjs:
//   README_PARTS=<snapshots dir with parts.json> README_FRAMES=<out dir> node render_frames.mjs scenes.mjs 512
// Writes README_FRAMES/<gif>/f0000.png... (stage at 2x) and README_FRAMES/meta.json.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const PARTS = process.env.README_PARTS, FRAMES = process.env.README_FRAMES;
const ONLY = (process.env.README_ONLY || '').split(',').filter(Boolean);
const parts = JSON.parse(fs.readFileSync(path.join(PARTS, 'parts.json'), 'utf8'));

const ease = (t) => (t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t));
const span = (t, a, b) => ease((t - a) / (b - a));
const lerp = (a, b, k) => a + (b - a) * k;
const clamp01 = (t) => Math.min(1, Math.max(0, t));
// Springy pop: 0 -> overshoot -> 1.
const pop = (t, a, d = 0.32) => { const u = clamp01((t - a) / d); return u >= 1 ? 1 : 1 + 2.2 * (u - 1) ** 3 + 1.2 * (u - 1) ** 2; };
const bez = (p0, c, p1, e) => ({ x: (1 - e) ** 2 * p0.x + 2 * (1 - e) * e * c.x + e * e * p1.x, y: (1 - e) ** 2 * p0.y + 2 * (1 - e) * e * c.y + e * e * p1.y });
const at = (r) => ({ x: r.x + r.w / 2, y: r.y + r.h / 2 });

// A real card: `name` from parts.json (pt bbox of its visible pixels) placed with its bbox at x, y.
const part = (id, name, x, y, s, extra = '', bbox = parts[name].bbox) => {
  const p = parts[name], [x0, y0, x1, y1] = bbox;
  return `<div id="${id}" class="part" style="left:${x}px;top:${y}px;width:${(x1 - x0) * s}px;height:${(y1 - y0) * s}px;${extra}">` +
    `<img src="${pathToFileURL(path.join(PARTS, p.file)).href}" style="left:${-x0 * s}px;top:${-y0 * s}px;width:${p.w * s}px;height:${p.h * s}px"></div>`;
};
const size = (name, s) => { const [x0, y0, x1, y1] = parts[name].bbox; return { w: (x1 - x0) * s, h: (y1 - y0) * s }; };

// GuideInk's squircle ring around a rect (same shape as hero.mjs), drawn from its start point.
const ringPath = (r) => {
  const k = 2 ** (1 / 4.5), w = r.w / 2, h = r.h / 2;
  const hw = Math.max(k * Math.max(w - 4, 0) + 2, w + 3, 10), hh = Math.max(k * Math.max(h - 4, 0) + 2, h + 3, 10);
  const cx = r.x + w, cy = r.y + h, e = 2 / 4.5, pts = [];
  for (let i = 0; i <= 97; i++) {
    const t = i / 90, a = t * 2 * Math.PI - 0.6, c = Math.cos(a), s = Math.sin(a);
    const wob = 1 + 0.015 * Math.sin(3 * a + 1) + 0.008 * Math.sin(5 * a) + (1.5 * Math.max(t - 0.85, 0) / 0.23) / Math.max(hw, hh);
    pts.push(`${(cx + hw * wob * Math.sign(c) * Math.abs(c) ** e).toFixed(2)},${(cy + hh * wob * Math.sign(s) * Math.abs(s) ** e).toFixed(2)}`);
  }
  return 'M' + pts.join('L');
};
const ring = (id, r, draw, alpha = 1) => `<g id="${id}" opacity="${alpha * (draw > 0 ? 1 : 0)}">` +
  ['rgba(255,255,255,.9)|3.6', '#1F85FF|2'].map((v) => { const [c, w] = v.split('|');
    return `<path d="${ringPath(r)}" pathLength="1" fill="none" stroke="${c}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round" stroke-dasharray="1" stroke-dashoffset="${(1 - draw).toFixed(3)}"/>`; }).join('') + '</g>';
const star = 'M0,-1 C.12,-.12 .12,-.12 1,0 C.12,.12 .12,.12 0,1 C-.12,.12 -.12,.12 -1,0 C-.12,-.12 -.12,-.12 0,-1Z';
const sparkles = (cx, cy, u, r0 = 30, degs = [-150, -100, -40, 10, -70, -125]) => {
  if (u <= 0 || u >= 1) return '';
  const r = r0 + 22 * (1 - (1 - u) ** 3), op = 1 - span(u, 0.6, 1);
  return degs.map((deg, i) => { const k = [1, 0.8, 1.1, 0.85, 1.25, 1.15][i];
    const a = (deg * Math.PI) / 180, s = 9 * k * Math.min(1, 0.6 + u * 4) * (1 - 0.4 * u);
    return `<path d="${star}" transform="translate(${(cx + Math.cos(a) * r * k).toFixed(1)},${(cy + Math.sin(a) * r * k).toFixed(1)}) scale(${s.toFixed(2)})" fill="#FFC83D" stroke="#fff" stroke-width=".2" opacity="${op.toFixed(2)}"/>`;
  }).join('');
};
const CURSOR = (fill) => `<svg viewBox="0 0 15 22" width="14" height="20"><path d="M1 1v17l4.2-4 2.9 6.6 2.7-1.2-2.8-6.4h6z" fill="${fill}" stroke="#fff" stroke-width="1.3" stroke-linejoin="round"/></svg>`;
// Cursor (and its click ripple) at p; `down` shrinks it a touch, `ripple` 0..1 grows a ring.
const cursor = (p, a, down, ripple = 0) => ({
  css: { cur: { left: `${p.x - 1}px`, top: `${p.y - 1}px`, opacity: a, transform: `scale(${down ? 0.86 : 1})` } },
  html: { rip: ripple > 0 && ripple < 1 ? `<circle cx="${p.x}" cy="${p.y}" r="${4 + 20 * ripple}" fill="none" stroke="#1F85FF" stroke-width="${3 * (1 - ripple)}" opacity="${1 - ripple}"/>` : '' },
});

const BASE = `*{box-sizing:border-box}html,body{margin:0;overflow:hidden;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;-webkit-font-smoothing:antialiased}
#z{position:absolute;inset:0;overflow:hidden}.part{position:absolute;overflow:visible}.part img{position:absolute;max-width:none}
svg.full{position:absolute;left:0;top:0;overflow:visible;pointer-events:none}#cur{position:absolute;transform-origin:0 0;z-index:20}
#buddy{position:absolute;z-index:5}.sky{background:radial-gradient(120% 100% at 15% 0%,#F4F9FF 0%,#CBE4FF 75%,#B7D8FB 100%)}
.win{position:absolute;border-radius:10px;background:#fff;overflow:hidden;box-shadow:0 0 0 .5px rgba(11,18,33,.18),0 10px 24px rgba(11,18,33,.16)}
.bar{height:26px;display:flex;align-items:center;padding:0 9px;gap:5px;background:#F2F4F7;border-bottom:.5px solid rgba(11,18,33,.08)}
.bar i{width:8px;height:8px;border-radius:50%;display:block}.bar b{font-size:9.5px;font-weight:600;color:#3A4150;margin-left:8px;flex:1}
.tb{height:18px;padding:0 9px;border-radius:5px;background:rgba(0,0,0,.06);font-size:8.5px;font-weight:600;color:#3A4150;display:flex;align-items:center;justify-content:center}
.key{position:absolute;height:34px;min-width:44px;padding:0 10px;border-radius:9px;background:#fff;color:#0B1221;font:700 14px -apple-system,system-ui;display:flex;align-items:center;justify-content:center;
  box-shadow:0 0 0 1px rgba(31,133,255,.35),0 3px 0 #9DC4F2,0 5px 10px rgba(11,18,33,.12)}
.bubble{position:absolute;padding:8px 13px;border-radius:16px;background:#fff;color:#0B1221;font:700 14px -apple-system,system-ui;white-space:nowrap;
  box-shadow:0 0 0 1px rgba(31,133,255,.25),0 6px 16px rgba(11,18,33,.12)}`;
const lights = '<i style="background:#FF5F57"></i><i style="background:#FEBC2E"></i><i style="background:#28C840"></i>';
const svgLayer = (inner = '') => `<svg class="full" width="100%" height="100%">${inner}</svg>`;

// --- 1. Just guide me: step 1 Export, step 2 PDF then Save, done + cheer ------------------------
const guide = (() => {
  const W = 480, H = 340, WIN = { x: 8, y: 10, w: 276, h: 190 };
  const exp = { x: WIN.x + WIN.w - 10 - 48, y: WIN.y + 5, w: 48, h: 19 };
  const SH = { x: WIN.x + 70, y: WIN.y + 36, w: 200, h: 120 }; // covers the slide title
  // Rows 24 pt with 10 pt gaps; the ring hugs the PDF label so it clears PowerPoint and the menu edge.
  const pdf = { x: SH.x + 8, y: SH.y + 30, w: 56, h: 24 }, save = { x: SH.x + SH.w - 62, y: SH.y + SH.h - 28, w: 54, h: 20 };
  const B = { x: 312, y: 6, s: 160 }, shoulder = { x: B.x + 0.36 * B.s, y: B.y + 0.6 * B.s };
  const aim = (r) => { const c = at(r); return `point(-1, ${(c.x - shoulder.x).toFixed(1)}, ${(c.y - shoulder.y).toFixed(1)})`; };
  const S = 0.9, card = { x: W - size('readme-walk-1', S).w - 6, y: 172 }, D = 1.0, done = { x: W - size('readme-walk-done', D).w - 10, y: 178 };
  const body = `<div id="z" class="sky">
<div class="win" style="left:${WIN.x}px;top:${WIN.y}px;width:${WIN.w}px;height:${WIN.h}px">
 <div class="bar" style="height:29px">${lights}<b style="font-size:11px">Science project.key</b><span class="tb" style="height:19px">Play</span><span class="tb" id="exp" style="width:${exp.w}px;height:${exp.h}px;font-size:10px">Export</span></div>
 <div style="display:flex;height:${WIN.h - 29}px"><div style="width:52px;background:#E9ECF1;padding:8px 7px;display:flex;flex-direction:column;gap:7px">
  ${[0, 1, 2].map((k) => `<div style="height:28px;border-radius:3px;background:#fff;box-shadow:0 0 0 .5px rgba(0,0,0,.12);${k === 0 ? 'outline:2px solid #1F85FF' : ''}"></div>`).join('')}</div>
  <div style="flex:1;background:#D9DDE3;display:flex;align-items:center;justify-content:center"><div style="width:190px;height:112px;background:#fff;border-radius:3px;display:flex;align-items:center;justify-content:center;font:900 26px -apple-system,system-ui;color:#F08A24">Volcanoes!</div></div></div>
</div>
<div id="sheet" style="position:absolute;left:${SH.x}px;top:${SH.y}px;width:${SH.w}px;height:${SH.h}px;border-radius:9px;background:#fff;box-shadow:0 0 0 .5px rgba(11,18,33,.2),0 8px 20px rgba(11,18,33,.2);color:#3A4150">
 <div style="padding:8px 10px 0;font-weight:700;font-size:11.5px">Export to:</div>
 ${['PDF', 'PowerPoint'].map((n, k) => `<div id="row${k}" style="position:absolute;left:8px;right:8px;top:${30 + k * 34}px;height:24px;border-radius:5px;display:flex;align-items:center;padding:0 8px;font:600 12.5px -apple-system,system-ui">${n}</div>`).join('')}
 <div id="save" class="tb" style="position:absolute;left:${save.x - SH.x}px;top:${save.y - SH.y}px;width:${save.w}px;height:${save.h}px;font-size:10.5px;background:#1F85FF;color:#fff">Save</div>
</div>
${svgLayer('<g id="ink"></g><g id="sp"></g><g id="rip"></g>')}
<img id="buddy" style="left:${B.x}px;top:${B.y}px;width:${B.s}px;height:${B.s}px">
${part('c1', 'readme-walk-1', card.x, card.y, S)}${part('c2', 'readme-walk-2', card.x, card.y, S)}${part('c3', 'readme-walk-done', done.x, done.y, D)}
<div id="cur">${CURSOR('#111')}</div></div>`;
  const T = 5.6;
  const tl = (t) => {
    const cmds = t < 1.55 ? ['p1', ["play('01_idle_normal')", aim(exp)]] : t < 2.55 ? ['p2', [aim(pdf)]] : t < 3.45 ? ['p3', [aim(save)]]
      : ['cheer', ['point(0)', "play('08_celebrating')"]];
    const sheetK = t >= 1.45 && t < 3.45 ? 1 : 0; // no fade: a half-clear menu shows the slide through
    let ink = '';
    if (t < 1.4) ink = ring('r1', exp, span(t, 0.05, 0.35), 1 - span(t, 1.33, 1.4));
    else if (t >= 1.55 && t < 2.5) ink = ring('r2', pdf, span(t, 1.6, 1.85), 1 - span(t, 2.43, 2.5));
    else if (t >= 2.6 && t < 3.4) ink = ring('r3', save, span(t, 2.65, 2.9), 1 - span(t, 3.33, 3.4));
    const c1 = t < 1.55 ? pop(t, 0.08) : 0, c2 = t >= 1.55 && t < 3.45 ? pop(t, 1.55, 0.25) : 0;
    const c3 = t >= 3.45 ? pop(t, 3.45) * (1 - span(t, 5.05, 5.4)) : 0;
    // The tip lands on the empty right part of each control: the label stays readable.
    const P0 = { x: 40, y: 370 }, pE = { x: exp.x + exp.w - 3, y: exp.y + exp.h - 3 }, pP = { x: pdf.x + pdf.w + 40, y: at(pdf).y + 3 }, pS = { x: save.x + save.w - 3, y: save.y + save.h - 3 };
    let p, down = false, rip = 0;
    if (t < 1.5) { p = bez(P0, { x: 120, y: 60 }, pE, ease((t - 0.45) / 0.85)); down = t > 1.33 && t < 1.43; rip = (t - 1.33) / 0.35; }
    else if (t < 2.55) { p = bez(pE, { x: 250, y: 40 }, pP, ease((t - 1.65) / 0.7)); down = t > 2.38 && t < 2.48; rip = (t - 2.38) / 0.35; }
    else { p = bez(pP, { x: 320, y: 110 }, pS, ease((t - 2.65) / 0.6));  down = t > 3.28 && t < 3.38; rip = (t - 3.28) / 0.35; }
    const cur = cursor(p, t < 0.4 ? 0 : t > 3.6 ? 0 : 1, down, rip); // gone before the done card: nothing covers it
    const sc = (k) => ({ opacity: Math.min(1, k * 1.4), transform: `scale(${0.85 + 0.15 * k})`, transformOrigin: '70% 0' });
    return {
      cmds,
      css: { ...cur.css, sheet: { opacity: sheetK, transform: `translateY(${(1 - sheetK) * -6}px)` }, c1: sc(c1), c2: sc(c2), c3: sc(c3),
        exp: { background: t > 1.33 && t < 1.45 ? '#1F85FF' : 'rgba(0,0,0,.06)', color: t > 1.33 && t < 1.45 ? '#fff' : '#3A4150' },
        row0: { background: t >= 2.4 ? '#1F85FF' : 'transparent', color: t >= 2.4 ? '#fff' : '#3A4150' },
        save: { background: t > 3.28 && t < 3.45 ? '#0E66D0' : '#1F85FF' } },
      html: { ...cur.html, ink, sp: sparkles(B.x + B.s / 2, B.y + B.s * 0.5, (t - 3.5) / 0.8, 30) },
    };
  };
  return { name: 'guide-me', W, H, T, fps: 20, body, tl, buddy: true };
})();

// --- 2. Three modes: Do it (he types, clicks Send) / Show me first (hold ring) / Just guide me ----
const modes = (() => {
  const W = 480, M = 1.2, ms = size('readme-mode-act', M), MX = (W - ms.w) / 2, MY = 14;
  const PY = MY + ms.h + 10; // below the white panel
  const WIN = { x: 192, y: PY + 6, w: 280, h: 118 }, send = { x: WIN.x + WIN.w - 72, y: WIN.y + WIN.h - 32, w: 60, h: 22 };
  const B = { x: 6, y: PY, s: 176 }, shoulder = { x: B.x + 0.64 * B.s, y: B.y + 0.6 * B.s };
  const aim = `point(1, ${(at(send).x - shoulder.x).toFixed(1)}, ${(at(send).y - shoulder.y).toFixed(1)})`;
  const PV = 0.8, pvY = WIN.y + WIN.h + 8, H = Math.ceil(pvY + size('readme-preview-00', PV).h + 6);
  const MSG = 'Hi Ms. Linh, our volcano poster is attached!';
  const body = `<div id="z" class="sky">
<div style="position:absolute;left:${MX - 8}px;top:${MY - 8}px;width:${ms.w + 16}px;height:${ms.h + 16}px;border-radius:16px;background:#fff;box-shadow:0 0 0 1px rgba(31,133,255,.18),0 6px 16px rgba(11,18,33,.10)"></div>
${['act', 'preview', 'guide'].map((m) => part(`m-${m}`, `readme-mode-${m}`, MX, MY, M)).join('')}
<div class="win" style="left:${WIN.x}px;top:${WIN.y}px;width:${WIN.w}px;height:${WIN.h}px">
 <div class="bar">${lights}<b style="font-size:11px">Mail</b></div>
 <div style="padding:8px 12px;font-size:11px;color:#5B6372;line-height:1.55"><div><b style="color:#3A4150">To:</b> Ms. Linh</div><div id="msg" style="color:#0B1221;white-space:nowrap"></div></div>
 <div id="send" class="tb" style="position:absolute;left:${send.x - WIN.x}px;top:${send.y - WIN.y}px;width:${send.w}px;height:${send.h}px;font-size:11px;background:#1F85FF;color:#fff">Send</div>
</div>
${svgLayer('<g id="ink"></g><g id="rip"></g>')}
<img id="buddy" style="left:${B.x}px;top:${B.y}px;width:${B.s}px;height:${B.s}px">
${Array.from({ length: 11 }, (_, k) => part(`pv${k}`, `readme-preview-${String(k).padStart(2, '0')}`, WIN.x, pvY, PV, 'opacity:0')).join('')}
<div id="cur">${CURSOR('#111')}</div></div>`;
  const T = 6.6;
  const tl = (t) => {
    const ph = t < 2.2 ? 0 : t < 4.4 ? 1 : 2, u = t - ph * 2.2; // phase time; 0 = Do it, so the loop starts there
    const cmds = ph === 0 ? ['act', ['point(0)', "play('04_typing_laptop')"]] : ['point', ["play('01_idle_normal')", aim]];
    const mx = (k) => (k === ph ? 1 : 0); // hard switch: a crossfade doubles the description text
    const sendAt = ph === 0 ? 1.45 : ph === 1 ? 1.75 : 1.45, sent = u >= sendAt + 0.1;
    const typed = ph === 0 ? Math.round(MSG.length * clamp01((u - 0.1) / 0.85)) : MSG.length;
    // Do it: BroBuddy's own (blue) cursor clicks. Show me first: ring + hold card, then his click. Guide: ring, you click.
    const blue = ph !== 2, from = { x: 470, y: H + 20 }, tgt = { x: send.x + send.w - 10, y: at(send).y + 3 };
    let p = bez(from, { x: 440, y: H - 40 }, tgt, ease((u - (sendAt - 0.7)) / 0.6));
    p = { x: lerp(p.x, 470, span(u, sendAt + 0.35, sendAt + 0.7)), y: lerp(p.y, H + 20, span(u, sendAt + 0.35, sendAt + 0.7)) };
    const down = u > sendAt - 0.07 && u < sendAt + 0.06;
    const cur = cursor(p, u > sendAt - 0.7 && u < sendAt + 0.7 ? 1 : 0, down, (u - sendAt + 0.07) / 0.4);
    // The ring hands over to the cursor: it fades as the cursor arrives, so nothing covers it.
    const ink = ph > 0 ? ring('r', send, span(u, 0.15, 0.4), 1 - span(u, sendAt - 0.3, sendAt - 0.12)) : '';
    const css = { ...cur.css, send: { background: sent ? '#22A55B' : down ? '#0E66D0' : '#1F85FF', transform: `scale(${down ? 0.92 : 1})` } };
    for (const [k, m] of ['act', 'preview', 'guide'].entries()) css[`m-${m}`] = { opacity: mx(k) };
    const hold = ph === 1 ? clamp01((u - 0.45) / 1.2) : 0, card = ph === 1 ? pop(u, 0.25, 0.28) * (1 - span(u, 1.9, 2.1)) : 0;
    for (let k = 0; k <= 10; k++) css[`pv${k}`] = { opacity: k === Math.min(10, Math.floor(hold * 10 + 1e-6)) ? Math.min(1, card * 1.3) : 0, transform: `scale(${0.9 + 0.1 * card})`, transformOrigin: '20% 0' };
    const caret = ph === 0 && u < 1.2 && Math.floor(u * 4) % 2 === 0 ? '|' : '';
    return { cmds, css, html: { ...cur.html, ink }, cursorFill: blue ? '#1F85FF' : '#111', setText: { send: sent ? '✓ Sent' : 'Send', msg: MSG.slice(0, typed) + caret } };
  };
  return { name: 'three-modes', W, H, T, fps: 20, body, tl, buddy: true };
})();

// --- 3. Reminders: he pops up with "Drink water", you tap Done, he cheers and ducks away ---------
const reminders = (() => {
  const W = 480, H = 300, S = 0.95, rs = size('readme-reminder', S), R = { x: 10, y: 70 };
  const B = { x: 318, s: 160, up: 128, down: 310 };
  const rb = parts['readme-reminder'].bbox;
  const done = { x: R.x + (306 - rb[0]) * S, y: R.y + (147.5 - rb[1]) * S };
  const tip = { x: done.x + 31, y: done.y + 14 }; // below-right of the "Done" label
  const body = `<div id="z" class="sky">
<div style="position:absolute;left:0;top:0;right:0;height:18px;background:rgba(255,255,255,.55);display:flex;align-items:center;gap:12px;padding:0 12px;font:600 10px -apple-system,system-ui;color:#3A4150"><span></span><b>Finder</b><span>File</span><span>Edit</span><span style="flex:1"></span><span>3:00 PM</span></div>
${part('rem', 'readme-reminder', R.x, R.y, S)}
${svgLayer('<g id="sp"></g><g id="rip"></g>')}
<img id="buddy" style="left:${B.x}px;width:${B.s}px;height:${B.s}px">
<div id="cur">${CURSOR('#111')}</div></div>`;
  const T = 4.3;
  const tl = (t) => {
    const cmds = t < 2.3 ? ['wave', ['point(0)', "play('01_idle_normal')"]] : ['cheer', ["play('08_celebrating')"]];
    const up = pop(t, 0, 0.3), dn = span(t, 3.95, 4.3), by = lerp(lerp(B.down, B.up, up), B.down, dn);
    const k = pop(t, 0.2, 0.3) * (1 - span(t, 2.3, 2.5));
    const p = bez({ x: 220, y: H + 30 }, { x: 260, y: 240 }, tip, ease((t - 1.0) / 0.8));
    const cur = cursor(p, t > 0.95 && t < 2.35 ? 1 : 0, t > 1.95 && t < 2.07, (t - 1.95) / 0.4);
    // Sparkles only above/right of him: the card sits on his left.
    return {
      cmds,
      css: { ...cur.css, buddy: { top: `${by}px` }, rem: { opacity: Math.min(1, k * 1.5), transform: `scale(${0.6 + 0.4 * k})`, transformOrigin: '100% 60%' } },
      html: { ...cur.html, sp: sparkles(B.x + B.s / 2 + 6, by + B.s * 0.35, (t - 2.4) / 0.8, 40, [-95, -65, -35, -5, -80, -20]) },
    };
  };
  return { name: 'reminders', W, H, T, fps: 20, body, tl, buddy: true };
})();

// --- 4. Read my documents: drop a PDF on him, cut to the answer card, zoom to the page chips ------
const documents = (() => {
  const W = 480, H = 300, h = parts['wave3-home-document-light'], HS = 0.77, T = 6.0;
  // Answer card (with the small avatar) and the question bubble, in points of the home snapshot.
  const CARD = [276, 297, 886, 497], ASK = [700, 56, 940, 166], CP = { x: 5, y: 104 }, AP = { x: W - (ASK[2] - ASK[0]) * HS - 20, y: 20 }; // bubble (711,64)-(931,158) + >= 20 px margin
  // Zoom frames the whole answer (lines pt x 340..812, first line to chip row y 315..481): no word cut at the edges.
  const P5 = { x: 486, y: 459.5, w: 36, h: 20.5 }, ROW = { x: 576, y: 398 }; // chip "p. 5" and the text block centre
  const st = (q) => ({ x: CP.x + (q.x - CARD[0]) * HS, y: CP.y + (q.y - CARD[1]) * HS });
  const F = st(ROW), Z = 1.25;
  const clip = (id, b, pos) => part(id, 'wave3-home-document-light', pos.x, pos.y, HS, 'overflow:hidden;border-radius:12px', b);
  const B = { x: 165, y: 22, s: 150 };
  const body = `<div id="z" class="sky">
<div id="sceneA" style="position:absolute;inset:0">
 <div id="zone" style="position:absolute;left:14px;top:12px;right:14px;bottom:12px;border-radius:24px;border:3px dashed #3B82F6"></div>
 <div style="position:absolute;left:0;right:0;top:196px;text-align:center;font:800 24px -apple-system,system-ui;color:#0B1221">Drop it here and I'll read it</div>
 <div style="position:absolute;left:0;right:0;top:232px;text-align:center;font:600 13.5px -apple-system,system-ui;color:#4A5468">PDF, Word, text, Markdown, RTF · with page numbers</div>
</div>
<img id="buddy" style="left:${B.x}px;top:${B.y}px;width:${B.s}px;height:${B.s}px">
<div id="file" style="position:absolute;width:96px;text-align:center;font:700 11.5px -apple-system,system-ui;color:#0B1221;z-index:6;transform-origin:50% 40%">
 <div style="margin:0 auto;width:62px;height:78px;border-radius:6px;background:#fff;box-shadow:0 0 0 .5px rgba(0,0,0,.2),0 6px 14px rgba(11,18,33,.22);position:relative;overflow:hidden">
  ${[14, 22, 30, 38, 46].map((y) => `<div style="position:absolute;left:9px;right:9px;top:${y}px;height:3px;background:#D5DBE5;border-radius:2px"></div>`).join('')}
  <div style="position:absolute;left:0;right:0;bottom:0;height:20px;background:#E5484D;color:#fff;font:800 12px -apple-system,system-ui;line-height:20px">PDF</div></div>
 <div style="margin-top:4px;background:rgba(255,255,255,.9);border-radius:5px;padding:1px 3px">Biology essay.pdf</div></div>
<div id="sceneB" style="position:absolute;inset:0"><div id="ans" style="position:absolute;inset:0;transform-origin:${F.x}px ${F.y}px">
 ${clip('ask', ASK, AP)}${clip('card', CARD, CP)}</div></div>
${svgLayer('<g id="ink"></g><g id="rip"></g>')}
<div id="veil" style="position:absolute;inset:0;background:#F4F9FF;z-index:15"></div>
<div id="cur">${CURSOR('#111')}</div></div>`;
  const bump = (t, a, m, b) => span(t, a, m) * (1 - span(t, m, b));
  const tl = (t) => {
    const A = t < 1.85 || t >= T - 0.15; // hard switch under a quick fade through the background
    const veil = Math.max(bump(t, 1.7, 1.85, 2.0), bump(t, T - 0.3, T - 0.15, T));
    const fp = bez({ x: 560, y: -70 }, { x: 420, y: 10 }, { x: 240, y: 92 }, ease((t - 0.15) / 0.95));
    const drop = span(t, 1.15, 1.3), over = span(t, 0.8, 1.05) * (1 - drop);
    const cur = cursor({ x: fp.x + 20, y: lerp(fp.y + 30, H + 30, span(t, 1.2, 1.6)) }, t > 0.1 && t < 1.6 ? 1 : 0, t > 1.1 && t < 1.2);
    const zk = span(t, 3.4, 3.95), z = 1 + (Z - 1) * zk;
    const c = st({ x: P5.x, y: P5.y }), ch = { x: F.x + (c.x - F.x) * z + (W / 2 - F.x) * zk, y: F.y + (c.y - F.y) * z + (H / 2 - F.y) * zk };
    const chip = { ...ch, w: P5.w * HS * z, h: P5.h * HS * z };
    const ink = !A && t > 3.9 ? ring('r', chip, span(t, 3.95, 4.15), 1) : '';
    const pulse = !A && t > 4.3 ? `<rect x="${chip.x - 2}" y="${chip.y - 2}" width="${chip.w + 4}" height="${chip.h + 4}" rx="${chip.h / 2 + 2}" fill="#1F85FF" opacity="${(0.18 * Math.sin(Math.min(1, (t - 4.3) / 1.0) * Math.PI)).toFixed(3)}"/>` : '';
    return {
      cmds: t >= 1.2 && t < 1.85 ? ['read', ["play('03_thinking')"]] : ['hi', ['point(0)', "play('01_idle_normal')"]],
      css: { ...cur.css, sceneA: { opacity: A ? 1 : 0 }, ask: { opacity: 1 - span(t, 3.25, 3.45) }, sceneB: { opacity: A ? 0 : 1, maskImage: zk > 0 ? [['90deg', 2], ['180deg', 6]].map(([d, e]) => `linear-gradient(${d}, transparent, #000 ${(e * Math.min(1, zk * 3)).toFixed(1)}%, #000 ${(100 - e * Math.min(1, zk * 3)).toFixed(1)}%, transparent)`).join(',') : 'none', maskComposite: 'intersect' }, buddy: { opacity: A ? 1 : 0 }, veil: { opacity: veil },
        zone: { borderColor: over > 0.5 ? '#1F85FF' : '#3B82F6', background: `rgba(31,133,255,${(0.1 * over).toFixed(3)})`, borderStyle: over > 0.5 ? 'solid' : 'dashed' },
        file: { left: `${fp.x - 48}px`, top: `${fp.y - 40}px`, opacity: A ? 1 - drop : 0, transform: `scale(${1 - 0.8 * drop})` },
        ans: { transform: `translate(${((W / 2 - F.x) * zk).toFixed(2)}px,${((H / 2 - F.y) * zk).toFixed(2)}px) scale(${z.toFixed(4)})` } },
      html: { ...cur.html, ink: pulse + ink },
    };
  };
  return { name: 'documents', W, H, T, fps: 15, body, tl, buddy: true };
})();

// --- 5. Safety: approval card (you deny), "Later…", then ctrl opt esc stops everything -----------
const safety = (() => {
  const W = 480, H = 356, A = 0.77, a = size('readme-approval', A), AX = (W - a.w) / 2, AY = (H - a.h) / 2; // >= 24 px pad
  // Deny button in snapshot points (measured on readme-approval.png), mapped onto the stage.
  const ab = parts['readme-approval'].bbox, sp = (x, y) => ({ x: AX + (x - ab[0]) * A, y: AY + (y - ab[1]) * A });
  const d0 = sp(64, 395), d1 = sp(315, 434), deny = { x: d0.x, y: d0.y, w: d1.x - d0.x, h: d1.y - d0.y };
  const tip = { x: deny.x + deny.w * 0.76, y: deny.y + deny.h * 0.6 }; // centre-right of Deny: clear of "Deny esc" (pt 159..218)
  const r1 = sp(578, 434), row = { x: deny.x - 3, y: deny.y - 3, w: r1.x - deny.x + 6, h: deny.h + 6 }; // both buttons
  const IS = 1.1, isz = size('island-tool-running-light', IS), IX = (W - isz.w) / 2;
  const B = { x: 145, y: 86, s: 190 };
  const body = `<div id="z" class="sky">
${part('appr', 'readme-approval', AX, AY, A, 'border-radius:16px;overflow:hidden').replace(/<\/div>$/, `
<div id="dpress" style="position:absolute;left:${deny.x - AX}px;top:${deny.y - AY}px;width:${deny.w}px;height:${deny.h}px;border-radius:${10 * A}px;background:rgba(150,20,40,.16);opacity:0"></div>
<div id="denied" class="bubble" style="left:${row.x - AX}px;top:${row.y - AY}px;width:${row.w}px;height:${row.h}px;display:flex;align-items:center;justify-content:center;gap:8px;font-size:16px;color:#B4232F;box-shadow:0 0 0 1.5px rgba(229,72,77,.5),0 8px 20px rgba(11,18,33,.18);opacity:0"><span style="width:22px;height:22px;border-radius:11px;background:#E5484D;color:#fff;font-size:13px;display:flex;align-items:center;justify-content:center">✕</span>Denied — nothing was deleted</div></div>`)}
<div id="later" class="bubble" style="left:50%;top:${H / 2 - 24}px;transform:translateX(-50%);font-size:20px;padding:11px 18px">Later, while he works…</div>
${part('isl1', 'island-tool-running-light', IX, 10, IS, 'border-radius:28px;overflow:hidden')}${part('isl2', 'island-stopped-light', IX, 10, IS, 'border-radius:28px;overflow:hidden')}
<img id="buddy" style="left:${B.x}px;top:${B.y}px;width:${B.s}px;height:${B.s}px">
${['ctrl', 'opt', 'esc'].map((k, i) => `<div class="key" id="k${i}" style="left:${148 + i * 66}px;top:${H - 66}px;font-size:16px;height:38px;min-width:50px">${k}</div>`).join('')}
${svgLayer('<g id="rip"></g>')}
<div id="cur">${CURSOR('#111')}</div></div>`;
  const T = 7.6, CLICK = 1.4, STOP = 5.0;
  const tl = (t) => {
    const cmds = t < STOP ? ['work', ['point(0)', "play('03_thinking')"]] : ['stop', ["play('01_idle_normal')"]];
    const k = pop(t, 0.1, 0.3), gone = span(t, 2.4, 2.7);
    const p = bez({ x: 400, y: H + 30 }, { x: 360, y: H - 20 }, tip, ease((t - 0.45) / 0.8));
    const down = t > CLICK && t < CLICK + 0.14;
    const cur = cursor(p, t > 0.4 && t < 1.62 ? 1 : 0, down, (t - CLICK) / 0.3);
    // Denied beat: chip pops over the buttons, holds >= 0.4 s, leaves with the card.
        const later = span(t, 2.7, 2.85) * (1 - span(t, 3.75, 3.9)); // fully readable 2.85..3.75
    const show = span(t, 3.85, 4.1) * (1 - span(t, 7.2, 7.55));
    const css = { ...cur.css, appr: { opacity: Math.min(1, k * 1.4) * (1 - gone), transform: `scale(${(0.85 + 0.15 * k) * (1 - 0.25 * gone)})`, transformOrigin: '50% 50%' },
      dpress: { opacity: t > CLICK ? 1 : 0, transform: `scale(${down ? 0.96 : 1})` },
      // The chip lives inside the card (covers both buttons, fades and shrinks with it as one layer).
      denied: { opacity: t >= 1.65 ? 1 : 0 }, // hard switch: a fade shows the button labels through it
      later: { opacity: later, transform: `translateX(-50%) scale(${0.9 + 0.1 * later})` },
      buddy: { opacity: show }, isl1: { opacity: t < STOP ? show : 0 }, isl2: { opacity: t >= STOP ? show : 0 } };
    for (let i = 0; i < 3; i++) {
      const at0 = 4.2 + i * 0.25, kin = pop(t, at0, 0.25) * (1 - span(t, 6.9, 7.2)), pr = t > at0 + 0.1 && t < 6.9; // pop, then held down
      css[`k${i}`] = { opacity: Math.min(1, kin * 1.4) * show, transform: `translateY(${(1 - kin) * 14 + (pr ? 3 : 0)}px)`,
        boxShadow: pr ? '0 0 0 2px #1F85FF,0 0 0 #9DC4F2,0 2px 6px rgba(11,18,33,.12)' : '', background: pr ? '#E8F2FF' : '#fff' };
    }
    return { cmds, css, html: cur.html };
  };
  return { name: 'safety', W, H, T, fps: 20, body, tl, buddy: true };
})();

// --- 6. English <-> Vietnamese: click the target side, knob slides, the incoming card fades in on top ---
const vietnamese = (() => {
  const W = 480, H = 300, S = 0.9, ws = size('readme-walk-1', S), B = { x: 4, y: 116, s: 176 };
  const CX = W - ws.w - 8, CY = 104; // card low enough that the bubble above it never overlaps
  const PX = W - 14 - 104, PY = 14; // the EN | VI pill
  // EN | VI labels; the knob holds a white copy, clipped to it, so the label under it is always white.
  const labels = (c, id) => `<div ${id}style="position:absolute;left:0;top:${id ? -3 : 0}px;width:104px;height:34px;display:flex;font:800 13px -apple-system,system-ui;color:${c}"><span style="flex:1;text-align:center;line-height:34px">EN</span><span style="flex:1;text-align:center;line-height:34px">VI</span></div>`;
  const body = `<div id="z" class="sky">
<div style="position:absolute;left:${PX}px;top:${PY}px;width:104px;height:34px;border-radius:17px;background:#fff;box-shadow:inset 0 0 0 1px rgba(31,133,255,.3)">
 ${labels('#0B1221', '')}
 <div id="knob" style="position:absolute;left:3px;top:3px;width:48px;height:28px;border-radius:14px;background:#1F85FF;box-shadow:0 2px 4px rgba(11,18,33,.18);overflow:hidden">${labels('#fff', 'id="lw" ')}</div></div>
<div class="bubble" id="hi-en" style="left:12px;top:60px">Hi! I'm BroBuddy 👋</div><div class="bubble" id="hi-vi" style="left:12px;top:60px">Chào! BroBuddy đây 👋</div>
<img id="buddy" style="left:${B.x}px;top:${B.y}px;width:${B.s}px;height:${B.s}px">
${part('w-en', 'readme-walk-1', CX, CY, S)}${part('w-vi', 'readme-walk-1-vi', CX, CY, S)}
${svgLayer('<g id="rip"></g>')}
<div id="cur">${CURSOR('#111')}</div></div>`;
  const T = 5.0; // = the idle clip: the wave loops by itself
  const C1 = 1.9, C2 = 4.4; // clicks: VI, then EN
  const tl = (t) => {
    const knob = span(t, C1 + 0.05, C1 + 0.3) * (1 - span(t, C2 + 0.05, C2 + 0.3)); // 0 = English, 1 = Vietnamese
    // Incoming language fades in ON TOP of the outgoing one (opaque cards/bubbles): never blank, then the old one hides.
    const toVi = span(t, C1 + 0.05, C1 + 0.3), toEn = span(t, C2 + 0.05, C2 + 0.3);
    const viTop = t < C2 + 0.05, vi = viTop ? toVi : toEn >= 1 ? 0 : 1, en = viTop ? (toVi >= 1 ? 0 : 1) : toEn;
    // Tip just below-right of the target label (VI going to Vietnamese, EN going back): the label stays readable.
    const tVI = { x: PX + 95, y: PY + 31 }, tEN = { x: PX + 44, y: PY + 31 }, off = { x: W - 60, y: H + 30 };
    let p, a = 0, down = false, rip = 0;
    if (t < 3.2) { p = bez(off, { x: 380, y: 160 }, tVI, ease((t - (C1 - 0.75)) / 0.65)); a = t > C1 - 0.8 && t < C1 + 0.6 ? 1 : 0; down = t > C1 && t < C1 + 0.1; rip = (t - C1) / 0.35; }
    else { p = bez(off, { x: 340, y: 160 }, tEN, ease((t - (C2 - 0.75)) / 0.65)); a = t > C2 - 0.8 && t < Math.min(T, C2 + 0.55) ? 1 : 0; down = t > C2 && t < C2 + 0.1; rip = (t - C2) / 0.35; }
    const cur = cursor(p, a, down, rip);
    const css = { ...cur.css, knob: { transform: `translateX(${(knob * 50).toFixed(2)}px)` }, lw: { transform: `translateX(${(-knob * 50).toFixed(2)}px)` } };
    for (const id of ['hi', 'w']) { css[`${id}-en`] = { opacity: en, zIndex: viTop ? 6 : 7 }; css[`${id}-vi`] = { opacity: vi, zIndex: viTop ? 7 : 6 }; }
    return { cmds: ['wave', ['point(0)', "play('01_idle_normal')"]], css, html: cur.html };
  };
  return { name: 'english-vietnamese', W, H, T, fps: 20, body, tl, buddy: true };
})();

// --- 7. Header: the idle wave on a round mist badge (transparent outside) ---------------------
const wave = (() => {
  const W = 200, H = 200;
  const body = `<div id="z" style="background:transparent">
<div style="position:absolute;left:6px;top:6px;width:188px;height:188px;border-radius:50%;background:radial-gradient(100% 100% at 30% 15%,#FFFFFF 0%,#F4F9FF 40%,#CBE4FF 100%);box-shadow:inset 0 0 0 3px #1F85FF"></div>
<img id="buddy" style="left:8px;top:2px;width:184px;height:184px;clip-path:circle(46% at 50% 52%)"></div>`;
  const T = 5.0;
  return { name: 'brobuddy-wave', W, H, T, fps: 15, body, tl: () => ({ cmds: ['wave', ['point(0)', "play('01_idle_normal')"]], css: {}, html: {} }), buddy: true, transparent: true };
})();

const APPLY = `window.apply = async (s) => {
  for (const [id, st] of Object.entries(s.css || {})) { const e = document.getElementById(id); if (e) Object.assign(e.style, st); }
  for (const [id, h] of Object.entries(s.html || {})) { const e = document.getElementById(id); if (e) e.innerHTML = h; }
  for (const [id, h] of Object.entries(s.setText || {})) { const e = document.getElementById(id); if (e) e.textContent = h; }
  if (s.cursorFill) document.querySelector('#cur path').setAttribute('fill', s.cursorFill);
  const b = document.getElementById('buddy'); if (b && s.png) { b.src = s.png; await b.decode(); }
};`;

export default async ({ buddy, browser }) => {
  const meta = {};
  for (const g of [guide, modes, reminders, documents, safety, vietnamese, wave]) {
    if (ONLY.length && !ONLY.includes(g.name)) continue;
    const dir = path.join(FRAMES, g.name);
    fs.rmSync(dir, { recursive: true, force: true });
    fs.mkdirSync(dir, { recursive: true });
    const html = path.join(dir, '_stage.html');
    fs.writeFileSync(html, `<!doctype html><html><head><meta charset="utf-8"><style>${BASE}html,body{width:${g.W}px;height:${g.H}px;background:${g.transparent ? 'transparent' : '#F4F9FF'}}</style></head><body>${g.body}<script>${APPLY}</script></body></html>`);
    const stage = await browser.newPage({ viewport: { width: g.W, height: g.H }, deviceScaleFactor: 2 });
    await stage.goto(pathToFileURL(html).href);
    await stage.evaluate(async () => { await document.fonts.ready; await Promise.all([...document.images].filter((i) => i.src).map((i) => i.decode())); });
    const n = Math.round(g.T * g.fps);
    let state = '';
    const go = async (c) => { if (c && state !== c[0]) { state = c[0]; for (const js of c[1]) await buddy(js); } };
    if (g.buddy) {
      await buddy('setPaused(true)');
      // Pre-roll one whole cycle with the same commands: the last frame's state = the first's, no crossfade.
      for (let i = 0; i < n; i++) { await go(g.tl(i / g.fps).cmds); await buddy.frame(1 / g.fps); }
    }
    for (let i = 0; i <= n; i++) {
      const s = g.tl(i === n ? 0 : i / g.fps); // frame n replays t = 0: it must come out identical
      if (g.buddy) { await go(s.cmds); s.png = 'data:image/png;base64,' + (await buddy.frame(1 / g.fps)).toString('base64'); }
      await stage.evaluate((v) => window.apply(v), s);
      await stage.screenshot({ path: path.join(dir, `f${String(i).padStart(4, '0')}.png`), omitBackground: !!g.transparent });
    }
    await stage.close();
    // One frame past the end must equal frame 0 (seamless loop); checked, then dropped.
    const last = path.join(dir, `f${String(n).padStart(4, '0')}.png`);
    const seam = fs.readFileSync(last).equals(fs.readFileSync(path.join(dir, 'f0000.png')));
    fs.renameSync(last, path.join(dir, '_seam.png'));
    meta[g.name] = { fps: g.fps, frames: n, width: g.W, seam, transparent: !!g.transparent };
    console.log(g.name, n, 'frames, seam', seam ? 'identical' : 'DIFFERS');
  }
  const file = path.join(FRAMES, 'meta.json');
  const old = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : {};
  fs.writeFileSync(file, JSON.stringify({ ...old, ...meta }, null, 1));
};
