import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import type {
  TelemetryMatchConfidence,
  ThinkingAccountingState,
  TranscriptRecord,
  TurnTelemetryEvidence,
} from '../shared/types.ts';
import {
  getActiveCatalog,
  subscribeCatalogChanges,
  type CompiledModelCatalog,
} from './catalogStore.ts';
import { isDatabasePathSymlinkFree } from './fsSafe.ts';
import { priceFor } from './pricing.ts';
import { parseStrictModelIdentity } from './routingAnomaly.ts';

export interface SqliteStatementLike {
  all(...args: unknown[]): Array<Record<string, unknown>>;
  run(...args: unknown[]): unknown;
}

export interface SqliteDatabaseLike {
  exec(sql: string): void;
  prepare(sql: string): SqliteStatementLike;
  close(): void;
}

export type SqliteDatabaseSyncCtor = new (
  location: string,
  options?: { readOnly?: boolean; timeout?: number },
) => SqliteDatabaseLike;

export interface ConversationGenMetadataRow {
  idx?: number;
  inputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  thinkingState: ThinkingAccountingState;
  ttftMs?: number;
  streamingMs?: number;
  modelEnum?: number;
  usageModelEnum?: number;
  modelName?: string;
  rawModelId?: string;
  displayModelName?: string;
  executionModelEnum?: number;
}

export type ConversationDBReadResult =
  | { kind: 'loaded'; rows: ConversationGenMetadataRow[]; signature: string; derivedParentId?: string }
  | { kind: 'missing'; signature: string }
  | { kind: 'transientFailure' };

const MAX_PB_DEPTH = 6;
const MAX_VARINT_BYTES = 10;
const VALID_ID_RE = /^[a-zA-Z0-9_-]{1,128}$/;
const CANONICAL_UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const SAFE_MODEL_NAME_RE = /^[A-Za-z0-9 .()_-]{1,64}$/;
const DERIVED_TRAJECTORY_TYPE = 22;
const DERIVED_PARENT_WANTED = new Set<number>([6]);

export const KNOWN_MODEL_ENUMS = new Map<number, string>();
const KNOWN_MODEL_ENUM_VALUES = new Set<string>();

function syncKnownModelEnumsFromCatalog(catalog: CompiledModelCatalog): void {
  KNOWN_MODEL_ENUMS.clear();
  KNOWN_MODEL_ENUM_VALUES.clear();
  for (const [k, v] of catalog.modelEnums.entries()) {
    KNOWN_MODEL_ENUMS.set(k, v);
    KNOWN_MODEL_ENUM_VALUES.add(v);
  }
}

syncKnownModelEnumsFromCatalog(getActiveCatalog());
subscribeCatalogChanges(syncKnownModelEnumsFromCatalog);

let cachedSqliteCtor: SqliteDatabaseSyncCtor | null | undefined = undefined;

export function loadNodeSqliteSync(): SqliteDatabaseSyncCtor | null {
  if (cachedSqliteCtor !== undefined) return cachedSqliteCtor;
  try {
    const builtin = (
      process as unknown as { getBuiltinModule?: (id: string) => unknown }
    ).getBuiltinModule?.('node:sqlite') as { DatabaseSync?: SqliteDatabaseSyncCtor } | undefined;
    if (builtin && typeof builtin.DatabaseSync === 'function') {
      cachedSqliteCtor = builtin.DatabaseSync;
      return cachedSqliteCtor;
    }
  } catch {
    // fallback to createRequire
  }
  try {
    const req = createRequire(import.meta.url);
    const mod = req('node:sqlite') as { DatabaseSync?: SqliteDatabaseSyncCtor } | undefined;
    if (mod && typeof mod.DatabaseSync === 'function') {
      cachedSqliteCtor = mod.DatabaseSync;
      return cachedSqliteCtor;
    }
  } catch {
    // unavailable
  }
  cachedSqliteCtor = null;
  return null;
}

export async function loadNodeSqliteAsync(): Promise<SqliteDatabaseSyncCtor | null> {
  const syncCtor = loadNodeSqliteSync();
  if (syncCtor) return syncCtor;
  try {
    const mod = (await import('node:sqlite')) as unknown as {
      DatabaseSync?: SqliteDatabaseSyncCtor;
    };
    if (mod && typeof mod.DatabaseSync === 'function') {
      cachedSqliteCtor = mod.DatabaseSync;
      return cachedSqliteCtor;
    }
  } catch {
    // unavailable
  }
  return null;
}

type PbValue =
  | { kind: 'varint'; value: bigint }
  | { kind: 'bytes'; value: Uint8Array };

function readVarintAt(buf: Uint8Array, offset: number): { value: bigint; next: number } | null {
  let value = 0n;
  let shift = 0n;
  let bytesRead = 0;
  let pos = offset;
  while (pos < buf.length && bytesRead < MAX_VARINT_BYTES) {
    const b = buf[pos++];
    bytesRead += 1;
    if (bytesRead === MAX_VARINT_BYTES && (b & 0xfe) !== 0) {
      return null;
    }
    value |= BigInt(b & 0x7f) << shift;
    if ((b & 0x80) === 0) {
      return { value, next: pos };
    }
    shift += 7n;
  }
  return null;
}

function findFirstBytesSlice(buf: Uint8Array, targetField: number): Uint8Array | null {
  let offset = 0;
  while (offset < buf.length) {
    const keyRes = readVarintAt(buf, offset);
    if (!keyRes) return null;
    offset = keyRes.next;
    const fieldNumber = Number(keyRes.value >> 3n);
    const wireType = Number(keyRes.value & 7n);
    if (fieldNumber <= 0) return null;

    if (wireType === 0) {
      const v = readVarintAt(buf, offset);
      if (!v) return null;
      offset = v.next;
    } else if (wireType === 1) {
      if (offset + 8 > buf.length) return null;
      offset += 8;
    } else if (wireType === 2) {
      const lenRes = readVarintAt(buf, offset);
      if (!lenRes) return null;
      offset = lenRes.next;
      const len = Number(lenRes.value);
      if (!Number.isSafeInteger(len) || len < 0 || offset + len > buf.length) return null;
      if (fieldNumber === targetField) {
        return buf.subarray(offset, offset + len);
      }
      offset += len;
    } else if (wireType === 5) {
      if (offset + 4 > buf.length) return null;
      offset += 4;
    } else {
      return null;
    }
  }
  return null;
}

function decodeProtobufFields(
  buf: Uint8Array,
  depth = 0,
  wantedFields?: ReadonlySet<number>,
): Map<number, PbValue[]> | null {
  if (depth > MAX_PB_DEPTH) return null;
  const result = new Map<number, PbValue[]>();
  let offset = 0;
  while (offset < buf.length) {
    const keyRes = readVarintAt(buf, offset);
    if (!keyRes) return null;
    offset = keyRes.next;
    const fieldNumber = Number(keyRes.value >> 3n);
    const wireType = Number(keyRes.value & 7n);
    if (fieldNumber <= 0) return null;
    const keep = wantedFields ? wantedFields.has(fieldNumber) : true;

    if (wireType === 0) {
      const v = readVarintAt(buf, offset);
      if (!v) return null;
      offset = v.next;
      if (keep) {
        let list = result.get(fieldNumber);
        if (!list) {
          list = [];
          result.set(fieldNumber, list);
        }
        list.push({ kind: 'varint', value: v.value });
      }
    } else if (wireType === 1) {
      if (offset + 8 > buf.length) return null;
      offset += 8;
    } else if (wireType === 2) {
      const lenRes = readVarintAt(buf, offset);
      if (!lenRes) return null;
      offset = lenRes.next;
      const len = Number(lenRes.value);
      if (!Number.isSafeInteger(len) || len < 0 || offset + len > buf.length) return null;
      if (keep) {
        let list = result.get(fieldNumber);
        if (!list) {
          list = [];
          result.set(fieldNumber, list);
        }
        list.push({ kind: 'bytes', value: buf.subarray(offset, offset + len) });
      }
      offset += len;
    } else if (wireType === 5) {
      if (offset + 4 > buf.length) return null;
      offset += 4;
    } else {
      return null;
    }
  }
  return result;
}

function firstInt(fields: Map<number, PbValue[]>, num: number): number | null {
  const first = fields.get(num)?.[0];
  if (!first || first.kind !== 'varint') return null;
  const signed = BigInt.asIntN(64, first.value);
  const n = Number(signed);
  return Number.isSafeInteger(n) ? n : null;
}

function firstBytes(fields: Map<number, PbValue[]>, num: number): Uint8Array | null {
  const first = fields.get(num)?.[0];
  if (!first || first.kind !== 'bytes') return null;
  return first.value;
}

function firstUtf8(fields: Map<number, PbValue[]>, num: number): string | null {
  const bytes = firstBytes(fields, num);
  if (!bytes || bytes.length === 0) return null;
  const text = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength).toString('utf8').trim();
  return text.length > 0 ? text : null;
}

export const MAX_TELEMETRY_DURATION_MS = 86_400_000;

function decodeDurationMs(bytes: Uint8Array | null, depth: number): number | undefined {
  if (!bytes || bytes.length === 0) return undefined;
  const fields = decodeProtobufFields(bytes, depth + 1, DURATION_WANTED);
  if (!fields) return undefined;
  const sec = firstInt(fields, 1) ?? 0;
  const nanos = firstInt(fields, 2) ?? 0;
  if (sec < 0 || nanos < 0 || nanos >= 1_000_000_000) return undefined;
  const total = sec * 1000 + nanos / 1e6;
  if (!Number.isFinite(total) || total < 0 || total > MAX_TELEMETRY_DURATION_MS) return undefined;
  return Math.round(total);
}

const CHAT_WANTED = new Set([3, 4, 11, 12, 19, 21]);
const USAGE_WANTED = new Set([1, 2, 3, 5, 9, 10]);
const PLAN_EXEC_WANTED = new Set([1]);
const DURATION_WANTED = new Set([1, 2]);

export function decodeGenerationRow(
  raw: Uint8Array,
  idx?: number,
): ConversationGenMetadataRow | null {
  const chatSlice = findFirstBytesSlice(raw, 1);
  if (!chatSlice) return null;
  const chat = decodeProtobufFields(chatSlice, 1, CHAT_WANTED);
  if (!chat) return null;
  const usageBytes = firstBytes(chat, 4);
  if (!usageBytes) return null;
  const usage = decodeProtobufFields(usageBytes, 2, USAGE_WANTED);
  if (!usage) return null;

  const rawUsageEnum = firstInt(usage, 1);
  const usageModelEnum = rawUsageEnum !== null && rawUsageEnum > 0 ? rawUsageEnum : undefined;
  const inputTokens = Math.max(0, firstInt(usage, 2) ?? 0);
  const outputTokens = Math.max(0, firstInt(usage, 3) ?? 0);
  const cacheReadTokens = Math.max(0, firstInt(usage, 5) ?? 0);
  const rawThinking = firstInt(usage, 9);
  const rawReply = firstInt(usage, 10);

  let thinkingTokens: number | undefined;
  let thinkingState: ThinkingAccountingState = 'unknown';
  if (rawThinking !== null) {
    if (rawThinking > 0 && rawThinking <= outputTokens) {
      thinkingTokens = rawThinking;
      thinkingState = 'positive';
    } else if (rawThinking === 0 && outputTokens > 0) {
      thinkingState = 'explicit_zero';
    } else {
      thinkingState = 'unknown';
    }
  } else if (outputTokens > 0 && rawReply !== null && rawReply === outputTokens) {
    // Wire-level proof: proto3 omits default 0 for field 9 while emitting reply field 10 == total output field 3.
    thinkingState = 'explicit_zero';
  }

  const rawEnum = firstInt(chat, 3);
  const modelEnum = rawEnum !== null && rawEnum > 0 ? rawEnum : undefined;
  const rawModelId = firstUtf8(chat, 19) ?? undefined;
  const displayModelName = firstUtf8(chat, 21) ?? undefined;
  const modelName = displayModelName ?? rawModelId;

  const rawTtft = decodeDurationMs(firstBytes(chat, 11), 1);
  const ttftMs = rawTtft !== undefined && rawTtft >= 0 ? rawTtft : undefined;
  const rawStreaming = decodeDurationMs(firstBytes(chat, 12), 1);
  const streamingMs = rawStreaming !== undefined && rawStreaming > 0 ? rawStreaming : undefined;

  let executionModelEnum: number | undefined;
  const pcSlice = findFirstBytesSlice(raw, 3);
  if (pcSlice) {
    const peSlice = findFirstBytesSlice(pcSlice, 60);
    if (peSlice) {
      const peFields = decodeProtobufFields(peSlice, 2, PLAN_EXEC_WANTED);
      const rawExec = peFields ? firstInt(peFields, 1) : null;
      if (rawExec !== null && rawExec > 0) {
        executionModelEnum = rawExec;
      }
    }
  }

  return {
    ...(idx !== undefined ? { idx } : {}),
    inputTokens,
    cacheReadTokens,
    outputTokens,
    thinkingTokens,
    thinkingState,
    ttftMs,
    streamingMs,
    modelEnum,
    usageModelEnum,
    modelName,
    rawModelId,
    displayModelName,
    executionModelEnum,
  };
}

/**
 * Decodes the parent `cascade_id` UUID from `parent_references.data` protobuf field 6.
 * Enforces strict canonical 36-char UUID validation matching Swift `ConversationTelemetryReader.decodeDerivedParentCascadeId`.
 */
export function decodeDerivedParentCascadeId(raw: Uint8Array): string | undefined {
  const fields = decodeProtobufFields(raw, 1, DERIVED_PARENT_WANTED);
  if (!fields) return undefined;
  const candidate = firstUtf8(fields, 6);
  if (!candidate || !CANONICAL_UUID_RE.test(candidate)) return undefined;
  return candidate;
}

/**
 * Model priority tier matching Swift `ConversationTelemetryReader.modelPriorityLevel`:
 * - Level 3: concrete non-unknown, non-Orchestrator model name
 * - Level 2: Orchestrator family (bare `Orchestrator` or `Orchestrator (...)`)
 * - Level 1: `unknown` or empty
 */
export function modelPriorityLevel(rawModel: string): number {
  const trimmed = rawModel.trim().toLowerCase();
  if (!trimmed || trimmed === 'unknown') return 1;
  if (
    trimmed === 'orchestrator' ||
    trimmed.startsWith('orchestrator ') ||
    trimmed.startsWith('orchestrator(') ||
    trimmed.startsWith('orchestrator-') ||
    trimmed.startsWith('orchestrator_')
  ) {
    return 2;
  }
  return 3;
}

/**
 * Strict privacy & schema-drift guard matching Swift `ConversationTelemetryReader.isTrustedModelNameCandidate`:
 * length <= 64, ASCII allowlist `[A-Za-z0-9 .()_-]`, Level 3, and either priced in `PricingCatalog`
 * or present in `KNOWN_MODEL_ENUMS` values so arbitrary prompt/body text can never enter the ledger.
 */
export function isTrustedModelNameCandidate(
  raw: string,
  timestampMs: number,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): boolean {
  const trimmed = raw.trim();
  if (!SAFE_MODEL_NAME_RE.test(trimmed)) return false;
  if (modelPriorityLevel(trimmed) !== 3) return false;
  if (catalog.modelEnumValues.has(trimmed)) return true;
  const parsed = parseStrictModelIdentity(trimmed, catalog);
  if (parsed.family === 'unknown' || parsed.isOrchestratorWrapper) {
    return false;
  }
  return priceFor(trimmed, timestampMs, catalog) !== null;
}

export function resolveEnrichedModel(
  transcriptModel: string,
  timestampMs: number,
  genRow: ConversationGenMetadataRow,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): string {
  // Precondition: never rewrite concrete Level 3 non-Orchestrator models.
  if (modelPriorityLevel(transcriptModel) > 2) {
    return transcriptModel;
  }

  let candidate: string | null = null;
  if (genRow.modelName && isTrustedModelNameCandidate(genRow.modelName, timestampMs, catalog)) {
    candidate = genRow.modelName.trim();
  } else if (genRow.modelEnum !== undefined) {
    const mapped = catalog.modelEnums.get(genRow.modelEnum);
    if (mapped && modelPriorityLevel(mapped) === 3) {
      candidate = mapped;
    }
  }
  if (
    !candidate &&
    genRow.executionModelEnum !== undefined &&
    genRow.modelEnum === genRow.executionModelEnum
  ) {
    const mapped = catalog.modelEnums.get(genRow.executionModelEnum);
    if (mapped && modelPriorityLevel(mapped) === 3) {
      candidate = mapped;
    }
  }

  if (!candidate) return transcriptModel;

  // Pricing protection: never replace a priced original model with an unpriced candidate.
  if (
    priceFor(transcriptModel, timestampMs, catalog) !== null &&
    priceFor(candidate, timestampMs, catalog) === null
  ) {
    return transcriptModel;
  }
  return candidate;
}

export function turnEvidenceKey(rec: Pick<
  TranscriptRecord,
  'timestampMs' | 'inputTokens' | 'cacheReadTokens' | 'outputTokens'
>): string {
  const ts = Math.round(Number.isFinite(rec.timestampMs) ? rec.timestampMs : 0);
  const i = Math.max(0, Math.trunc(rec.inputTokens));
  const c = Math.max(0, Math.trunc(rec.cacheReadTokens));
  const o = Math.max(0, Math.trunc(rec.outputTokens));
  return `${ts}|${i}|${c}|${o}`;
}

export function enrichRecordsWithGenRows(
  records: TranscriptRecord[],
  genRows: ConversationGenMetadataRow[],
  lookahead = 8,
  nominalModels?: readonly string[],
  catalog: CompiledModelCatalog = getActiveCatalog(),
): {
  records: TranscriptRecord[];
  matchedCount: number;
  changed: boolean;
  evidenceByKey: Map<string, TurnTelemetryEvidence>;
} {
  const evidenceByKey = new Map<string, TurnTelemetryEvidence>();
  if (records.length === 0 || genRows.length === 0) {
    return { records, matchedCount: 0, changed: false, evidenceByKey };
  }

  const out = records.slice();
  let genCursor = 0;
  let matchedCount = 0;
  let changed = false;
  const window = Math.max(1, lookahead);

  for (let i = 0; i < out.length; i += 1) {
    const rec = out[i];
    const upper = Math.min(genRows.length, genCursor + window);
    let found = -1;
    let tripletMatches = 0;
    for (let j = genCursor; j < upper; j += 1) {
      const g = genRows[j];
      if (
        g.inputTokens === rec.inputTokens &&
        g.cacheReadTokens === rec.cacheReadTokens &&
        g.outputTokens === rec.outputTokens
      ) {
        if (found < 0) found = j;
        tripletMatches += 1;
      }
    }
    if (found < 0) continue;
    const g = genRows[found];
    genCursor = found + 1;
    matchedCount += 1;

    // Also check if another nearby transcript record shares the exact same triplet,
    // making cross-source pairing ambiguous.
    let duplicateRecTriplet = false;
    const recUpper = Math.min(out.length, i + window);
    for (let r = Math.max(0, i - window + 1); r < recUpper; r += 1) {
      if (r === i) continue;
      const other = out[r];
      if (
        other.inputTokens === rec.inputTokens &&
        other.cacheReadTokens === rec.cacheReadTokens &&
        other.outputTokens === rec.outputTokens
      ) {
        duplicateRecTriplet = true;
        break;
      }
    }

    const matchConfidence: TelemetryMatchConfidence =
      tripletMatches === 1 && !duplicateRecTriplet ? 'exact_unique' : 'ambiguous';
    const nominalModel = nominalModels?.[i] ?? rec.model;

    const evidence: TurnTelemetryEvidence = {
      ...(g.idx !== undefined ? { dbRowIdx: g.idx } : {}),
      matchConfidence,
      nominalModel,
      thinkingState: g.thinkingState,
      ...(g.thinkingTokens !== undefined ? { thinkingTokens: g.thinkingTokens } : {}),
      ...(g.modelEnum !== undefined ? { chatModelEnum: g.modelEnum } : {}),
      ...(g.usageModelEnum !== undefined ? { usageModelEnum: g.usageModelEnum } : {}),
      ...(g.executionModelEnum !== undefined ? { executionModelEnum: g.executionModelEnum } : {}),
      ...(g.rawModelId !== undefined ? { rawModelId: g.rawModelId } : {}),
      ...(g.displayModelName !== undefined ? { displayModelName: g.displayModelName } : {}),
    };
    evidenceByKey.set(turnEvidenceKey(rec), evidence);

    // Resolve from nominal transcript model so catalog enum updates/corrections can re-resolve
    // original Orchestrator/unknown (Level <= 2) turns while still protecting original Level 3 models
    // and never downgrading an already-priced model to an unpriced candidate.
    const reResolved = resolveEnrichedModel(nominalModel, rec.timestampMs, g, catalog);
    const losesPricing =
      priceFor(rec.model, rec.timestampMs, catalog) !== null &&
      priceFor(reResolved, rec.timestampMs, catalog) === null;
    const mergedModel =
      !losesPricing && modelPriorityLevel(reResolved) >= modelPriorityLevel(rec.model)
        ? reResolved
        : rec.model;
    const mergedThinking = g.thinkingTokens ?? rec.thinkingTokens;
    const mergedTtft = g.ttftMs ?? rec.ttftMs;
    const mergedStreaming = g.streamingMs ?? rec.streamingMs;

    if (
      mergedModel !== rec.model ||
      mergedThinking !== rec.thinkingTokens ||
      mergedTtft !== rec.ttftMs ||
      mergedStreaming !== rec.streamingMs
    ) {
      changed = true;
      const next: TranscriptRecord = {
        ...rec,
        model: mergedModel,
      };
      if (mergedThinking !== undefined) next.thinkingTokens = mergedThinking;
      else delete next.thinkingTokens;
      if (mergedTtft !== undefined) next.ttftMs = mergedTtft;
      else delete next.ttftMs;
      if (mergedStreaming !== undefined) next.streamingMs = mergedStreaming;
      else delete next.streamingMs;
      out[i] = next;
    }
  }

  return { records: out, matchedCount, changed, evidenceByKey };
}

function statRegularFile(filePath: string): { sig: string; size: number } | null {
  try {
    const st = fs.lstatSync(filePath);
    if (st.isSymbolicLink() || !st.isFile()) return null;
    return { sig: `${Math.trunc(st.mtimeMs)}:${st.size}`, size: st.size };
  } catch {
    return null;
  }
}

export class ConversationTelemetryReader {
  public readonly conversationsDir: string;
  private readonly DatabaseSync: SqliteDatabaseSyncCtor | null;

  constructor(conversationsDir: string, DatabaseSync: SqliteDatabaseSyncCtor | null) {
    this.conversationsDir = conversationsDir;
    this.DatabaseSync = DatabaseSync;
  }

  public get isAvailable(): boolean {
    return this.DatabaseSync !== null;
  }

  public databasePath(conversationId: string): string | null {
    if (!VALID_ID_RE.test(conversationId)) return null;
    return path.join(this.conversationsDir, `${conversationId}.db`);
  }

  public signature(conversationId: string): string {
    const dbPath = this.databasePath(conversationId);
    if (!dbPath || !isDatabasePathSymlinkFree(dbPath)) return 'missing';
    const mainStat = statRegularFile(dbPath);
    if (!mainStat) return 'missing';
    const walStat = statRegularFile(`${dbPath}-wal`);
    return `${mainStat.sig}|${walStat ? walStat.sig : ''}`;
  }

  public readGenMetadata(conversationId: string): ConversationDBReadResult {
    const dbPath = this.databasePath(conversationId);
    if (!dbPath || !isDatabasePathSymlinkFree(dbPath)) {
      return { kind: 'missing', signature: 'missing' };
    }
    const mainStat = statRegularFile(dbPath);
    if (!mainStat) return { kind: 'missing', signature: 'missing' };
    const walStat = statRegularFile(`${dbPath}-wal`);
    const sig = `${mainStat.sig}|${walStat ? walStat.sig : ''}`;

    if (!this.DatabaseSync) {
      return { kind: 'missing', signature: sig };
    }

    const hasActiveWAL = (walStat?.size ?? 0) > 0;
    // Closed WAL databases without `-wal`/`-shm` fail plain readOnly open with SQLITE_CANTOPEN;
    // open via immutable=1 URI only when no non-empty `-wal` is present.
    const encoded = dbPath
      .split(path.sep)
      .map((seg) => encodeURIComponent(seg))
      .join('/');
    const fileUriPrefix = process.platform === 'win32' ? 'file:///' : 'file:';
    const openTarget = hasActiveWAL
      ? dbPath
      : `${fileUriPrefix}${encoded}?mode=ro&immutable=1`;

    let db: SqliteDatabaseLike | null = null;
    try {
      db = new this.DatabaseSync(openTarget, { readOnly: true, timeout: 150 });
      const rawRows = db.prepare('SELECT idx, data FROM gen_metadata ORDER BY idx ASC').all();
      const rows: ConversationGenMetadataRow[] = [];
      for (const r of rawRows) {
        const blob = r.data;
        const rowIdx = typeof r.idx === 'number' && Number.isFinite(r.idx) ? Math.trunc(r.idx) : undefined;
        if (blob instanceof Uint8Array && blob.length > 0) {
          const decoded = decodeGenerationRow(blob, rowIdx);
          if (decoded) rows.push(decoded);
        }
      }
      const derivedParentId = this.readDerivedParentId(db, conversationId);
      return {
        kind: 'loaded',
        rows,
        signature: sig,
        ...(derivedParentId ? { derivedParentId } : {}),
      };
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      if (/no such table/i.test(msg)) {
        return { kind: 'loaded', rows: [], signature: sig };
      }
      return { kind: 'transientFailure' };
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

  private readDerivedParentId(db: SqliteDatabaseLike, conversationId: string): string | undefined {
    try {
      const metaRows = db.prepare('SELECT trajectory_type FROM trajectory_meta LIMIT 1').all();
      const rawType = metaRows[0]?.trajectory_type;
      if (typeof rawType !== 'number' || Math.trunc(rawType) !== DERIVED_TRAJECTORY_TYPE) {
        return undefined;
      }
      const refRows = db.prepare('SELECT data FROM parent_references ORDER BY idx ASC LIMIT 1').all();
      const blob = refRows[0]?.data;
      if (!(blob instanceof Uint8Array) || blob.length === 0) {
        return undefined;
      }
      const parentId = decodeDerivedParentCascadeId(blob);
      if (!parentId || parentId.toLowerCase() === conversationId.toLowerCase()) {
        return undefined;
      }
      return parentId;
    } catch {
      return undefined;
    }
  }
}
