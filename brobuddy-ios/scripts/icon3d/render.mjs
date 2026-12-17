// Headless three.js stills of BroBuddy.glb.  node render.mjs jobs.json
// jobs: [{out, clip, t, morphs, hide, w, h, fov, rotY, fit|pos+target, ground}]
// Needs: three (website/node_modules), Playwright + Google Chrome (real GPU for WebGL).
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';

const here = path.dirname(new URL(import.meta.url).pathname);
const repo = path.resolve(here, '../../..');
const three = process.env.THREE_DIR || path.join(repo, 'website/node_modules/three');
const glb = process.env.BROBUDDY_GLB || path.resolve(repo, '../BroBuddy-Kit/BroBuddy.glb');
const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PLAYWRIGHT_DIR || 'playwright');

const types = { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm', '.glb': 'model/gltf-binary' };
const server = http.createServer((q, r) => {
  const u = decodeURIComponent(q.url.split('?')[0]);
  const f = u === '/BroBuddy.glb' ? glb : u.startsWith('/three/') ? path.join(three, u.slice(7)) : path.join(here, u === '/' ? 'render.html' : u);
  fs.readFile(f, (e, b) => { if (e) { r.writeHead(404); r.end(); return; } r.writeHead(200, { 'content-type': types[path.extname(f)] || 'application/octet-stream' }); r.end(b); });
}).listen(0, '127.0.0.1');
const jobs = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const browser = await chromium.launch({ channel: 'chrome', headless: true, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });
const page = await browser.newPage();
page.on('pageerror', e => { console.error('PAGE ERROR', String(e)); process.exitCode = 1; });
await page.goto(`http://127.0.0.1:${server.address().port}/`);
await page.waitForFunction(() => window.api);
await page.evaluate(() => window.api.load());
for (const j of jobs) {
  await page.evaluate(([c, t, m, h]) => window.api.pose(c, t, m, h), [j.clip, j.t || 0, j.morphs || {}, j.hide || []]);
  const url = await page.evaluate(o => window.api.render(o), j);
  fs.writeFileSync(j.out, Buffer.from(url.split(',')[1], 'base64'));
}
await browser.close();
server.close();
console.log(`rendered ${jobs.length}`);
