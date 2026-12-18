// Headless renders of the real companion page (Resources/Companion3D, run build.sh first).
//   node render_frames.mjs scenario.mjs [size]
// scenario.mjs: `export default async ({ buddy, page, browser, messages, url }) => {...}` where
// buddy(js) evaluates against window.BroBuddy and `await buddy.frame(dt)` returns a PNG Buffer.
// Needs Playwright (PLAYWRIGHT_DIR) + Google Chrome (real GPU for WebGL); no new repo deps.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';

const here = path.dirname(new URL(import.meta.url).pathname);
const dir = process.env.COMPANION_DIR || path.resolve(here, '../../BroBuddyApp/Resources/Companion3D');
const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PLAYWRIGHT_DIR || 'playwright');
const size = Number(process.argv[3] || 512);

const types = { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm', '.glb': 'model/gltf-binary', '.png': 'image/png' };
const server = http.createServer((q, r) => {
  const u = decodeURIComponent(q.url.split('?')[0]);
  const f = path.join(dir, path.normalize(u === '/' ? 'index.html' : u).replace(/^(\.\.[/\\])+/, ''));
  fs.readFile(f, (e, b) => {
    if (e) { r.writeHead(404); r.end(); return; }
    // The app's CSP allows only brobuddy3d:; over loopback http drop it.
    if (f.endsWith('index.html')) b = Buffer.from(String(b).replace(/<meta http-equiv="Content-Security-Policy"[^>]*>/, ''));
    r.writeHead(200, { 'content-type': types[path.extname(f)] || 'application/octet-stream' });
    r.end(b);
  });
}).listen(0, '127.0.0.1');

const browser = await chromium.launch({ channel: 'chrome', headless: true, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });
const page = await browser.newPage({ viewport: { width: size, height: size }, deviceScaleFactor: 1 });
page.on('pageerror', (e) => { console.error('PAGE ERROR', String(e)); process.exitCode = 1; });
await page.addInitScript(() => {
  window.__messages = [];
  window.webkit = { messageHandlers: { buddy: { postMessage: (m) => window.__messages.push(m) } } };
});
const url = `http://127.0.0.1:${server.address().port}/`;
await page.goto(url);
await page.waitForFunction(() => window.__messages.some((m) => m.type === 'ready' || m.type === 'error'), null, { timeout: 60000 });
const messages = await page.evaluate(() => window.__messages);
const failed = messages.find((m) => m.type === 'error');
if (failed) throw new Error(failed.message);

const buddy = (js) => page.evaluate(`window.BroBuddy.${js}`);
buddy.frame = async (dt) => Buffer.from((await page.evaluate((d) => window.BroBuddy.frame(d), dt)).split(',')[1], 'base64');
const scenario = (await import(pathToFileURL(path.resolve(process.argv[2])).href)).default;
await scenario({ buddy, page, browser, messages, url });
await browser.close();
server.close();
