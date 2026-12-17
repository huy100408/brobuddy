// Requires Playwright. Run: node brobuddy-server/tests/browser/hud.cjs
// Optional: PLAYWRIGHT_MODULE and CHROME_PATH for an existing local installation.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const TERMS_VERSION = /^Version:\s*(\S+)/.exec(require('node:fs').readFileSync(require('node:path').resolve(__dirname, '../../src/brobuddy_server/static/hud/terms.md'), 'utf8'))[1];
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const assert = require('node:assert/strict');
const html = fs.readFileSync(path.resolve(__dirname, '../../src/brobuddy_server/static/hud.html'), 'utf8');
const assets = path.resolve(__dirname, '../../src/brobuddy_server/static/hud');
const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'brobuddy-hud-test-'));
(async () => {
 const browser = await chromium.launch({executablePath:process.env.CHROME_PATH || undefined,headless:true});
 try {
  const context = await browser.newContext({viewport:{width:1280,height:860}});
  const page = await context.newPage();
  const errors = [], requests = [], routing = [];
  const tiers = {light:{}, normal:{}, hard:{}, very_hard_frontend:{}};
  let holdSettings = false, releaseSettings, rejectAuth = false, verifyDown = true;
  page.on('pageerror', e => errors.push(e.message));
  await page.addInitScript(v => { try { localStorage.setItem('brobuddy.termsAccepted', v); } catch (e) {} }, TERMS_VERSION); // skip the terms gate
  await page.addInitScript(() => {
   if (!location.protocol.startsWith('http')) return;
   window.hudSent = [];
   class TestSocket {
    constructor() { this.readyState=0; window.hudSocket=this; setTimeout(()=>{this.readyState=1;this.onopen?.();},20); }
    send(text) { window.hudSent.push(JSON.parse(text)); }
   }
   window.WebSocket=TestSocket;
   window.SpeechRecognition=class {
    constructor() { window.hudRecognition=this; }
    start() {}
    stop() { this.onend?.(); }
   };
  });
  await page.route('http://127.0.0.1:19876/**', async route => {
   const urlPath = new URL(route.request().url()).pathname;
   requests.push({path:urlPath,method:route.request().method()});
   if(urlPath==='/hud') return route.fulfill({contentType:'text/html',body:html});
   if(urlPath.startsWith('/hud/assets/')) {
    const file = path.join(assets, path.basename(urlPath));
    if(!fs.existsSync(file)) return route.fulfill({status:404,body:''});
    return route.fulfill({contentType:file.endsWith('.js')?'text/javascript':file.endsWith('.css')?'text/css':file.endsWith('.jpg')?'image/jpeg':'audio/mpeg',body:fs.readFileSync(file)});
   }
   if(urlPath==='/api/auth/verify' && verifyDown) return route.fulfill({status:503,contentType:'application/json',body:'{}'});
   if(urlPath==='/api/auth/verify' && rejectAuth) return route.fulfill({status:401,contentType:'application/json',body:'{}'});
   let data={};
   if(urlPath==='/api/settings/router') {
    if(route.request().method()==='PUT') routing.push(route.request().postDataJSON());
    data={enabled:false,tiers,...routing.at(-1),providers:[{kind:'claude_cli',available:true},{kind:'codex_cli',available:true}]};
   }
   if(urlPath==='/api/settings/remote-access') data={enabled:route.request().method()==='PUT',requires_restart:true};
   if(urlPath==='/api/pairing/devices') data={devices:[{id:'test-id',device_name:'Office phone'}]};
   if(urlPath==='/api/pairing/code') data={code:'123456',expires_at:Date.now()/1000+600,pairing_uri:'jarvis://pair?host=192.0.2.1&port=19876&code=123456'};
   if(urlPath==='/api/pairing/connection-info') data={host_ips:['192.0.2.1'],port:19876};
   if(urlPath==='/api/system/info') data={os_name:'Windows',os_release:'11'};
   if(urlPath==='/api/settings') {
    if(holdSettings) await new Promise(resolve=>{releaseSettings=resolve;});
    data={base_url:'http://127.0.0.1:11434/v1',protocol:'openai',model:'test-model',api_key_configured:true,honorific:'Sir',safe_mode:true};
   }
   return route.fulfill({contentType:'application/json',body:JSON.stringify(data)});
  });
  await page.goto('http://127.0.0.1:19876/hud#token=test-server-token');
  // Server not answering: clear error state with a Retry button, main screen stays closed.
  await page.locator('#bootRetry').waitFor({state:'visible'});
  assert.match(await page.locator('#bootStatus').innerText(),/unavailable/);
  assert.equal(await page.locator('#boot').getAttribute('data-error'),'1');
  assert.equal(await page.locator('#bootSteps li[data-state="error"]').count(),1);
  assert.equal(await page.locator('[data-view=account],#btnSign').count(),0);
  await page.locator('#boot').click();
  await page.waitForTimeout(200);
  assert(await page.locator('#shell').isHidden(),'main screen opened while the server was down');
  assert.equal(await page.evaluate(()=>window.hudSocket===undefined),true);
  await page.screenshot({path:path.join(shots,'boot-error.png')});
  // Boot screen fits a phone and never shifts while stages change.
  await page.setViewportSize({width:375,height:812});
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'boot overflows at 375');
  await page.setViewportSize({width:1280,height:860});
  // Server comes back: Retry walks the stages and goes straight to ready.
  verifyDown=false; holdSettings=true;
  const box0 = await page.locator('.boot-inner').boundingBox();
  await page.locator('#bootRetry').click();
  assert.equal(await page.locator('#boot').getAttribute('data-error'),null);
  assert(Math.abs((await page.locator('.boot-inner').boundingBox()).height-box0.height)<2,'boot layout shifted between error and loading');
  while(!releaseSettings) await page.waitForTimeout(10);
  holdSettings=false; releaseSettings(); releaseSettings=null;
  await page.locator('#boot[data-phase="word"]').waitFor({timeout:15000});
  for (const path of ['/api/settings','/api/integrations','/api/permissions']) assert(requests.some(r=>r.path===path));
  assert(!requests.some(r=>/^\/api\/(me$|billing|admin|chat\/sync|auth\/google)/.test(r.path)));
  assert.equal(await page.evaluate(()=>window.hudSocket!==undefined),true,'websocket never opened');
  assert.equal(await page.evaluate(()=>document.querySelector('#bootBar').parentNode.getAttribute('aria-valuenow')),'100');
  await page.screenshot({path:path.join(shots,'boot.png')});
  await page.locator('#boot').click();
  await page.locator('#boot').waitFor({state:'detached'});
  assert.equal(await page.locator('#cornerLink').innerText(),'Online');
  await page.screenshot({path:path.join(shots,'main.png')});
  holdSettings=true;
  await page.locator('.navbtn[data-go="settings"]').click();
  await page.waitForFunction(()=>document.querySelector('#sSave').disabled);
  await page.evaluate(()=>document.querySelector('#formSettings').requestSubmit());
  assert(!requests.some(r=>r.method==='PUT'));
  await page.waitForFunction(()=>document.querySelector('#setMsg').textContent.includes('Loading'));
  while(!releaseSettings) await page.waitForTimeout(10);
  holdSettings=false; releaseSettings();
  await page.waitForFunction(()=>!document.querySelector('#sSave').disabled);
  assert(await page.locator('#sSafe').isChecked());
  assert.equal(await page.locator('#sHon').evaluate(el=>getComputedStyle(el).borderRadius),'8px');
  await page.screenshot({path:path.join(shots,'settings.png')});
  await page.locator('[data-cat="intelligence"]').click();
  for(const kind of ['claude_cli','codex_cli','endpoint']) {
   const button=page.locator('[data-source="'+kind+'"]');
   assert.equal(await button.count(),1,'Missing provider selector: '+kind);
   await button.click();
   await page.waitForFunction(k=>document.querySelector('[data-source="'+k+'"]').getAttribute('aria-pressed')==='true',kind);
   const last=routing.at(-1);
   if(kind==='endpoint') assert.deepEqual(last,{enabled:false});
   else {
    assert.equal(last.enabled,true);
    assert.deepEqual(Object.keys(last.tiers),Object.keys(tiers));
    assert(Object.values(last.tiers).every(t=>t.provider===kind && t.model==='' && t.enabled));
   }
  }
  assert.equal(await page.locator('#keyStatus').innerText(),'✓ Configured on this PC');
  await page.locator('#sClearKey').click();
  assert(await page.locator('#clearNote').isVisible());
  await page.screenshot({path:path.join(shots,'settings-ai.png'),fullPage:true});
  await page.locator('[data-cat="connection"]').click();
  await page.locator('#phEnable').click();
  await page.locator('#phQR').waitFor({state:'visible'});
  assert(requests.some(r=>r.path==='/api/settings/remote-access' && r.method==='PUT'));
  await page.getByRole('button',{name:'Revoke Office phone'}).click();
  await page.waitForFunction(()=>!document.querySelector('#phDevices button'));
  assert(requests.some(r=>r.path==='/api/pairing/devices/test-id' && r.method==='DELETE'));
  await page.screenshot({path:path.join(shots,'settings-connection.png'),fullPage:true});
  await page.locator('#sCancel').click();
  await page.locator('#input').fill('Test message');
  await page.locator('#btnSend').click();
  const first = await page.evaluate(()=>hudSent.find(x=>x.type==='command'));
  assert.equal(first.text,'Test message');
  assert.match(first.conversation_id,/^[0-9a-f-]{36}$/i);
  assert(!('user_token' in first));
  await page.evaluate(()=>hudSocket.onmessage({data:JSON.stringify({type:'task_completed',result:'Test reply'})}));
  assert.match(await page.locator('#log').innerText(),/Test reply/);
  await page.locator('#btnNewSide').click();
  await page.locator('#input').fill('Second chat');
  await page.locator('#btnSend').click();
  const second = await page.evaluate(()=>hudSent.filter(x=>x.type==='command').at(-1));
  assert.notEqual(second.conversation_id,first.conversation_id);
  await page.evaluate(()=>hudSocket.onmessage({data:JSON.stringify({type:'task_completed',result:'Done'})}));
  await page.locator('[aria-label="Delete chat"]').first().click();
  assert.equal(await page.evaluate(()=>hudSent.filter(x=>x.type==='forget_conversation').at(-1).conversation_id),second.conversation_id);
  await page.locator('#btnEar').click();
  for(const transcript of ['First command','Second command']) {
   await page.evaluate(text=>{
    window.speechResults=window.speechResults || [];
    const result=[{transcript:text}]; result.isFinal=true;
    window.speechResults.push(result);
    hudRecognition.onresult({results:window.speechResults});
   },transcript);
   assert.equal(await page.evaluate(()=>hudSent.filter(x=>x.type==='command').at(-1).text),transcript);
   await page.evaluate(()=>hudSocket.onmessage({data:JSON.stringify({type:'task_completed',result:'Done'})}));
  }
  await page.locator('#btnEar').click();
  for(const action of ['escape','backdrop','approve']) {
   await page.evaluate(()=>hudSocket.onmessage({data:JSON.stringify({type:'approval_required',request_id:'test-request',tool_name:'shell',tool_args:{command:'echo test'},severity:'HIGH',reason:'Test approval'})}));
   await page.locator('#gate').waitFor({state:'visible'});
   await page.keyboard.press('Shift+Tab');
   assert(await page.evaluate(()=>document.querySelector('#gate').contains(document.activeElement)));
   await page.keyboard.press('Tab');
   assert(await page.evaluate(()=>document.querySelector('#gate').contains(document.activeElement)));
   await page.screenshot({path:path.join(shots,'approval.png')});
   if(action==='escape') await page.keyboard.press('Escape');
   else if(action==='backdrop') await page.locator('#gateBack').click({position:{x:5,y:5}});
   else await page.locator('#apApprove').click();
   assert.equal(await page.evaluate(()=>hudSent.filter(x=>x.type==='approval_response').at(-1).decision),action==='approve'?'APPROVE':'DENY');
  }
  for(const size of [{width:1040,height:800},{width:375,height:812},{width:812,height:375}]) {
   await page.setViewportSize(size);
   assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),`overflow at ${size.width}`);
   const composer = await page.locator('#input').boundingBox();
   assert(composer.width>60,`composer collapsed at ${size.width}`);
   await page.screenshot({path:path.join(shots,`${size.width}.png`)});
  }
  await page.emulateMedia({reducedMotion:'reduce'});
  await page.reload();
  await page.locator('#shell').waitFor({state:'visible'});
  assert.equal(await page.locator('#boot').count(),0);
  await page.locator('.seg [data-go="settings"]').click();
  await page.locator('[data-appear="light"]').click();
  assert.equal(await page.locator('html').getAttribute('data-theme'),'light');
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
  rejectAuth=true;
  await page.goto('about:blank');
  await page.goto('http://127.0.0.1:19876/hud#token=invalid-test-token');
  await page.locator('#bootRetry').waitFor({state:'visible'});
  assert(await page.locator('#shell').isHidden());
  assert.match(await page.locator('#bootStatus').innerText(),/not authorised/);
  assert.deepEqual(errors,[]);
  console.log('PASS: staged boot with error state and Retry, per-chat ids and forget, boot, chat, settings load gate, speech deduplication, modal focus and decisions, responsive widths, reduced motion, light theme, rejected auth, no JS errors');
  console.log('Screenshots: '+shots);
 } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exit(1)});
