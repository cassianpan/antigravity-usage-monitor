import fs from 'node:fs';
import path from 'node:path';
import type {
  SessionSource,
  TranscriptRecord,
  TurnSwitchSignal,
  TurnTelemetryEvidence,
} from '../shared/types.ts';
import { getActiveCatalog, type CompiledModelCatalog } from './catalogStore.ts';
import {
  ConversationTelemetryReader,
  enrichRecordsWithGenRows,
  turnEvidenceKey,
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
  type?: unknown;
  source?: unknown;
  tool_calls?: unknown;
}

type PlanModeDirective = 'enter' | 'exit';

interface ParsedTranscriptLineResult {
  record: TranscriptRecord | null;
  isUserInput: boolean;
  hasEnterPlanMode: boolean;
  hasExitPlanMode: boolean;
  planDirectives: PlanModeDirective[];
  isAccountingOnly: boolean;
}

interface TranscriptCursorState {
  lastKnownModel: string | null;
  pendingUserInput: boolean;
  pendingEnterPlanMode: boolean;
  pendingExitPlanMode: boolean;
}

function isUserInputRawLine(raw: RawTranscriptLine): boolean {
  const rawType = typeof raw.type === 'string' ? raw.type.trim().toUpperCase() : '';
  const rawSource = typeof raw.source === 'string' ? raw.source.trim().toUpperCase() : '';
  return rawType === 'USER_INPUT' || rawSource === 'USER_EXPLICIT';
}

function isNonModelAccountingRawLine(raw: RawTranscriptLine): boolean {
  const rawType = typeof raw.type === 'string' ? raw.type.trim().toUpperCase() : '';
  const rawSource = typeof raw.source === 'string' ? raw.source.trim().toUpperCase() : '';
  return (
    rawType === 'CHECKPOINT' ||
    rawType === 'SYSTEM_MESSAGE' ||
    rawType === 'ERROR_MESSAGE' ||
    rawSource === 'SYSTEM'
  );
}

function extractPlanModeToolFlags(rawToolCalls: unknown): {
  hasEnterPlanMode: boolean;
  hasExitPlanMode: boolean;
  planDirectives: PlanModeDirective[];
} {
  let hasEnterPlanMode = false;
  let hasExitPlanMode = false;
  const planDirectives: PlanModeDirective[] = [];
  if (!Array.isArray(rawToolCalls)) {
    return { hasEnterPlanMode, hasExitPlanMode, planDirectives };
  }
  for (const entry of rawToolCalls) {
    let toolName = '';
    if (typeof entry === 'string') {
      toolName = entry.trim().toLowerCase();
    } else if (entry && typeof entry === 'object') {
      const obj = entry as { name?: unknown; function?: { name?: unknown } };
      if (typeof obj.name === 'string') {
        toolName = obj.name.trim().toLowerCase();
      } else if (obj.function && typeof obj.function.name === 'string') {
        toolName = obj.function.name.trim().toLowerCase();
      }
    }
    if (toolName === 'enter_plan_mode') {
      hasEnterPlanMode = true;
      planDirectives.push('enter');
    } else if (toolName === 'exit_plan_mode') {
      hasExitPlanMode = true;
      planDirectives.push('exit');
    }
  }
  return { hasEnterPlanMode, hasExitPlanMode, planDirectives };
}

function applyPlanDirectivesToCursorState(
  directives: readonly PlanModeDirective[],
  cursorState: TranscriptCursorState,
): void {
  for (const directive of directives) {
    if (directive === 'enter') {
      cursorState.pendingEnterPlanMode = true;
    } else {
      cursorState.pendingExitPlanMode = true;
      cursorState.pendingEnterPlanMode = false;
    }
  }
}

function mergeTurnSwitchSignal(
  existing: TurnSwitchSignal | undefined,
  next: TurnSwitchSignal,
): TurnSwitchSignal {
  if (!existing) return next;
  return {
    precededByUserInput: existing.precededByUserInput || next.precededByUserInput,
    hasEnterPlanMode: existing.hasEnterPlanMode || next.hasEnterPlanMode,
    hasExitPlanMode: existing.hasExitPlanMode || next.hasExitPlanMode,
    precededByEnterPlanMode:
      Boolean(existing.precededByEnterPlanMode) || Boolean(next.precededByEnterPlanMode),
    precededByExitPlanMode:
      Boolean(existing.precededByExitPlanMode) || Boolean(next.precededByExitPlanMode),
  };
}

function applyLineSignalsToCursorState(
  parsed: ParsedTranscriptLineResult,
  cursorState: TranscriptCursorState,
  switchSignalsByKey: Map<string, TurnSwitchSignal>,
): void {
  if (parsed.isUserInput) {
    cursorState.pendingUserInput = true;
  }
  const record = parsed.record;
  if (!record) {
    applyPlanDirectivesToCursorState(parsed.planDirectives, cursorState);
    return;
  }
  const precededByUserInput = cursorState.pendingUserInput;
  const precededByEnterPlanMode = cursorState.pendingEnterPlanMode;
  const precededByExitPlanMode = cursorState.pendingExitPlanMode;
  if (
    precededByUserInput ||
    parsed.hasEnterPlanMode ||
    parsed.hasExitPlanMode ||
    precededByEnterPlanMode ||
    precededByExitPlanMode
  ) {
    const key = turnEvidenceKey(record);
    switchSignalsByKey.set(
      key,
      mergeTurnSwitchSignal(switchSignalsByKey.get(key), {
        precededByUserInput,
        hasEnterPlanMode: parsed.hasEnterPlanMode,
        hasExitPlanMode: parsed.hasExitPlanMode,
        precededByEnterPlanMode,
        precededByExitPlanMode,
      }),
    );
  }
  if (parsed.isAccountingOnly) {
    applyPlanDirectivesToCursorState(parsed.planDirectives, cursorState);
  } else {
    cursorState.pendingUserInput = false;
    cursorState.pendingEnterPlanMode = false;
    cursorState.pendingExitPlanMode = false;
  }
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
 * Strictly extracts only numeric token counts, timestamp, model identifier,
 * and boolean/tool-name routing boundary flags.
 * Never reads or retains prompts, messages, tool arguments, tool outputs, or file paths.
 */
function parseTranscriptLineDetailed(
  lineText: string,
  conversationId: string,
  fallbackModel?: string | null,
): ParsedTranscriptLineResult {
  const empty: ParsedTranscriptLineResult = {
    record: null,
    isUserInput: false,
    hasEnterPlanMode: false,
    hasExitPlanMode: false,
    planDirectives: [],
    isAccountingOnly: false,
  };
  const trimmed = lineText.trim();
  if (!trimmed) return empty;

  let raw: RawTranscriptLine;
  try {
    const parsed: unknown = JSON.parse(trimmed);
    if (!parsed || typeof parsed !== 'object') return empty;
    raw = parsed as RawTranscriptLine;
  } catch {
    return empty;
  }

  const isUserInput = isUserInputRawLine(raw);
  const isAccountingOnly = isNonModelAccountingRawLine(raw);
  const { hasEnterPlanMode, hasExitPlanMode, planDirectives } = extractPlanModeToolFlags(
    raw.tool_calls,
  );

  const inputTokens = parseFiniteNonNegInt(raw.input_tokens);
  const cacheReadTokens = parseFiniteNonNegInt(raw.cache_read_tokens);
  const outputTokens = parseFiniteNonNegInt(raw.output_tokens);

  if (inputTokens === null && outputTokens === null && cacheReadTokens === null) {
    return {
      record: null,
      isUserInput,
      hasEnterPlanMode,
      hasExitPlanMode,
      planDirectives,
      isAccountingOnly,
    };
  }

  if (typeof raw.created_at !== 'string') {
    return {
      record: null,
      isUserInput,
      hasEnterPlanMode,
      hasExitPlanMode,
      planDirectives,
      isAccountingOnly,
    };
  }
  const timestampMs = parseISO8601Ms(raw.created_at);
  if (timestampMs === null) {
    return {
      record: null,
      isUserInput,
      hasEnterPlanMode,
      hasExitPlanMode,
      planDirectives,
      isAccountingOnly,
    };
  }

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
    record: {
      timestampMs,
      model: resolvedModel,
      inputTokens: inputTokens ?? 0,
      cacheReadTokens: cacheReadTokens ?? 0,
      outputTokens: outputTokens ?? 0,
      conversationId,
    },
    isUserInput,
    hasEnterPlanMode,
    hasExitPlanMode,
    planDirectives,
    isAccountingOnly,
  };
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
  return parseTranscriptLineDetailed(lineText, conversationId, fallbackModel).record;
}

export function parseTranscriptBuffer(
  buf: Buffer,
  conversationId: string,
  modelHolder?: { lastKnownModel: string | null },
): TranscriptRecord[] {
  const state: TranscriptCursorState = {
    lastKnownModel: modelHolder?.lastKnownModel ?? null,
    pendingUserInput: false,
    pendingEnterPlanMode: false,
    pendingExitPlanMode: false,
  };
  const detailed = parseTranscriptBufferDetailed(buf, conversationId, state);
  if (modelHolder) {
    modelHolder.lastKnownModel = state.lastKnownModel;
  }
  return detailed.records;
}

function parseTranscriptBufferDetailed(
  buf: Buffer,
  conversationId: string,
  cursorState?: TranscriptCursorState,
): {
  records: TranscriptRecord[];
  switchSignalsByKey: Map<string, TurnSwitchSignal>;
} {
  const results: TranscriptRecord[] = [];
  const switchSignalsByKey = new Map<string, TurnSwitchSignal>();
  const workingState: TranscriptCursorState = cursorState ?? {
    lastKnownModel: null,
    pendingUserInput: false,
    pendingEnterPlanMode: false,
    pendingExitPlanMode: false,
  };
  let hasLeadingUnknown = false;

  const text = buf.toString('utf8');
  const lines = text.split('\n');
  for (const line of lines) {
    if (!line) continue;
    const parsed = parseTranscriptLineDetailed(line, conversationId, workingState.lastKnownModel);
    applyLineSignalsToCursorState(parsed, workingState, switchSignalsByKey);
    const record = parsed.record;
    if (!record) continue;
    if (record.model.toLowerCase() !== 'unknown') {
      workingState.lastKnownModel = record.model;
    } else {
      hasLeadingUnknown = true;
    }
    results.push(record);
  }

  if (hasLeadingUnknown && workingState.lastKnownModel) {
    const resolved = workingState.lastKnownModel;
    for (let i = 0; i < results.length; i += 1) {
      if (results[i].model.toLowerCase() === 'unknown') {
        results[i] = { ...results[i], model: resolved };
      }
    }
  }

  return { records: results, switchSignalsByKey };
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
  pendingUserInput: boolean;
  pendingEnterPlanMode: boolean;
  pendingExitPlanMode: boolean;
  switchSignalsByKey: Map<string, TurnSwitchSignal>;
  dbSignature: string | null;
  catalogGeneration: number;
  dbFailureCount: number;
  lastFailedDbSignature: string | null;
  evidenceByKey: Map<string, TurnTelemetryEvidence>;
  evidenceHash: string;
  derivedParentId?: string;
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
  switchSignalsByConversationId?: Map<string, Map<string, TurnSwitchSignal>>;
  evidenceRevision?: number;
  sourceIdsByConversationId?: Map<string, string>;
  sourceLabelsByConversationId?: Map<string, string>;
  derivedParentByConversationId?: Map<string, string>;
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

  public refresh(options?: {
    forceRescan?: boolean;
    now?: Date;
    catalog?: CompiledModelCatalog;
  }): TranscriptScanResult {
    const now = options?.now ?? new Date();
    const activeCatalog = options?.catalog ?? getActiveCatalog();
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
                const holder: TranscriptCursorState = {
                  lastKnownModel: null,
                  pendingUserInput: false,
                  pendingEnterPlanMode: false,
                  pendingExitPlanMode: false,
                };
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
                  pendingUserInput: holder.pendingUserInput,
                  pendingEnterPlanMode: holder.pendingEnterPlanMode,
                  pendingExitPlanMode: holder.pendingExitPlanMode,
                  switchSignalsByKey: fresh.switchSignalsByKey,
                  dbSignature: null,
                  catalogGeneration: 0,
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
                const holder: TranscriptCursorState = {
                  lastKnownModel: cursor.lastKnownModel,
                  pendingUserInput: cursor.pendingUserInput,
                  pendingEnterPlanMode: cursor.pendingEnterPlanMode,
                  pendingExitPlanMode: cursor.pendingExitPlanMode,
                };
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
                cursor.pendingUserInput = holder.pendingUserInput;
                cursor.pendingEnterPlanMode = holder.pendingEnterPlanMode;
                cursor.pendingExitPlanMode = holder.pendingExitPlanMode;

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
                for (const [key, signal] of delta.switchSignalsByKey.entries()) {
                  cursor.switchSignalsByKey.set(
                    key,
                    mergeTurnSwitchSignal(cursor.switchSignalsByKey.get(key), signal),
                  );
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

            if (
              this.enrichCursorFromDb(
                src.telemetryReader,
                cursor,
                conversationId,
                transcriptChanged,
                activeCatalog,
              )
            ) {
              fileChanged = true;
            }
            this.cursors.set(transcriptPath, cursor);
            if (fileChanged) {
              changedPaths.add(transcriptPath);
            }
          } else {
            const headData = preadBytes(fd, 0, HEAD_FINGERPRINT_CAP) ?? Buffer.alloc(0);
            const holder: TranscriptCursorState = {
              lastKnownModel: null,
              pendingUserInput: false,
              pendingEnterPlanMode: false,
              pendingExitPlanMode: false,
            };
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
              pendingUserInput: holder.pendingUserInput,
              pendingEnterPlanMode: holder.pendingEnterPlanMode,
              pendingExitPlanMode: holder.pendingExitPlanMode,
              switchSignalsByKey: fresh.switchSignalsByKey,
              dbSignature: null,
              catalogGeneration: 0,
              dbFailureCount: 0,
              lastFailedDbSignature: null,
              evidenceByKey: new Map(),
              evidenceHash: '',
            };
            this.enrichCursorFromDb(
              src.telemetryReader,
              cursor,
              conversationId,
              true,
              activeCatalog,
            );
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
          switchSignalsByConversationId: new Map(),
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
        switchSignalsByConversationId: new Map(),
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
        switchSignalsByKey: Map<string, TurnSwitchSignal>;
        derivedParentId?: string;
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
            switchSignalsByKey: cursor.switchSignalsByKey,
            ...(cursor.derivedParentId ? { derivedParentId: cursor.derivedParentId } : {}),
          });
        } else {
          existing.anyChanged = combinedChanged;
          if (!existing.derivedParentId && cursor.derivedParentId) {
            existing.derivedParentId = cursor.derivedParentId;
          }
        }
      } else {
        winnerByConversation.set(item.conversationId, {
          records: cursor.records,
          source: item.source,
          sourceId: item.sourceId,
          ...(item.sourceLabel ? { sourceLabel: item.sourceLabel } : {}),
          anyChanged: isChanged,
          evidenceByKey: cursor.evidenceByKey,
          switchSignalsByKey: cursor.switchSignalsByKey,
          ...(cursor.derivedParentId ? { derivedParentId: cursor.derivedParentId } : {}),
        });
        winnerOrder.push(item.conversationId);
      }
    }

    const allRecords: TranscriptRecord[] = [];
    const changedByConversation: Record<string, TranscriptRecord[]> = {};
    const conversationIds = new Set<string>();
    const sourcesByConversationId = new Map<string, SessionSource>();
    const evidenceByConversationId = new Map<string, Map<string, TurnTelemetryEvidence>>();
    const switchSignalsByConversationId = new Map<string, Map<string, TurnSwitchSignal>>();
    const sourceIdsByConversationId = new Map<string, string>();
    const sourceLabelsByConversationId = new Map<string, string>();
    const derivedParentByConversationId = new Map<string, string>();

    for (const cid of winnerOrder) {
      const winner = winnerByConversation.get(cid);
      if (!winner) continue;
      conversationIds.add(cid);
      sourcesByConversationId.set(cid, winner.source);
      if (winner.evidenceByKey.size > 0) {
        evidenceByConversationId.set(cid, new Map(winner.evidenceByKey));
      }
      if (winner.switchSignalsByKey.size > 0) {
        switchSignalsByConversationId.set(cid, new Map(winner.switchSignalsByKey));
      }
      sourceIdsByConversationId.set(cid, winner.sourceId);
      if (winner.sourceLabel) {
        sourceLabelsByConversationId.set(cid, winner.sourceLabel);
      }
      if (winner.derivedParentId) {
        derivedParentByConversationId.set(cid, winner.derivedParentId);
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
        switchSignalsByConversationId,
        evidenceRevision: this.evidenceRevision,
        sourceIdsByConversationId,
        sourceLabelsByConversationId,
        derivedParentByConversationId,
      };
    }

    return {
      records: allRecords,
      conversationCount: conversationIds.size,
      sourcesByConversationId,
      evidenceByConversationId,
      switchSignalsByConversationId,
      evidenceRevision: this.evidenceRevision,
      sourceIdsByConversationId,
      sourceLabelsByConversationId,
      derivedParentByConversationId,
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

  public turnSwitchSignalsSnapshot(): Map<string, Map<string, TurnSwitchSignal>> {
    const winnerByConv = new Map<
      string,
      { records: TranscriptRecord[]; switchSignalsByKey: Map<string, TurnSwitchSignal> }
    >();
    for (const cursor of this.cursors.values()) {
      if (cursor.records.length === 0) continue;
      const existing = winnerByConv.get(cursor.conversationId);
      if (!existing || shouldPreferRecords(cursor.records, existing.records)) {
        winnerByConv.set(cursor.conversationId, {
          records: cursor.records,
          switchSignalsByKey: cursor.switchSignalsByKey,
        });
      }
    }
    const byConversationId = new Map<string, Map<string, TurnSwitchSignal>>();
    for (const [cid, entry] of winnerByConv.entries()) {
      if (entry.switchSignalsByKey.size > 0) {
        byConversationId.set(cid, new Map(entry.switchSignalsByKey));
      }
    }
    return byConversationId;
  }

  private readSlice(
    fd: number,
    offset: number,
    fileSize: number,
    conversationId: string,
    cursorState: TranscriptCursorState,
  ): {
    records: TranscriptRecord[];
    switchSignalsByKey: Map<string, TurnSwitchSignal>;
    newOffset: number;
  } {
    if (fileSize <= offset) {
      return { records: [], switchSignalsByKey: new Map(), newOffset: offset };
    }
    const toRead = fileSize - offset;
    const data = preadBytes(fd, offset, toRead);
    if (!data || data.length === 0) {
      return { records: [], switchSignalsByKey: new Map(), newOffset: offset };
    }

    const lastNewline = data.lastIndexOf(0x0a);
    if (lastNewline >= 0) {
      const completeLength = lastNewline + 1;
      const completeData = data.subarray(0, completeLength);
      const parsed = parseTranscriptBufferDetailed(completeData, conversationId, cursorState);
      return {
        records: parsed.records,
        switchSignalsByKey: parsed.switchSignalsByKey,
        newOffset: offset + completeLength,
      };
    }

    // Single line without trailing newline: only advance if valid JSON record.
    const single = parseTranscriptLineDetailed(
      data.toString('utf8'),
      conversationId,
      cursorState.lastKnownModel,
    );
    if (single.record) {
      if (single.record.model.toLowerCase() !== 'unknown') {
        cursorState.lastKnownModel = single.record.model;
      }
      const switchSignalsByKey = new Map<string, TurnSwitchSignal>();
      applyLineSignalsToCursorState(single, cursorState, switchSignalsByKey);
      return {
        records: [single.record],
        switchSignalsByKey,
        newOffset: offset + data.length,
      };
    }
    return { records: [], switchSignalsByKey: new Map(), newOffset: offset };
  }

  private enrichCursorFromDb(
    telemetryReader: ConversationTelemetryReader | null,
    cursor: FileCursor,
    conversationId: string,
    forceCheck: boolean,
    catalog: CompiledModelCatalog,
  ): boolean {
    if (!telemetryReader || cursor.records.length === 0) {
      return false;
    }
    const currentSig = telemetryReader.signature(conversationId);
    const catalogChanged = cursor.catalogGeneration !== catalog.generation;
    if (!forceCheck && cursor.dbSignature === currentSig && (!catalogChanged || currentSig === 'missing')) {
      if (catalogChanged && currentSig === 'missing') {
        cursor.catalogGeneration = catalog.generation;
      }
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
        cursor.catalogGeneration = catalog.generation;
      }
      return false;
    }
    cursor.dbSignature = res.signature;
    cursor.catalogGeneration = catalog.generation;
    cursor.dbFailureCount = 0;
    cursor.lastFailedDbSignature = null;
    if (res.kind === 'loaded') {
      cursor.derivedParentId = res.derivedParentId;
    } else {
      cursor.derivedParentId = undefined;
    }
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
      catalog,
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
