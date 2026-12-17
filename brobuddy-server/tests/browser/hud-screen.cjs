// Live screen module test. Requires Playwright. Run: node brobuddy-server/tests/browser/hud-screen.cjs
// Optional: PLAYWRIGHT_MODULE and CHROME_PATH for an existing local installation.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const TERMS_VERSION = /^Version:\s*(\S+)/.exec(require('node:fs').readFileSync(require('node:path').resolve(__dirname, '../../src/brobuddy_server/static/hud/terms.md'), 'utf8'))[1];
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const assert = require('node:assert/strict');
const html = fs.readFileSync(path.resolve(__dirname, '../../src/brobuddy_server/static/hud.html'), 'utf8');
const assets = path.resolve(__dirname, '../../src/brobuddy_server/static/hud');
const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'brobuddy-hud-screen-'));
(async () => {
 const browser = await chromium.launch({executablePath:process.env.CHROME_PATH || undefined,headless:true});
 try {
  const context = await browser.newContext({viewport:{width:1280,height:860}});
  const page = await context.newPage();
  const errors = [], puts = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.addInitScript(v => { try { localStorage.setItem('brobuddy.termsAccepted', v); } catch (e) {} }, TERMS_VERSION); // skip the terms gate
  await page.addInitScript(() => {
   if (!location.protocol.startsWith('http')) return;
   window.hudSent = []; window.screenSockets = []; window.screenSent = [];
   class TestSocket {
    constructor(url, protocols) {
     this.url = url; this.protocols = protocols || []; this.readyState = 0; this.closed = false;
     this.screen = url.includes('/ws/screen');
     if (this.screen) window.screenSockets.push(this); else window.hudSocket = this;
     setTimeout(() => { if (this.closed) return; this.readyState = 1; this.onopen?.(); }, 20);
    }
    send(text) { (this.screen ? window.screenSent : window.hudSent).push(JSON.parse(text)); }
    close() { if (this.closed) return; this.closed = true; this.readyState = 3; setTimeout(() => this.onclose?.({code:1000}), 0); }
   }
   window.WebSocket = TestSocket;
   window.SpeechRecognition = class { start() {} stop() {} };
   // Server side of the fake: push init + JPEG frames into the newest screen socket.
   window.screenNow = () => window.screenSockets.at(-1);
   window.pushFrames = async (n, gap) => {
    const c = document.createElement('canvas'); c.width = 320; c.height = 180;
    const g = c.getContext('2d');
    for (let i = 0; i < n; i++) {
     const grad = g.createLinearGradient(0, 0, 320, 180);
     grad.addColorStop(0, '#0b3d5c'); grad.addColorStop(1, '#2a9d8f');
     g.fillStyle = grad; g.fillRect(0, 0, 320, 180);
     g.fillStyle = '#fff'; g.fillRect(20, 20, 120, 16); g.fillRect(20 + i * 4, 120, 40, 40);
     const blob = await new Promise(r => c.toBlob(r, 'image/jpeg', 0.8));
     window.screenNow().onmessage?.({data: blob});
     await new Promise(r => setTimeout(r, gap));
    }
   };
  });
  await page.route('http://127.0.0.1:19876/**', async route => {
   const req = route.request(), urlPath = new URL(req.url()).pathname;
   if(urlPath==='/hud') return route.fulfill({contentType:'text/html',body:html});
   if(urlPath.startsWith('/hud/assets/')) {
    const file = path.join(assets, path.basename(urlPath));
    if(!fs.existsSync(file)) return route.fulfill({status:404,body:''});
    return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':'audio/mpeg',body:fs.readFileSync(file)});
   }
   let data = {};
   if(urlPath==='/api/settings') {
    if(req.method()==='PUT') puts.push(JSON.parse(req.postData()));
    data = {base_url:'http://127.0.0.1:11434/v1',protocol:'openai',model:'test-model',api_key_configured:false,honorific:'Sir'};
   }
   return route.fulfill({contentType:'application/json',body:JSON.stringify(data)});
  });
  const last = type => page.evaluate(t => screenSent.filter(x => x.type === t).at(-1), type);

  await page.goto('http://127.0.0.1:19876/hud#token=test-server-token');
  await page.locator('#boot[data-phase="word"]').waitFor();
  await page.locator('#boot:not([data-phase="loading"])').waitFor({timeout:15000});
  await page.locator('#boot').click();
  await page.locator('#boot').waitFor({state:'detached'});
  assert.equal(await page.evaluate(() => screenSockets.length), 0, 'screen socket opened outside the Screen view');
  assert.equal(await page.locator('#cornerFps').innerText(), '—');

  // Opening the Screen view connects /ws/screen with the server token.
  await page.locator('.navbtn[data-go="screen"]').click();
  await page.waitForFunction(() => screenSockets.length === 1 && screenNow().readyState === 1);
  const url = new URL(await page.evaluate(() => screenNow().url));
  assert.equal(url.pathname, '/ws/screen');
  assert.equal(url.search, '', 'the token must not be in the socket URL');
  assert.deepEqual(await page.evaluate(() => screenNow().protocols), ['brobuddy.v1', 'token.test-server-token']);
  await page.screenshot({path:path.join(shots,'screen-waiting.png')});
  await page.evaluate(() => screenNow().onmessage({data: JSON.stringify({type:'init',width:1920,height:1080,fps:30,scale:1})}));
  await page.evaluate(() => pushFrames(14, 80));
  assert.equal(await page.locator('#scrState').innerText(), 'DISPLAY LIVE');
  assert.equal(await page.locator('#scrDim').innerText(), '1920×1080');
  assert(await page.locator('#scrPh').isHidden(), 'placeholder still shown with frames');
  assert.match(await page.locator('#scrFps').innerText(), /^\d+\.\d FPS$/);
  assert.notEqual(await page.locator('#scrFps').innerText(), '0.0 FPS');
  assert.equal(await page.locator('#tel-display').innerText(), '1920×1080');
  assert.match(await page.locator('#tel-screen').innerText(), /^[1-9]\d*\.\d FPS · \d+ MS$/);
  assert.match(await page.locator('#cornerFps').innerText(), /^\d+ FPS$/);
  const painted = await page.evaluate(() => {
   const c = document.querySelector('#scrCanvas'), g = c.getContext('2d');
   const p = g.getImageData(c.width / 2, c.height / 2, 1, 1).data; return p[3] > 0 && (p[0] + p[1] + p[2]) > 30;
  });
  assert(painted, 'frame not drawn on the canvas');

  // Latency from the server's ping reply.
  await page.evaluate(() => screenNow().onmessage({data: JSON.stringify({status:'ok',action:'pong',timestamp:Date.now()/1000 - 0.05})}));
  assert.match(await page.locator('#scrLat').innerText(), /^(4\d|5\d|6\d) ms$/);

  // Pointer modes send only messages the server accepts.
  const box = await page.locator('#scrView').boundingBox();
  const cx = box.x + box.width / 2, cy = box.y + box.height / 2;
  await page.mouse.click(cx, cy);
  let m = await last('tap');
  assert.equal(m.normalized, true); assert.equal(m.button, 'left'); assert.equal(m.double, false);
  assert(Math.abs(m.x - 0.5) < 0.01 && Math.abs(m.y - 0.5) < 0.01, 'tap not centred');
  await page.mouse.click(cx, cy, {button:'right'});
  m = await last('click'); assert.equal(m.button, 'right');
  await page.locator('[data-mode="double"]').click();
  await page.mouse.click(cx, cy);
  assert.equal((await last('tap')).double, true);
  await page.locator('[data-mode="drag"]').click();
  await page.mouse.move(cx - 100, cy); await page.mouse.down(); await page.mouse.move(cx + 100, cy, {steps:5}); await page.mouse.up();
  m = await last('drag');
  assert(m.from_x < m.to_x && m.normalized === true && m.button === 'left', 'drag payload');
  await page.locator('[data-mode="scroll"]').click();
  await page.mouse.move(cx, cy); await page.mouse.wheel(0, 120);
  m = await last('scroll'); assert(m.dy < 0 && m.dx === 0, 'wheel down should scroll down');
  // Ctrl+wheel zooms locally; 1:1 resets.
  await page.locator('[data-mode="pan"]').click();
  await page.mouse.move(cx, cy); await page.keyboard.down('Control'); await page.mouse.wheel(0, -300); await page.keyboard.up('Control');
  assert(await page.locator('#scrOne').isVisible(), '1:1 not shown after zoom');
  await page.screenshot({path:path.join(shots,'screen-zoomed.png')});
  await page.locator('#scrOne').click();
  assert(await page.locator('#scrOne').isHidden());
  const types = await page.evaluate(() => [...new Set(screenSent.map(x => x.type))]);
  for (const t of types) assert(['tap','click','move','drag','scroll','type_text','key','hotkey','ping'].includes(t), 'unsupported message '+t);

  // Keyboard bar.
  await page.locator('#scrKb').click();
  await page.locator('#scrKeys').waitFor();
  await page.locator('[data-mod="command"]').click();
  await page.locator('#scrText').fill('c');
  await page.locator('#scrSend').click();
  m = await last('key'); assert.equal(m.key, 'c'); assert.deepEqual(m.modifiers, ['command']);
  assert.equal(await page.locator('[data-mod="command"]').getAttribute('aria-pressed'), 'false');
  await page.locator('[data-key="escape"]').click();
  m = await last('key'); assert.equal(m.key, 'escape'); assert.equal(m.modifiers, undefined);
  await page.locator('[data-hot="command,v"]').click();
  assert.deepEqual((await last('hotkey')).keys, ['command','v']);
  await page.locator('#scrText').fill('hello world');
  await page.locator('#scrText').press('Enter');
  assert.equal((await last('type_text')).text, 'hello world');
  await page.screenshot({path:path.join(shots,'screen-keyboard.png')});

  for (const size of [{width:375,height:812},{width:812,height:375}]) {
   await page.setViewportSize(size);
   await page.waitForTimeout(100);
   const wide = await page.evaluate(() => [...document.querySelectorAll('body *')].filter(e => e.getBoundingClientRect().right > innerWidth + 1 && e.offsetParent).map(e => e.tagName + '#' + e.id + '.' + e.className).slice(0, 8));
   assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow at ${size.width}: ${wide}`);
   const tools = await page.locator('.scr-tools').boundingBox();
   assert(tools.x + tools.width <= size.width + 1, `toolbar overflow at ${size.width}`);
   const v = await page.locator('#scrView').boundingBox();
   assert(v.height > 40, `viewport collapsed at ${size.width}x${size.height}`);
   await page.screenshot({path:path.join(shots,`screen-${size.width}.png`)});
  }
  await page.locator('#scrKbClose').click();
  await page.setViewportSize({width:375,height:812});
  await page.screenshot({path:path.join(shots,'screen-375-nokb.png')});
  await page.setViewportSize({width:1280,height:860});

  // Leaving the view disconnects and stays disconnected.
  const first = await page.evaluate(() => screenSockets.length);
  await page.locator('.seg [data-go="telemetry"]').click();
  await page.waitForTimeout(1300);
  assert(await page.evaluate(() => screenNow().closed), 'socket left open after leaving the view');
  assert.equal(await page.evaluate(() => screenSockets.length), first, 'reconnected while hidden');
  assert.equal(await page.locator('#cornerFps').innerText(), '—');
  // Coming back reconnects; a server drop reconnects with backoff.
  await page.locator('.seg [data-go="screen"]').click();
  await page.waitForFunction(n => screenSockets.length === n + 1 && screenNow().readyState === 1, first);
  await page.evaluate(() => { const s = screenNow(); s.readyState = 3; s.onclose({code:1006}); });
  assert.match(await page.locator('#scrErr').innerText(), /Reconnecting/);
  await page.waitForFunction(n => screenSockets.length === n + 2, first, {timeout:3000});
  await page.waitForFunction(() => screenNow().readyState === 1);
  // Manual disconnect does not reconnect.
  await page.locator('#scrToggle').click();
  await page.waitForTimeout(1300);
  assert(await page.evaluate(() => screenNow().closed));
  assert.equal(await page.evaluate(() => screenSockets.length), first + 2);
  assert(await page.locator('#scrGo').isVisible());
  await page.screenshot({path:path.join(shots,'screen-offline.png')});
  await page.locator('#scrGo').click();
  await page.waitForFunction(n => screenSockets.length === n + 3, first);

  // Settings > Connection > Screen Streaming: saved on this PC, never sent to the server.
  await page.locator('.seg [data-go="settings"]').click();
  await page.locator('[data-cat="connection"]').click();
  await page.waitForFunction(() => !document.querySelector('#sSave').disabled);
  assert.equal(await page.locator('#stFps').innerText(), '20 fps');
  await page.locator('[data-step="fps,1"]').click();
  await page.locator('[data-step="quality,5"]').click();
  await page.locator('#stRe').uncheck();
  await page.locator('#modStream').scrollIntoViewIfNeeded();
  await page.screenshot({path:path.join(shots,'settings-stream.png')});
  await page.locator('#sSave').click();
  await page.waitForFunction(() => localStorage.getItem('brobuddy.screen.fps') === '21');
  assert.equal(await page.evaluate(() => localStorage.getItem('brobuddy.screen.quality')), '70');
  assert.equal(await page.evaluate(() => localStorage.getItem('brobuddy.screen.reconnect')), '0');
  assert.equal(puts.length, 1);
  assert(!Object.keys(puts[0]).some(k => /fps|quality|reconnect|screen/i.test(k)), 'stream prefs leaked into PUT');
  await page.setViewportSize({width:375,height:812});
  await page.locator('.seg [data-go="settings"]').click();
  await page.locator('[data-cat="connection"]').click();
  assert.equal(await page.locator('#stFps').innerText(), '21 fps');
  await page.locator('#modStream').scrollIntoViewIfNeeded();
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'settings overflow at 375');
  await page.screenshot({path:path.join(shots,'settings-stream-375.png')});
  await page.locator('[data-cat="general"]').click();
  await page.locator('[data-appear="light"]').click();
  await page.setViewportSize({width:1280,height:860});
  await page.locator('.seg [data-go="screen"]').click();
  await page.evaluate(() => pushFrames(3, 60));
  await page.locator('#scrKb').click();
  await page.screenshot({path:path.join(shots,'screen-light.png')});

  assert.deepEqual(errors, []);
  console.log('PASS: connects only on the Screen view, token auth, frames drawn, FPS/latency/display telemetry, tap/right/double/drag/scroll payloads, zoom + 1:1, keyboard bar, responsive 375/812, disconnect on leave, backoff reconnect, manual disconnect, stream settings saved locally, light theme, no JS errors');
  console.log('Screenshots: '+shots);
 } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exit(1)});
