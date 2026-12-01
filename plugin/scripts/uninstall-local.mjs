import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const args = new Set(process.argv.slice(2));
const dryRun = args.has('--dry-run');

const homeDir = os.homedir();
const geminiDir = path.join(homeDir, '.gemini');
const configDir = path.join(geminiDir, 'config');
const pluginsDir = path.join(configDir, 'plugins');
const antigravityDir = path.join(geminiDir, 'antigravity');
const antigravityCliDir = path.join(geminiDir, 'antigravity-cli');

const targets = [
  {
    label: 'plugin bundle',
    ancestors: [geminiDir, configDir, pluginsDir],
    target: path.join(pluginsDir, 'antigravity-usage-monitor'),
    allowSymlinkTarget: true,
  },
  {
    label: 'plugin_data cache',
    ancestors: [geminiDir, antigravityDir, path.join(antigravityDir, 'plugin_data')],
    target: path.join(antigravityDir, 'plugin_data', 'antigravity-usage-monitor'),
    allowSymlinkTarget: false,
  },
  {
    label: 'plugin-data cache',
    ancestors: [geminiDir, antigravityDir, path.join(antigravityDir, 'plugin-data')],
    target: path.join(antigravityDir, 'plugin-data', 'antigravity-usage-monitor'),
    allowSymlinkTarget: false,
  },
  {
    label: 'CLI plugin_data cache',
    ancestors: [geminiDir, antigravityCliDir, path.join(antigravityCliDir, 'plugin_data')],
    target: path.join(antigravityCliDir, 'plugin_data', 'antigravity-usage-monitor'),
    allowSymlinkTarget: false,
  },
];

if (dryRun) {
  for (const item of targets) {
    console.log(`[dry-run] Would remove ${item.label}: ${item.target}`);
  }
  process.exit(0);
}

let removedCount = 0;

for (const item of targets) {
  for (const ancestor of item.ancestors) {
    const st = fs.lstatSync(ancestor, { throwIfNoEntry: false });
    if (st !== undefined && (st.isSymbolicLink() || !st.isDirectory())) {
      console.error(`Refusing to traverse symlink or non-directory ancestor: ${ancestor}`);
      process.exit(1);
    }
  }

  const targetStat = fs.lstatSync(item.target, { throwIfNoEntry: false });
  if (targetStat === undefined) {
    continue;
  }

  if (targetStat.isSymbolicLink()) {
    if (!item.allowSymlinkTarget) {
      console.error(`Refusing to delete symlink target: ${item.target}`);
      process.exit(1);
    }
    fs.unlinkSync(item.target);
    console.log(`Removed symlinked ${item.label}: ${item.target}`);
    removedCount += 1;
    continue;
  }

  if (!targetStat.isDirectory()) {
    console.error(`Refusing to delete non-directory target: ${item.target}`);
    process.exit(1);
  }

  fs.rmSync(item.target, { recursive: true, force: true });
  console.log(`Removed ${item.label}: ${item.target}`);
  removedCount += 1;
}

if (removedCount === 0) {
  console.log('Antigravity Usage Monitor plugin is already uninstalled.');
} else {
  console.log(
    'Note: If Antigravity is currently open, reload the window (Cmd/Ctrl+R, View -> Reload) or restart Antigravity to clear any cached sidebar icon.',
  );
}
