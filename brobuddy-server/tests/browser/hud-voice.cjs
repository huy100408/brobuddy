// Requires Playwright. Run: node brobuddy-server/tests/browser/hud-voice.cjs
// Optional: PLAYWRIGHT_MODULE and CHROME_PATH for an existing local installation.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const TERMS_VERSION = /^Version:\s*(\S+)/.exec(require('node:fs').readFileSync(require('node:path').resolve(__dirname, '../../src/brobuddy_server/static/hud/terms.md'), 'utf8'))[1];
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const assert = require('node:assert/strict');
const html = fs.readFileSync(path.resolve(__dirname, '../../src/brobuddy_server/static/hud.html'), 'utf8');
const assets = path.resolve(__dirname, '../../src/brobuddy_server/static/hud');
const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'brobuddy-hud-voice-'));
// A tiny WAV header; playback is stubbed, so only the bytes' type matters.
const wav = Buffer.from('UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YQAAAAA=', 'base64');
(async () => {
 const browser = await chromium.launch({executablePath:process.env.CHROME_PATH || undefined,headless:true});
 try {
  const context = await browser.newContext({viewport:{width:1280,height:860}});
  const page = await context.newPage();
  const errors = [], puts = [], synth = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.addInitScript(v => { try { localStorage.setItem('brobuddy.termsAccepted', v); } catch (e) {} }, TERMS_VERSION); // skip the terms gate
  await page.addInitScript(() => {
   if (!location.protocol.startsWith('http')) return;
   window.hudSent = []; window.played = []; window.paused = []; window.spoken = []; window.recs = [];
   window.playMs = 300;
   class TestSocket {
    constructor() { this.readyState=0; window.hudSocket=this; setTimeout(()=>{this.readyState=1;this.onopen?.();},20); }
    send(text) { window.hudSent.push(JSON.parse(text)); }
   }
   window.WebSocket=TestSocket;
   window.SpeechRecognition=class {
    constructor() { window.recs.push(this); this.stopped=false; }
    start() {}
    stop() { this.stopped=true; this.onend?.(); }
    abort() { this.stopped=true; this.onend?.(); }
   };
   HTMLMediaElement.prototype.play = function () {
    const el = this; window.played.push(el.src);
    el._t = setTimeout(()=>el.onended && el.onended(), window.playMs);
    return Promise.resolve();
   };
   HTMLMediaElement.prototype.pause = function () { clearTimeout(this._t); window.paused.push(this.src); };
   Object.defineProperty(window,'speechSynthesis',{configurable:true,value:{
    speak(u) { window.spoken.push(u.text); setTimeout(()=>u.onend && u.onend(), 150); },
    cancel() {}, getVoices() { return []; }
   }});
  });
  await page.route('http://127.0.0.1:19876/**', async route => {
   const req = route.request(), urlPath = new URL(req.url()).pathname;
   if(urlPath==='/hud') return route.fulfill({contentType:'text/html',body:html});
   if(urlPath.startsWith('/hud/assets/')) {
    const file = path.join(assets, path.basename(urlPath));
    if(!fs.existsSync(file)) return route.fulfill({status:404,body:''});
    return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':'audio/mpeg',body:fs.readFileSync(file)});
   }
   if(urlPath==='/api/voice/startup') return route.fulfill({status:204});
   if(urlPath==='/api/voice/synthesize') {
    synth.push({body:req.postDataJSON(),auth:!!req.headers()['authorization']});
    return route.fulfill({contentType:'audio/wav',body:wav});
   }
   let data={};
   if(urlPath==='/api/settings') {
    if(req.method()==='PUT') puts.push(req.postDataJSON());
    data={base_url:'http://127.0.0.1:11434/v1',protocol:'openai',model:'test-model',api_key_configured:false,honorific:'Captain',
     tts_engine:'kokoro',kokoro_voice:'am_fenrir',fish_model:'s2-pro',fish_reference_id:'5d54f31470f743a796e3ee669941d449',fish_api_key_configured:true};
   }
   return route.fulfill({contentType:'application/json',body:JSON.stringify(data)});
  });
  const ws = msg => page.evaluate(m=>hudSocket.onmessage({data:JSON.stringify(m)}),msg);
  await page.goto('http://127.0.0.1:19876/hud#token=test-server-token');
  await page.locator('#boot[data-phase="word"]').waitFor();
  // A 204 startup response requests the local browser voice fallback.
  await page.waitForFunction(()=>spoken.length>0);
  assert.equal(await page.evaluate(()=>spoken[0]),'Hello, Captain. BroBuddy is ready.');
  await page.locator('#boot:not([data-phase="loading"])').waitFor({timeout:15000});
  await page.locator('#boot').click();
  await page.locator('#boot').waitFor({state:'detached'});

  // Server audio plays as a blob and drives the speaking state.
  await page.evaluate(()=>{ window.playMs=600; });
  await ws({type:'voice',text:'Hello *there*',audio:'UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YQAAAAA=',format:'wav'});
  assert.match(await page.evaluate(()=>played.at(-1)),/^blob:/);
  assert.equal(await page.locator('#cornerVoice').innerText(),'Speaking');
  await page.waitForFunction(()=>document.querySelector('#cornerVoice').textContent==='Quiet');
  // No audio: browser speech in the selected language.
  await ws({type:'voice',text:'Fallback line',audio:null,format:'wav'});
  assert.equal(await page.evaluate(()=>spoken.at(-1)),'Fallback line');
  await page.waitForFunction(()=>document.querySelector('#cornerVoice').textContent==='Quiet');
  // Sending a command stops playback.
  await page.evaluate(()=>{ window.playMs=60000; });
  await ws({type:'voice',text:'Long reply',audio:'UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YQAAAAA=',format:'wav'});
  assert.equal(await page.locator('#cornerVoice').innerText(),'Speaking');
  await page.locator('#input').fill('Stop talking');
  await page.locator('#btnSend').click();
  assert.equal(await page.locator('#cornerVoice').innerText(),'Quiet');
  assert.match(await page.evaluate(()=>paused.at(-1)),/^blob:/);
  await ws({type:'task_completed',result:'Done'});
  await page.evaluate(()=>{ window.playMs=300; });

  // Voice view: hold to talk sends what was heard on release.
  await page.locator('.seg [data-go="voice"]').click();
  assert.equal(await page.locator('[data-view="voice"] .voice-copy p').innerText(),'Hold to talk');
  const mic = page.locator('[data-view="voice"] .mic-btn');
  const box = await mic.boundingBox();
  assert(box.width>=58,'voice mic is not the large Mac size');
  await page.mouse.move(box.x+box.width/2, box.y+box.height/2);
  await page.mouse.down();
  await page.waitForFunction(()=>document.querySelector('[data-view="voice"] .mic-btn').classList.contains('live'));
  await page.screenshot({path:path.join(shots,'voice-held.png')});
  await page.evaluate(()=>{ const r=[{transcript:'what time is it'}]; r.isFinal=true; recs.at(-1).onresult({results:[r]}); });
  await page.mouse.up();
  assert(await page.evaluate(()=>recs.at(-1).stopped),'release did not stop the recogniser');
  assert.equal(await page.evaluate(()=>hudSent.filter(x=>x.type==='command').at(-1).text),'what time is it');
  await ws({type:'task_completed',result:'Done'});
  await page.waitForFunction(()=>!document.querySelector('[data-view="voice"] .mic-btn').classList.contains('live'));
  await page.screenshot({path:path.join(shots,'voice.png')});

  // Settings: Mac Speech & Audio Synthesis fields, write-only Fish key, Test Voice.
  await page.locator('.seg [data-go="settings"]').click();
  await page.locator('[data-cat="voice"]').click();
  await page.waitForFunction(()=>!document.querySelector('#sSave').disabled);
  assert.equal(await page.locator('#modVoice [aria-label="Kokoro voice"] .on').innerText(),'Fenrir (M)');
  await page.locator('#modVoice [data-v="fish"]').click();
  const key = page.locator('#modVoice input[type=password]');
  assert.equal(await key.inputValue(),'');
  assert.match(await key.getAttribute('placeholder'),/Saved/);
  assert.equal(await page.locator('#modVoice [aria-label="Fish model"] .on').innerText(),'s2-pro');
  await page.screenshot({path:path.join(shots,'settings-voice.png')});
  await page.locator('#modVoice').getByText('Test Voice').click();
  await page.waitForFunction(()=>document.querySelector('#modVoice .vx-msg').textContent.includes('server voice'));
  assert.deepEqual(synth[0],{body:{text:'This is BroBuddy.',language:'en'},auth:true});
  assert.match(await page.evaluate(()=>played.at(-1)),/^blob:/);
  await page.locator('#modVoice [data-v="s1"]').click();
  await key.fill('test-fish-key');
  await page.locator('#sSave').click();
  await page.waitForFunction(()=>document.querySelector('#status').textContent.includes('Settings saved'));
  assert.equal(puts.at(-1).tts_engine,'fish');
  assert.equal(puts.at(-1).fish_model,'s1');
  assert.equal(puts.at(-1).kokoro_voice,'am_fenrir');
  assert.equal(puts.at(-1).fish_api_key,'test-fish-key');
  // Leaving the key empty keeps the saved one.
  await page.locator('.seg [data-go="settings"]').click();
  await page.locator('[data-cat="voice"]').click();
  await page.waitForFunction(()=>!document.querySelector('#sSave').disabled);
  assert.equal(await key.inputValue(),'');
  const saved = puts.length;
  await page.locator('#sSave').click();
  while(puts.length===saved) await page.waitForTimeout(20);
  assert.equal('fish_api_key' in puts.at(-1),false);

  // "Hey BroBuddy" stays off until enabled, then sends only what follows the wake word.
  const before = await page.evaluate(()=>recs.length);
  await page.waitForTimeout(500);
  assert.equal(await page.evaluate(()=>recs.length),before,'wake word started while disabled');
  await page.locator('.seg [data-go="settings"]').click();
  await page.locator('[data-cat="voice"]').click();
  await page.locator('#modVoice .switchline').nth(1).click();
  await page.waitForFunction(n=>recs.length>n && recs.at(-1).continuous,before);
  await page.locator('#sCancel').click();
  await page.evaluate(()=>{ const r=[{transcript:'the weather is nice'}]; recs.at(-1).onresult({results:[r]}); });
  await page.waitForTimeout(1600);
  const count = await page.evaluate(()=>hudSent.filter(x=>x.type==='command').length);
  await page.evaluate(()=>{ const r=[{transcript:'hey BroBuddy open notes'}]; recs.at(-1).onresult({results:[r]}); });
  await page.waitForFunction(n=>hudSent.filter(x=>x.type==='command').length>n,count);
  assert.equal(await page.evaluate(()=>hudSent.filter(x=>x.type==='command').at(-1).text),'open notes');
  await ws({type:'task_completed',result:'Done'});
  // Muted while BroBuddy talks.
  await page.waitForFunction(()=>!recs.at(-1).stopped);
  await page.evaluate(()=>{ window.playMs=800; });
  await ws({type:'voice',text:'Reply',audio:'UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0YQAAAAA=',format:'wav'});
  assert(await page.evaluate(()=>recs.at(-1).stopped),'wake word kept listening while speaking');
  await page.waitForFunction(()=>document.querySelector('#cornerVoice').textContent==='Quiet');
  await page.waitForFunction(()=>!recs.at(-1).stopped);

  for(const size of [{width:375,height:812},{width:1040,height:800}]) {
   await page.setViewportSize(size);
   await page.locator('.seg [data-go="settings"]').click();
   await page.locator('[data-cat="voice"]').click();
   assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),`overflow at ${size.width}`);
   assert(await page.evaluate(()=>[...document.querySelectorAll('#modVoice .vx-seg')].every(s=>s.scrollWidth<=s.clientWidth+1)),`segment overflow at ${size.width}`);
   await page.screenshot({path:path.join(shots,`settings-${size.width}.png`),fullPage:true});
   await page.locator('.seg [data-go="voice"]').click();
   await page.screenshot({path:path.join(shots,`voice-${size.width}.png`)});
  }
  assert.deepEqual(errors,[]);
  console.log('PASS: local startup greeting, server audio, speech fallback, stop on command, hold to talk, voice settings load/save, write-only Fish key, Test Voice, Hey BroBuddy wake word and ducking, 375px layout, no JS errors');
  console.log('Screenshots: '+shots);
 } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exit(1)});
