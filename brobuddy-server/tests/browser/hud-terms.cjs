// Requires Playwright. Run: node brobuddy-server/tests/browser/hud-terms.cjs
// Optional: PLAYWRIGHT_MODULE and CHROME_PATH for an existing local installation.
// Checks the first-launch Terms of Service gate with a fake server.
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const assert = require('node:assert/strict');
const html = fs.readFileSync(path.resolve(__dirname, '../../src/brobuddy_server/static/hud.html'), 'utf8');
const assets = path.resolve(__dirname, '../../src/brobuddy_server/static/hud');
const VERSION = /^Version:\s*(\S+)/.exec(fs.readFileSync(path.join(assets, 'terms.md'), 'utf8'))[1];
const shots = fs.mkdtempSync(path.join(os.tmpdir(), 'brobuddy-hud-terms-'));
const TYPES = { js: 'text/javascript', css: 'text/css', md: 'text/plain', jpg: 'image/jpeg', mp3: 'audio/mpeg' };

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || undefined, headless: true });
  const errors = [];
  for (const viewport of [{ width: 1280, height: 860 }, { width: 390, height: 844 }]) {
    const context = await browser.newContext({ viewport });
    await context.route('https://**', r => r.abort());
    const page = await context.newPage();
    page.on('pageerror', e => errors.push(e.message));
    await page.addInitScript(() => {
      class TestSocket { constructor() { this.readyState = 0; setTimeout(() => { this.readyState = 1; this.onopen?.(); }, 20); } send() {} close() {} }
      window.WebSocket = TestSocket;
    });
    await page.route('http://127.0.0.1:19876/**', route => {
      const p = new URL(route.request().url()).pathname;
      if (p === '/hud') return route.fulfill({ contentType: 'text/html', body: html });
      if (p.startsWith('/hud/assets/')) {
        const file = path.join(assets, path.basename(p));
        if (!fs.existsSync(file)) return route.fulfill({ status: 404, body: '' });
        return route.fulfill({ contentType: TYPES[file.split('.').pop()] || 'application/octet-stream', body: fs.readFileSync(file) });
      }
      return route.fulfill({ contentType: 'application/json', body: '{}' });
    });
    await page.goto('http://127.0.0.1:19876/hud#token=test-server-token');
    const gate = page.locator('#termsGate');
    await gate.waitFor({ state: 'visible' });
    assert.match(await gate.innerText(), /Privacy Policy/);
    assert.equal(await page.locator('#termsBody h3').count() > 20, true, 'all sections rendered');
    assert.equal(await page.locator('#termsAccept').isDisabled(), true, 'accept needs the checkbox');
    await page.keyboard.press('Escape');
    assert.equal(await gate.isVisible(), true, 'Esc must not dismiss the terms');
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'no horizontal overflow');
    await page.screenshot({ path: path.join(shots, `terms-${viewport.width}.png`) });
    await page.locator('#termsCheck').check();
    await page.locator('#termsAccept').click();
    await gate.waitFor({ state: 'detached' });
    assert.equal(await page.evaluate(() => localStorage.getItem('brobuddy.termsAccepted')), VERSION);
    await page.reload();
    await page.waitForTimeout(800);
    assert.equal(await page.locator('#termsGate').count(), 0, 'accepted version is not asked again');
    await context.close();
  }
  await browser.close();
  assert.deepEqual(errors, []);
  console.log('hud-terms ok; screenshots in ' + shots);
})().catch(e => { console.error(e); process.exit(1); });
