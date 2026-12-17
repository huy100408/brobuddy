import { defineConfig } from 'vite';
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const at = (p) => fileURLToPath(new URL(p, import.meta.url));

// vi/index.html is index.html opening in Vietnamese: generated here so the two never drift.
function writeVietnamesePage() {
  const vi = readFileSync(at('./index.html'), 'utf8')
    .replace('<html lang="en" data-bilingual>', '<html lang="vi" data-bilingual data-lang-default="vi">')
    .replace(/(<title data-en="[^"]*" data-vi="([^"]*)">)[^<]*/, '$1$2')
    .replace(/(data-vi="([^"]*)" content=")[^"]*"/g, '$1$2"')
    .replace('rel="canonical" href="https://huy100408.github.io/jarvis-install/"', 'rel="canonical" href="https://huy100408.github.io/jarvis-install/vi/"')
    .replace('"og:url" content="https://huy100408.github.io/jarvis-install/"', '"og:url" content="https://huy100408.github.io/jarvis-install/vi/"')
    .replace('"og:locale" content="en_US"', '"og:locale" content="vi_VN"')
    .replace(/\b(href|src)="(?!#|\/|[a-z]+:)([^"]*)"/g, (_, attr, ref) => `${attr}="${ref === './' ? '../' : ref === 'vi/' ? './' : '../' + ref}"`);
  mkdirSync(at('./vi'), { recursive: true });
  writeFileSync(at('./vi/index.html'), vi);
}
writeVietnamesePage();

export default defineConfig({
  base: './',
  appType: 'mpa',               // dev/preview answer 404 for missing files, like GitHub Pages does
  build: {
    outDir: 'dist',
    assetsDir: 'app',           // public/assets holds the classic scripts, fonts and icons
    chunkSizeWarningLimit: 1100, // three.js is one lazy chunk; the gzip budget is enforced by the tests
    rollupOptions: { input: { main: at('./index.html'), vi: at('./vi/index.html') } },
  },
});
