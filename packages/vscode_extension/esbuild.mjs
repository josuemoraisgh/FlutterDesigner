// Bundles the webview script (browser context). The extension host code is
// compiled by tsc (see tsconfig.json).
import { build } from 'esbuild';

await build({
  entryPoints: ['webview/properties.ts'],
  bundle: true,
  format: 'iife',
  target: 'es2020',
  outfile: 'out/webview/properties.js',
  sourcemap: true,
  logLevel: 'warning',
});
console.log('webview bundled');
