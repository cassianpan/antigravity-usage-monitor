import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const pluginRoot = path.resolve(__dirname, '..');
const entryFile = path.join(pluginRoot, 'src', 'server.ts');
const outDir = path.join(pluginRoot, 'dist');
const outFile = path.join(outDir, 'server.mjs');

fs.mkdirSync(outDir, { recursive: true });

await esbuild.build({
  entryPoints: [entryFile],
  outfile: outFile,
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node20',
  minify: true,
  sourcemap: false,
  external: ['node:*'],
  banner: {
    js: [
      "import { createRequire as __aumCreateRequire } from 'node:module';",
      'const require = __aumCreateRequire(import.meta.url);',
    ].join('\n'),
  },
  logLevel: 'info',
});

const stat = fs.statSync(outFile);
console.log(
  `Built ${path.relative(pluginRoot, outFile)} (${(stat.size / 1024).toFixed(1)} KiB)`,
);
