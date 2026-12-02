import os from 'node:os';
import path from 'node:path';
import type { SessionSource } from '../shared/types.ts';

export interface TranscriptSourcePaths {
  source: SessionSource;
  brainDir: string;
  conversationsDir: string | null;
}

export interface ResolvedPaths {
  platform: NodeJS.Platform;
  homeDir: string;
  dataDir: string;
  brainDir: string;
  conversationsDir: string | null;
  cliBrainDir: string | null;
  cliConversationsDir: string | null;
  transcriptSources: TranscriptSourcePaths[];
  snapshotPath: string;
  desktopDbCandidates: string[];
  cliDbPath: string;
  desktopLogCandidates: string[];
  cliLogDir: string;
  legacyMacLedgerPath: string | null;
  legacyMacSafetyAuditPath: string | null;
  legacyMacQuotaCalibrationPath: string | null;
  legacyMacPlistPath: string | null;
  pluginLedgerPath: string;
  pluginSafetyAuditPath: string;
  preferencesPath: string;
}

export interface PathResolverOptions {
  platform?: NodeJS.Platform;
  homeDir?: string;
  env?: NodeJS.ProcessEnv;
  dataDir?: string;
}

function dedupePaths(items: Array<string | undefined | null>): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of items) {
    if (!item) continue;
    const trimmed = item.trim();
    if (!trimmed) continue;
    const normalized = path.normalize(trimmed);
    if (!seen.has(normalized)) {
      seen.add(normalized);
      out.push(normalized);
    }
  }
  return out;
}

export function resolvePaths(options: PathResolverOptions = {}): ResolvedPaths {
  const platform = options.platform ?? process.platform;
  const homeDir = options.homeDir ?? os.homedir();
  const env = options.env ?? process.env;
  const join = platform === 'win32' ? path.win32.join : path.posix.join;

  const dataDir =
    options.dataDir?.trim() ||
    env.AUM_DATA_DIR?.trim() ||
    join(homeDir, '.gemini', 'antigravity', 'plugin-data', 'antigravity-usage-monitor');

  const norm = platform === 'win32' ? path.win32.normalize : path.posix.normalize;
  const defaultBrainDir = join(homeDir, '.gemini', 'antigravity', 'brain');
  const explicitBrainDir = env.AUM_BRAIN_DIR?.trim() || '';
  const brainDir = explicitBrainDir || defaultBrainDir;
  const isCustomBrainDir = Boolean(explicitBrainDir) && norm(brainDir) !== norm(defaultBrainDir);

  // Align with Swift TranscriptIndex: only fall back to the host's default conversations directory
  // and CLI source when brainDir is the default directory; custom AUM_BRAIN_DIR stays isolated
  // unless AUM_CONVERSATIONS_DIR / AUM_CLI_BRAIN_DIR are explicitly provided.
  const conversationsDir: string | null =
    env.AUM_CONVERSATIONS_DIR?.trim() ||
    (!isCustomBrainDir ? join(homeDir, '.gemini', 'antigravity', 'conversations') : null);

  const defaultCliBrainDir = join(homeDir, '.gemini', 'antigravity-cli', 'brain');
  const explicitCliBrainDir = env.AUM_CLI_BRAIN_DIR?.trim() || '';
  const cliBrainDir: string | null =
    explicitCliBrainDir || (!isCustomBrainDir ? defaultCliBrainDir : null);

  const cliConversationsDir: string | null = cliBrainDir
    ? env.AUM_CLI_CONVERSATIONS_DIR?.trim() ||
      (norm(cliBrainDir) === norm(defaultCliBrainDir)
        ? join(homeDir, '.gemini', 'antigravity-cli', 'conversations')
        : null)
    : null;

  const transcriptSources: TranscriptSourcePaths[] = [
    {
      source: 'desktop',
      brainDir,
      conversationsDir,
    },
  ];
  if (cliBrainDir && norm(cliBrainDir) !== norm(brainDir)) {
    transcriptSources.push({
      source: 'cli',
      brainDir: cliBrainDir,
      conversationsDir: cliConversationsDir,
    });
  }

  const snapshotPath =
    env.AUM_SNAPSHOT_PATH?.trim() ||
    join(homeDir, '.gemini', 'antigravity-cli', 'usage-monitor-snapshot.json');

  const cliDbPath =
    env.AUM_CLI_DB_PATH?.trim() ||
    join(homeDir, '.gemini', 'antigravity-cli', 'conversation_summaries.db');

  const cliLogDir =
    env.AUM_CLI_LOG_DIR?.trim() ||
    join(homeDir, '.gemini', 'antigravity-cli', 'log');

  const appData = env.APPDATA?.trim() || join(homeDir, 'AppData', 'Roaming');
  const localAppData = env.LOCALAPPDATA?.trim() || join(homeDir, 'AppData', 'Local');
  const xdgConfigHome = env.XDG_CONFIG_HOME?.trim() || join(homeDir, '.config');
  const xdgStateHome = env.XDG_STATE_HOME?.trim() || join(homeDir, '.local', 'state');

  const geminiDesktopDb = join(homeDir, '.gemini', 'antigravity', 'conversation_summaries.db');
  let defaultDesktopDbs: string[];
  let defaultDesktopLogs: string[];

  if (platform === 'darwin') {
    defaultDesktopDbs = [
      join(homeDir, 'Library', 'Application Support', 'Antigravity', 'conversation_summaries.db'),
      geminiDesktopDb,
    ];
    defaultDesktopLogs = [
      join(homeDir, 'Library', 'Logs', 'Antigravity', 'language_server.log'),
    ];
  } else if (platform === 'win32') {
    defaultDesktopDbs = [
      join(appData, 'Antigravity', 'conversation_summaries.db'),
      geminiDesktopDb,
    ];
    defaultDesktopLogs = [
      join(appData, 'Antigravity', 'logs', 'language_server.log'),
      join(localAppData, 'Antigravity', 'logs', 'language_server.log'),
      join(homeDir, '.gemini', 'antigravity', 'logs', 'language_server.log'),
    ];
  } else {
    defaultDesktopDbs = [
      join(xdgConfigHome, 'Antigravity', 'conversation_summaries.db'),
      geminiDesktopDb,
    ];
    defaultDesktopLogs = [
      join(xdgConfigHome, 'Antigravity', 'logs', 'language_server.log'),
      join(xdgStateHome, 'Antigravity', 'logs', 'language_server.log'),
      join(homeDir, '.gemini', 'antigravity', 'logs', 'language_server.log'),
    ];
  }

  const desktopDbCandidates = env.AUM_DESKTOP_DB_PATH?.trim()
    ? dedupePaths([env.AUM_DESKTOP_DB_PATH])
    : dedupePaths(defaultDesktopDbs);

  const desktopLogCandidates = env.AUM_DESKTOP_LOG_PATH?.trim()
    ? dedupePaths([env.AUM_DESKTOP_LOG_PATH])
    : dedupePaths(defaultDesktopLogs);

  const explicitLegacyMacDir = env.AUM_LEGACY_MAC_DIR?.trim() || null;
  const legacyMacDir =
    explicitLegacyMacDir ||
    (platform === 'darwin'
      ? join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor')
      : null);

  const explicitPlistPath = env.AUM_LEGACY_MAC_PLIST_PATH?.trim() || null;
  const legacyMacPlistPath =
    explicitPlistPath ||
    (platform === 'darwin' && !explicitLegacyMacDir
      ? join(homeDir, 'Library', 'Preferences', 'com.cassian.antigravity-usage-monitor.plist')
      : null);

  return {
    platform,
    homeDir,
    dataDir,
    brainDir,
    conversationsDir,
    cliBrainDir,
    cliConversationsDir,
    transcriptSources,
    snapshotPath,
    desktopDbCandidates,
    cliDbPath,
    desktopLogCandidates,
    cliLogDir,
    legacyMacLedgerPath: legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-ledger-v1.json')
      : null,
    legacyMacSafetyAuditPath: legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-safety-audit-v1.json')
      : null,
    legacyMacQuotaCalibrationPath: legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-quota-calibration-v1.json')
      : null,
    legacyMacPlistPath,
    pluginLedgerPath: join(dataDir, 'usage-monitor-ledger-v1.json'),
    pluginSafetyAuditPath: join(dataDir, 'usage-monitor-safety-audit-v1.json'),
    preferencesPath: join(dataDir, 'preferences.json'),
  };
}
