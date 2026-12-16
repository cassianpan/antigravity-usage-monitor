import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import type { CollaborationMode, RunningAgentsPayload, SessionSource } from '../shared/types.ts';
import { databaseFileSignature, isPathSymlinkFree } from './fsSafe.ts';

export interface RawTopologyInput {
  conversationId: string;
  parentConversationId: string;
  agentName: string;
  nestingDepth: number;
}

export interface PersistedTopologyEntry {
  parentConversationId?: string;
  rootConversationId: string;
  nestingDepth: number;
  mode: CollaborationMode;
  isBuiltinSubagent?: boolean;
}

export interface TopologyClassification {
  conversationId: string;
  parentConversationId: string;
  rootConversationId: string;
  agentName: string;
  nestingDepth: number;
  mode: CollaborationMode;
  isBuiltinSubagent: boolean;
}

const BUILTIN_SUBAGENT_NAMES = new Set(['browser', 'research', 'self', 'image-generator']);
const MAX_TOPOLOGY_CHAIN_DEPTH = 16;

export function isTeamworkAgentName(raw: string): boolean {
  const lower = raw.trim().toLowerCase();
  return lower === 'teamwork' || lower.startsWith('teamwork_');
}

export function isBuiltinSubagentName(raw: string): boolean {
  const lower = raw.trim().toLowerCase();
  return BUILTIN_SUBAGENT_NAMES.has(lower);
}

export function isNonTrivialTopologyEntry(
  entry: PersistedTopologyEntry,
  conversationId: string,
): boolean {
  return (
    entry.mode !== 'solo' ||
    Boolean(entry.parentConversationId && entry.parentConversationId.trim()) ||
    entry.rootConversationId !== conversationId ||
    entry.nestingDepth > 0 ||
    Boolean(entry.isBuiltinSubagent)
  );
}

function shouldPreferRawRow(candidate: RawTopologyInput, existing: RawTopologyInput): boolean {
  const candHasParent = candidate.parentConversationId.length > 0;
  const existHasParent = existing.parentConversationId.length > 0;
  if (candHasParent !== existHasParent) return candHasParent;

  const candHasAgent = candidate.agentName.length > 0;
  const existHasAgent = existing.agentName.length > 0;
  if (candHasAgent !== existHasAgent) return candHasAgent;

  if (candidate.nestingDepth !== existing.nestingDepth) {
    return candidate.nestingDepth > existing.nestingDepth;
  }
  return false;
}

/**
 * Deterministically deduplicates raw topology rows across databases (in canonical DB order),
 * matching Swift `ConversationTopologyClassifier.mergeRawRows`.
 */
export function mergeRawTopologyRows(dbRowLists: RawTopologyInput[][]): RawTopologyInput[] {
  const winnerById = new Map<string, RawTopologyInput>();
  const order: string[] = [];

  for (const list of dbRowLists) {
    for (const raw of list) {
      const cid = raw.conversationId.trim();
      if (!cid) continue;
      const normalized: RawTopologyInput = {
        conversationId: cid,
        parentConversationId: (raw.parentConversationId ?? '').trim(),
        agentName: (raw.agentName ?? '').trim(),
        nestingDepth: Math.max(0, Number.isFinite(raw.nestingDepth) ? Math.trunc(raw.nestingDepth) : 0),
      };
      const existing = winnerById.get(cid);
      if (existing) {
        if (shouldPreferRawRow(normalized, existing)) {
          winnerById.set(cid, normalized);
        }
      } else {
        winnerById.set(cid, normalized);
        order.push(cid);
      }
    }
  }

  const out: RawTopologyInput[] = [];
  for (const cid of order) {
    const row = winnerById.get(cid);
    if (row) out.push(row);
  }
  return out;
}

/**
 * Graph-first root resolution + evidence-aware collaboration mode classification,
 * matching Swift `ConversationTopologyClassifier.resolveMerged` 1-to-1.
 */
export function resolveMergedTopology(
  liveRows: RawTopologyInput[],
  swarmCoordinatorIds: Set<string>,
  persisted: Record<string, PersistedTopologyEntry> = {},
): {
  nodes: Map<string, TopologyClassification>;
  persistedEntries: Record<string, PersistedTopologyEntry>;
} {
  const dedupedLive = mergeRawTopologyRows([liveRows]);
  const liveById = new Map<string, RawTopologyInput>();
  for (const row of dedupedLive) {
    liveById.set(row.conversationId, row);
  }

  const cleanPersisted = new Map<string, PersistedTopologyEntry>();
  for (const [rawCid, entry] of Object.entries(persisted)) {
    const cid = rawCid.trim();
    if (!cid || !entry) continue;
    const trimmedParent = entry.parentConversationId?.trim() || undefined;
    const trimmedRoot = entry.rootConversationId?.trim() || cid;
    cleanPersisted.set(cid, {
      ...(trimmedParent ? { parentConversationId: trimmedParent } : {}),
      rootConversationId: trimmedRoot,
      nestingDepth: Math.max(0, Number.isFinite(entry.nestingDepth) ? Math.trunc(entry.nestingDepth) : 0),
      mode: entry.mode,
      ...(entry.isBuiltinSubagent ? { isBuiltinSubagent: true } : {}),
    });
  }

  const allIds = new Set<string>([...liveById.keys(), ...cleanPersisted.keys()]);
  if (allIds.size === 0) {
    return { nodes: new Map(), persistedEntries: {} };
  }

  // Pass 1: Unified parent-edge graph (live non-empty parent overrides persisted; corrupt empty live parent preserves persisted child parent).
  const mergedParent = new Map<string, string | undefined>();
  const mergedDepth = new Map<string, number>();

  for (const cid of allIds) {
    const live = liveById.get(cid);
    const prev = cleanPersisted.get(cid);
    const liveParent = live && live.parentConversationId ? live.parentConversationId : undefined;
    const prevParent = prev?.parentConversationId || undefined;

    const resolvedParent = liveParent ?? prevParent;
    mergedParent.set(cid, resolvedParent);

    if (live && prev) {
      mergedDepth.set(
        cid,
        liveParent
          ? live.nestingDepth
          : Math.max(prev.nestingDepth, live.nestingDepth),
      );
    } else if (live) {
      mergedDepth.set(cid, live.nestingDepth);
    } else if (prev) {
      mergedDepth.set(cid, prev.nestingDepth);
    } else {
      mergedDepth.set(cid, 0);
    }
  }

  // Pass 2: Resolve ancestor chains & rootConversationId on the unified parent-edge graph.
  const chains = new Map<string, string[]>();
  const roots = new Map<string, string>();

  for (const cid of allIds) {
    const chain: string[] = [cid];
    const visited = new Set<string>([cid]);
    let cursor = mergedParent.get(cid);
    let hops = 0;
    while (cursor && hops < MAX_TOPOLOGY_CHAIN_DEPTH && !visited.has(cursor)) {
      visited.add(cursor);
      chain.push(cursor);
      hops += 1;
      cursor = mergedParent.get(cursor);
    }
    const tail = chain[chain.length - 1] ?? cid;
    if (!liveById.has(tail) && !mergedParent.get(tail)) {
      const tailPrev = cleanPersisted.get(tail);
      if (
        tailPrev &&
        tailPrev.rootConversationId &&
        tailPrev.rootConversationId !== tail &&
        hops < MAX_TOPOLOGY_CHAIN_DEPTH &&
        !visited.has(tailPrev.rootConversationId)
      ) {
        visited.add(tailPrev.rootConversationId);
        chain.push(tailPrev.rootConversationId);
      }
    }
    chains.set(cid, chain);
    roots.set(cid, chain[chain.length - 1] ?? cid);
  }

  const isSameTree = (id: string): boolean => {
    const prev = cleanPersisted.get(id);
    if (!prev) return false;
    const curParent = mergedParent.get(id);
    const curRoot = roots.get(id) ?? id;
    if (curParent !== prev.parentConversationId || curRoot !== prev.rootConversationId) {
      return false;
    }
    const chain = chains.get(id) ?? [id];
    for (let i = 1; i < chain.length; i += 1) {
      const ancestor = chain[i];
      const ancPrev = cleanPersisted.get(ancestor);
      if (ancPrev) {
        const ancParent = mergedParent.get(ancestor);
        const ancRoot = roots.get(ancestor) ?? ancestor;
        if (ancParent !== ancPrev.parentConversationId || ancRoot !== ancPrev.rootConversationId) {
          return false;
        }
      }
    }
    return true;
  };

  // Pass 3: Evidence-aware mode classification.
  const nodes = new Map<string, TopologyClassification>();
  const nextPersisted: Record<string, PersistedTopologyEntry> = {};

  for (const cid of allIds) {
    const chain = chains.get(cid) ?? [cid];
    const rootId = roots.get(cid) ?? cid;
    const parentId = mergedParent.get(cid);
    const depth = mergedDepth.get(cid) ?? 0;
    const live = liveById.get(cid);
    const prev = cleanPersisted.get(cid);

    const hasLiveTeamworkInChain = chain.some((id) => {
      const name = liveById.get(id)?.agentName;
      return typeof name === 'string' && name.length > 0 && isTeamworkAgentName(name);
    });
    const hasPersistedTeamworkInChain = chain.some((id) => {
      const p = cleanPersisted.get(id);
      return Boolean(p && p.mode === 'teamwork' && isSameTree(id));
    });

    let isBuiltin = false;
    if (live) {
      if (live.agentName.length > 0) {
        isBuiltin = isBuiltinSubagentName(live.agentName);
      } else if (prev?.isBuiltinSubagent && parentId === prev.parentConversationId) {
        isBuiltin = true;
      }
    } else {
      isBuiltin = Boolean(prev?.isBuiltinSubagent);
    }

    const hasLiveSwarmAncestor = chain.slice(1).some((id) => swarmCoordinatorIds.has(id));
    const hasPersistedSwarmOnSameTree = prev?.mode === 'swarm' && isSameTree(cid);

    let mode: CollaborationMode;
    if (hasLiveTeamworkInChain || hasPersistedTeamworkInChain) {
      mode = 'teamwork';
    } else if (!parentId) {
      mode = 'solo';
    } else if (isBuiltin) {
      mode = 'subagent';
    } else if (hasLiveSwarmAncestor || hasPersistedSwarmOnSameTree) {
      mode = 'swarm';
    } else {
      mode = 'subagent';
    }

    const effectiveBuiltin = mode === 'subagent' && isBuiltin;
    nodes.set(cid, {
      conversationId: cid,
      parentConversationId: parentId ?? '',
      rootConversationId: rootId,
      agentName: live?.agentName ?? '',
      nestingDepth: depth,
      mode,
      isBuiltinSubagent: effectiveBuiltin,
    });

    const entry: PersistedTopologyEntry = {
      ...(parentId ? { parentConversationId: parentId } : {}),
      rootConversationId: rootId,
      nestingDepth: depth,
      mode,
      ...(effectiveBuiltin ? { isBuiltinSubagent: true } : {}),
    };
    if (isNonTrivialTopologyEntry(entry, cid)) {
      nextPersisted[cid] = entry;
    }
  }

  return { nodes, persistedEntries: nextPersisted };
}

/**
 * Pure collaboration topology classifier matching Swift `ConversationTopologyClassifier.classify`:
 * priority: teamwork > solo (no parent) > builtin subagent > swarm (swarm.json ancestor) > subagent.
 */
export function classifyConversationTopology(
  rows: RawTopologyInput[],
  swarmCoordinatorIds: Set<string>,
): Map<string, TopologyClassification> {
  return resolveMergedTopology(rows, swarmCoordinatorIds, {}).nodes;
}

export interface ConversationMeta {
  conversationId: string;
  title: string;
  source?: SessionSource;
  sourceLabel?: string;
  isRunning: boolean;
  subagentCount: number;
  lastModifiedMs: number | null;
  nestingDepth: number;
  parentConversationId: string;
  agentName?: string;
  rootConversationId?: string;
  collaborationMode?: CollaborationMode;
  isBuiltinSubagent?: boolean;
}

export interface ExternalAgentDbSource {
  sourceId: string;
  label: string;
  dbPath: string;
  brainDir?: string;
}

export interface AgentInspectionResult {
  runningAgents: RunningAgentsPayload;
  conversationsById: Map<string, ConversationMeta>;
  liveTopologyRows: RawTopologyInput[];
  swarmCoordinatorIds: Set<string>;
}

interface SqliteDatabaseLike {
  prepare(sql: string): { all(...args: unknown[]): Array<Record<string, unknown>> };
  close(): void;
}

interface SqliteModuleLike {
  DatabaseSync: new (path: string, options?: { readOnly?: boolean; timeout?: number }) => SqliteDatabaseLike;
}

const DEFAULT_MAX_STALE_MS = 6 * 3600 * 1000;

interface PreciseTimestamp {
  ms: number;
  epochSec: number;
  nanos: number;
}

function parseSqliteTimestampPrecise(raw: unknown): PreciseTimestamp | null {
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    if (raw > 1e12) {
      const epochSec = Math.floor(raw / 1000);
      const nanos = Math.min(999_999_999, Math.max(0, Math.round((raw - epochSec * 1000) * 1e6)));
      return { ms: raw, epochSec, nanos };
    }
    const epochSec = Math.floor(raw);
    const nanos = Math.min(999_999_999, Math.max(0, Math.round((raw - epochSec) * 1e9)));
    return { ms: Math.round(raw * 1000), epochSec, nanos };
  }
  if (typeof raw !== 'string') return null;
  let normalized = raw.trim();
  if (!normalized) return null;

  if (normalized.length > 10 && normalized[10] === ' ') {
    normalized = `${normalized.slice(0, 10)}T${normalized.slice(11)}`;
  }

  // Extract arbitrary-precision fractional digits (up to nanosecond resolution) before Date.parse.
  let nanos = 0;
  const tIdxPre = normalized.indexOf('T');
  const dotIdx = tIdxPre >= 0 ? normalized.indexOf('.', tIdxPre + 1) : normalized.indexOf('.');
  if (dotIdx >= 0) {
    let endIdx = dotIdx + 1;
    while (endIdx < normalized.length && normalized[endIdx] >= '0' && normalized[endIdx] <= '9') {
      endIdx += 1;
    }
    const fracDigits = normalized.slice(dotIdx + 1, endIdx);
    if (fracDigits.length > 0) {
      const padded = fracDigits.slice(0, 9).padEnd(9, '0');
      nanos = Number.parseInt(padded, 10) || 0;
    }
    normalized = `${normalized.slice(0, dotIdx)}${normalized.slice(endIdx)}`;
  }

  const tIdx = normalized.indexOf('T');
  const timePart = tIdx >= 0 ? normalized.slice(tIdx + 1) : '';
  const hasTz =
    timePart.includes('Z') ||
    timePart.includes('z') ||
    timePart.includes('+') ||
    timePart.includes('-');
  if (!hasTz && tIdx >= 0) {
    normalized += 'Z';
  }

  const baseMs = Date.parse(normalized);
  if (!Number.isFinite(baseMs)) return null;
  const epochSec = Math.trunc(baseMs / 1000);
  return {
    ms: baseMs + Math.floor(nanos / 1e6),
    epochSec,
    nanos,
  };
}

export function parseSqliteTimestampMs(raw: unknown): number | null {
  return parseSqliteTimestampPrecise(raw)?.ms ?? null;
}

async function loadNodeSqlite(): Promise<SqliteModuleLike | null> {
  try {
    const mod = (await import('node:sqlite')) as unknown as SqliteModuleLike;
    if (mod && typeof mod.DatabaseSync === 'function') {
      return mod;
    }
    return null;
  } catch {
    return null;
  }
}

interface RawSummaryRow {
  id: string;
  title: string;
  status: string;
  killed: number;
  nestingDepth: number;
  parentId: string;
  agentName: string;
  rawSource: string;
  lastModifiedMs: number | null;
  lastModifiedPrecise: PreciseTimestamp | null;
}

const CLI_SCRIPT_RUNTIMES = new Set([
  'sh',
  'bash',
  'zsh',
  'dash',
  'ksh',
  'fish',
  'node',
  'nodejs',
  'bun',
  'deno',
  'tsx',
  'ts-node',
  'python',
  'python3',
  'ruby',
  'perl',
  'osascript',
]);

const CLI_WRAPPER_BINARIES = new Set([
  'sh',
  'bash',
  'zsh',
  'dash',
  'ksh',
  'fish',
  'login',
  'tmux',
  'screen',
  'env',
  'nohup',
  'nice',
  'caffeinate',
  'timeout',
  'gtimeout',
  'script',
  'sudo',
  'su',
  'launchd',
  'xargs',
  'parallel',
  'watch',
  'entr',
]);

const CLI_SCRIPT_EXT_RE = /\.(sh|bash|zsh|mjs|cjs|js|ts|mts|cts|py|rb|pl|command|scpt)$/i;
const CLI_APP_ALIASES: Record<string, string> = {
  'visual studio code': 'VS Code',
  'visual studio code - insiders': 'VS Code Insiders',
  iterm2: 'iTerm2',
  iterm: 'iTerm2',
  terminal: 'Terminal',
  ghostty: 'Ghostty',
  warp: 'Warp',
  cursor: 'Cursor',
  zed: 'Zed',
  wezterm: 'WezTerm',
  'wezterm-gui': 'WezTerm',
  alacritty: 'Alacritty',
  kitty: 'kitty',
  antigravity: 'Antigravity',
  windsurf: 'Windsurf',
  cmux: 'cmux',
  't3 code': 'T3 Code',
};

function sanitizeCallerLabel(raw: string): string | null {
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > 40) return null;
  for (let i = 0; i < trimmed.length; i += 1) {
    const code = trimmed.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) return null;
  }
  return trimmed;
}

export function parseCLICallerLabelFromScriptPath(rawPath: string): string | null {
  const trimmed = rawPath.trim();
  if (!trimmed || trimmed.length > 1024) return null;
  const parts = trimmed.replace(/\\/g, '/').split('/').filter(Boolean);
  if (parts.length === 0) return null;
  for (let i = 0; i < parts.length - 2; i += 1) {
    if (parts[i]!.toLowerCase() === 'skills') {
      const safe = sanitizeCallerLabel(parts[i + 1]!);
      if (safe) return safe;
    }
  }
  return sanitizeCallerLabel(parts[parts.length - 1]!);
}

const CLI_SHELL_RUNTIMES = new Set(['sh', 'bash', 'zsh', 'dash', 'ksh', 'fish']);
const CLI_JS_RUNTIMES = new Set(['node', 'nodejs', 'bun', 'deno', 'tsx', 'ts-node']);
const SAFE_SHELL_SHORT_FLAGS = new Set(['e', 'u', 'x', 'f', 'n', 'v', 'l', 'i', 'a', 'h', 'B', 'E', 'H', 'T', 'p']);
const SAFE_SHELL_LONG_FLAGS = new Set(['--noprofile', '--norc', '--login', '--posix', '--verbose', '--no-rcs']);
const SAFE_PYTHON_SHORT_FLAGS = new Set(['u', 'B', 'E', 'I', 'O', 'P', 'S', 's', 'v', 'q', 'b', 'd', 'i', 'x']);
const SAFE_PYTHON_VALUE_FLAGS = new Set(['-W', '-X', '--check-hash-based-pycs']);
const SAFE_JS_ZERO_ARG_FLAGS = new Set([
  '--experimental-strip-types',
  '--enable-source-maps',
  '--no-warnings',
  '--watch',
  '--smol',
  '--allow-all',
  '-A',
  '--no-check',
  '--transpile-only',
  '--esm',
]);
const SAFE_JS_VALUE_FLAGS = new Set([
  '-r',
  '--require',
  '--import',
  '--loader',
  '-C',
  '--conditions',
  '--env-file',
  '--preload',
  '--config',
]);
const SAFE_RUBY_SHORT_FLAGS = new Set(['w', 'v', 'd', 'l', 'n', 'p', 'a', 's', 'S', 'W']);
const SAFE_RUBY_VALUE_FLAGS = new Set(['-I', '-r', '-C']);
const SAFE_PERL_SHORT_FLAGS = new Set(['w', 'W', 't', 'T', 'l', 'n', 'p', 'a', 's', 'S', 'v']);
const SAFE_PERL_VALUE_FLAGS = new Set(['-I', '-M', '-m']);
const SAFE_OSASCRIPT_VALUE_FLAGS = new Set(['-l', '-s']);
const CLI_KNOWN_TOOL_BINARIES = new Set([
  'codex',
  'claude',
  'paseo',
  'make',
  'npm',
  'pnpm',
  'yarn',
  'cargo',
  'go',
  'uv',
  'just',
]);
const CLI_SCRIPT_EXT_BOUNDARY_RE =
  /\.(?:sh|bash|zsh|mjs|cjs|js|ts|mts|cts|py|rb|pl|command|scpt)(?=\s|$)/i;

interface ParsedProcessCommand {
  executable: string;
  bin: string;
  rest: string;
  ambiguous: boolean;
}

function normalizeBinaryBasename(rawExec: string): string {
  const base = path.basename(rawExec.replace(/\\/g, '/')).toLowerCase();
  return base.replace(/^-+/, '');
}

function isKnownProcessBinary(bin: string): boolean {
  return (
    bin === 'agy' ||
    CLI_SCRIPT_RUNTIMES.has(bin) ||
    bin.startsWith('python3.') ||
    CLI_WRAPPER_BINARIES.has(bin) ||
    CLI_KNOWN_TOOL_BINARIES.has(bin) ||
    Object.prototype.hasOwnProperty.call(CLI_APP_ALIASES, bin)
  );
}

function parseCommandWithOptionalComm(argsStr: string, comm?: string): ParsedProcessCommand {
  const trimmed = argsStr.trim();
  if (!trimmed) return { executable: '', bin: '', rest: '', ambiguous: false };

  // 1. Kernel-verified `comm` (macOS full executable path with spaces preserved, or Linux basename).
  if (comm) {
    const cleanComm = comm.trim();
    if (cleanComm) {
      if (trimmed === cleanComm) {
        return { executable: cleanComm, bin: normalizeBinaryBasename(cleanComm), rest: '', ambiguous: false };
      }
      if (trimmed.startsWith(cleanComm) && /\s/.test(trimmed[cleanComm.length] ?? '')) {
        return {
          executable: cleanComm,
          bin: normalizeBinaryBasename(cleanComm),
          rest: trimmed.slice(cleanComm.length).trimStart(),
          ambiguous: false,
        };
      }
      // Linux 15-char `comm` or symlink/login-shell mismatch: match `/<commBase>` prefix if present before flags/second abs path.
      const commBin = normalizeBinaryBasename(cleanComm);
      if (commBin && trimmed.startsWith('/')) {
        const escaped = commBin.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        const re = new RegExp(`^(/[^\\n]*?/${escaped})(?=\\s|$)`, 'i');
        const m = re.exec(trimmed);
        if (m?.[1] && !/\s+\//.test(m[1]) && !/\s+--?[a-zA-Z0-9]/.test(m[1])) {
          return {
            executable: m[1],
            bin: commBin,
            rest: trimmed.slice(m[1].length).trimStart(),
            ambiguous: false,
          };
        }
      }
      // Fall back to `args` split while preserving kernel-verified `commBin` / `.app` identity.
      // Never feed a truncated/ambiguous `rest` into script extraction.
      const fallback = splitExecutableAndRest(trimmed);
      return {
        executable: cleanComm.includes('/') ? cleanComm : fallback.executable,
        bin: commBin || fallback.bin,
        rest: fallback.ambiguous ? '' : fallback.rest,
        ambiguous: false,
      };
    }
  }

  return splitExecutableAndRest(trimmed);
}

function splitExecutableAndRest(argsStr: string): ParsedProcessCommand {
  const trimmed = argsStr.trim();
  if (!trimmed) return { executable: '', bin: '', rest: '', ambiguous: false };
  const firstChar = trimmed[0];
  if (firstChar === '"' || firstChar === "'") {
    const closeIdx = trimmed.indexOf(firstChar, 1);
    if (closeIdx > 1) {
      const executable = trimmed.slice(1, closeIdx);
      return {
        executable,
        bin: normalizeBinaryBasename(executable),
        rest: trimmed.slice(closeIdx + 1).trimStart(),
        ambiguous: false,
      };
    }
  }
  // Preserve spaces inside macOS `.app` bundle executable paths (e.g. `/Applications/Visual Studio Code.app/Contents/MacOS/Electron`).
  const appExecMatch = trimmed.match(/^(\/(?:[^\s/\n]+\/)*[^/\n]+\.app\/(?:[^\s/\n]+\/)*[^\s/\n]+)(?=\s|$)/);
  if (appExecMatch?.[1]) {
    const executable = appExecMatch[1];
    return {
      executable,
      bin: normalizeBinaryBasename(executable),
      rest: trimmed.slice(executable.length).trimStart(),
      ambiguous: false,
    };
  }
  const spaceIdx = trimmed.search(/\s/);
  if (spaceIdx === -1) {
    return { executable: trimmed, bin: normalizeBinaryBasename(trimmed), rest: '', ambiguous: false };
  }
  const firstTok = trimmed.slice(0, spaceIdx);
  const rest = trimmed.slice(spaceIdx).trimStart();
  const firstBin = normalizeBinaryBasename(firstTok);

  // Detect space-containing non-`.app` `.../agy` installs BEFORE checking `isKnownProcessBinary(firstBin)`,
  // so paths whose first segment happens to match a known binary name (e.g. `/Users/u/node tools/bin/agy -p ...`)
  // are still recognized as `agy` processes even without kernel `comm`.
  if (trimmed.startsWith('/') && firstBin !== 'agy') {
    const agyExecMatch = trimmed.match(/^(\/[^\n]*?\/agy)(?=\s|$)/i);
    if (agyExecMatch?.[1] && !/\s+\//.test(agyExecMatch[1]) && !/\s+--?[a-zA-Z0-9]/.test(agyExecMatch[1])) {
      return {
        executable: agyExecMatch[1],
        bin: 'agy',
        rest: trimmed.slice(agyExecMatch[1].length).trimStart(),
        ambiguous: false,
      };
    }
  }

  if (isKnownProcessBinary(firstBin)) {
    return { executable: firstTok, bin: firstBin, rest, ambiguous: false };
  }

  // Without kernel `comm`, an unknown absolute executable path followed by non-flag tokens has an ambiguous
  // whitespace boundary (e.g. `/Users/u/Library/Application Support/node/bin/node ...`). Mark ambiguous instead of truncating.
  if (firstTok.startsWith('/') && rest && !rest.startsWith('-') && !rest.startsWith('+')) {
    return { executable: firstTok, bin: firstBin, rest, ambiguous: true };
  }

  return { executable: firstTok, bin: firstBin, rest, ambiguous: false };
}

function readNextToken(str: string, start: number): { token: string; quoted: boolean; nextPos: number } | null {
  let pos = start;
  while (pos < str.length && /\s/.test(str[pos]!)) pos += 1;
  if (pos >= str.length) return null;
  const ch = str[pos]!;
  if (ch === '"' || ch === "'") {
    const closeIdx = str.indexOf(ch, pos + 1);
    if (closeIdx > pos) {
      return {
        token: str.slice(pos + 1, closeIdx),
        quoted: true,
        nextPos: closeIdx + 1,
      };
    }
  }
  let end = pos;
  while (end < str.length && !/\s/.test(str[end]!)) end += 1;
  return {
    token: str.slice(pos, end),
    quoted: false,
    nextPos: end,
  };
}

function isSafeScriptFilenameComponent(candidate: string): boolean {
  const base = path.basename(candidate.replace(/\\/g, '/'));
  if (!base || base.startsWith('.')) return false;
  if (/\s-/.test(base) || /[;|&$`"'<>]/.test(base)) return false;
  return true;
}

function allCharsIn(str: string, allowed: ReadonlySet<string>): boolean {
  if (!str) return false;
  for (let i = 0; i < str.length; i += 1) {
    if (!allowed.has(str[i]!)) return false;
  }
  return true;
}

/**
 * Closed-world allowlist of harmless leading flags before a script path.
 * Returns `1` (zero-arg flag), `2` (value-taking flag), or `null` (fail-closed: abort script extraction).
 */
function allowedFlagAdvance(tok: string, runtime: string): 1 | 2 | null {
  if (tok.length < 2) return null;

  if (CLI_SHELL_RUNTIMES.has(runtime)) {
    if (SAFE_SHELL_LONG_FLAGS.has(tok)) return 1;
    if (!(tok.startsWith('-') || tok.startsWith('+')) || tok.startsWith('--')) return null;
    const body = tok.slice(1);
    if (allCharsIn(body, SAFE_SHELL_SHORT_FLAGS)) return 1;
    const last = body[body.length - 1];
    if ((last === 'o' || last === 'O') && (body.length === 1 || allCharsIn(body.slice(0, -1), SAFE_SHELL_SHORT_FLAGS))) {
      return 2;
    }
    return null;
  }

  if (runtime === 'python' || runtime === 'python3' || runtime.startsWith('python3.')) {
    if (SAFE_PYTHON_VALUE_FLAGS.has(tok)) return 2;
    if (tok.startsWith('--check-hash-based-pycs=')) return 1;
    if (!tok.startsWith('-') || tok.startsWith('--')) return null;
    if (allCharsIn(tok.slice(1), SAFE_PYTHON_SHORT_FLAGS)) return 1;
    return null;
  }

  if (CLI_JS_RUNTIMES.has(runtime)) {
    if (SAFE_JS_ZERO_ARG_FLAGS.has(tok)) return 1;
    if (SAFE_JS_VALUE_FLAGS.has(tok)) return 2;
    if (tok.startsWith('--')) {
      const eqIdx = tok.indexOf('=');
      if (eqIdx > 2 && SAFE_JS_VALUE_FLAGS.has(tok.slice(0, eqIdx))) return 1;
    }
    return null;
  }

  if (runtime === 'ruby') {
    if (SAFE_RUBY_VALUE_FLAGS.has(tok)) return 2;
    if (!tok.startsWith('-') || tok.startsWith('--')) return null;
    if (allCharsIn(tok.slice(1), SAFE_RUBY_SHORT_FLAGS)) return 1;
    return null;
  }

  if (runtime === 'perl') {
    if (SAFE_PERL_VALUE_FLAGS.has(tok)) return 2;
    if (!tok.startsWith('-') || tok.startsWith('--')) return null;
    if (allCharsIn(tok.slice(1), SAFE_PERL_SHORT_FLAGS)) return 1;
    return null;
  }

  if (runtime === 'osascript') {
    if (SAFE_OSASCRIPT_VALUE_FLAGS.has(tok)) return 2;
    return null;
  }

  return null;
}

function extractScriptFromTail(tail: string): string | null {
  const trimmed = tail.trim();
  if (!trimmed) return null;

  // 1. Quoted path preserves spaces directly.
  if (trimmed[0] === '"' || trimmed[0] === "'") {
    const first = readNextToken(trimmed, 0);
    if (!first) return null;
    if (
      (CLI_SCRIPT_EXT_RE.test(first.token) || (first.token.includes('/') && !/^https?:\/\//i.test(first.token))) &&
      isSafeScriptFilenameComponent(first.token)
    ) {
      return first.token;
    }
    return null;
  }

  const first = readNextToken(trimmed, 0);
  if (!first) return null;
  const firstTok = first.token;

  // 2. Standard single-token script path with known extension (no spaces in path).
  if (CLI_SCRIPT_EXT_RE.test(firstTok) && !/^https?:\/\//i.test(firstTok) && isSafeScriptFilenameComponent(firstTok)) {
    return firstTok;
  }

  // 3. Space-containing script path up to the first known script extension boundary
  //    (e.g. `/Users/u/Library/Application Support/skills/task-review/scripts/run.sh --flag`).
  //    Reject if a flag (`--foo`/`-x`) or a second absolute path (` /...`) appears before the extension.
  const extMatch = CLI_SCRIPT_EXT_BOUNDARY_RE.exec(trimmed);
  if (extMatch && typeof extMatch.index === 'number') {
    const candidate = trimmed.slice(0, extMatch.index + extMatch[0].length);
    if (
      !/^https?:\/\//i.test(candidate) &&
      !/\s+\//.test(candidate) &&
      !/\s+--?[a-zA-Z0-9]/.test(candidate) &&
      isSafeScriptFilenameComponent(candidate)
    ) {
      return candidate;
    }
  }

  // 4. Extensionless path: accept ONLY when unambiguously delimited (end of line or followed by a flag),
  //    so space-containing extensionless paths like `/Users/u/Library/Application Support/runner` return null
  //    instead of fabricating `"Application"`.
  if (firstTok.includes('/') && !/^https?:\/\//i.test(firstTok) && isSafeScriptFilenameComponent(firstTok)) {
    const restAfterFirst = trimmed.slice(first.nextPos).trimStart();
    if (!restAfterFirst || restAfterFirst.startsWith('-')) {
      return firstTok;
    }
  }
  return null;
}

function extractScriptFromRest(rest: string, runtime: string): string | null {
  if (!rest) return null;

  let pos = 0;
  while (pos < rest.length) {
    while (pos < rest.length && /\s/.test(rest[pos]!)) pos += 1;
    if (pos >= rest.length) return null;
    if (rest[pos] === '"' || rest[pos] === "'") {
      return extractScriptFromTail(rest.slice(pos));
    }
    const next = readNextToken(rest, pos);
    if (!next) return null;
    const tok = next.token;
    if (tok === '--') {
      return extractScriptFromTail(rest.slice(next.nextPos));
    }
    if (tok.startsWith('-') || tok.startsWith('+')) {
      const advance = allowedFlagAdvance(tok, runtime);
      if (advance === null) return null;
      pos = next.nextPos;
      if (advance === 2) {
        const val = readNextToken(rest, pos);
        pos = val ? val.nextPos : rest.length;
      }
      continue;
    }
    return extractScriptFromTail(rest.slice(pos));
  }
  return null;
}

function extractAppBundleLabel(execOrArgs: string): string | null {
  const normalized = execOrArgs.replace(/\\/g, '/');
  const match = normalized.match(/(?:^|\/)([^/\n]+?)\.app(?:\/|$)/i);
  if (!match?.[1]) return null;
  const safe = sanitizeCallerLabel(match[1]);
  if (!safe) return null;
  return CLI_APP_ALIASES[safe.toLowerCase()] ?? safe;
}

/**
 * Parses `ps -axo pid=,ppid=,args=` output (and optional kernel-verified `ps -axo pid=,ppid=,comm=` output)
 * to resolve a privacy-safe caller label (e.g. `task-review`, `Terminal`, `Antigravity`)
 * for active default `agy` CLI processes (ignoring `agy-silent-sync-` probes and isolated `--gemini-dir`/`--app-data-dir` runs).
 * Returns a shared caller label only when EVERY live default `agy` CLI process resolves unambiguously to the same non-empty label.
 */
export function parseCLICallerLabelFromPsOutput(psOutput: string, commOutput?: string): string | null {
  const commByPid = new Map<number, string>();
  if (commOutput) {
    for (const rawLine of commOutput.split(/\r?\n/)) {
      const m = rawLine.match(/^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/);
      if (!m) continue;
      const pid = Number.parseInt(m[1]!, 10);
      if (Number.isFinite(pid)) {
        commByPid.set(pid, m[3]!);
      }
    }
  }

  const procByPid = new Map<number, { ppid: number; args: string; parsed: ParsedProcessCommand }>();
  const agyPids: number[] = [];

  for (const rawLine of psOutput.split(/\r?\n/)) {
    const m = rawLine.match(/^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/);
    if (!m) continue;
    const pid = Number.parseInt(m[1]!, 10);
    const ppid = Number.parseInt(m[2]!, 10);
    const args = m[3]!;
    if (!Number.isFinite(pid) || !Number.isFinite(ppid)) continue;
    const parsed = parseCommandWithOptionalComm(args, commByPid.get(pid));
    procByPid.set(pid, { ppid, args, parsed });

    if (parsed.bin !== 'agy') continue;
    if (args.includes('agy-silent-sync-')) continue;
    if (/(?:^|\s)--(?:gemini[-_]dir|app[-_]data[-_]dir)(?:=|\s)/.test(args)) continue;
    agyPids.push(pid);
  }

  if (agyPids.length === 0) return null;

  const labels = new Set<string>();
  for (const agyPid of agyPids) {
    let cursor = procByPid.get(agyPid)?.ppid ?? 0;
    const visited = new Set<number>([agyPid]);
    let resolved: string | null = null;
    for (let hop = 0; hop < 8 && cursor > 1; hop += 1) {
      if (visited.has(cursor)) break;
      visited.add(cursor);
      const proc = procByPid.get(cursor);
      if (!proc) break;
      const { executable, bin, rest, ambiguous } = proc.parsed;

      // Without verified `comm`, never guess or truncate an ambiguous space-containing executable path.
      if (ambiguous) {
        resolved = null;
        break;
      }

      if (CLI_SCRIPT_RUNTIMES.has(bin) || bin.startsWith('python3.')) {
        const script = extractScriptFromRest(rest, bin);
        if (script) {
          const label = parseCLICallerLabelFromScriptPath(script);
          if (label) {
            resolved = label;
            break;
          }
        }
        cursor = proc.ppid;
        continue;
      }

      if (CLI_WRAPPER_BINARIES.has(bin)) {
        cursor = proc.ppid;
        continue;
      }

      const appLabel = extractAppBundleLabel(executable);
      if (appLabel) {
        resolved = appLabel;
        break;
      }

      const safeBin = sanitizeCallerLabel(bin);
      if (safeBin) {
        resolved = CLI_APP_ALIASES[safeBin.toLowerCase()] ?? safeBin;
        break;
      }
      cursor = proc.ppid;
    }
    // Every live default `agy` process must resolve cleanly; otherwise attribution across processes is ambiguous.
    if (!resolved) return null;
    labels.add(resolved);
  }

  return labels.size === 1 ? Array.from(labels)[0]! : null;
}

function detectLiveCLICallerLabel(): string | null {
  if (process.platform === 'win32') return null;
  try {
    const argsOut = execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,args='], {
      encoding: 'utf8',
      timeout: 300,
      maxBuffer: 2 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'ignore'],
    });
    let commOut: string | undefined;
    try {
      commOut = execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,comm='], {
        encoding: 'utf8',
        timeout: 300,
        maxBuffer: 2 * 1024 * 1024,
        stdio: ['ignore', 'pipe', 'ignore'],
      });
    } catch {
      commOut = undefined;
    }
    return parseCLICallerLabelFromPsOutput(argsOut, commOut);
  } catch {
    return null;
  }
}

interface CachedDbRows {
  signature: string | null;
  rows: RawSummaryRow[];
}

/**
 * Instance-scoped cache storing ONLY complete verified raw SQLite rows per DB path.
 * Never caches post-processed `isRunning`, `cutoffMs`, `sourceLabel`, or `swarm.json` classification.
 */
export class AgentInspectionCache {
  private readonly byPath = new Map<string, CachedDbRows>();

  public getMatching(dbKey: string, signature: string): RawSummaryRow[] | null {
    const entry = this.byPath.get(dbKey);
    if (!entry || entry.signature !== signature) return null;
    return entry.rows;
  }

  public getLastKnown(dbKey: string): RawSummaryRow[] | null {
    return this.byPath.get(dbKey)?.rows ?? null;
  }

  public set(dbKey: string, rows: RawSummaryRow[], signature: string | null): void {
    this.byPath.set(dbKey, { rows, signature });
  }

  public clear(dbKey: string): void {
    this.byPath.delete(dbKey);
  }
}

function hasRegularSwarmMarker(brainDirs: string[], conversationId: string): boolean {
  for (const brainDir of brainDirs) {
    const markerPath = path.join(brainDir, conversationId, '.system_generated', 'swarm', 'swarm.json');
    if (!isPathSymlinkFree(markerPath, { allowMissing: false })) {
      continue;
    }
    try {
      const lst = fs.lstatSync(markerPath);
      if (!lst.isSymbolicLink() && lst.isFile()) {
        return true;
      }
    } catch {
      // ignore missing marker
    }
  }
  return false;
}

function isSqliteBusyError(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false;
  const obj = err as { errcode?: unknown; code?: unknown; message?: unknown };
  if (obj.errcode === 5 || obj.errcode === 6) return true;
  const msg = `${typeof obj.code === 'string' ? obj.code : ''} ${typeof obj.message === 'string' ? obj.message : ''}`;
  return /SQLITE_BUSY|SQLITE_LOCKED|database is locked|database table is locked/i.test(msg);
}

type RawDbReadResult =
  | { status: 'success'; rows: RawSummaryRow[] }
  | { status: 'busy' }
  | { status: 'unavailable' };

function readRawRowsFromDatabase(
  DatabaseSync: SqliteModuleLike['DatabaseSync'],
  dbPath: string,
): RawDbReadResult {
  let db: SqliteDatabaseLike | null = null;
  try {
    db = new DatabaseSync(dbPath, { readOnly: true, timeout: 500 });
    const infoRows = db.prepare('PRAGMA table_info(conversation_summaries)').all();
    const colNames = new Set(
      infoRows
        .map((col) => (typeof col.name === 'string' ? col.name.trim() : ''))
        .filter((name) => name.length > 0),
    );
    if (
      !colNames.has('conversation_id') ||
      !colNames.has('parent_conversation_id') ||
      !colNames.has('nesting_depth')
    ) {
      return { status: 'unavailable' };
    }
    const hasAgentName = colNames.has('agent_name');
    const hasSource = colNames.has('source');
    const selectParts = [
      'conversation_id',
      'title',
      'status',
      'killed',
      'nesting_depth',
      'parent_conversation_id',
      ...(hasAgentName ? ['agent_name'] : []),
      ...(hasSource ? ['source'] : []),
      'last_modified_time',
    ];
    const selectCols = selectParts.join(', ');

    const rawRows = db
      .prepare(
        `SELECT ${selectCols}
         FROM conversation_summaries
         ORDER BY last_modified_time DESC`,
      )
      .all();

    const rows: RawSummaryRow[] = [];
    for (const r of rawRows) {
      const id = typeof r.conversation_id === 'string' ? r.conversation_id.trim() : '';
      if (!id) continue;
      const ts = parseSqliteTimestampPrecise(r.last_modified_time);
      rows.push({
        id,
        title: typeof r.title === 'string' ? r.title.trim() : '',
        status: typeof r.status === 'string' ? r.status : '',
        killed: typeof r.killed === 'number' ? r.killed : 0,
        nestingDepth:
          typeof r.nesting_depth === 'number' && Number.isFinite(r.nesting_depth)
            ? Math.max(0, Math.trunc(r.nesting_depth))
            : 0,
        parentId: typeof r.parent_conversation_id === 'string' ? r.parent_conversation_id.trim() : '',
        agentName: typeof r.agent_name === 'string' ? r.agent_name.trim() : '',
        rawSource: typeof r.source === 'string' ? r.source.trim() : '',
        lastModifiedMs: ts?.ms ?? null,
        lastModifiedPrecise: ts,
      });
    }
    return { status: 'success', rows };
  } catch (err: unknown) {
    if (isSqliteBusyError(err)) {
      return { status: 'busy' };
    }
    return { status: 'unavailable' };
  } finally {
    if (db) {
      try {
        db.close();
      } catch {
        // ignore close error
      }
    }
  }
}

function loadRawRowsWithCache(
  DatabaseSync: SqliteModuleLike['DatabaseSync'],
  dbPath: string,
  cache?: AgentInspectionCache,
): { ok: boolean; rows: RawSummaryRow[] } {
  const normKey = path.normalize(dbPath);
  const preSig = databaseFileSignature(dbPath);
  if (preSig === null) {
    cache?.clear(normKey);
    return { ok: false, rows: [] };
  }

  if (cache) {
    const cached = cache.getMatching(normKey, preSig);
    if (cached !== null) {
      return { ok: true, rows: cached };
    }
  }

  const readRes = readRawRowsFromDatabase(DatabaseSync, dbPath);
  if (readRes.status === 'success') {
    const postSig = databaseFileSignature(dbPath);
    if (postSig === null) {
      cache?.clear(normKey);
      return { ok: false, rows: [] };
    }
    if (cache) {
      cache.set(normKey, readRes.rows, postSig === preSig ? preSig : null);
    }
    return { ok: true, rows: readRes.rows };
  }

  if (readRes.status === 'busy') {
    // Never advance cached signature on busy failure; serve last-known raw rows if available.
    const fallback = cache?.getLastKnown(normKey) ?? null;
    if (fallback !== null) {
      return { ok: true, rows: fallback };
    }
    return { ok: false, rows: [] };
  }

  cache?.clear(normKey);
  return { ok: false, rows: [] };
}

function isNewerPreciseTimestamp(
  incoming: PreciseTimestamp | null,
  existing: PreciseTimestamp | null,
): boolean {
  if (!incoming) return false;
  if (!existing) return true;
  if (incoming.epochSec !== existing.epochSec) {
    return incoming.epochSec > existing.epochSec;
  }
  return incoming.nanos > existing.nanos;
}

function reconcileDuplicateRawRows(perDbRows: RawSummaryRow[][]): RawSummaryRow[] {
  const byId = new Map<string, RawSummaryRow>();
  for (const rows of perDbRows) {
    for (const row of rows) {
      const existing = byId.get(row.id);
      if (!existing) {
        byId.set(row.id, row);
        continue;
      }
      if (isNewerPreciseTimestamp(row.lastModifiedPrecise, existing.lastModifiedPrecise)) {
        byId.set(row.id, {
          ...row,
          title: row.title || existing.title,
          rawSource: row.rawSource || existing.rawSource,
        });
      } else if (!existing.title && row.title) {
        byId.set(row.id, {
          ...existing,
          title: row.title,
          rawSource: existing.rawSource || row.rawSource,
        });
      }
    }
  }
  return Array.from(byId.values());
}

function summarizeSourceRows(
  rows: RawSummaryRow[],
  cutoffMs: number,
  source: SessionSource,
  sourceLabel?: string,
): { runningTopLevelIds: Set<string>; metaById: Map<string, ConversationMeta> } {
  const isMirroredCLI = (r: RawSummaryRow): boolean =>
    source === 'desktop' && r.rawSource === 'CORTEX_TRAJECTORY_SOURCE_CLI';

  const activeRunningRows = rows.filter(
    (r) =>
      !isMirroredCLI(r) &&
      r.status === 'CASCADE_RUN_STATUS_RUNNING' &&
      r.killed === 0 &&
      r.lastModifiedMs !== null &&
      r.lastModifiedMs >= cutoffMs,
  );

  const topLevelRunning = activeRunningRows.filter((r) => r.nestingDepth === 0);
  const topLevelIds = new Set(topLevelRunning.map((r) => r.id));

  const parentById = new Map<string, string>();
  for (const r of activeRunningRows) {
    if (r.parentId) parentById.set(r.id, r.parentId);
  }

  const subagentCountByTopId = new Map<string, number>();
  for (const r of activeRunningRows) {
    if (r.nestingDepth <= 0) continue;
    let cursor = r.parentId;
    const visited = new Set<string>([r.id]);
    while (cursor && !visited.has(cursor)) {
      visited.add(cursor);
      if (topLevelIds.has(cursor)) {
        subagentCountByTopId.set(cursor, (subagentCountByTopId.get(cursor) ?? 0) + 1);
        break;
      }
      cursor = parentById.get(cursor) ?? '';
    }
  }

  const metaById = new Map<string, ConversationMeta>();
  for (const r of rows) {
    const mirrored = isMirroredCLI(r);
    const effectiveSource: SessionSource = mirrored ? 'cli' : source;
    const isRunning = !mirrored && topLevelIds.has(r.id);
    // Keep raw empty string when DB title is absent so cross-source merge & snapshot title fallbacks work cleanly.
    metaById.set(r.id, {
      conversationId: r.id,
      title: r.title,
      source: effectiveSource,
      ...(sourceLabel && !mirrored ? { sourceLabel } : {}),
      isRunning,
      subagentCount: subagentCountByTopId.get(r.id) ?? 0,
      lastModifiedMs: r.lastModifiedMs,
      nestingDepth: r.nestingDepth,
      parentConversationId: r.parentId,
      agentName: r.agentName,
      rootConversationId: r.id,
      collaborationMode: 'solo',
    });
  }

  return { runningTopLevelIds: topLevelIds, metaById };
}

/**
 * Dynamically attempts to load `node:sqlite` and read Desktop + CLI + external `conversation_summaries.db`
 * strictly in read-only mode, unifying cross-DB topology rows and computing staleness/markers fresh on every call.
 */
export async function inspectRunningAgents(options: {
  desktopDbCandidates: string[];
  cliDbPath: string;
  externalSources?: ExternalAgentDbSource[];
  brainDirs?: string[];
  now?: Date;
  maxStaleMs?: number;
  sqliteLoader?: () => Promise<SqliteModuleLike | null>;
  cache?: AgentInspectionCache;
  persistedTopology?: Record<string, PersistedTopologyEntry>;
  derivedParentByConversationId?: ReadonlyMap<string, string>;
  cliCallerDetector?: () => string | null;
}): Promise<AgentInspectionResult> {
  const persistedTopology = options.persistedTopology ?? {};
  const brainDirs = Array.from(
    new Set([
      ...(options.brainDirs ?? []),
      ...(options.externalSources ?? []).map((e) => e.brainDir).filter((v): v is string => Boolean(v)),
    ]),
  );

  const sqliteMod = await (options.sqliteLoader ?? loadNodeSqlite)();
  if (!sqliteMod) {
    const candidateParents = new Set<string>();
    for (const entry of Object.values(persistedTopology)) {
      if (entry.parentConversationId) candidateParents.add(entry.parentConversationId);
    }
    const swarmIds = new Set<string>();
    if (brainDirs.length > 0) {
      for (const pid of candidateParents) {
        if (hasRegularSwarmMarker(brainDirs, pid)) swarmIds.add(pid);
      }
    }
    const conversationsById = new Map<string, ConversationMeta>();
    if (Object.keys(persistedTopology).length > 0) {
      const { nodes } = resolveMergedTopology([], swarmIds, persistedTopology);
      for (const [cid, node] of nodes.entries()) {
        conversationsById.set(cid, {
          conversationId: cid,
          title: '',
          isRunning: false,
          subagentCount: 0,
          lastModifiedMs: null,
          nestingDepth: node.nestingDepth,
          parentConversationId: node.parentConversationId,
          agentName: '',
          rootConversationId: node.rootConversationId,
          collaborationMode: node.mode,
          isBuiltinSubagent: node.isBuiltinSubagent,
        });
      }
    }
    return {
      runningAgents: {
        available: false,
        totalCount: 0,
        desktopCount: 0,
        cliCount: 0,
      },
      conversationsById,
      liveTopologyRows: [],
      swarmCoordinatorIds: swarmIds,
    };
  }

  const nowMs = (options.now ?? new Date()).getTime();
  const cutoffMs = nowMs - (options.maxStaleMs ?? DEFAULT_MAX_STALE_MS);

  let anyAvailable = false;
  const desktopRunningIds = new Set<string>();
  const cliRunningIds = new Set<string>();
  const externalRunningIds = new Set<string>();
  const externalLabelSet = new Set<string>();
  const conversationsById = new Map<string, ConversationMeta>();
  const perDbTopologyRows: RawTopologyInput[][] = [];
  const seenDbs = new Set<string>();

  const desktopRawRowGroups: RawSummaryRow[][] = [];

  // Cross-source display merge (desktop vs CLI vs external): preserve running-state union
  // so runningAgents counts and session isRunning/subagentCount stay consistent across independent sources.
  const mergeConversationsDisplay = (metaById: Map<string, ConversationMeta>) => {
    for (const [id, meta] of metaById) {
      const existing = conversationsById.get(id);
      if (!existing) {
        conversationsById.set(id, meta);
      } else {
        const incomingTs = meta.lastModifiedMs ?? Number.NEGATIVE_INFINITY;
        const existingTs = existing.lastModifiedMs ?? Number.NEGATIVE_INFINITY;
        const preferIncomingDisplay =
          (meta.isRunning && !existing.isRunning) ||
          (meta.isRunning === existing.isRunning && incomingTs > existingTs);
        if (preferIncomingDisplay) {
          conversationsById.set(id, {
            ...meta,
            title: meta.title || existing.title,
            ...(meta.sourceLabel || existing.sourceLabel
              ? { sourceLabel: meta.sourceLabel || existing.sourceLabel }
              : {}),
          });
        } else {
          if (!existing.title && meta.title) {
            existing.title = meta.title;
          }
          if (!existing.sourceLabel && meta.sourceLabel) {
            existing.sourceLabel = meta.sourceLabel;
          }
        }
      }
    }
  };

  const loadDbRows = (dbPath: string): RawSummaryRow[] | null => {
    const trimmed = dbPath.trim();
    if (!trimmed) return null;
    const normDb = path.normalize(trimmed);
    if (seenDbs.has(normDb)) return null;
    seenDbs.add(normDb);

    const loaded = loadRawRowsWithCache(sqliteMod.DatabaseSync, trimmed, options.cache);
    if (!loaded.ok) return null;
    anyAvailable = true;

    perDbTopologyRows.push(
      loaded.rows.map((r) => ({
        conversationId: r.id,
        parentConversationId: r.parentId,
        agentName: r.agentName,
        nestingDepth: r.nestingDepth,
      })),
    );
    return loaded.rows;
  };

  // Canonical DB order matching Swift: all readable desktop candidates -> CLI -> external.
  for (const desktopDbPath of options.desktopDbCandidates) {
    const rows = loadDbRows(desktopDbPath);
    if (rows) desktopRawRowGroups.push(rows);
  }
  if (desktopRawRowGroups.length > 0) {
    const reconciledDesktop = reconcileDuplicateRawRows(desktopRawRowGroups);
    const desktopSummary = summarizeSourceRows(reconciledDesktop, cutoffMs, 'desktop');
    for (const id of desktopSummary.runningTopLevelIds) desktopRunningIds.add(id);
    mergeConversationsDisplay(desktopSummary.metaById);
  }

  if (options.cliDbPath) {
    const cliRows = loadDbRows(options.cliDbPath);
    if (cliRows) {
      const cliSummary = summarizeSourceRows(cliRows, cutoffMs, 'cli');
      for (const id of cliSummary.runningTopLevelIds) cliRunningIds.add(id);
      if (cliSummary.runningTopLevelIds.size > 0) {
        const callerLabel = (options.cliCallerDetector ?? detectLiveCLICallerLabel)();
        if (callerLabel) {
          for (const id of cliSummary.runningTopLevelIds) {
            const meta = cliSummary.metaById.get(id);
            if (meta && !meta.sourceLabel) {
              meta.sourceLabel = callerLabel;
            }
          }
        }
      }
      mergeConversationsDisplay(cliSummary.metaById);
    }
  }
  for (const ext of options.externalSources ?? []) {
    const extRows = loadDbRows(ext.dbPath);
    if (extRows) {
      const extSummary = summarizeSourceRows(extRows, cutoffMs, 'external', ext.label);
      for (const id of extSummary.runningTopLevelIds) externalRunningIds.add(id);
      if (extSummary.runningTopLevelIds.size > 0 && ext.label) {
        externalLabelSet.add(ext.label);
      }
      mergeConversationsDisplay(extSummary.metaById);
    }
  }

  let liveTopologyRows = mergeRawTopologyRows(perDbTopologyRows);
  if (options.derivedParentByConversationId && options.derivedParentByConversationId.size > 0) {
    const indexById = new Map<string, number>();
    for (let i = 0; i < liveTopologyRows.length; i += 1) {
      const cid = liveTopologyRows[i]!.conversationId;
      if (!indexById.has(cid)) {
        indexById.set(cid, i);
      }
    }
    const mergedRows = [...liveTopologyRows];
    let changed = false;
    for (const [cid, parentId] of options.derivedParentByConversationId.entries()) {
      if (!cid || !parentId || cid.toLowerCase() === parentId.toLowerCase()) {
        continue;
      }
      const existingIdx = indexById.get(cid);
      if (existingIdx !== undefined) {
        const existing = mergedRows[existingIdx]!;
        // Preserve any existing non-empty parent edge, but backfill empty parent_conversation_id.
        if (existing.parentConversationId) continue;
        mergedRows[existingIdx] = {
          conversationId: existing.conversationId,
          parentConversationId: parentId,
          agentName: existing.agentName,
          nestingDepth: Math.max(1, existing.nestingDepth),
        };
        changed = true;
      } else {
        indexById.set(cid, mergedRows.length);
        mergedRows.push({
          conversationId: cid,
          parentConversationId: parentId,
          agentName: '',
          nestingDepth: 1,
        });
        changed = true;
      }
    }
    if (changed) {
      liveTopologyRows = mergedRows;
    }
  }

  const candidateParents = new Set<string>();
  for (const r of liveTopologyRows) {
    if (r.parentConversationId) candidateParents.add(r.parentConversationId);
  }
  for (const entry of Object.values(persistedTopology)) {
    if (entry.parentConversationId) candidateParents.add(entry.parentConversationId);
  }
  const swarmCoordinatorIds = new Set<string>();
  if (brainDirs.length > 0) {
    for (const pid of candidateParents) {
      if (hasRegularSwarmMarker(brainDirs, pid)) {
        swarmCoordinatorIds.add(pid);
      }
    }
  }

  const { nodes } = resolveMergedTopology(liveTopologyRows, swarmCoordinatorIds, persistedTopology);
  for (const [cid, node] of nodes.entries()) {
    const existing = conversationsById.get(cid);
    if (existing) {
      existing.parentConversationId = node.parentConversationId;
      existing.rootConversationId = node.rootConversationId;
      existing.nestingDepth = node.nestingDepth;
      existing.collaborationMode = node.mode;
      existing.isBuiltinSubagent = node.isBuiltinSubagent;
      if (node.agentName) {
        existing.agentName = node.agentName;
      }
    }
  }

  const desktopCount = desktopRunningIds.size;
  const cliCount = cliRunningIds.size;
  const externalCount = externalRunningIds.size;
  const runningAgents: RunningAgentsPayload = {
    available: anyAvailable,
    totalCount: desktopCount + cliCount + externalCount,
    desktopCount,
    cliCount,
  };
  if (externalCount > 0) {
    runningAgents.externalCount = externalCount;
    if (externalLabelSet.size > 0) {
      runningAgents.externalLabels = Array.from(externalLabelSet);
    }
  }

  return {
    runningAgents,
    conversationsById,
    liveTopologyRows,
    swarmCoordinatorIds,
  };
}
