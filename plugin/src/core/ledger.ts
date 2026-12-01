import type { TranscriptRecord } from '../shared/types.ts';
import { loadVersionedJson, savePrivateFileAtomic } from './fsSafe.ts';

export interface CompactEntry {
  /** Epoch seconds (millisecond precision), compatible with Swift UsageLedger. */
  t: number;
  /** Model identifier. */
  m: string;
  /** Uncached input tokens. */
  i: number;
  /** Cache read tokens. */
  c: number;
  /** Output tokens. */
  o: number;
}

interface UsageLedgerFile {
  version: number;
  updatedAt: string;
  conversations: Record<string, CompactEntry[]>;
}

function toCompact(record: TranscriptRecord): CompactEntry {
  const sec = record.timestampMs / 1000;
  return {
    t: Number.isFinite(sec) ? Math.round(sec * 1000) / 1000 : 0,
    m: record.model,
    i: Math.max(0, Math.trunc(record.inputTokens)),
    c: Math.max(0, Math.trunc(record.cacheReadTokens)),
    o: Math.max(0, Math.trunc(record.outputTokens)),
  };
}

function fromCompact(entry: CompactEntry, conversationId: string): TranscriptRecord {
  return {
    timestampMs: Math.round(entry.t * 1000),
    model: entry.m,
    inputTokens: Math.max(0, Math.trunc(entry.i)),
    cacheReadTokens: Math.max(0, Math.trunc(entry.c)),
    outputTokens: Math.max(0, Math.trunc(entry.o)),
    conversationId,
  };
}

function validateLedgerPayload(raw: unknown): UsageLedgerFile | null {
  if (!raw || typeof raw !== 'object') return null;
  const obj = raw as Record<string, unknown>;
  if (obj.version !== 1) return null;
  if (!obj.conversations || typeof obj.conversations !== 'object' || Array.isArray(obj.conversations)) {
    return null;
  }
  const conversations: Record<string, CompactEntry[]> = {};
  for (const [convId, rawList] of Object.entries(obj.conversations as Record<string, unknown>)) {
    if (!Array.isArray(rawList)) return null;
    const entries: CompactEntry[] = [];
    for (const item of rawList) {
      if (!item || typeof item !== 'object') return null;
      const e = item as Record<string, unknown>;
      if (
        typeof e.t !== 'number' ||
        !Number.isFinite(e.t) ||
        typeof e.m !== 'string' ||
        typeof e.i !== 'number' ||
        typeof e.c !== 'number' ||
        typeof e.o !== 'number'
      ) {
        return null;
      }
      entries.push({
        t: e.t,
        m: e.m,
        i: Math.max(0, Math.trunc(e.i)),
        c: Math.max(0, Math.trunc(e.c)),
        o: Math.max(0, Math.trunc(e.o)),
      });
    }
    conversations[convId] = entries;
  }

  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    conversations,
  };
}

function entriesEqual(a: CompactEntry[] | undefined, b: CompactEntry[]): boolean {
  if (!a || a.length !== b.length) return false;
  for (let idx = 0; idx < a.length; idx += 1) {
    const x = a[idx];
    const y = b[idx];
    if (x.t !== y.t || x.m !== y.m || x.i !== y.i || x.c !== y.c || x.o !== y.o) {
      return false;
    }
  }
  return true;
}

/**
 * Privacy-safe numeric-only local usage ledger stored inside `${PLUGIN_DATA}`.
 * Optionally performs a strictly read-only merge from the macOS menu-bar App's
 * legacy ledger without ever writing to the legacy directory.
 */
export class UsageLedger {
  public readonly filePath: string;
  private readonly legacyReadOnlyPath: string | null;
  private conversations: Record<string, CompactEntry[]> = {};
  private cachedRecords: TranscriptRecord[] = [];
  private loaded = false;
  private readOnlyFutureVersion = false;
  private hasUnflushedChanges = false;
  private lastFlushMs = 0;

  constructor(filePath: string, legacyReadOnlyPath?: string | null) {
    this.filePath = filePath;
    this.legacyReadOnlyPath = legacyReadOnlyPath ?? null;
  }

  public mergeAndPersist(
    liveByConversation: Record<string, TranscriptRecord[]>,
    options?: { now?: Date; forceFlush?: boolean },
  ): { records: TranscriptRecord[]; conversationCount: number } {
    const now = options?.now ?? new Date();
    const forceFlush = options?.forceFlush ?? false;
    const canPersist = this.ensureLoaded(now);

    let mutated = false;
    for (const [convId, liveRecords] of Object.entries(liveByConversation)) {
      if (liveRecords.length === 0) continue;
      const compact = liveRecords.map(toCompact);
      if (!entriesEqual(this.conversations[convId], compact)) {
        this.conversations[convId] = compact;
        this.hasUnflushedChanges = true;
        mutated = true;
      }
    }

    if (
      mutated ||
      (this.cachedRecords.length === 0 && Object.keys(this.conversations).length > 0)
    ) {
      this.rebuildRecordCache();
    }

    const nowMs = now.getTime();
    if (
      canPersist &&
      !this.readOnlyFutureVersion &&
      this.hasUnflushedChanges &&
      (forceFlush || nowMs - this.lastFlushMs >= 2000)
    ) {
      this.persist(now);
    }

    return {
      records: this.cachedRecords,
      conversationCount: Object.keys(this.conversations).length,
    };
  }

  public flush(now: Date = new Date()): void {
    if (!this.loaded || this.readOnlyFutureVersion || !this.hasUnflushedChanges) {
      return;
    }
    this.persist(now);
  }

  private ensureLoaded(now: Date): boolean {
    if (this.loaded) {
      return !this.readOnlyFutureVersion;
    }

    const result = loadVersionedJson<UsageLedgerFile>(
      this.filePath,
      1,
      validateLedgerPayload,
      { now },
    );

    if (result.kind === 'unreadable') {
      return false;
    }
    if (result.kind === 'futureVersion') {
      this.readOnlyFutureVersion = true;
      this.loaded = true;
      return false;
    }
    if (result.kind === 'loaded') {
      this.conversations = { ...result.data.conversations };
    }

    // Strictly read-only merge from macOS menu-bar App legacy ledger (never writes to legacy path).
    if (this.legacyReadOnlyPath && this.legacyReadOnlyPath !== this.filePath) {
      const legacy = loadVersionedJson<UsageLedgerFile>(
        this.legacyReadOnlyPath,
        1,
        validateLedgerPayload,
        { now, readOnly: true },
      );
      if (legacy.kind === 'loaded') {
        for (const [convId, legacyEntries] of Object.entries(legacy.data.conversations)) {
          const existing = this.conversations[convId];
          if (!existing || legacyEntries.length > existing.length) {
            this.conversations[convId] = legacyEntries;
            this.hasUnflushedChanges = true;
          }
        }
      }
    }

    this.rebuildRecordCache();
    this.loaded = true;
    return true;
  }

  private rebuildRecordCache(): void {
    const rebuilt: TranscriptRecord[] = [];
    for (const [convId, entries] of Object.entries(this.conversations)) {
      for (const entry of entries) {
        rebuilt.push(fromCompact(entry, convId));
      }
    }
    this.cachedRecords = rebuilt;
  }

  private persist(now: Date): void {
    const payload: UsageLedgerFile = {
      version: 1,
      updatedAt: now.toISOString(),
      conversations: this.conversations,
    };
    const ok = savePrivateFileAtomic(this.filePath, JSON.stringify(payload));
    if (ok) {
      this.lastFlushMs = now.getTime();
      this.hasUnflushedChanges = false;
    }
  }
}
