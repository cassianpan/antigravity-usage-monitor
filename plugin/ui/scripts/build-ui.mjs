import { mkdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const uiRoot = path.resolve(__dirname, '..');
const entryTs = path.join(uiRoot, 'src', 'main.ts');
const stylesCssPath = path.join(uiRoot, 'src', 'styles.css');
const outHtmlPath = path.resolve(uiRoot, '..', 'dist', 'app.html');

function escapeInlineTag(content, tagName) {
  const re = new RegExp(`</${tagName}`, 'gi');
  return content.replace(re, `<\\/${tagName}`);
}

const pruneUnusedZodLocales = {
  name: 'prune-unused-zod-locales',
  setup(buildApi) {
    buildApi.onLoad({ filter: /zod[/\\]v4[/\\]locales[/\\][^/\\]+\.js$/ }, (args) => {
      const base = path.basename(args.path);
      if (base === 'index.js' || base === 'en.js') {
        return null;
      }
      return {
        contents: 'export default function () { return { localeError: () => "" }; }',
        loader: 'js',
      };
    });
  },
};

async function build() {
  const jsResult = await esbuild.build({
    entryPoints: [entryTs],
    bundle: true,
    write: false,
    format: 'iife',
    platform: 'browser',
    target: ['es2022'],
    treeShaking: true,
    minify: true,
    legalComments: 'none',
    plugins: [pruneUnusedZodLocales],
    define: {
      'process.env.NODE_ENV': '"production"',
    },
  });

  const jsFile = jsResult.outputFiles[0];
  if (!jsFile) {
    throw new Error('esbuild produced no JS output');
  }

  const rawCss = await readFile(stylesCssPath, 'utf8');
  const cssResult = await esbuild.transform(rawCss, {
    loader: 'css',
    minify: true,
  });

  const safeCss = escapeInlineTag(cssResult.code.trim(), 'style');
  const safeJs = escapeInlineTag(jsFile.text.trim(), 'script');

  const html = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>Antigravity Usage Monitor</title>
<style>${safeCss}</style>
</head>
<body>
<div id="app"></div>
<script>${safeJs}</script>
</body>
</html>
`;

  if (/<(?:script|link)\b[^>]*\b(?:src|href)\s*=\s*["']?https?:\/\//i.test(html)) {
    throw new Error('CSP violation: external http(s) script or link detected in app.html');
  }
  if (/@import\s+(?:url\()?\s*["']?https?:\/\//i.test(safeCss)) {
    throw new Error('CSP violation: external @import detected in CSS');
  }

  const MAX_BUNDLE_BYTES = 500 * 1024;
  const bundleBytes = Buffer.byteLength(html, 'utf8');
  if (bundleBytes >= MAX_BUNDLE_BYTES) {
    throw new Error(
      `Bundle size guard failed: app.html is ${(bundleBytes / 1024).toFixed(1)} KB (must stay < 500.0 KB)`,
    );
  }

  await mkdir(path.dirname(outHtmlPath), { recursive: true });
  await writeFile(outHtmlPath, html, 'utf8');

  const sizeKB = (bundleBytes / 1024).toFixed(1);
  console.log(`Built ${path.relative(uiRoot, outHtmlPath)} (${sizeKB} KB)`);
}

build().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
