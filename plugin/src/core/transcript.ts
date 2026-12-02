import fs from 'node:fs';
import path from 'node:path';
import type { SessionSource, TranscriptRecord } from '../shared/types.ts';
import {
  ConversationTelemetryReader,
  enrichRecordsWithGenRows,
} from './conversationTelemetry.ts';
import { fnv1a64, openRegularFileReadOnly, preadBytes } from './fsSafe.ts';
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
  ino: number;
  byteOffset: number;
  mtimeMs: number;
  headFingerprint: bigint;
  headFingerprintLength: number;
  records: TranscriptRecord[];
  lastKnownModel: string | null;
  dbSignature: string | null;
  dbFailureCount: number;
  lastFailedDbSignature: string | null;
}

export interface TranscriptSourceConfig {
  source: SessionSource;
  brainDir: string;
  telemetryReader?: ConversationTelemetryReader | null;
}

interface InternalTranscriptSource {
  source: SessionSource;
  brainDir: string;
  normalizedBrainDir: string;
  telemetryReader: ConversationTelemetryReader | null;
}

export interface TranscriptScanResult {
  records: TranscriptRecord[];
  conversationCount: number;
  sourcesByConversationId?: Map<string, SessionSource>;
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
  private readonly sources: InternalTranscriptSource[];
  private readonly ledger: UsageLedger | null;
  private cursors = new Map<string, FileCursor>();
  private hasSeededLedger = false;

  constructor(
    brainDirOrSources: string | TranscriptSourceConfig[],
    ledger?: UsageLedger | null,
    telemetryReader?: ConversationTelemetryReader | null,
  ) {
    if (typeof brainDirOrSources === 'string') {
      this.sources = [
        {
          source: 'desktop',
          brainDir: brainDirOrSources,
          normalizedBrainDir: path.normalize(brainDirOrSources),
          telemetryReader: telemetryReader ?? null,
        },
      ];
    } else {
      const seen = new Set<string>();
      const list: InternalTranscriptSource[] = [];
      for (const item of brainDirOrSources) {
        const normalizedBrainDir = path.normalize(item.brainDir);
        if (seen.has(normalizedBrainDir)) continue;
        seen.add(normalizedBrainDir);
        list.push({
          source: item.source,
          brainDir: item.brainDir,
          normalizedBrainDir,
          telemetryReader: item.telemetryReader ?? null,
        });
      }
      this.sources = list;
    }
    this.ledger = ledger ?? null;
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
    this.cursors.clear();
    this.hasSeededLedger = false;
  }

  public refresh(options?: { forceRescan?: boolean; now?: Date }): TranscriptScanResult {
    const now = options?.now ?? new Date();
    if (options?.forceRescan) {
      this.cursors.clear();
      this.hasSeededLedger = false;
    }

    let anyReadableSource = false;
    const activePaths = new Set<string>();
    const activeEntries: Array<{
      path: string;
      conversationId: string;
      source: SessionSource;
    }> = [];
    const changedPaths = new Set<string>();

    for (const src of this.sources) {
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
                const holder = { lastKnownModel: null as string | null };
                const fresh = this.readSlice(fd, 0, fileSize, conversationId, holder);
                cursor = {
                  ino,
                  byteOffset: fresh.newOffset,
                  mtimeMs,
                  headFingerprint: upgradedHash,
                  headFingerprintLength: upgradedLen,
                  records: fresh.records,
                  lastKnownModel: holder.lastKnownModel,
                  dbSignature: null,
                  dbFailureCount: 0,
                  lastFailedDbSignature: null,
                };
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
                }
                if (delta.records.length > 0) {
                  cursor.records.push(...delta.records);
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
              ino,
              byteOffset: fresh.newOffset,
              mtimeMs,
              headFingerprint: fnv1a64(headData),
              headFingerprintLength: headData.length,
              records: fresh.records,
              lastKnownModel: holder.lastKnownModel,
              dbSignature: null,
              dbFailureCount: 0,
              lastFailedDbSignature: null,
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
      this.cursors.clear();
      if (this.ledger) {
        const merged = this.ledger.mergeAndPersist({}, { now, forceFlush: !this.hasSeededLedger });
        return { ...merged, sourcesByConversationId: new Map() };
      }
      return { records: [], conversationCount: 0, sourcesByConversationId: new Map() };
    }

    for (const key of this.cursors.keys()) {
      if (!activePaths.has(key)) {
        this.cursors.delete(key);
      }
    }

    const winnerByConversation = new Map<
      string,
      { records: TranscriptRecord[]; source: SessionSource; anyChanged: boolean }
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
            anyChanged: combinedChanged,
          });
        } else {
          existing.anyChanged = combinedChanged;
        }
      } else {
        winnerByConversation.set(item.conversationId, {
          records: cursor.records,
          source: item.source,
          anyChanged: isChanged,
        });
        winnerOrder.push(item.conversationId);
      }
    }

    const allRecords: TranscriptRecord[] = [];
    const changedByConversation: Record<string, TranscriptRecord[]> = {};
    const conversationIds = new Set<string>();
    const sourcesByConversationId = new Map<string, SessionSource>();

    for (const cid of winnerOrder) {
      const winner = winnerByConversation.get(cid);
      if (!winner) continue;
      conversationIds.add(cid);
      sourcesByConversationId.set(cid, winner.source);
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
      return { ...merged, sourcesByConversationId };
    }

    return {
      records: allRecords,
      conversationCount: conversationIds.size,
      sourcesByConversationId,
    };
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
      return false;
    }
    const enriched = enrichRecordsWithGenRows(cursor.records, res.rows);
    if (enriched.changed) {
      cursor.records = enriched.records;
      return true;
    }
    return false;
  }
}
