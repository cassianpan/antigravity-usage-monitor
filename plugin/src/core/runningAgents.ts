import fs from 'node:fs';
import type { RunningAgentsPayload, SessionSource } from '../shared/types.ts';

export interface ConversationMeta {
  conversationId: string;
  title: string;
  source?: SessionSource;
  isRunning: boolean;
  subagentCount: number;
  lastModifiedMs: number | null;
  nestingDepth: number;
  parentConversationId: string;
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
  lastModifiedMs: number | null;
}

function queryDatabase(
  DatabaseSync: SqliteModuleLike['DatabaseSync'],
  dbPath: string,
  cutoffMs: number,
  source: SessionSource,
): { ok: boolean; runningTopLevelCount: number; metaById: Map<string, ConversationMeta> } {
  const empty = { ok: false, runningTopLevelCount: 0, metaById: new Map<string, ConversationMeta>() };
  try {
    const lst = fs.lstatSync(dbPath);
    if (lst.isSymbolicLink() || !lst.isFile()) {
      return empty;
    }
  } catch {
    return empty;
  }

  let db: SqliteDatabaseLike | null = null;
  try {
    db = new DatabaseSync(dbPath, { readOnly: true, timeout: 200 });
    const rawRows = db
      .prepare(
        `SELECT conversation_id, title, status, killed, nesting_depth, parent_conversation_id, last_modified_time
         FROM conversation_summaries
         ORDER BY last_modified_time DESC
         LIMIT 500`,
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

    const metaById = new Map<string, ConversationMeta>();
    for (const r of rows) {
      const isRunning = topLevelIds.has(r.id);
      metaById.set(r.id, {
        conversationId: r.id,
        title: r.title || r.id.slice(0, 8),
        source,
        isRunning,
        subagentCount: subagentCountByTopId.get(r.id) ?? 0,
        lastModifiedMs: r.lastModifiedMs,
        nestingDepth: r.nestingDepth,
        parentConversationId: r.parentId,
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
  const conversationsById = new Map<string, ConversationMeta>();

  for (const desktopDbPath of options.desktopDbCandidates) {
    const res = queryDatabase(sqliteMod.DatabaseSync, desktopDbPath, cutoffMs, 'desktop');
    if (res.ok) {
      anyAvailable = true;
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

  const cliRes = queryDatabase(sqliteMod.DatabaseSync, options.cliDbPath, cutoffMs, 'cli');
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

  return {
    runningAgents: {
      available: anyAvailable,
      totalCount: desktopCount + cliCount,
      desktopCount,
      cliCount,
    },
    conversationsById,
  };
}
