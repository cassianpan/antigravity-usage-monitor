import fs from 'node:fs';
import path from 'node:path';
import type { CollaborationMode, RunningAgentsPayload, SessionSource } from '../shared/types.ts';
import { isDatabasePathSymlinkFree, isPathSymlinkFree } from './fsSafe.ts';

export interface RawTopologyInput {
  conversationId: string;
  parentConversationId: string;
  agentName: string;
  nestingDepth: number;
}

export interface TopologyClassification {
  conversationId: string;
  parentConversationId: string;
  rootConversationId: string;
  agentName: string;
  nestingDepth: number;
  mode: CollaborationMode;
}

const BUILTIN_SUBAGENT_NAMES = new Set(['browser', 'research', 'self', 'image-generator']);
const MAX_TOPOLOGY_CHAIN_DEPTH = 16;

function isTeamworkAgentName(raw: string): boolean {
  const lower = raw.trim().toLowerCase();
  return lower === 'teamwork' || lower.startsWith('teamwork_');
}

/**
 * Pure collaboration topology classifier matching Swift `ConversationTopologyClassifier.classify`:
 * priority: teamwork > solo (no parent) > builtin subagent > swarm (swarm.json ancestor) > subagent.
 */
export function classifyConversationTopology(
  rows: RawTopologyInput[],
  swarmCoordinatorIds: Set<string>,
): Map<string, TopologyClassification> {
  const rowById = new Map<string, RawTopologyInput>();
  for (const row of rows) {
    if (row.conversationId) {
      rowById.set(row.conversationId, row);
    }
  }

  const result = new Map<string, TopologyClassification>();
  for (const [cid, row] of rowById.entries()) {
    const chain: string[] = [cid];
    const visited = new Set<string>([cid]);
    let cursor = row.parentConversationId;
    let hops = 0;
    while (cursor && hops < MAX_TOPOLOGY_CHAIN_DEPTH && !visited.has(cursor)) {
      visited.add(cursor);
      chain.push(cursor);
      hops += 1;
      const parentRow = rowById.get(cursor);
      if (parentRow) {
        cursor = parentRow.parentConversationId;
      } else {
        break;
      }
    }

    const rootId = chain[chain.length - 1] ?? cid;
    const lowerSelfAgent = row.agentName.trim().toLowerCase();
    const hasTeamworkInChain = chain.some((id) => {
      const name = rowById.get(id)?.agentName;
      return typeof name === 'string' && isTeamworkAgentName(name);
    });
    const hasSwarmAncestor = chain.slice(1).some((id) => swarmCoordinatorIds.has(id));

    let mode: CollaborationMode;
    if (hasTeamworkInChain) {
      mode = 'teamwork';
    } else if (!row.parentConversationId) {
      mode = 'solo';
    } else if (BUILTIN_SUBAGENT_NAMES.has(lowerSelfAgent)) {
      mode = 'subagent';
    } else if (hasSwarmAncestor) {
      mode = 'swarm';
    } else {
      mode = 'subagent';
    }

    result.set(cid, {
      conversationId: cid,
      parentConversationId: row.parentConversationId,
      rootConversationId: rootId,
      agentName: row.agentName,
      nestingDepth: row.nestingDepth,
      mode,
    });
  }

  return result;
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
}

interface SqliteDatabaseLike {
  prepare(sql: string): { all(...args: unknown[]): Array<Record<string, unknown>> };
  close(): void;
}

interface SqliteModuleLike {
  DatabaseSync: new (path: string, options?: { readOnly?: boolean; timeout?: number }) => SqliteDatabaseLike;
}

const DEFAULT_MAX_STALE_MS = 6 * 3600 * 1000;

export function parseSqliteTimestampMs(raw: unknown): number | null {
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    return raw > 1e12 ? raw : Math.round(raw * 1000);
  }
  if (typeof raw !== 'string') return null;
  let normalized = raw.trim();
  if (!normalized) return null;

  if (normalized.length > 10 && normalized[10] === ' ') {
    normalized = `${normalized.slice(0, 10)}T${normalized.slice(11)}`;
  }

  // Strip sub-millisecond fractional digits so Date.parse handles arbitrary precision cleanly.
  const dotIdx = normalized.indexOf('.');
  if (dotIdx >= 0) {
    let endIdx = dotIdx + 1;
    while (endIdx < normalized.length && normalized[endIdx] >= '0' && normalized[endIdx] <= '9') {
      endIdx += 1;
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

  const parsed = Date.parse(normalized);
  return Number.isFinite(parsed) ? parsed : null;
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

function queryDatabase(
  DatabaseSync: SqliteModuleLike['DatabaseSync'],
  dbPath: string,
  cutoffMs: number,
  source: SessionSource,
  brainDirs: string[],
  sourceLabel?: string,
): { ok: boolean; runningTopLevelCount: number; metaById: Map<string, ConversationMeta> } {
  const empty = { ok: false, runningTopLevelCount: 0, metaById: new Map<string, ConversationMeta>() };
  if (!isDatabasePathSymlinkFree(dbPath)) {
    return empty;
  }

  let db: SqliteDatabaseLike | null = null;
  try {
    db = new DatabaseSync(dbPath, { readOnly: true, timeout: 200 });
    let hasAgentName = false;
    try {
      const infoRows = db.prepare('PRAGMA table_info(conversation_summaries)').all();
      hasAgentName = infoRows.some((col) => col.name === 'agent_name');
    } catch {
      hasAgentName = false;
    }

    const selectCols = hasAgentName
      ? 'conversation_id, title, status, killed, nesting_depth, parent_conversation_id, agent_name, last_modified_time'
      : 'conversation_id, title, status, killed, nesting_depth, parent_conversation_id, last_modified_time';

    const rawRows = db
      .prepare(
        `SELECT ${selectCols}
         FROM conversation_summaries
         ORDER BY last_modified_time DESC
         LIMIT 2000`,
      )
      .all();

    const rows: RawSummaryRow[] = [];
    for (const r of rawRows) {
      const id = typeof r.conversation_id === 'string' ? r.conversation_id.trim() : '';
      if (!id) continue;
      rows.push({
        id,
        title: typeof r.title === 'string' ? r.title.trim() : '',
        status: typeof r.status === 'string' ? r.status : '',
        killed: typeof r.killed === 'number' ? r.killed : 0,
        nestingDepth: typeof r.nesting_depth === 'number' ? r.nesting_depth : 0,
        parentId: typeof r.parent_conversation_id === 'string' ? r.parent_conversation_id.trim() : '',
        agentName: typeof r.agent_name === 'string' ? r.agent_name.trim() : '',
        lastModifiedMs: parseSqliteTimestampMs(r.last_modified_time),
      });
    }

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

    const candidateParents = new Set<string>();
    for (const r of rows) {
      if (r.parentId) candidateParents.add(r.parentId);
    }
    const swarmCoordinatorIds = new Set<string>();
    if (brainDirs.length > 0) {
      for (const pid of candidateParents) {
        if (hasRegularSwarmMarker(brainDirs, pid)) {
          swarmCoordinatorIds.add(pid);
        }
      }
    }

    const topo = classifyConversationTopology(
      rows.map((r) => ({
        conversationId: r.id,
        parentConversationId: r.parentId,
        agentName: r.agentName,
        nestingDepth: r.nestingDepth,
      })),
      swarmCoordinatorIds,
    );

    const metaById = new Map<string, ConversationMeta>();
    for (const r of rows) {
      const isRunning = topLevelIds.has(r.id);
      const node = topo.get(r.id);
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
        rootConversationId: node?.rootConversationId ?? r.id,
        collaborationMode: node?.mode ?? 'solo',
      });
    }

    return {
      ok: true,
      runningTopLevelCount: topLevelRunning.length,
      metaById,
    };
  } catch {
    return empty;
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

/**
 * Dynamically attempts to load `node:sqlite` and read Desktop + CLI `conversation_summaries.db`
 * strictly in read-only mode. Gracefully degrades when `node:sqlite` is unsupported or DB is missing/locked.
 */
export async function inspectRunningAgents(options: {
  desktopDbCandidates: string[];
  cliDbPath: string;
  externalSources?: ExternalAgentDbSource[];
  brainDirs?: string[];
  now?: Date;
  maxStaleMs?: number;
  sqliteLoader?: () => Promise<SqliteModuleLike | null>;
}): Promise<AgentInspectionResult> {
  const empty: AgentInspectionResult = {
    runningAgents: {
      available: false,
      totalCount: 0,
      desktopCount: 0,
      cliCount: 0,
    },
    conversationsById: new Map(),
  };

  const sqliteMod = await (options.sqliteLoader ?? loadNodeSqlite)();
  if (!sqliteMod) {
    return empty;
  }

  const nowMs = (options.now ?? new Date()).getTime();
  const cutoffMs = nowMs - (options.maxStaleMs ?? DEFAULT_MAX_STALE_MS);

  let anyAvailable = false;
  let desktopCount = 0;
  let cliCount = 0;
  let externalCount = 0;
  const externalLabelSet = new Set<string>();
  const conversationsById = new Map<string, ConversationMeta>();

  const brainDirs = Array.from(
    new Set([
      ...(options.brainDirs ?? []),
      ...(options.externalSources ?? []).map((e) => e.brainDir).filter((v): v is string => Boolean(v)),
    ]),
  );

  let resolvedDesktopDb: string | null = null;
  for (const desktopDbPath of options.desktopDbCandidates) {
    const res = queryDatabase(sqliteMod.DatabaseSync, desktopDbPath, cutoffMs, 'desktop', brainDirs);
    if (res.ok) {
      anyAvailable = true;
      resolvedDesktopDb = path.normalize(desktopDbPath);
      desktopCount += res.runningTopLevelCount;
      for (const [id, meta] of res.metaById) {
        const existing = conversationsById.get(id);
        if (!existing || (meta.lastModifiedMs ?? 0) > (existing.lastModifiedMs ?? 0)) {
          conversationsById.set(id, meta);
        }
      }
      break;
    }
  }

  const cliRes = queryDatabase(sqliteMod.DatabaseSync, options.cliDbPath, cutoffMs, 'cli', brainDirs);
  if (cliRes.ok) {
    anyAvailable = true;
    cliCount = cliRes.runningTopLevelCount;
    for (const [id, meta] of cliRes.metaById) {
      const existing = conversationsById.get(id);
      if (!existing || meta.isRunning || (meta.lastModifiedMs ?? 0) > (existing.lastModifiedMs ?? 0)) {
        conversationsById.set(id, meta);
      }
    }
  }

  const seenDbs = new Set<string>([path.normalize(options.cliDbPath)]);
  if (resolvedDesktopDb) seenDbs.add(resolvedDesktopDb);
  for (const ext of options.externalSources ?? []) {
    const normDb = path.normalize(ext.dbPath);
    if (seenDbs.has(normDb)) continue;
    seenDbs.add(normDb);
    const extRes = queryDatabase(
      sqliteMod.DatabaseSync,
      ext.dbPath,
      cutoffMs,
      'external',
      brainDirs,
      ext.label,
    );
    if (extRes.ok) {
      anyAvailable = true;
      externalCount += extRes.runningTopLevelCount;
      if (extRes.runningTopLevelCount > 0 && ext.label) {
        externalLabelSet.add(ext.label);
      }
      for (const [id, meta] of extRes.metaById) {
        const existing = conversationsById.get(id);
        if (!existing || meta.isRunning || (meta.lastModifiedMs ?? 0) > (existing.lastModifiedMs ?? 0)) {
          conversationsById.set(id, meta);
        }
      }
    }
  }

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
  };
}
