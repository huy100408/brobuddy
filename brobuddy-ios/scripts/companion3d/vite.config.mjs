// Built with the website's installed vite + three (no new dependency): see build.sh.
import { fileURLToPath } from 'node:url';

const at = (p) => fileURLToPath(new URL(p, import.meta.url));
const three = at('../../../website/node_modules/three');

const banner = `/*! BroBuddy companion page. Bundles three.js (MIT, Copyright 2010-2026 three.js authors) and\n * DRACOLoader, which loads Google's Draco decoder (Apache-2.0) shipped next to this file.\n * Licenses: LICENSE-three.txt, LICENSE-draco.txt, NOTICE-draco.txt in this folder. */`;

export default {
  logLevel: 'warn',
  // r187's DRACOLoader names default decoder URLs via import.meta.url, which lib mode would
  // inline as 1.6 MB of base64. We always call setDecoderPath('./'), so keep them plain URLs.
  plugins: [{
    // Keep the license banner: the minifier drops comments.
    name: 'license-banner', generateBundle: (_o, bundle) => { for (const c of Object.values(bundle)) if (c.type === 'chunk') c.code = banner + '\n' + c.code; },
  }, {
    name: 'no-inline-draco', enforce: 'pre',
    transform: (code, id) => id.endsWith('DRACOLoader.js') ? code.replaceAll('import.meta.url', 'document.baseURI') : null,
  }],
  resolve: {
    alias: [
      { find: /^three\/examples\/jsm\/(.*)$/, replacement: three + '/examples/jsm/$1' },
      { find: /^three$/, replacement: three + '/build/three.module.js' },
    ],
  },
  build: {
    outDir: at('../../BroBuddyApp/Resources/Companion3D'),
    emptyOutDir: false,
    minify: true,
    copyPublicDir: false,
    lib: { entry: at('./main.js'), formats: ['iife'], name: 'BroBuddy3D', fileName: () => 'companion3d.js' },
  },
};
