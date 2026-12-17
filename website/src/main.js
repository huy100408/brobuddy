// Page shell: starts the WebGL stage, or falls back to a static poster. Everything here is plain DOM and works
// without WebGL: the dock popovers, the mini "where is the button?" demo, the approval card, .buddy packs, the
// notch, "Hear BroBuddy" and the opt-in sounds. The stage listens for the `brobuddy:*` events dispatched below.
// (The language switch, copy buttons and terms gate are classic scripts in public/assets.)
const root = document.documentElement;
const canvas = document.getElementById('stage');
const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
const $ = (q, el = document) => el.querySelector(q), $$ = (q, el = document) => [...el.querySelectorAll(q)];
const emit = (name, detail) => document.dispatchEvent(new CustomEvent('brobuddy:' + name, { detail }));
const vi = () => root.lang === 'vi';
const inLang = (el) => ($(`[lang="${vi() ? 'vi' : 'en'}"]`, el) || el).textContent;

function fallback(err) {
  if (err) console.warn('BroBuddy 3D stage unavailable:', err.message || err);
  root.classList.remove('webgl', 'webgl-ready');
  root.classList.add('no-webgl');
  if (!fallback.done) { fallback.done = true; trackActs(); }
  if ($('.poster')) return;
  // portrait screens get the portrait still, so the whole wordmark stays in frame
  const tall = matchMedia('(max-aspect-ratio: 4/5)').matches, img = new Image();
  img.className = tall ? 'poster poster-tall' : 'poster'; img.alt = '';
  img.src = new URL(tall ? 'poster-tall.jpg' : 'poster.jpg', $('script[src$="boot.js"]').src).href;
  canvas.after(img);
}
// No render loop in the fallback: the act rail and the act-aware styles (the dock's Download button bows out in the finale)
// follow whichever section crosses the middle of the screen.
function trackActs() {
  const acts = $$('.act'), railLinks = $$('.rail a');
  const io = new IntersectionObserver((entries) => {
    for (const en of entries) {
      if (!en.isIntersecting) continue;
      const i = acts.indexOf(en.target); root.dataset.act = i;
      railLinks.forEach((a, k) => (k === i ? a.setAttribute('aria-current', 'true') : a.removeAttribute('aria-current')));
    }
  }, { rootMargin: '-45% 0px -45% 0px' });
  acts.forEach((a) => io.observe(a));
}

if (/[?&]nowebgl=1\b/.test(location.search) || !window.WebGL2RenderingContext) fallback();
else {
  root.classList.add('webgl');
  root.classList.toggle('reduced', reduced);
  import('./stage/index.js').then((m) => m.start({ canvas, reduced })).catch(fallback);
}

// ---- dock popovers: "More" (all downloads) and "Demo" (the mini demo)
const dock = $('.dock'), more = $('.more:not(.demo)', dock), demoBtn = $('.more.demo', dock);
function openDock(which) {                              // 'open' | 'demo-open' | null
  dock.classList.toggle('open', which === 'open'); dock.classList.toggle('demo-open', which === 'demo-open');
  more.setAttribute('aria-expanded', String(which === 'open')); demoBtn.setAttribute('aria-expanded', String(which === 'demo-open'));
  if (which === 'demo-open') mini(mini.id || 'export');
}
more.addEventListener('click', () => openDock(dock.classList.contains('open') ? null : 'open'));
demoBtn.addEventListener('click', () => openDock(dock.classList.contains('demo-open') ? null : 'demo-open'));
addEventListener('keydown', (e) => {
  if (e.key !== 'Escape' || !dock.matches('.open, .demo-open')) return;
  const back = dock.classList.contains('open') ? more : demoBtn; openDock(null); back.focus();
});
addEventListener('pointerdown', (e) => { if (dock.matches('.open, .demo-open') && !dock.contains(e.target)) openDock(null); });
$('.md-go')?.addEventListener('click', () => openDock(null));

// ---- mini demo: ask where a control is; BroBuddy flies there and circles it (instant with reduced motion)
const md = $('.md'), mdBox = $('.dock-demo'), mdQ = $('#md-q'), mdAsks = $$('[data-md-ask]');
const MD = { export: [277, 18, 38, 15], dark: [289, 109, 24, 14], size: [251, 75, 60, 16] };      // centre x, y, radius x, y in the SVG
let mdTimers = [];
function mini(id) {
  if (!md || !MD[id]) return;
  mini.id = id;
  const [cx, cy, rx, ry] = MD[id], q = inLang(mdAsks.find((b) => b.dataset.mdAsk === id)), bb = $('.md-bb', md), ink = $('.md-ink', md), pin = $('.md-pin', md);
  mdTimers.forEach(clearTimeout); mdTimers = [];
  const at = (ms, fn) => (reduced ? fn() : mdTimers.push(setTimeout(fn, ms)));
  mdAsks.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.mdAsk === id)));
  md.classList.remove('ink', 'pin'); mdBox.classList.remove('done'); mdBox.firstElementChild.classList.add('typing');
  bb.style.transform = ''; mdQ.textContent = reduced ? q : '';
  let d = '';                                           // a slightly wobbly loop that overshoots its start, like a pen would
  for (let i = 0; i <= 44; i++) { const u = i / 44, a = -2.5 + u * Math.PI * 2 * 1.1, k = 1 + 0.06 * Math.sin(a * 3 + cx) + u * 0.07; d += `${i ? 'L' : 'M'}${(cx + Math.cos(a) * rx * k).toFixed(1)} ${(cy + Math.sin(a) * ry * k).toFixed(1)}`; }
  ink.setAttribute('d', d);
  pin.setAttribute('transform', `translate(${cx - rx - 5} ${cy})`);
  const typed = q.length * 26;
  for (let i = 1; i <= q.length; i++) at(i * 26, () => { mdQ.textContent = q.slice(0, i); });
  at(typed + 250, () => { mdBox.firstElementChild.classList.remove('typing'); bb.style.transform = `translate(340px, ${cy + 30}px)`; });   // beside the window, pen toward the control
  at(typed + 1050, () => md.classList.add('ink'));
  at(typed + 1900, () => md.classList.add('pin'));
  at(typed + 2150, () => { mdBox.classList.add('done'); $('#live').textContent = inLang($('.md-found')); });
}
mdAsks.forEach((b) => b.addEventListener('click', () => mini(b.dataset.mdAsk)));

// ---- the approval card: Approve / Deny / Ask again
const card = $('#approval');
card?.addEventListener('click', (e) => {
  const b = e.target.closest('[data-answer]');
  if (!b) return;
  const state = b.dataset.answer;
  card.dataset.state = state;
  emit('approval', state); if (state !== 'ask') sound(state === 'approved' ? 'yes' : 'no');
  const next = state === 'ask' ? $('[data-answer="approved"]', card) : $('.card-r', card);
  next.focus({ preventScroll: true });
  $('#live').textContent = state === 'ask' ? '' : inLang($(state === 'approved' ? '.ok' : '.no', card));
});

// ---- .buddy packs: try one on, copy its install line
const packCmd = $('#pack-cmd'), packs = $$('[data-pack]');
packs.forEach((b) => b.addEventListener('click', () => {
  const on = b.getAttribute('aria-pressed') !== 'true';
  packs.forEach((x) => x.setAttribute('aria-pressed', String(on && x === b)));
  packCmd.hidden = !on; $('code', packCmd).textContent = 'brobuddy add github:huy100408/' + b.dataset.repo;
  emit('pack', on ? b.dataset.pack : null);
}));

// ---- notch easter egg
const notch = $('.notch');
notch?.addEventListener('click', () => { const on = notch.getAttribute('aria-pressed') !== 'true'; notch.setAttribute('aria-pressed', String(on)); if (on) sound('pop'); });

// ---- "Hear BroBuddy": a greeting through the Web Speech API (the browser's own voice; no audio files)
const hear = $('#hear'), synth = window.speechSynthesis;
if (!synth || !window.SpeechSynthesisUtterance) root.classList.add('no-speech');
else {
  synth.getVoices();                                    // some browsers only fill the list after the first call
  const done = () => { hear.classList.remove('speaking'); emit('talk', false); };
  hear.addEventListener('click', () => {
    if (synth.speaking) { synth.cancel(); return done(); }
    const lang = vi() ? 'vi-VN' : 'en-US', u = new SpeechSynthesisUtterance(vi() ? 'Xin chào, BroBuddy đây. BroBuddy chỉ chỗ cần bấm, còn bạn là người quyết định.' : "Hi, I'm BroBuddy. I point at things, and you make the call.");
    u.lang = lang; u.voice = synth.getVoices().find((v) => v.lang.replace('_', '-').startsWith(lang.slice(0, 2))) || null;
    u.pitch = 1.25; u.rate = 1.02;
    u.onstart = () => { hear.classList.add('speaking'); emit('talk', true); };
    u.onend = u.onerror = done;
    synth.speak(u);
  });
  addEventListener('pagehide', () => synth.cancel());
}

// ---- opt-in sounds (muted until the speaker button is pressed): marimba pops and a shield chime, synthesised
const snd = $('.snd');
let audio = null;
function note(freq, at, len, gain = 0.2) {
  const t = audio.currentTime + at, g = audio.createGain();
  g.gain.setValueAtTime(0.0001, t); g.gain.exponentialRampToValueAtTime(gain, t + 0.008); g.gain.exponentialRampToValueAtTime(0.0001, t + len);
  g.connect(audio.destination);
  for (const [mult, vol] of [[1, 1], [4, 0.22]]) {                                  // a marimba bar: fundamental plus the 4th partial
    const o = audio.createOscillator(), og = audio.createGain();
    o.frequency.value = freq * mult; og.gain.value = vol; o.connect(og).connect(g); o.start(t); o.stop(t + len + 0.02);
  }
}
function sound(name) {
  if (!audio || snd.getAttribute('aria-pressed') !== 'true') return;
  if (name === 'chime') { note(880, 0, 0.7, 0.12); note(1318.5, 0.07, 0.9, 0.1); }
  else if (name === 'yes') { note(523.25, 0, 0.3); note(659.25, 0.09, 0.3); note(783.99, 0.18, 0.5); }
  else if (name === 'no') { note(392, 0, 0.3); note(311.13, 0.12, 0.45); }
  else if (name === 'pet') { note(659.25, 0, 0.22, 0.1); note(880, 0.08, 0.3, 0.08); }
  else if (name === 'dance') [523.25, 659.25, 783.99, 1046.5, 783.99, 1046.5].forEach((f, i) => note(f, i * 0.11, 0.25, 0.14));
  else if (name === 'tada') { note(783.99, 0, 0.2); note(1046.5, 0.1, 0.25); note(1318.5, 0.2, 0.6, 0.14); }
  else note([523.25, 587.33, 659.25, 783.99][Math.floor(Math.random() * 4)], 0, 0.32);
}
snd?.addEventListener('click', () => {
  const on = snd.getAttribute('aria-pressed') !== 'true';
  snd.setAttribute('aria-pressed', String(on));
  if (!on) return;
  audio ??= new (window.AudioContext || window.webkitAudioContext)();
  audio.resume(); sound('pop');
});
document.addEventListener('brobuddy:sfx', (e) => sound(e.detail));

// ---- type "bro" anywhere (outside a text field): BroBuddy dances
let typed = '';
addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey || e.key.length !== 1 || e.target.closest?.('input, textarea, [contenteditable]')) return;
  typed = (typed + e.key.toLowerCase()).slice(-3);
  if (typed !== 'bro') return;
  typed = ''; emit('dance'); sound('dance');
  root.classList.add('dancing'); setTimeout(() => root.classList.remove('dancing'), 4200);
  $('#live').textContent = vi() ? 'BroBuddy đang nhảy!' : 'BroBuddy is dancing!';
});

// ---- a download that really started (the terms gate cancels the first click until the terms are accepted):
// a little confetti pop from the button, and BroBuddy cheers
const TINTS = ['#1F85FF', '#FFC94A', '#EC7E7C', '#1FB43A', '#E6D5B7'];
document.addEventListener('click', (e) => {
  const a = e.target.closest?.('a[download]');
  if (!a || e.defaultPrevented) return;
  emit('cheer'); sound('tada');
  if (reduced) return;
  const r = a.getBoundingClientRect(), box = document.createElement('div');
  box.className = 'confetti'; box.style.cssText = `left:${r.left + r.width / 2}px;top:${r.top + r.height / 2}px`;
  for (let i = 0; i < 18; i++) {
    const p = document.createElement('i'), ang = (i / 18) * Math.PI * 2 + Math.random() * 0.3, d = 60 + Math.random() * 70;
    p.style.cssText = `--x:${(Math.cos(ang) * d).toFixed(0)}px;--y:${(Math.sin(ang) * d - 40).toFixed(0)}px;--r:${(Math.random() * 720 - 360).toFixed(0)}deg;background:${TINTS[i % 5]}`;
    box.appendChild(p);
  }
  document.body.appendChild(box); setTimeout(() => box.remove(), 1100);
});

// ---- magnetic buttons: the dock, the finale downloads and the chips lean toward the pointer (fine pointers only)
if (!reduced && matchMedia('(pointer: fine)').matches) {
  let mag = null, magR = null;
  const MAG = '.get, .more, .chip, .fin-btn:not(.off), .poses button, .rich .asks button, .card-b button';
  const release = () => { if (mag) { mag.style.translate = ''; mag = null; } };
  addEventListener('pointermove', (e) => {
    const el = e.target.closest?.(MAG);
    if (el !== mag) { release(); if (el) { mag = el; magR = el.getBoundingClientRect(); } }   // measured once, before it moves
    if (!el) return;
    const r = magR;
    el.style.translate = `${((e.clientX - r.left - r.width / 2) * 0.18).toFixed(1)}px ${((e.clientY - r.top - r.height / 2) * 0.28).toFixed(1)}px`;
  }, { passive: true });
  addEventListener('pointerleave', release); addEventListener('scroll', release, { passive: true });
}
