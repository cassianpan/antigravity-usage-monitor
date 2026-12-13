import fs from 'node:fs';
import path from 'node:path';
import type { SessionSource, TranscriptRecord, TurnTelemetryEvidence } from '../shared/types.ts';
import {
  ConversationTelemetryReader,
  enrichRecordsWithGenRows,
} from './conversationTelemetry.ts';
import { fnv1a64, isDirectorySymlinkFree, openRegularFileReadOnly, preadBytes } from './fsSafe.ts';
import type { UsageLedger } from './ledger.ts';

const HEAD_FINGERPRINT_CAP = 256;
const MAX_CONSECUTIVE_DB_FAILURES = 3;

interface RawTranscriptLine {
  created_at?: unknown;
  model?: unknown;
  input_tokens?: unknown;
  cache_read_tokens?: unknown;
  output_tokens?: unknown;
}

function parseFiniteNonNegInt(val: unknown): number | null {
  if (typeof val !== 'number' || !Number.isFinite(val)) return null;
  return Math.max(0, Math.trunc(val));
}

export function parseISO8601Ms(raw: string): number | null {
  const trimmed = raw.trim();
  if (!trimmed) return null;
  const parsed = Date.parse(trimmed);
  if (!Number.isFinite(parsed)) return null;

  // JS Date.parse truncates sub-millisecond fractional seconds, whereas Swift
  // UsageLedger rounds epoch seconds to the nearest millisecond (`(raw * 1000).rounded()`).
  const fracMatch = /\.(\d{4,})(?=[Zz+-]|$)/.exec(trimmed);
  if (fracMatch) {
    const fourthDigit = fracMatch[1].charCodeAt(3) - 48;
    if (fourthDigit >= 5) {
      return parsed + (parsed >= 0 ? 1 : -1);
    }
  }
  return parsed;
}

/**
 * Strictly extracts only numeric token counts, timestamp, and model identifier.
 * Never reads or retains prompts, messages, tool outputs, or file paths.
 */
export function parseTranscriptLine(
  lineText: string,
  conversationId: string,
  fallbackModel?: string | null,
): TranscriptRecord | null {
  const trimmed = lineText.trim();
  if (!trimmed) return null;

  let raw: RawTranscriptLine;
  try {
    const parsed: unknown = JSON.parse(trimmed);
    if (!parsed || typeof parsed !== 'object') return null;
    raw = parsed as RawTranscriptLine;
  } catch {
    return null;
  }

  const inputTokens = parseFiniteNonNegInt(raw.input_tokens);
  const cacheReadTokens = parseFiniteNonNegInt(raw.cache_read_tokens);
  const outputTokens = parseFiniteNonNegInt(raw.output_tokens);

  if (inputTokens === null && outputTokens === null && cacheReadTokens === null) {
    return null;
  }

  if (typeof raw.created_at !== 'string') return null;
  const timestampMs = parseISO8601Ms(raw.created_at);
  if (timestampMs === null) return null;

  const explicitModel = typeof raw.model === 'string' ? raw.model.trim() : '';
  let resolvedModel: string;
  if (explicitModel && explicitModel.toLowerCase() !== 'unknown') {
    resolvedModel = explicitModel;
  } else if (fallbackModel && fallbackModel.trim() && fallbackModel.toLowerCase() !== 'unknown') {
    resolvedModel = fallbackModel.trim();
  } else {
    resolvedModel = 'unknown';
  }

  return {
    timestampMs,
    model: resolvedModel,
    inputTokens: inputTokens ?? 0,
    cacheReadTokens: cacheReadTokens ?? 0,
    outputTokens: outputTokens ?? 0,
    conversationId,
  };
}

export function parseTranscriptBuffer(
  buf: Buffer,
  conversationId: string,
  modelHolder?: { lastKnownModel: string | null },
): TranscriptRecord[] {
  const results: TranscriptRecord[] = [];
  let lastKnownModel = modelHolder?.lastKnownModel ?? null;
  let hasLeadingUnknown = false;

  const text = buf.toString('utf8');
  const lines = text.split('\n');
  for (const line of lines) {
    if (!line) continue;
    const record = parseTranscriptLine(line, conversationId, lastKnownModel);
    if (!record) continue;
    if (record.model.toLowerCase() !== 'unknown') {
      lastKnownModel = record.model;
    } else {
      hasLeadingUnknown = true;
    }
    results.push(record);
  }

  if (hasLeadingUnknown && lastKnownModel) {
    const resolved = lastKnownModel;
    for (let i = 0; i < results.length; i += 1) {
      if (results[i].model.toLowerCase() === 'unknown') {
        results[i] = { ...results[i], model: resolved };
      }
    }
  }

  if (modelHolder) {
    modelHolder.lastKnownModel = lastKnownModel;
  }
  return results;
}

interface FileCursor {
  conversationId: string;
  ino: number;
  byteOffset: number;
  mtimeMs: number;
  headFingerprint: bigint;
  headFingerprintLength: number;
  records: TranscriptRecord[];
  nominalModels: string[];
  lastKnownModel: string | null;
  dbSignature: string | null;
  dbFailureCount: number;
  lastFailedDbSignature: string | null;
  evidenceByKey: Map<string, TurnTelemetryEvidence>;
  evidenceHash: string;
}

function serializeEvidenceSignature(map: ReadonlyMap<string, TurnTelemetryEvidence>): string {
  if (map.size === 0) return '';
  const parts: string[] = [];
  for (const [k, ev] of map.entries()) {
    parts.push(
      `${k}:${ev.dbRowIdx ?? ''}:${ev.matchConfidence}:${ev.nominalModel}:${ev.thinkingState}:${ev.thinkingTokens ?? ''}:${ev.chatModelEnum ?? ''}:${ev.usageModelEnum ?? ''}:${ev.executionModelEnum ?? ''}:${ev.rawModelId ?? ''}:${ev.displayModelName ?? ''}`,
    );
  }
  return parts.join(';');
}

export interface TranscriptSourceConfig {
  source: SessionSource;
  sourceId?: string;
  sourceLabel?: string;
  brainDir: string;
  telemetryReader?: ConversationTelemetryReader | null;
}

interface InternalTranscriptSource {
  source: SessionSource;
  sourceId: string;
  sourceLabel?: string;
  brainDir: string;
  normalizedBrainDir: string;
  telemetryReader: ConversationTelemetryReader | null;
  telemetryReaderExplicit?: boolean;
}

export interface TranscriptScanResult {
  records: TranscriptRecord[];
  conversationCount: number;
  sourcesByConversationId?: Map<string, SessionSource>;
  evidenceByConversationId?: Map<string, Map<string, TurnTelemetryEvidence>>;
  evidenceRevision?: number;
  sourceIdsByConversationId?: Map<string, string>;
  sourceLabelsByConversationId?: Map<string, string>;
}

function shouldPreferRecords(
  candidate: TranscriptRecord[],
  existing: TranscriptRecord[],
): boolean {
  if (candidate.length !== existing.length) {
    return candidate.length > existing.length;
  }
  const candLatest = candidate.length > 0 ? candidate[candidate.length - 1].timestampMs : -Infinity;
  const existLatest = existing.length > 0 ? existing[existing.length - 1].timestampMs : -Infinity;
  return candLatest > existLatest;
}

export class TranscriptIndex {
  private sources: InternalTranscriptSource[];
  private readonly ledger: UsageLedger | null;
  private cursors = new Map<string, FileCursor>();
  private hasSeededLedger = false;
  private evidenceRevision = 0;

  constructor(
    brainDirOrSources: string | TranscriptSourceConfig[],
    ledger?: UsageLedger | null,
    telemetryReader?: ConversationTelemetryReader | null,
  ) {
    if (typeof brainDirOrSources === 'string') {
      this.sources = [
        {
          source: 'desktop',
          sourceId: 'desktop',
          brainDir: brainDirOrSources,
          normalizedBrainDir: path.normalize(brainDirOrSources),
          telemetryReader: telemetryReader ?? null,
        },
      ];
    } else {
      this.sources = TranscriptIndex.buildInternalSources(brainDirOrSources);
    }
    this.ledger = ledger ?? null;
  }

  private static buildInternalSources(items: TranscriptSourceConfig[]): InternalTranscriptSource[] {
    const seen = new Set<string>();
    const list: InternalTranscriptSource[] = [];
    for (const item of items) {
      const normalizedBrainDir = path.normalize(item.brainDir);
      if (seen.has(normalizedBrainDir)) continue;
      seen.add(normalizedBrainDir);
      list.push({
        source: item.source,
        sourceId: item.sourceId ?? item.source,
        ...(item.sourceLabel ? { sourceLabel: item.sourceLabel } : {}),
        brainDir: item.brainDir,
        normalizedBrainDir,
        telemetryReader: item.telemetryReader ?? null,
        telemetryReaderExplicit: item.telemetryReader !== undefined,
      });
    }
    return list;
  }

  public updateSources(nextSources: TranscriptSourceConfig[]): void {
    const built = TranscriptIndex.buildInternalSources(nextSources);
    const prevByDir = new Map<string, InternalTranscriptSource>();
    for (const src of this.sources) {
      prevByDir.set(src.normalizedBrainDir, src);
    }

    const nextPrefixes: string[] = [];
    for (const src of built) {
      const prev = prevByDir.get(src.normalizedBrainDir);
      if (prev && !src.telemetryReaderExplicit && prev.telemetryReader) {
        src.telemetryReader = prev.telemetryReader;
      }
      const prefix = src.normalizedBrainDir.endsWith(path.sep)
        ? src.normalizedBrainDir
        : `${src.normalizedBrainDir}${path.sep}`;
      nextPrefixes.push(prefix);
    }

    for (const key of Array.from(this.cursors.keys())) {
      if (!nextPrefixes.some((prefix) => key.startsWith(prefix))) {
        this.cursors.delete(key);
      }
    }
    this.sources = built;
  }

  public getBrainDirs(): string[] {
    return this.sources.map((s) => s.brainDir);
  }

  public setTelemetryReader(reader: ConversationTelemetryReader | null): void {
    const primary = this.sources[0];
    if (!primary) return;
    if (primary.telemetryReader !== reader) {
      primary.telemetryReader = reader;
      // Invalidate stored dbSignature so next refresh enriches with the newly attached reader.
      for (const cursor of this.cursors.values()) {
        cursor.dbSignature = null;
      }
    }
  }

  public setTelemetryReaders(readersByBrainDir: Map<string, ConversationTelemetryReader | null>): void {
    let changed = false;
    for (const src of this.sources) {
      const next =
        readersByBrainDir.get(src.brainDir) ??
        readersByBrainDir.get(src.normalizedBrainDir);
      if (next !== undefined && src.telemetryReader !== next) {
        src.telemetryReader = next;
        changed = true;
      }
    }
    if (changed) {
      for (const cursor of this.cursors.values()) {
        cursor.dbSignature = null;
      }
    }
  }

  public reset(): void {
    if (this.cursors.size > 0) {
      this.evidenceRevision += 1;
    }
    this.cursors.clear();
    this.hasSeededLedger = false;
  }

  public refresh(options?: { forceRescan?: boolean; now?: Date }): TranscriptScanResult {
    const now = options?.now ?? new Date();
    if (options?.forceRescan) {
      if (this.cursors.size > 0) {
        this.evidenceRevision += 1;
      }
      this.cursors.clear();
      this.hasSeededLedger = false;
    }

    let anyReadableSource = false;
    const activePaths = new Set<string>();
    const activeEntries: Array<{
      path: string;
      conversationId: string;
      source: SessionSource;
      sourceId: string;
      sourceLabel?: string;
    }> = [];
    const changedPaths = new Set<string>();

    for (const src of this.sources) {
      if (!isDirectorySymlinkFree(src.brainDir)) {
        continue;
      }
      let entries: fs.Dirent[];
      try {
        entries = fs.readdirSync(src.brainDir, { withFileTypes: true });
      } catch {
        continue;
      }
      anyReadableSource = true;

      for (const entry of entries) {
        if (entry.name.startsWith('.')) continue;
        if (entry.isSymbolicLink() || !entry.isDirectory()) continue;

        const conversationId = entry.name;
        const transcriptPath = path.join(
          src.brainDir,
          conversationId,
          '.system_generated',
          'logs',
          'transcript.jsonl',
        );

        const opened = openRegularFileReadOnly(transcriptPath);
        if (!opened) continue;
        const { fd, stat } = opened;

        try {
          if (!activePaths.has(transcriptPath)) {
            activePaths.add(transcriptPath);
            activeEntries.push({
              path: transcriptPath,
              conversationId,
              source: src.source,
              sourceId: src.sourceId,
              ...(src.sourceLabel ? { sourceLabel: src.sourceLabel } : {}),
            });
          }
          const ino = stat.ino;
          const fileSize = Math.max(0, stat.size);
          const mtimeMs = stat.mtimeMs;

          let fileChanged = !this.hasSeededLedger;
          let transcriptChanged = false;
          let cursor = this.cursors.get(transcriptPath);

          if (cursor) {
            const unchangedMeta =
              cursor.ino === ino &&
              cursor.byteOffset === fileSize &&
              cursor.mtimeMs === mtimeMs;

            if (!unchangedMeta) {
              const headData = preadBytes(fd, 0, HEAD_FINGERPRINT_CAP) ?? Buffer.alloc(0);
              let headMismatch = false;
              if (cursor.byteOffset > 0 && cursor.headFingerprintLength > 0) {
                const compareLen = Math.min(cursor.headFingerprintLength, HEAD_FINGERPRINT_CAP);
                if (headData.length < compareLen) {
                  headMismatch = true;
                } else {
                  const prefixHash = fnv1a64(headData.subarray(0, compareLen));
                  headMismatch = prefixHash !== cursor.headFingerprint;
                }
              }

              const wasRewritten =
                cursor.ino !== ino || fileSize < cursor.byteOffset || headMismatch;
              const upgradedHash = fnv1a64(headData);
              const upgradedLen = headData.length;

              if (wasRewritten) {
                const hadEvidence = cursor.evidenceByKey.size > 0;
                const holder = { lastKnownModel: null as string | null };
                const fresh = this.readSlice(fd, 0, fileSize, conversationId, holder);
                cursor = {
                  conversationId,
                  ino,
                  byteOffset: fresh.newOffset,
                  mtimeMs,
                  headFingerprint: upgradedHash,
                  headFingerprintLength: upgradedLen,
                  records: fresh.records,
                  nominalModels: fresh.records.map((r) => r.model),
                  lastKnownModel: holder.lastKnownModel,
                  dbSignature: null,
                  dbFailureCount: 0,
                  lastFailedDbSignature: null,
                  evidenceByKey: new Map(),
                  evidenceHash: '',
                };
                if (hadEvidence) {
                  this.evidenceRevision += 1;
                }
                fileChanged = true;
                transcriptChanged = true;
              } else if (fileSize > cursor.byteOffset) {
                const hadNoModelBefore = cursor.lastKnownModel === null;
                const holder = { lastKnownModel: cursor.lastKnownModel };
                const delta = this.readSlice(
                  fd,
                  cursor.byteOffset,
                  fileSize,
                  conversationId,
                  holder,
                );
                cursor.byteOffset = delta.newOffset;
                cursor.mtimeMs = mtimeMs;
                cursor.headFingerprint = upgradedHash;
                cursor.headFingerprintLength = upgradedLen;
                cursor.lastKnownModel = holder.lastKnownModel;

                if (hadNoModelBefore && holder.lastKnownModel) {
                  const resolved = holder.lastKnownModel;
                  cursor.records = cursor.records.map((rec) =>
                    rec.model.toLowerCase() === 'unknown' ? { ...rec, model: resolved } : rec,
                  );
                  cursor.nominalModels = cursor.nominalModels.map((m) =>
                    m.toLowerCase() === 'unknown' ? resolved : m,
                  );
                }
                if (delta.records.length > 0) {
                  cursor.records.push(...delta.records);
                  cursor.nominalModels.push(...delta.records.map((r) => r.model));
                }
                if (delta.records.length > 0 || (hadNoModelBefore && holder.lastKnownModel !== null)) {
                  fileChanged = true;
                  transcriptChanged = true;
                }
              } else {
                cursor.mtimeMs = mtimeMs;
                cursor.headFingerprint = upgradedHash;
                cursor.headFingerprintLength = upgradedLen;
              }
            }

            if (this.enrichCursorFromDb(src.telemetryReader, cursor, conversationId, transcriptChanged)) {
              fileChanged = true;
            }
            this.cursors.set(transcriptPath, cursor);
            if (fileChanged) {
              changedPaths.add(transcriptPath);
            }
          } else {
            const headData = preadBytes(fd, 0, HEAD_FINGERPRINT_CAP) ?? Buffer.alloc(0);
            const holder = { lastKnownModel: null as string | null };
            const fresh = this.readSlice(fd, 0, fileSize, conversationId, holder);
            cursor = {
              conversationId,
              ino,
              byteOffset: fresh.newOffset,
              mtimeMs,
              headFingerprint: fnv1a64(headData),
              headFingerprintLength: headData.length,
              records: fresh.records,
              nominalModels: fresh.records.map((r) => r.model),
              lastKnownModel: holder.lastKnownModel,
              dbSignature: null,
              dbFailureCount: 0,
              lastFailedDbSignature: null,
              evidenceByKey: new Map(),
              evidenceHash: '',
            };
            this.enrichCursorFromDb(src.telemetryReader, cursor, conversationId, true);
            this.cursors.set(transcriptPath, cursor);
            if (cursor.records.length > 0) {
              changedPaths.add(transcriptPath);
            }
          }
        } finally {
          try {
            fs.closeSync(fd);
          } catch {
            // ignore close error
          }
        }
      }
    }

    if (!anyReadableSource) {
      if (this.cursors.size > 0) {
        this.evidenceRevision += 1;
      }
      this.cursors.clear();
      if (this.ledger) {
        const merged = this.ledger.mergeAndPersist({}, { now, forceFlush: !this.hasSeededLedger });
        return {
          ...merged,
          sourcesByConversationId: new Map(),
          evidenceByConversationId: new Map(),
          evidenceRevision: this.evidenceRevision,
          sourceIdsByConversationId: new Map(),
          sourceLabelsByConversationId: new Map(),
        };
      }
      return {
        records: [],
        conversationCount: 0,
        sourcesByConversationId: new Map(),
        evidenceByConversationId: new Map(),
        evidenceRevision: this.evidenceRevision,
        sourceIdsByConversationId: new Map(),
        sourceLabelsByConversationId: new Map(),
      };
    }

    for (const [key, staleCursor] of this.cursors.entries()) {
      if (!activePaths.has(key)) {
        if (staleCursor.evidenceByKey.size > 0) {
          this.evidenceRevision += 1;
        }
        this.cursors.delete(key);
      }
    }

    const winnerByConversation = new Map<
      string,
      {
        records: TranscriptRecord[];
        source: SessionSource;
        sourceId: string;
        sourceLabel?: string;
        anyChanged: boolean;
        evidenceByKey: Map<string, TurnTelemetryEvidence>;
      }
    >();
    const winnerOrder: string[] = [];

    for (const item of activeEntries) {
      const cursor = this.cursors.get(item.path);
      if (!cursor || cursor.records.length === 0) continue;
      const isChanged = changedPaths.has(item.path);
      const existing = winnerByConversation.get(item.conversationId);
      if (existing) {
        const combinedChanged = existing.anyChanged || isChanged;
        if (shouldPreferRecords(cursor.records, existing.records)) {
          winnerByConversation.set(item.conversationId, {
            records: cursor.records,
            source: item.source,
            sourceId: item.sourceId,
            ...(item.sourceLabel ? { sourceLabel: item.sourceLabel } : {}),
            anyChanged: combinedChanged,
            evidenceByKey: cursor.evidenceByKey,
          });
        } else {
          existing.anyChanged = combinedChanged;
        }
      } else {
        winnerByConversation.set(item.conversationId, {
          records: cursor.records,
          source: item.source,
          sourceId: item.sourceId,
          ...(item.sourceLabel ? { sourceLabel: item.sourceLabel } : {}),
          anyChanged: isChanged,
          evidenceByKey: cursor.evidenceByKey,
        });
        winnerOrder.push(item.conversationId);
      }
    }

    const allRecords: TranscriptRecord[] = [];
    const changedByConversation: Record<string, TranscriptRecord[]> = {};
    const conversationIds = new Set<string>();
    const sourcesByConversationId = new Map<string, SessionSource>();
    const evidenceByConversationId = new Map<string, Map<string, TurnTelemetryEvidence>>();
    const sourceIdsByConversationId = new Map<string, string>();
    const sourceLabelsByConversationId = new Map<string, string>();

    for (const cid of winnerOrder) {
      const winner = winnerByConversation.get(cid);
      if (!winner) continue;
      conversationIds.add(cid);
      sourcesByConversationId.set(cid, winner.source);
      if (winner.evidenceByKey.size > 0) {
        evidenceByConversationId.set(cid, new Map(winner.evidenceByKey));
      }
      sourceIdsByConversationId.set(cid, winner.sourceId);
      if (winner.sourceLabel) {
        sourceLabelsByConversationId.set(cid, winner.sourceLabel);
      }
      if (winner.anyChanged) {
        changedByConversation[cid] = winner.records;
      }
      allRecords.push(...winner.records);
    }

    const forceInitialFlush = !this.hasSeededLedger;
    if (this.ledger) {
      this.hasSeededLedger = true;
      const merged = this.ledger.mergeAndPersist(changedByConversation, {
        now,
        forceFlush: forceInitialFlush,
      });
      return {
        ...merged,
        sourcesByConversationId,
        evidenceByConversationId,
        evidenceRevision: this.evidenceRevision,
        sourceIdsByConversationId,
        sourceLabelsByConversationId,
      };
    }

    return {
      records: allRecords,
      conversationCount: conversationIds.size,
      sourcesByConversationId,
      evidenceByConversationId,
      evidenceRevision: this.evidenceRevision,
      sourceIdsByConversationId,
      sourceLabelsByConversationId,
    };
  }

  public telemetryEvidenceSnapshot(): {
    byConversationId: Map<string, Map<string, TurnTelemetryEvidence>>;
    revision: number;
  } {
    const winnerByConv = new Map<
      string,
      { records: TranscriptRecord[]; evidenceByKey: Map<string, TurnTelemetryEvidence> }
    >();
    for (const cursor of this.cursors.values()) {
      if (cursor.records.length === 0) continue;
      const existing = winnerByConv.get(cursor.conversationId);
      if (!existing || shouldPreferRecords(cursor.records, existing.records)) {
        winnerByConv.set(cursor.conversationId, {
          records: cursor.records,
          evidenceByKey: cursor.evidenceByKey,
        });
      }
    }
    const byConversationId = new Map<string, Map<string, TurnTelemetryEvidence>>();
    for (const [cid, entry] of winnerByConv.entries()) {
      if (entry.evidenceByKey.size > 0) {
        byConversationId.set(cid, new Map(entry.evidenceByKey));
      }
    }
    return { byConversationId, revision: this.evidenceRevision };
  }

  private readSlice(
    fd: number,
    offset: number,
    fileSize: number,
    conversationId: string,
    modelHolder: { lastKnownModel: string | null },
  ): { records: TranscriptRecord[]; newOffset: number } {
    if (fileSize <= offset) return { records: [], newOffset: offset };
    const toRead = fileSize - offset;
    const data = preadBytes(fd, offset, toRead);
    if (!data || data.length === 0) return { records: [], newOffset: offset };

    const lastNewline = data.lastIndexOf(0x0a);
    if (lastNewline >= 0) {
      const completeLength = lastNewline + 1;
      const completeData = data.subarray(0, completeLength);
      const records = parseTranscriptBuffer(completeData, conversationId, modelHolder);
      return { records, newOffset: offset + completeLength };
    }

    // Single line without trailing newline: only advance if valid JSON record.
    const single = parseTranscriptLine(
      data.toString('utf8'),
      conversationId,
      modelHolder.lastKnownModel,
    );
    if (single) {
      if (single.model.toLowerCase() !== 'unknown') {
        modelHolder.lastKnownModel = single.model;
      }
      return { records: [single], newOffset: offset + data.length };
    }
    return { records: [], newOffset: offset };
  }

  private enrichCursorFromDb(
    telemetryReader: ConversationTelemetryReader | null,
    cursor: FileCursor,
    conversationId: string,
    forceCheck: boolean,
  ): boolean {
    if (!telemetryReader || cursor.records.length === 0) {
      return false;
    }
    const currentSig = telemetryReader.signature(conversationId);
    if (!forceCheck && cursor.dbSignature === currentSig) {
      return false;
    }
    const res = telemetryReader.readGenMetadata(conversationId);
    if (res.kind === 'transientFailure') {
      // Bounded retry per signature: after N consecutive failures on the same signature,
      // park on this signature until the DB or -wal changes to avoid hot-looping corrupt DBs.
      if (cursor.lastFailedDbSignature === currentSig) {
        cursor.dbFailureCount += 1;
      } else {
        cursor.lastFailedDbSignature = currentSig;
        cursor.dbFailureCount = 1;
      }
      if (cursor.dbFailureCount >= MAX_CONSECUTIVE_DB_FAILURES) {
        cursor.dbSignature = currentSig;
      }
      return false;
    }
    cursor.dbSignature = res.signature;
    cursor.dbFailureCount = 0;
    cursor.lastFailedDbSignature = null;
    if (res.kind === 'missing' || res.rows.length === 0) {
      if (cursor.evidenceByKey.size > 0) {
        cursor.evidenceByKey = new Map();
        cursor.evidenceHash = '';
        this.evidenceRevision += 1;
      }
      return false;
    }
    const enriched = enrichRecordsWithGenRows(
      cursor.records,
      res.rows,
      8,
      cursor.nominalModels,
    );
    const nextHash = serializeEvidenceSignature(enriched.evidenceByKey);
    if (nextHash !== cursor.evidenceHash) {
      cursor.evidenceByKey = enriched.evidenceByKey;
      cursor.evidenceHash = nextHash;
      this.evidenceRevision += 1;
    }
    if (enriched.changed) {
      cursor.records = enriched.records;
      return true;
    }
    return false;
  }
}
