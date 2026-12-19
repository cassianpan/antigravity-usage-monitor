import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import type { SessionSource } from '../shared/types.ts';
import {
  isDirectorySymlinkFree,
  isMissingDirectorySymlinkFree,
  isPathSymlinkFree,
  loadVersionedJson,
  normalizeDarwinSystemPrefix,
} from './fsSafe.ts';

export interface TranscriptSourcePaths {
  source: SessionSource;
  sourceId: string;
  sourceLabel?: string;
  brainDir: string;
  conversationsDir: string | null;
}

export interface ResolvedExternalSource {
  id: string;
  label: string;
  rootPath: string;
  brainDir: string;
  conversationsDir: string | null;
  summaryDbPath: string;
  includeInQuotaCalibration: boolean;
  origin: 'config' | 'env';
  aliasIds?: string[];
  canScanFilesystem?: boolean;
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
  legacyMacLedgerPath: string | null;
  legacyMacQuotaCalibrationPath: string | null;
  legacyMacPlistPath: string | null;
  legacyMacSourcesPath: string | null;
  legacyMacAttributionPath: string | null;
  legacyMacTopologyPath: string | null;
  legacyMacPricingCatalogPath: string | null;
  pluginLedgerPath: string;
  pluginSourcesPath: string;
  pluginAttributionPath: string;
  pluginTopologyPath: string;
  pluginPricingCatalogPath: string;
  sourcesConfigCandidates: string[];
  extraDataDirsEnvRaw: string;
  isCustomBrainDir: boolean;
  preferencesPath: string;
}

export interface PathResolverOptions {
  platform?: NodeJS.Platform;
  homeDir?: string;
  env?: NodeJS.ProcessEnv;
  dataDir?: string;
}

function pathHelperFor(platform: NodeJS.Platform) {
  return platform === 'win32' ? path.win32 : path.posix;
}

export function normalizePathForDedupe(
  rawPath: string,
  platform: NodeJS.Platform = process.platform,
): string {
  const p = pathHelperFor(platform);
  const normalized = p.normalize(rawPath.trim());
  if (platform === 'win32') {
    return normalized.replace(/[\\]+$/, '').toLowerCase() || normalized.toLowerCase();
  }
  return normalized.length > 1 ? normalized.replace(/\/+$/, '') : normalized;
}

function dedupePaths(items: Array<string | undefined | null>, platform: NodeJS.Platform = process.platform): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  const p = pathHelperFor(platform);
  for (const item of items) {
    if (!item) continue;
    const trimmed = item.trim();
    if (!trimmed) continue;
    const normalized = p.normalize(trimmed);
    const key = normalizePathForDedupe(normalized, platform);
    if (!seen.has(key)) {
      seen.add(key);
      out.push(normalized);
    }
  }
  return out;
}

export function inferExternalSourceLabel(
  rootPath: string,
  platform: NodeJS.Platform = process.platform,
): string {
  const lower = rootPath.toLowerCase();
  if (lower.includes('/.t3/') || lower.includes('\\.t3\\') || lower.includes('/t3code/') || lower.includes('\\t3code\\')) {
    return 'T3 Code';
  }
  if (lower.includes('/.paseo/') || lower.includes('\\.paseo\\')) {
    return 'Paseo';
  }
  const p = pathHelperFor(platform);
  const leaf = p.basename(rootPath);
  const generic = new Set(['antigravity-acp', 'antigravity-cli', 'antigravity', 'data', '.gemini']);
  if (leaf && !generic.has(leaf.toLowerCase())) {
    return leaf.slice(0, 40);
  }
  const parent = p.basename(p.dirname(rootPath));
  if (parent && parent !== '.' && parent !== '/' && !generic.has(parent.toLowerCase())) {
    return parent.slice(0, 40);
  }
  return 'agy ACP';
}

export function parseExtraDataDirEnv(
  rawEnv: string | undefined,
  options?: { platform?: NodeJS.Platform; homeDir?: string },
): Array<{ rootPath: string; label: string }> {
  if (!rawEnv || !rawEnv.trim()) return [];
  const platform = options?.platform ?? process.platform;
  const p = pathHelperFor(platform);
  const delimiter = platform === 'win32' ? ';' : ':';
  const seen = new Set<string>();
  const results: Array<{ rootPath: string; label: string }> = [];

  for (const part of rawEnv.split(delimiter)) {
    let candidate = part.trim();
    if (!candidate) continue;
    if (
      (candidate.startsWith('"') && candidate.endsWith('"')) ||
      (candidate.startsWith("'") && candidate.endsWith("'"))
    ) {
      candidate = candidate.slice(1, -1).trim();
    }
    if (!candidate) continue;
    if (candidate.startsWith('~/') || (platform === 'win32' && candidate.startsWith('~\\'))) {
      const home = options?.homeDir ?? os.homedir();
      candidate = p.join(home, candidate.slice(2));
    }
    if (!p.isAbsolute(candidate)) continue;
    const normalized = p.normalize(candidate);
    const key = normalizePathForDedupe(normalized, platform);
    if (seen.has(key)) continue;
    seen.add(key);
    results.push({
      rootPath: normalized,
      label: inferExternalSourceLabel(normalized, platform),
    });
  }
  return results;
}

interface RawExternalSourceEntry {
  id: string;
  label: string;
  rootPath: string;
  status: 'pending' | 'enabled' | 'disabled';
  includeInQuotaCalibration?: boolean;
}

interface ExternalSourcesConfigFile {
  version: number;
  sources: RawExternalSourceEntry[];
  retiredIdsByPath?: Record<string, string>;
}

function validateExternalSourcesConfig(raw: unknown): ExternalSourcesConfigFile | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  if (obj.version !== 1 || !Array.isArray(obj.sources)) return null;
  const sources: RawExternalSourceEntry[] = [];
  for (const item of obj.sources) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) continue;
    const e = item as Record<string, unknown>;
    if (
      typeof e.id !== 'string' ||
      !e.id.trim() ||
      typeof e.label !== 'string' ||
      typeof e.rootPath !== 'string' ||
      !e.rootPath.trim()
    ) {
      continue;
    }
    if (e.status !== 'pending' && e.status !== 'enabled' && e.status !== 'disabled') {
      continue;
    }
    sources.push({
      id: e.id.trim(),
      label: e.label.trim().slice(0, 40) || inferExternalSourceLabel(e.rootPath),
      rootPath: e.rootPath.trim(),
      status: e.status,
      includeInQuotaCalibration: typeof e.includeInQuotaCalibration === 'boolean' ? e.includeInQuotaCalibration : false,
    });
  }
  const retiredIdsByPath: Record<string, string> = {};
  if (obj.retiredIdsByPath && typeof obj.retiredIdsByPath === 'object' && !Array.isArray(obj.retiredIdsByPath)) {
    for (const [rawPath, rawId] of Object.entries(obj.retiredIdsByPath as Record<string, unknown>)) {
      if (typeof rawPath === 'string' && typeof rawId === 'string' && rawPath.trim() && rawId.trim()) {
        retiredIdsByPath[rawPath.trim()] = rawId.trim();
      }
    }
  }
  return { version: 1, sources, retiredIdsByPath };
}

function computeRootAliasIds(
  normalizedRoot: string,
  key: string,
  retiredId: string | undefined,
  primaryId: string,
  platform: NodeJS.Platform,
): string[] {
  const candidates = new Set<string>();
  const addHashes = (value: string) => {
    const hex = crypto.createHash('sha256').update(value).digest('hex').slice(0, 16);
    candidates.add(`env-${hex}`);
    candidates.add(`ext-${hex}`);
  };
  const addDarwinSpellingVariants = (value: string) => {
    for (const prefix of ['/var', '/tmp', '/etc']) {
      if (value === prefix || value.startsWith(`${prefix}/`)) {
        addHashes(`/private${value}`);
      }
      const priv = `/private${prefix}`;
      if (value === priv || value.startsWith(`${priv}/`)) {
        addHashes(value.slice('/private'.length));
      }
    }
  };
  addHashes(key);
  if (normalizedRoot && normalizedRoot !== key) {
    addHashes(normalizedRoot);
  }
  if (platform === 'darwin') {
    const darwinCanon = normalizeDarwinSystemPrefix(normalizedRoot, platform);
    if (darwinCanon && darwinCanon !== key && darwinCanon !== normalizedRoot) {
      addHashes(darwinCanon);
    }
    addDarwinSpellingVariants(key);
    addDarwinSpellingVariants(normalizedRoot);
  }
  if (retiredId) {
    candidates.add(retiredId);
  }
  candidates.delete(primaryId);
  return [...candidates];
}

function evaluateRootAccess(
  rootPath: string,
  platform: NodeJS.Platform,
  skipFsValidation: boolean,
): { allowed: boolean; canScanFilesystem: boolean } {
  if (skipFsValidation) {
    return { allowed: true, canScanFilesystem: true };
  }
  const p = pathHelperFor(platform);
  const brainDir = p.join(rootPath, 'brain');
  if (
    isDirectorySymlinkFree(rootPath, platform) &&
    isPathSymlinkFree(brainDir, { platform, allowMissing: true })
  ) {
    return { allowed: true, canScanFilesystem: true };
  }
  if (
    isMissingDirectorySymlinkFree(rootPath, platform) &&
    isPathSymlinkFree(brainDir, { platform, allowMissing: true })
  ) {
    // Temporarily missing / unmounted symlink-free directory: keep archived visibility enabled.
    return { allowed: true, canScanFilesystem: false };
  }
  return { allowed: false, canScanFilesystem: false };
}

export function resolveExtraSources(options: {
  paths: ResolvedPaths;
  skipFsValidation?: boolean;
}): ResolvedExternalSource[] {
  const { paths, skipFsValidation = false } = options;
  const platform = paths.platform;
  const p = pathHelperFor(platform);

  const canonicalLookupKey = (rawPath: string): string => {
    const normalized = p.normalize(rawPath);
    const darwinCanon = platform === 'darwin' ? normalizeDarwinSystemPrefix(normalized, platform) : normalized;
    return normalizePathForDedupe(darwinCanon, platform);
  };

  const defaultDesktopRoot = p.dirname(paths.brainDir);
  const defaultCliRoot = paths.cliBrainDir ? p.dirname(paths.cliBrainDir) : null;
  const excludedKeys = new Set<string>([
    canonicalLookupKey(defaultDesktopRoot),
    canonicalLookupKey(paths.brainDir),
  ]);
  if (defaultCliRoot && paths.cliBrainDir) {
    excludedKeys.add(canonicalLookupKey(defaultCliRoot));
    excludedKeys.add(canonicalLookupKey(paths.cliBrainDir));
  }

  const configEntriesByKey = new Map<string, RawExternalSourceEntry>();
  const retiredIdByKey = new Map<string, string>();
  for (const cfgPath of paths.sourcesConfigCandidates) {
    const loaded = loadVersionedJson<ExternalSourcesConfigFile>(
      cfgPath,
      1,
      validateExternalSourcesConfig,
      { readOnly: true },
    );
    if (loaded.kind !== 'loaded') continue;
    for (const entry of loaded.data.sources) {
      if (!p.isAbsolute(entry.rootPath)) continue;
      const key = canonicalLookupKey(entry.rootPath);
      if (!configEntriesByKey.has(key)) {
        configEntriesByKey.set(key, entry);
      }
    }
    if (loaded.data.retiredIdsByPath) {
      for (const [rawPath, retiredId] of Object.entries(loaded.data.retiredIdsByPath)) {
        if (!p.isAbsolute(rawPath)) continue;
        const key = canonicalLookupKey(rawPath);
        if (!retiredIdByKey.has(key)) {
          retiredIdByKey.set(key, retiredId);
        }
      }
    }
  }

  const out: ResolvedExternalSource[] = [];
  const seenRoots = new Set<string>();

  // 1. Explicit env authorization (`AUM_EXTRA_DATA_DIRS`) overrides config disabled/ignored states.
  const envEntries = parseExtraDataDirEnv(paths.extraDataDirsEnvRaw, {
    platform,
    homeDir: paths.homeDir,
  });
  for (const envItem of envEntries) {
    const lookupKey = canonicalLookupKey(envItem.rootPath);
    if (excludedKeys.has(lookupKey) || seenRoots.has(lookupKey)) continue;
    const access = evaluateRootAccess(envItem.rootPath, platform, skipFsValidation);
    if (!access.allowed) continue;
    seenRoots.add(lookupKey);
    const matchingConfig = configEntriesByKey.get(lookupKey);
    const retiredId = retiredIdByKey.get(lookupKey);
    const rawKey = normalizePathForDedupe(envItem.rootPath, platform);
    const primaryId = matchingConfig?.id ?? `env-${crypto.createHash('sha256').update(rawKey).digest('hex').slice(0, 16)}`;
    const convDir = p.join(envItem.rootPath, 'conversations');
    const hasConv =
      access.canScanFilesystem &&
      (skipFsValidation || isDirectorySymlinkFree(convDir, platform));
    out.push({
      id: primaryId,
      label: matchingConfig?.label || envItem.label,
      rootPath: envItem.rootPath,
      brainDir: p.join(envItem.rootPath, 'brain'),
      conversationsDir: hasConv ? convDir : null,
      summaryDbPath: p.join(envItem.rootPath, 'conversation_summaries.db'),
      includeInQuotaCalibration: Boolean(matchingConfig?.includeInQuotaCalibration),
      origin: 'env',
      aliasIds: computeRootAliasIds(envItem.rootPath, lookupKey, retiredId, primaryId, platform),
      canScanFilesystem: access.canScanFilesystem,
    });
  }

  // 2. Shared config files (`usage-monitor-sources-v1.json`) — strictly only `status === 'enabled'`.
  for (const cfgPath of paths.sourcesConfigCandidates) {
    const loaded = loadVersionedJson<ExternalSourcesConfigFile>(
      cfgPath,
      1,
      validateExternalSourcesConfig,
      { readOnly: true },
    );
    if (loaded.kind !== 'loaded') continue;
    for (const entry of loaded.data.sources) {
      if (entry.status !== 'enabled') continue;
      if (!p.isAbsolute(entry.rootPath)) continue;
      const normalizedRoot = p.normalize(entry.rootPath);
      const lookupKey = canonicalLookupKey(normalizedRoot);
      if (excludedKeys.has(lookupKey) || seenRoots.has(lookupKey)) continue;
      const access = evaluateRootAccess(normalizedRoot, platform, skipFsValidation);
      if (!access.allowed) continue;
      seenRoots.add(lookupKey);
      const retiredId = retiredIdByKey.get(lookupKey);
      const convDir = p.join(normalizedRoot, 'conversations');
      const hasConv =
        access.canScanFilesystem &&
        (skipFsValidation || isDirectorySymlinkFree(convDir, platform));
      out.push({
        id: entry.id,
        label: entry.label,
        rootPath: normalizedRoot,
        brainDir: p.join(normalizedRoot, 'brain'),
        conversationsDir: hasConv ? convDir : null,
        summaryDbPath: p.join(normalizedRoot, 'conversation_summaries.db'),
        includeInQuotaCalibration: Boolean(entry.includeInQuotaCalibration),
        origin: 'config',
        aliasIds: computeRootAliasIds(normalizedRoot, lookupKey, retiredId, entry.id, platform),
        canScanFilesystem: access.canScanFilesystem,
      });
    }
  }

  return out;
}

function dirLstatToken(targetPath: string): string {
  try {
    const lst = fs.lstatSync(targetPath);
    if (lst.isSymbolicLink()) return 'symlink';
    if (!lst.isDirectory()) return 'other';
    return `dir:${lst.ino}:${lst.mtimeMs}`;
  } catch (err: unknown) {
    const code = (err as NodeJS.ErrnoException | null)?.code;
    return code === 'ENOENT' ? 'missing' : 'err';
  }
}

export function computeSourcesWatchSignature(paths: ResolvedPaths): string {
  const platform = paths.platform;
  const p = pathHelperFor(platform);
  const parts: string[] = [paths.extraDataDirsEnvRaw];
  const candidateRoots: string[] = [];
  const seenKeys = new Set<string>();

  for (const envEntry of parseExtraDataDirEnv(paths.extraDataDirsEnvRaw, {
    platform,
    homeDir: paths.homeDir,
  })) {
    const key = normalizePathForDedupe(envEntry.rootPath, platform);
    if (!seenKeys.has(key)) {
      seenKeys.add(key);
      candidateRoots.push(envEntry.rootPath);
    }
  }

  for (const cfgPath of paths.sourcesConfigCandidates) {
    try {
      const lst = fs.lstatSync(cfgPath);
      if (lst.isSymbolicLink() || !lst.isFile()) {
        parts.push(`${cfgPath}:invalid`);
        continue;
      }
      parts.push(`${cfgPath}:${lst.ino}:${lst.size}:${lst.mtimeMs}`);
    } catch {
      parts.push(`${cfgPath}:missing`);
      continue;
    }
    const loaded = loadVersionedJson<ExternalSourcesConfigFile>(
      cfgPath,
      1,
      validateExternalSourcesConfig,
      { readOnly: true },
    );
    if (loaded.kind !== 'loaded') continue;
    for (const entry of loaded.data.sources) {
      if (entry.status !== 'enabled' || !p.isAbsolute(entry.rootPath)) continue;
      const normRoot = p.normalize(entry.rootPath);
      const key = normalizePathForDedupe(normRoot, platform);
      if (!seenKeys.has(key)) {
        seenKeys.add(key);
        candidateRoots.push(normRoot);
      }
    }
  }

  for (const rootPath of candidateRoots) {
    const access = evaluateRootAccess(rootPath, platform, false);
    const rootState = !access.allowed
      ? 'unsafe'
      : access.canScanFilesystem
        ? 'scan'
        : 'missing';
    const rootTok = dirLstatToken(rootPath);
    const brainTok = dirLstatToken(p.join(rootPath, 'brain'));
    const convOk = isDirectorySymlinkFree(p.join(rootPath, 'conversations'), platform) ? '1' : '0';
    parts.push(`root:${rootPath}:${rootState}:${rootTok}:${brainTok}:${convOk}`);
  }

  return parts.join('|');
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
  const isCustomBrainDir =
    Boolean(explicitBrainDir) &&
    normalizePathForDedupe(brainDir, platform) !== normalizePathForDedupe(defaultBrainDir, platform);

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
      (normalizePathForDedupe(cliBrainDir, platform) === normalizePathForDedupe(defaultCliBrainDir, platform)
        ? join(homeDir, '.gemini', 'antigravity-cli', 'conversations')
        : null)
    : null;

  const transcriptSources: TranscriptSourcePaths[] = [
    {
      source: 'desktop',
      sourceId: 'desktop',
      brainDir,
      conversationsDir,
    },
  ];
  if (cliBrainDir && normalizePathForDedupe(cliBrainDir, platform) !== normalizePathForDedupe(brainDir, platform)) {
    transcriptSources.push({
      source: 'cli',
      sourceId: 'cli',
      brainDir: cliBrainDir,
      conversationsDir: cliConversationsDir,
    });
  }

  const snapshotPath =
    env.AUM_SNAPSHOT_PATH?.trim() ||
    join(homeDir, '.gemini', 'antigravity-cli', 'usage-monitor-snapshot.json');

  const explicitCliDbPath = env.AUM_CLI_DB_PATH?.trim() || '';
  const cliDbPath =
    explicitCliDbPath ||
    (!isCustomBrainDir
      ? join(homeDir, '.gemini', 'antigravity-cli', 'conversation_summaries.db')
      : '');

  const appData = env.APPDATA?.trim() || join(homeDir, 'AppData', 'Roaming');
  const xdgConfigHome = env.XDG_CONFIG_HOME?.trim() || join(homeDir, '.config');

  const geminiDesktopDb = join(homeDir, '.gemini', 'antigravity', 'conversation_summaries.db');
  let defaultDesktopDbs: string[];

  if (platform === 'darwin') {
    defaultDesktopDbs = [
      join(homeDir, 'Library', 'Application Support', 'Antigravity', 'conversation_summaries.db'),
      geminiDesktopDb,
    ];
  } else if (platform === 'win32') {
    defaultDesktopDbs = [
      join(appData, 'Antigravity', 'conversation_summaries.db'),
      geminiDesktopDb,
    ];
  } else {
    defaultDesktopDbs = [
      join(xdgConfigHome, 'Antigravity', 'conversation_summaries.db'),
      geminiDesktopDb,
    ];
  }

  const explicitDesktopDbPath = env.AUM_DESKTOP_DB_PATH?.trim() || '';
  const desktopDbCandidates = explicitDesktopDbPath
    ? dedupePaths([explicitDesktopDbPath], platform)
    : isCustomBrainDir
      ? []
      : dedupePaths(defaultDesktopDbs, platform);

  const explicitLegacyMacDir = env.AUM_LEGACY_MAC_DIR?.trim() || null;
  const legacyMacDir =
    explicitLegacyMacDir ||
    (platform === 'darwin'
      ? join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor')
      : null);
  const legacyMacTopologyPath = explicitLegacyMacDir
    ? join(explicitLegacyMacDir, 'usage-monitor-topology-v1.json')
    : !isCustomBrainDir && legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-topology-v1.json')
      : null;
  const legacyMacPricingCatalogPath = explicitLegacyMacDir
    ? join(explicitLegacyMacDir, 'usage-monitor-pricing-catalog-v1.json')
    : !isCustomBrainDir && legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-pricing-catalog-v1.json')
      : null;

  const explicitPlistPath = env.AUM_LEGACY_MAC_PLIST_PATH?.trim() || null;
  const legacyMacPlistPath =
    explicitPlistPath ||
    (platform === 'darwin' && !explicitLegacyMacDir
      ? join(homeDir, 'Library', 'Preferences', 'com.cassian.antigravity-usage-monitor.plist')
      : null);

  const pluginSourcesPath = join(dataDir, 'usage-monitor-sources-v1.json');
  const legacyMacSourcesPath = legacyMacDir
    ? join(legacyMacDir, 'usage-monitor-sources-v1.json')
    : null;
  const explicitSourcesPath = env.AUM_SOURCES_PATH?.trim() || null;

  let sourcesConfigCandidates: string[];
  if (explicitSourcesPath) {
    sourcesConfigCandidates = dedupePaths([explicitSourcesPath], platform);
  } else if (isCustomBrainDir) {
    sourcesConfigCandidates = [];
  } else {
    sourcesConfigCandidates = dedupePaths(
      [legacyMacSourcesPath, pluginSourcesPath],
      platform,
    );
  }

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
    legacyMacLedgerPath: legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-ledger-v1.json')
      : null,
    legacyMacQuotaCalibrationPath: legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-quota-calibration-v1.json')
      : null,
    legacyMacPlistPath,
    legacyMacSourcesPath,
    legacyMacAttributionPath: legacyMacDir
      ? join(legacyMacDir, 'usage-monitor-attribution-v1.json')
      : null,
    legacyMacTopologyPath,
    legacyMacPricingCatalogPath,
    pluginLedgerPath: join(dataDir, 'usage-monitor-ledger-v1.json'),
    pluginSourcesPath,
    pluginAttributionPath: join(dataDir, 'usage-monitor-attribution-v1.json'),
    pluginTopologyPath: join(dataDir, 'usage-monitor-topology-v1.json'),
    pluginPricingCatalogPath: join(dataDir, 'usage-monitor-pricing-catalog-v1.json'),
    sourcesConfigCandidates,
    extraDataDirsEnvRaw: env.AUM_EXTRA_DATA_DIRS?.trim() || '',
    isCustomBrainDir,
    preferencesPath: join(dataDir, 'preferences.json'),
  };
}
