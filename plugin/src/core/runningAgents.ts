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
  lastModifiedMs: number | null;
  lastModifiedPrecise: PreciseTimestamp | null;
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
    db = new DatabaseSync(dbPath, { readOnly: true, timeout: 200 });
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
    const selectCols = hasAgentName
      ? 'conversation_id, title, status, killed, nesting_depth, parent_conversation_id, agent_name, last_modified_time'
      : 'conversation_id, title, status, killed, nesting_depth, parent_conversation_id, last_modified_time';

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
        });
      } else if (!existing.title && row.title) {
        byId.set(row.id, {
          ...existing,
          title: row.title,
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
  const activeRunningRows = rows.filter(
    (r) =>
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
    const isRunning = topLevelIds.has(r.id);
    metaById.set(r.id, {
      conversationId: r.id,
      title: r.title || r.id.slice(0, 8),
      source,
      ...(sourceLabel ? { sourceLabel } : {}),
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
          });
        } else if (!existing.title && meta.title) {
          existing.title = meta.title;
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

  const liveTopologyRows = mergeRawTopologyRows(perDbTopologyRows);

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
