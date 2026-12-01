import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const pluginRoot = path.resolve(__dirname, '..');

const args = new Set(process.argv.slice(2));
const useSymlink = args.has('--symlink');
const dryRun = args.has('--dry-run');

const geminiDir = path.join(os.homedir(), '.gemini');
const configDir = path.join(geminiDir, 'config');
const pluginsDir = path.join(configDir, 'plugins');
const targetDir = path.join(pluginsDir, 'antigravity-usage-monitor');

const requiredFiles = [
  'plugin.json',
  'mcp_config.json',
  path.join('dist', 'server.mjs'),
];

for (const rel of requiredFiles) {
  const full = path.join(pluginRoot, rel);
  if (!fs.existsSync(full)) {
    console.error(`Missing required artifact: ${full}. Run "npm run build:server" first.`);
    process.exit(1);
  }
}

const optionalFiles = [
  path.join('dist', 'app.html'),
  'README.md',
];

const copyDirs = ['assets', 'skills'];

if (dryRun) {
  console.log(`[dry-run] Would install plugin to: ${targetDir} (mode: ${useSymlink ? 'symlink' : 'copy'})`);
  process.exit(0);
}

// Validate and create `.gemini` -> `config` -> `plugins` step-by-step using lstatSync
// so symlinks (including dangling symlinks) are rejected before any mkdirSync.
for (const dir of [geminiDir, configDir, pluginsDir]) {
  const st = fs.lstatSync(dir, { throwIfNoEntry: false });
  if (st !== undefined) {
    if (st.isSymbolicLink() || !st.isDirectory()) {
      console.error(`Refusing to install: path is a symlink or non-directory (${dir})`);
      process.exit(1);
    }
  } else {
    fs.mkdirSync(dir, { mode: 0o700 });
  }
}

const targetStat = fs.lstatSync(targetDir, { throwIfNoEntry: false });

if (useSymlink) {
  if (targetStat !== undefined) {
    if (targetStat.isSymbolicLink()) {
      fs.unlinkSync(targetDir);
    } else {
      console.error(`Target already exists and is not a symlink: ${targetDir}. Remove it first or omit --symlink.`);
      process.exit(1);
    }
  }
  fs.symlinkSync(pluginRoot, targetDir, process.platform === 'win32' ? 'junction' : 'dir');
  console.log(`Linked ${targetDir} -> ${pluginRoot}`);
  process.exit(0);
}

if (targetStat !== undefined && targetStat.isSymbolicLink()) {
  console.error(`Refusing to overwrite symlink target: ${targetDir}`);
  process.exit(1);
}
if (targetStat !== undefined && !targetStat.isDirectory()) {
  console.error(`Refusing to overwrite non-directory target: ${targetDir}`);
  process.exit(1);
}

const stagingDir = path.join(
  pluginsDir,
  `.antigravity-usage-monitor.staging-${process.pid}-${crypto.randomUUID().slice(0, 8)}`,
);

function copyRecursive(src, dst) {
  const st = fs.lstatSync(src);
  if (st.isSymbolicLink()) return;
  if (st.isDirectory()) {
    fs.mkdirSync(dst, { recursive: true });
    for (const entry of fs.readdirSync(src)) {
      copyRecursive(path.join(src, entry), path.join(dst, entry));
    }
    return;
  }
  fs.mkdirSync(path.dirname(dst), { recursive: true });
  fs.copyFileSync(src, dst);
}

try {
  fs.mkdirSync(stagingDir, { recursive: true, mode: 0o700 });

  for (const rel of [...requiredFiles, ...optionalFiles]) {
    const src = path.join(pluginRoot, rel);
    if (fs.existsSync(src)) {
      const dst = path.join(stagingDir, rel);
      fs.mkdirSync(path.dirname(dst), { recursive: true });
      fs.copyFileSync(src, dst);
    }
  }

  for (const dir of copyDirs) {
    const src = path.join(pluginRoot, dir);
    if (fs.existsSync(src)) {
      copyRecursive(src, path.join(stagingDir, dir));
    }
  }

  const backupDir = `${targetDir}.old-${process.pid}-${crypto.randomUUID().slice(0, 6)}`;
  const preSwapStat = fs.lstatSync(targetDir, { throwIfNoEntry: false });
  if (preSwapStat !== undefined && (preSwapStat.isSymbolicLink() || !preSwapStat.isDirectory())) {
    throw new Error(`Refusing to overwrite symlink or non-directory target: ${targetDir}`);
  }
  const hadExisting = preSwapStat !== undefined;

  if (hadExisting) {
    fs.renameSync(targetDir, backupDir);
  }
  try {
    fs.renameSync(stagingDir, targetDir);
  } catch (err) {
    if (hadExisting && fs.existsSync(backupDir)) {
      fs.renameSync(backupDir, targetDir);
    }
    throw err;
  }
  if (hadExisting && fs.existsSync(backupDir)) {
    fs.rmSync(backupDir, { recursive: true, force: true });
  }

  if (process.platform !== 'win32') {
    try {
      fs.chmodSync(targetDir, 0o700);
    } catch {
      // ignore chmod errors
    }
  }

  console.log(`Installed Antigravity Usage Monitor plugin to ${targetDir}`);
  if (!fs.existsSync(path.join(targetDir, 'dist', 'app.html'))) {
    console.warn('Note: dist/app.html was not found. Build plugin/ui/ for the full interactive UI.');
  }
} catch (err) {
  fs.rmSync(stagingDir, { recursive: true, force: true });
  console.error(`Install failed: ${err instanceof Error ? err.message : String(err)}`);
  process.exit(1);
}
