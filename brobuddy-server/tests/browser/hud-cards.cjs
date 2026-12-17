// Requires Playwright. Run: node brobuddy-server/tests/browser/hud-cards.cjs
// Optional: PLAYWRIGHT_MODULE and CHROME_PATH for an existing local installation.
// Pushes sample hud payloads through a fake WebSocket and checks the cards from static/hud/cards.js.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const TERMS_VERSION = /^Version:\s*(\S+)/.exec(require('node:fs').readFileSync(require('node:path').resolve(__dirname, '../../src/brobuddy_server/static/hud/terms.md'), 'utf8'))[1];
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const assert = require('node:assert/strict');
const staticDir = path.resolve(__dirname, '../../src/brobuddy_server/static');
const html = fs.readFileSync(path.join(staticDir, 'hud.html'), 'utf8');
const globe = fs.readFileSync(path.join(staticDir, 'globe.html'), 'utf8');
const assets = path.join(staticDir, 'hud');
const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'brobuddy-hud-cards-'));
const PIXEL = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkqP9fDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'base64');

const weather = {type:'weather',city:'Hanoi',temp_c:31.4,feels_like_c:36,humidity:70,wind_kmh:12.5,code:63,lat:21.03,lon:105.85,
 hourly:[['13:00',31,63],['14:00',32,63],['15:00',33,2],['16:00',32,2],['17:00',30,1],['18:00',29,0],['19:00',28,0],['20:00',27,0]].map(([time,temp_c,code])=>({time,temp_c,code}))};
const pictures = {type:'pictures',query:'red pandas',items:[
 {title:'Red panda <b>on a branch</b>',thumb:'https://upload.wikimedia.org/wikipedia/commons/thumb/a/a1/Panda.jpg/320px-Panda.jpg',page:'https://example.org/1'},
 {title:'Second panda',thumb:'https://img.example.org/2.jpg',page:'https://example.org/2'},
 {title:'Duplicate',thumb:'https://img.example.org/2.jpg'},
 {title:'Script URL',thumb:'javascript:alert(1)'},
 {title:'Broken image',thumb:'https://img.example.org/broken.jpg'}]};
const youtube = {type:'youtube',video_id:'dQw4w9WgXcQ',query:'never gonna',title:'Never Gonna Give You Up'};
const chart = {type:'chart',title:'Weekly steps',kind:'bar',labels:['Mon','Tue','Wed','Thu','Fri'],values:[4000,8000,6500,12000,9000]};
const line = {type:'chart',title:'Temperature',kind:'line',labels:['A','B','C','D'],values:[1,4,2,5]};
const website = {type:'website',url:'https://example.com/docs?q=1',title:'Example docs'};
const badSite = {type:'website',url:'javascript:alert(1)',title:'Bad'};
const files = {type:'files',query:'report',items:[{name:'report.pdf',path:'C:\\Users\\me\\Documents\\report.pdf',is_dir:false,size:1200},{name:'Reports',path:'C:\\Users\\me\\Reports',is_dir:true}]};
const earth = {type:'earth',origin:{name:'Hanoi',lat:21.03,lon:105.85,elev_m:12},dest:{name:'Paris',lat:48.86,lon:2.35,elev_m:null},distance_km:9184.4,distance_mi:5706.9,profile:[]};
const music = {type:'music',app:'Spotify',artist:'Daft Punk',track:'Harder, Better, Faster, Stronger',state:'playing'};

(async () => {
 const browser = await chromium.launch({executablePath:process.env.CHROME_PATH || undefined,headless:true});
 try {
  const context = await browser.newContext({viewport:{width:1280,height:860}});
  await context.grantPermissions(['clipboard-read','clipboard-write'],{origin:'http://127.0.0.1:19876'});
  const page = await context.newPage();
  const errors = [], globeUrls = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.addInitScript(v => { try { localStorage.setItem('brobuddy.termsAccepted', v); } catch (e) {} }, TERMS_VERSION); // skip the terms gate
  await page.addInitScript(() => {
   if (!location.protocol.startsWith('http') || window.top !== window) return;
   window.hudSent = [];
   class TestSocket {
    constructor(url) { this.readyState=0; if (String(url).includes('/ws/agent')) window.hudSocket=this; setTimeout(()=>{this.readyState=1;this.onopen?.();},20); }
    send(text) { window.hudSent.push(JSON.parse(text)); }
   }
   window.WebSocket=TestSocket;
  });
  // Nothing leaves the machine: images get a 1px PNG, the rest of the internet is blocked.
  await page.route(/^https?:\/\/(?!127\.0\.0\.1:19876)/, route => {
   const u = route.request().url();
   if (route.request().resourceType()==='image' && !u.includes('broken')) return route.fulfill({contentType:'image/png',body:PIXEL});
   return route.abort();
  });
  await page.route('http://127.0.0.1:19876/**', async route => {
   const url = new URL(route.request().url()), urlPath = url.pathname;
   if(urlPath==='/hud') return route.fulfill({contentType:'text/html',body:html});
   if(urlPath==='/hud/globe') { globeUrls.push(url.search); return route.fulfill({contentType:'text/html',body:globe}); }
   if(urlPath.startsWith('/hud/assets/')) {
    const file = path.join(assets, path.basename(urlPath));
    if(!fs.existsSync(file)) return route.fulfill({status:404,body:''});
    return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':'audio/mpeg',body:fs.readFileSync(file)});
   }
   let data={};
   if(urlPath==='/api/settings') data={base_url:'http://127.0.0.1:11434/v1',protocol:'openai',model:'test-model',api_key_configured:true,honorific:'Sir',safe_mode:true};
   return route.fulfill({contentType:'application/json',body:JSON.stringify(data)});
  });
  await page.goto('http://127.0.0.1:19876/hud#token=test-server-token');
  await page.locator('#boot[data-phase="word"]').waitFor();
  await page.locator('#boot:not([data-phase="loading"])').waitFor({timeout:15000});
  await page.locator('#boot').click();
  await page.locator('#boot').waitFor({state:'detached'});
  const push = (msg) => page.evaluate(m => hudSocket.onmessage({data:JSON.stringify(m)}), msg);
  const result = (tool, hud, output='ok') => push({type:'tool_result',tool_name:tool,success:true,output,hud:JSON.stringify(hud)});
  const ask = (text) => page.evaluate(t => BroBuddyHUD.sendText(t), text);
  const shot = async (name) => (await page.waitForTimeout(900), page.screenshot({path:path.join(shots,name+'.png')}));

  // Weather + map
  await ask('weather in Hanoi');
  await result('inhud', weather);
  const wx = page.locator('#log .xc-stack');
  await wx.waitFor();
  assert.equal(await wx.locator('.xc-temp').innerText(),'31°C');
  assert.equal(await wx.locator('.xc-cond').innerText(),'RAIN');
  assert.match(await wx.locator('.xc-stats').innerText(),/36°C[\s\S]*70%[\s\S]*12 KM\/H/);
  assert.equal(await wx.locator('.xc-hours > div').count(),8);
  assert.equal(await wx.locator('.xc-drop').count(),14);
  assert(await wx.locator('.xc-map img').count()>=4,'map tiles missing');
  assert.equal(await wx.locator('.xc-grip').getAttribute('aria-label'),'Resize preview');
  const before = await wx.locator('.xc-rs-box').evaluate(e=>e.offsetHeight);
  await wx.locator('.xc-grip').focus(); await page.keyboard.press('ArrowDown');
  assert.equal(await wx.locator('.xc-rs-box').evaluate(e=>e.offsetHeight),before+20);
  await shot('weather');

  // Pictures + lightbox
  await ask('show me red pandas');
  await result('inhud', pictures);
  const strip = page.locator('#log .xc-strip');
  await strip.waitFor();
  assert.equal(await strip.locator('.xc-thumb').count(),3,'dedupe and unsafe URL filter');
  assert.equal(await strip.locator('p').first().innerText(),'RED PANDA <B>ON A BRANCH</B>');
  assert.equal(await page.locator('#log .xc-pic b').count(),0,'title was parsed as HTML');
  await page.waitForFunction(()=>document.querySelectorAll('.xc-thumb.dead').length===1);
  await shot('pictures');
  const thumb = strip.locator('.xc-thumb').first();
  await thumb.focus(); await page.keyboard.press('Enter');
  const zoom = page.locator('#xcZoom');
  await zoom.waitFor();
  assert.match(await zoom.locator('img').getAttribute('src'),/\/1280px-Panda\.jpg$/);
  assert.equal(await page.evaluate(()=>document.activeElement.textContent),'CLOSE');
  await page.keyboard.press('Tab');
  assert.equal(await page.evaluate(()=>document.activeElement.textContent),'CLOSE','focus left the dialog');
  await shot('lightbox');
  await page.keyboard.press('Escape');
  await zoom.waitFor({state:'detached'});
  assert.equal(await page.evaluate(()=>document.activeElement.classList.contains('xc-thumb') && document.activeElement.dataset.src.includes('Panda')),true,'focus did not return to the thumbnail');
  await thumb.click(); await zoom.waitFor();
  await zoom.click({position:{x:5,y:300}});
  await zoom.waitFor({state:'detached'});

  // YouTube, charts, website, files, camera
  await ask('play rick astley');
  await result('inhud', youtube);
  const yt = page.locator('#log iframe[src*="youtube-nocookie.com/embed/dQw4w9WgXcQ"]');
  await yt.waitFor({state:'attached'});
  assert.equal(await yt.getAttribute('referrerpolicy'),'strict-origin-when-cross-origin');
  await result('inhud', {type:'youtube',video_id:'"><script>',title:'Bad id'});
  await page.locator('#log .xc-none',{hasText:'NO VIDEO ID'}).waitFor();
  await ask('charts');
  await result('inhud', chart);
  await result('inhud', line);
  await page.locator('#log .xc-chart').nth(1).waitFor();
  assert.equal(await page.locator('#log .xc-chart').first().locator('rect').count(),5);
  assert.equal(await page.locator('#log .xc-chart').nth(1).locator('path').count(),4);
  await shot('charts');
  await ask('website and files');
  await result('inhud', website);
  await result('inhud', badSite, 'bad site');
  await result('inhud', files);
  await result('camera', {type:'camera'});
  const open = page.locator('#log a.xc-btn');
  await open.waitFor();
  assert.equal(await open.getAttribute('href'),'https://example.com/docs?q=1');
  assert.equal(await open.getAttribute('rel'),'noopener noreferrer');
  assert.equal(await page.locator('#log a[href^="javascript"]').count(),0);
  await page.locator('#log .xc-files .xc-btn').first().click();
  await page.locator('#log .xc-files .xc-btn',{hasText:'COPIED'}).waitFor();
  assert.equal(await page.evaluate(()=>navigator.clipboard.readText()),'C:\\Users\\me\\Documents\\report.pdf');
  await shot('website-files-camera');
  await page.locator('#log .xc-btn',{hasText:'OPEN SCREEN'}).click();
  assert.equal(await page.evaluate(()=>BroBuddyHUD.destination),'screen');
  await page.locator('.navbtn[data-go="assistant"]').click();

  // Generic and terminal cards
  await ask('run a long command');
  await push({type:'tool_call',tool_name:'shell',args:{command:'dir'}});
  await push({type:'terminal_stream',session_id:'abc12345',stream:'stdout',text:'line\n'.repeat(120)});
  await page.locator('#log .hcard.xc-gen.long').waitFor();
  assert.equal(await page.locator('#log .hcard.xc-gen.long .ht').count(),0);
  assert.equal(await page.locator('#log .hcard.xc-gen').first().locator('.ht').innerText(),'TOOL // SHELL');

  // Code blocks in a BroBuddy reply
  await push({type:'task_completed',result:'Here you go:\n```python\nprint("<b>hi</b>")\n```\nDone.'});
  const code = page.locator('#log .msg.brobuddy .xc-code');
  await code.waitFor();
  assert.equal(await code.locator('.xc-lang').innerText(),'PYTHON');
  assert.equal(await code.locator('code').innerText(),'print("<b>hi</b>")');
  await code.locator('.xc-copy').click();
  await code.locator('.xc-copy.done',{hasText:'Copied'}).waitFor();
  assert.equal(await page.evaluate(()=>navigator.clipboard.readText()),'print("<b>hi</b>")');
  await shot('code');

  // Music in the corner panel
  assert.equal(await page.locator('#cornerMusic').innerText(),'Nothing playing');
  await ask('what is playing');
  await result('applications', music);
  await page.waitForFunction(()=>document.querySelector('#cornerMusic b')?.textContent==='Harder, Better, Faster, Stronger');
  assert.equal(await page.locator('#cornerMusic small').innerText(),'Spotify · Daft Punk');
  await shot('music');

  // Earth: globe behind the deck, card in the corner
  await ask('distance to Paris');
  await result('inhud', earth);
  const frame = page.locator('[data-view="assistant"] > iframe.xc-globe');
  await frame.waitFor({state:'attached'});
  assert.equal(await frame.getAttribute('sandbox'),'allow-scripts');
  const src = new URL(await frame.getAttribute('src'),'http://x');
  assert.equal(src.pathname,'/hud/globe');
  assert.equal(src.searchParams.get('dn'),'Paris');
  assert.equal(src.searchParams.get('olat'),'21.03');
  assert(await page.locator('.corner').isHidden(),'corner panel should give way to the earth card');
  const corner = page.locator('.xc-corner');
  assert.match(await corner.innerText(),/EARTH \/\/ HANOI → PARIS[\s\S]*9184 KM[\s\S]*5707 MI[\s\S]*HERE {2}12 M[\s\S]*DEST {2}—/);
  assert.equal(await page.locator('#log .xc-compact').isHidden(),true);
  const loads = globeUrls.length;
  await push({type:'thought',thought:'thinking'});
  await page.waitForTimeout(100);
  assert.equal(globeUrls.length,loads,'globe reloaded on an unrelated render');
  const globeFrame = page.frameLocator('iframe.xc-globe');
  await globeFrame.locator('.map-btn[data-mode="streets"]').waitFor();
  assert.equal(await globeFrame.locator('.map-btn.active').getAttribute('data-mode'), 'streets');
  await globeFrame.locator('.map-btn[data-mode="hybrid"]').click();
  await globeFrame.locator('.map-btn[data-mode="hybrid"].active').waitFor();
  assert.equal(await page.evaluate(()=>localStorage.getItem('brobuddy.map_mode')), 'hybrid');
  await shot('earth');
  await page.evaluate(()=>document.documentElement.setAttribute('data-theme','light'));
  await page.waitForFunction(()=>document.querySelector('iframe.xc-globe').src.includes('light=1'));
  await shot('earth-light');
  await page.evaluate(()=>document.documentElement.removeAttribute('data-theme'));

  // Phone width: no sideways scroll, the earth card moves into the deck
  await page.setViewportSize({width:375,height:812});
  await page.waitForTimeout(150);
  assert.equal(await page.locator('#log .xc-compact').isVisible(),true);
  for (const [q, h] of [['weather', weather], ['pics', pictures], ['chart', chart], ['files', files]]) {
   await ask(q); await result('inhud', h);
   await page.waitForTimeout(80);
   const wide = await page.evaluate(()=>{
    const out=[]; const vw=document.documentElement.clientWidth;
    document.querySelectorAll('#log > *').forEach(e=>{ const r=e.getBoundingClientRect(); if(r.right>vw+1||r.left<-1) out.push(e.className+' '+Math.round(r.left)+'..'+Math.round(r.right)); });
    return {out, scroll:document.documentElement.scrollWidth>vw};
   });
   assert.deepEqual(wide,{out:[],scroll:false},q+' overflows at 375px');
   await shot('phone-'+q);
  }
  await ask('code on phone');
  await push({type:'task_completed',result:'```js\nconst aVeryLongLine = "' + 'x'.repeat(200) + '";\n```'});
  await page.locator('#log .xc-code').waitFor();
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth),true,'code overflows at 375px');
  await shot('phone-code');

  // Reduced motion stops the weather and chart animations
  await page.emulateMedia({reducedMotion:'reduce'});
  await ask('weather again'); await result('inhud', weather);
  await page.locator('#log .xc-drop').first().waitFor();
  assert.equal(await page.locator('#log .xc-drop').first().evaluate(e=>getComputedStyle(e).animationName),'none');

  assert.deepEqual(errors,[]);
  console.log('PASS: weather + map, pictures + lightbox focus, youtube, charts, website, files copy, camera, generic/terminal cards, code copy, corner music, earth globe + corner card, light theme, 375px, reduced motion, no JS errors');
  console.log('Screenshots: '+shots);
 } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
