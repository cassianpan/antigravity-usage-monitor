import fs from 'node:fs';
import type { TranscriptRecord } from '../shared/types.ts';
import { MAX_TELEMETRY_DURATION_MS, modelPriorityLevel } from './conversationTelemetry.ts';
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
  /** Optional thinking tokens (`> 0 && <= o`). */
  k?: number;
  /** Optional TTFT in milliseconds (`>= 0`). */
  f?: number;
  /** Optional streaming duration in milliseconds (`> 0`). */
  s?: number;
}

interface UsageLedgerFile {
  version: number;
  updatedAt: string;
  conversations: Record<string, CompactEntry[]>;
}

function normalizeEpochSec(sec: number): number {
  const scaled = Math.round(sec * 1000);
  if (!Number.isFinite(scaled) || Math.abs(scaled) >= 9_000_000_000_000_000) {
    return 0;
  }
  return scaled / 1000;
}

function sanitizeOptionalThinking(raw: unknown, outputTokens: number): number | undefined {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) return undefined;
  const val = Math.round(raw);
  return val > 0 && val <= outputTokens ? val : undefined;
}

function sanitizeOptionalTtft(raw: unknown): number | undefined {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) return undefined;
  const val = Math.round(raw);
  return val >= 0 && val <= MAX_TELEMETRY_DURATION_MS ? val : undefined;
}

function sanitizeOptionalStreaming(raw: unknown): number | undefined {
  if (typeof raw !== 'number' || !Number.isFinite(raw)) return undefined;
  const val = Math.round(raw);
  return val > 0 && val <= MAX_TELEMETRY_DURATION_MS ? val : undefined;
}

function toCompact(record: TranscriptRecord): CompactEntry {
  const o = Math.max(0, Math.trunc(record.outputTokens));
  const entry: CompactEntry = {
    t: normalizeEpochSec(record.timestampMs / 1000),
    m: record.model,
    i: Math.max(0, Math.trunc(record.inputTokens)),
    c: Math.max(0, Math.trunc(record.cacheReadTokens)),
    o,
  };
  const k = sanitizeOptionalThinking(record.thinkingTokens, o);
  const f = sanitizeOptionalTtft(record.ttftMs);
  const s = sanitizeOptionalStreaming(record.streamingMs);
  if (k !== undefined) entry.k = k;
  if (f !== undefined) entry.f = f;
  if (s !== undefined) entry.s = s;
  return entry;
}

function fromCompact(entry: CompactEntry, conversationId: string): TranscriptRecord {
  const outputTokens = Math.max(0, Math.trunc(entry.o));
  const rec: TranscriptRecord = {
    timestampMs: Math.round(entry.t * 1000),
    model: entry.m,
    inputTokens: Math.max(0, Math.trunc(entry.i)),
    cacheReadTokens: Math.max(0, Math.trunc(entry.c)),
    outputTokens,
    conversationId,
  };
  const k = sanitizeOptionalThinking(entry.k, outputTokens);
  const f = sanitizeOptionalTtft(entry.f);
  const s = sanitizeOptionalStreaming(entry.s);
  if (k !== undefined) rec.thinkingTokens = k;
  if (f !== undefined) rec.ttftMs = f;
  if (s !== undefined) rec.streamingMs = s;
  return rec;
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
      const o = Math.max(0, Math.trunc(e.o));
      const entry: CompactEntry = {
        t: normalizeEpochSec(e.t),
        m: e.m,
        i: Math.max(0, Math.trunc(e.i)),
        c: Math.max(0, Math.trunc(e.c)),
        o,
      };
      // Per-field fault tolerance: drop invalid optional k/f/s while keeping the valid base entry intact.
      const k = sanitizeOptionalThinking(e.k, o);
      const f = sanitizeOptionalTtft(e.f);
      const s = sanitizeOptionalStreaming(e.s);
      if (k !== undefined) entry.k = k;
      if (f !== undefined) entry.f = f;
      if (s !== undefined) entry.s = s;
      entries.push(entry);
    }
    conversations[convId] = entries;
  }

  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    conversations,
  };
}

/** Identity equality `(roundMs(t), i, c, o)` used for monotonic alignment and prefix truncation guard. */
function sameIdentity(x: CompactEntry, y: CompactEntry): boolean {
  return (
    Math.round(x.t * 1000) === Math.round(y.t * 1000) &&
    x.i === y.i &&
    x.c === y.c &&
    x.o === y.o
  );
}

/** Full content equality including model and optional `k/f/s`, used only to decide whether to persist. */
function sameContent(x: CompactEntry, y: CompactEntry): boolean {
  return (
    sameIdentity(x, y) &&
    x.m === y.m &&
    x.k === y.k &&
    x.f === y.f &&
    x.s === y.s
  );
}

function entriesContentEqual(a: CompactEntry[] | undefined, b: CompactEntry[]): boolean {
  if (!a || a.length !== b.length) return false;
  for (let idx = 0; idx < a.length; idx += 1) {
    if (!sameContent(a[idx], b[idx])) {
      return false;
    }
  }
  return true;
}

function mergeMonotonicEntry(existing: CompactEntry, incoming: CompactEntry): CompactEntry {
  const oldLevel = modelPriorityLevel(existing.m);
  const newLevel = modelPriorityLevel(incoming.m);
  const mergedModel = newLevel >= oldLevel ? incoming.m : existing.m;
  const merged: CompactEntry = {
    t: incoming.t,
    m: mergedModel,
    i: incoming.i,
    c: incoming.c,
    o: incoming.o,
  };
  const k = incoming.k ?? existing.k;
  const f = incoming.f ?? existing.f;
  const s = incoming.s ?? existing.s;
  if (k !== undefined) merged.k = k;
  if (f !== undefined) merged.f = f;
  if (s !== undefined) merged.s = s;
  return merged;
}

/**
 * Arbitrary-length common-prefix monotonic merge with short-scan truncation guard,
 * mirroring Swift `UsageLedger.mergeConversationEntries`.
 */
function mergeConversationEntries(
  existing: CompactEntry[] | undefined,
  incoming: CompactEntry[],
): CompactEntry[] {
  if (!existing || existing.length === 0) {
    return incoming;
  }

  // Short-scan truncation guard: if incoming is a strict identity prefix of existing,
  // retain full existing length and monotonically merge the prefix in place.
  if (incoming.length < existing.length) {
    let isIdentityPrefix = true;
    for (let idx = 0; idx < incoming.length; idx += 1) {
      if (!sameIdentity(existing[idx], incoming[idx])) {
        isIdentityPrefix = false;
        break;
      }
    }
    if (isIdentityPrefix) {
      const merged = existing.slice();
      for (let idx = 0; idx < incoming.length; idx += 1) {
        merged[idx] = mergeMonotonicEntry(existing[idx], incoming[idx]);
      }
      return merged;
    }
  }

  const merged = incoming.slice();
  const prefixLen = Math.min(existing.length, incoming.length);
  for (let idx = 0; idx < prefixLen; idx += 1) {
    if (sameIdentity(existing[idx], incoming[idx])) {
      merged[idx] = mergeMonotonicEntry(existing[idx], incoming[idx]);
    }
  }
  return merged;
}

/**
 * Read-only merge from macOS legacy ledger: preserves plugin history whenever
 * legacy diverges (non-prefix) and is not strictly longer, while still merging
 * monotonically when legacy is an identity prefix or strictly longer.
 */
function mergeLegacyConversationEntries(
  existing: CompactEntry[] | undefined,
  legacyEntries: CompactEntry[],
): CompactEntry[] {
  if (!existing || existing.length === 0) {
    return legacyEntries;
  }
  if (legacyEntries.length <= existing.length) {
    let isIdentityPrefix = true;
    for (let idx = 0; idx < legacyEntries.length; idx += 1) {
      if (!sameIdentity(existing[idx], legacyEntries[idx])) {
        isIdentityPrefix = false;
        break;
      }
    }
    if (!isIdentityPrefix) {
      return existing;
    }
    const merged = existing.slice();
    for (let idx = 0; idx < legacyEntries.length; idx += 1) {
      merged[idx] = mergeMonotonicEntry(existing[idx], legacyEntries[idx]);
    }
    return merged;
  }
  return mergeConversationEntries(existing, legacyEntries);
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
  private lastLegacySignature: string | null = null;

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

    let mutated = this.syncFromLegacyReadOnly(now);
    for (const [convId, liveRecords] of Object.entries(liveByConversation)) {
      if (liveRecords.length === 0) continue;
      const compact = liveRecords.map(toCompact);
      const existing = this.conversations[convId];
      const merged = mergeConversationEntries(existing, compact);

      if (!entriesContentEqual(existing, merged)) {
        this.conversations[convId] = merged;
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

    this.syncFromLegacyReadOnly(now);
    this.rebuildRecordCache();
    this.loaded = true;
    return true;
  }

  /**
   * Strictly read-only sync from the macOS menu-bar App legacy ledger (never writes to legacy path).
   * Uses an `lstatSync` `(ino, size, mtimeMs)` signature so steady-state polls incur zero JSON parsing,
   * while picking up newly archived conversations if the macOS app writes while the plugin is running.
   */
  private syncFromLegacyReadOnly(now: Date): boolean {
    if (!this.legacyReadOnlyPath || this.legacyReadOnlyPath === this.filePath) {
      return false;
    }

    let st: fs.Stats;
    try {
      st = fs.lstatSync(this.legacyReadOnlyPath);
    } catch {
      return false;
    }
    if (st.isSymbolicLink() || !st.isFile()) {
      return false;
    }

    const signature = `${st.ino}:${st.size}:${st.mtimeMs}`;
    if (this.lastLegacySignature === signature) {
      return false;
    }
    this.lastLegacySignature = signature;

    const legacy = loadVersionedJson<UsageLedgerFile>(
      this.legacyReadOnlyPath,
      1,
      validateLedgerPayload,
      { now, readOnly: true },
    );
    if (legacy.kind !== 'loaded') {
      return false;
    }

    let mutated = false;
    for (const [convId, legacyEntries] of Object.entries(legacy.data.conversations)) {
      if (legacyEntries.length === 0) continue;
      const existing = this.conversations[convId];
      const merged = mergeLegacyConversationEntries(existing, legacyEntries);

      if (!entriesContentEqual(existing, merged)) {
        this.conversations[convId] = merged;
        this.hasUnflushedChanges = true;
        mutated = true;
      }
    }
    return mutated;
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
