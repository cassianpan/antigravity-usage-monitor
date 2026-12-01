import fs from 'node:fs';
import path from 'node:path';
import type {
  AuditWindowKey,
  PeriodSummary,
  SafetyAuditPayload,
  SafetyAuditReasonItem,
  SafetyAuditWindowItem,
} from '../shared/types.ts';
import {
  fnv1a64,
  loadVersionedJson,
  openRegularFileReadOnly,
  preadBytes,
  savePrivateFileAtomic,
} from './fsSafe.ts';
import { costUSD, priceFor } from './pricing.ts';

export type SafetyAuditSource = 'desktop' | 'cli';
export type SafetyAuditStage = 's1' | 's2' | 's3';

export interface SafetyAuditEvent {
  t: number; // epoch seconds
  s: SafetyAuditStage;
  src: SafetyAuditSource;
  trig: boolean;
  inChars: number;
  outChars: number;
  durMs: number;
  model?: string | null;
  fallback: boolean;
  rateLimited: boolean;
  reasonTag?: string | null;
  fk?: string | null;
}

export const CHARS_PER_TOKEN = 3.0;
export const STAGE2_RUBRIC_INPUT_TOKENS = 12_000;
export const STAGE2_CACHE_READ_RATIO = 0.17;
const DEFAULT_STAGE2_INPUT_PER_M = 0.3;
const DEFAULT_STAGE2_CACHE_READ_PER_M = 0.03;
const DEFAULT_STAGE2_OUTPUT_PER_M = 2.5;
const DEFAULT_STAGE3_INPUT_PER_M = 1.5;
const DEFAULT_STAGE3_CACHE_READ_PER_M = 0.075;
const DEFAULT_STAGE3_OUTPUT_PER_M = 7.5;
const HEAD_FINGERPRINT_CAP = 256;
const MAX_PENDING_TAIL_BYTES = 4 * 1024 * 1024;
const RETENTION_SECONDS = 60 * 86400;

export const ALLOWED_FAILURE_KINDS = new Set<string>([
  '429',
  '4xx',
  '5xx',
  'timeout',
  'unmarshal',
  'canceled',
  'other',
]);

const KNOWN_DIRECT_STAGE1_REASONS = new Set<string>([
  'unquoted_shell_operators',
  'unknown_command',
  'unallowed_env_var',
  'empty_pipe_segment',
  'absolute_path',
  'allowed_tool',
  'allowed_pipe_chain',
  'subshell',
  'command_substitution',
  'redirection',
]);

const FAST_MARKERS = [
  'Monitor ',
  'llm_monitor',
  'LLM_MONITOR_',
  'LLM_CALL_',
  'sir_flash_lite',
  'agy_tool_safety',
  'severe_internal_risks_agy',
  'RESOURCE_EXHAUSTED',
  'status 429',
  'HTTP 429',
  '(code 429)',
  'code=429',
  'code: 429',
  'Too Many Requests',
];

function sanitizeFailureKind(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  return ALLOWED_FAILURE_KINDS.has(raw) ? raw : null;
}

export function effectiveFailureKind(ev: SafetyAuditEvent): string | null {
  const fk = sanitizeFailureKind(ev.fk);
  if (fk) return fk;
  return ev.rateLimited && ev.outChars === 0 ? '429' : null;
}

export function isAuditEventFailed(ev: SafetyAuditEvent): boolean {
  return effectiveFailureKind(ev) !== null;
}

export function isAuditEventBilled(ev: SafetyAuditEvent): boolean {
  if (ev.s !== 's2' && ev.s !== 's3') return false;
  const fk = effectiveFailureKind(ev);
  if (ev.outChars === 0 && (fk === '429' || fk === '4xx' || fk === '5xx')) {
    return false;
  }
  return true;
}

function roundedEpochMicroseconds(t: number): number {
  const safeT = Number.isFinite(t) ? t : 0;
  return Math.round(safeT * 1_000_000);
}

function roundedEpochMilliseconds(t: number): number {
  const safeT = Number.isFinite(t) ? t : 0;
  return Math.round(safeT * 1_000);
}

function isLegacyMillisecondAligned(t: number): boolean {
  return roundedEpochMicroseconds(t) % 1000 === 0;
}

function legacyCoarseKey(ev: SafetyAuditEvent, msBucket: number): string {
  return `${ev.src}|${ev.s}|${msBucket}|${ev.inChars}|${ev.outChars}|${ev.durMs}|${ev.trig ? 1 : 0}|${ev.fallback ? 1 : 0}|${ev.rateLimited ? 1 : 0}|${ev.reasonTag ?? ''}`;
}

export function dedupeKeyForEvent(ev: SafetyAuditEvent): string {
  const us = roundedEpochMicroseconds(ev.t);
  return `${ev.src}|${ev.s}|${us}|${ev.inChars}|${ev.outChars}|${ev.durMs}|${ev.trig ? 1 : 0}|${ev.fallback ? 1 : 0}|${ev.rateLimited ? 1 : 0}|${ev.reasonTag ?? ''}`;
}

export function variantKeyForEvent(ev: SafetyAuditEvent): string {
  const us = roundedEpochMicroseconds(ev.t);
  return `${ev.src}|${ev.s}|${us}|${ev.inChars}|${ev.outChars}|${ev.durMs}|${ev.trig ? 1 : 0}|${ev.reasonTag ?? ''}`;
}

export function sanitizeStage1Reason(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  if (KNOWN_DIRECT_STAGE1_REASONS.has(trimmed)) {
    return trimmed;
  }
  if (trimmed.startsWith('unsupported_tool:')) {
    const toolName = trimmed.slice('unsupported_tool:'.length).trim();
    const safe = toolName.replace(/[^A-Za-z0-9_-]/g, '');
    if (safe.length > 0 && safe.length <= 40) {
      return `unsupported_tool: ${safe}`;
    }
    return 'unsupported_tool';
  }
  return 'other';
}

export function estimateAuditTokens(chars: number): number {
  if (!Number.isFinite(chars) || chars <= 0) return 0;
  return Math.max(0, Math.round(chars / CHARS_PER_TOKEN));
}

export function estimateAuditEventTokens(ev: SafetyAuditEvent): {
  uncachedInput: number;
  cacheRead: number;
  output: number;
} {
  if (!isAuditEventBilled(ev)) {
    return { uncachedInput: 0, cacheRead: 0, output: 0 };
  }
  const output = estimateAuditTokens(ev.outChars);
  if (ev.s === 's2') {
    const hasCallActivity = ev.inChars > 0 || ev.outChars > 0 || ev.durMs > 0;
    if (!hasCallActivity) {
      return { uncachedInput: 0, cacheRead: 0, output: 0 };
    }
    const totalIn = estimateAuditTokens(ev.inChars) + STAGE2_RUBRIC_INPUT_TOKENS;
    const cacheRead = Math.round(totalIn * STAGE2_CACHE_READ_RATIO);
    const uncachedInput = Math.max(0, totalIn - cacheRead);
    return { uncachedInput, cacheRead, output };
  }
  return { uncachedInput: estimateAuditTokens(ev.inChars), cacheRead: 0, output };
}

export function estimateAuditEventCostUSD(ev: SafetyAuditEvent): number {
  const toks = estimateAuditEventTokens(ev);
  if (toks.uncachedInput <= 0 && toks.cacheRead <= 0 && toks.output <= 0) return 0;

  if (ev.model) {
    const price = priceFor(ev.model, ev.t * 1000);
    if (price) {
      return costUSD(price, toks.uncachedInput, toks.cacheRead, toks.output);
    }
  }

  if (ev.s === 's2') {
    return (
      (toks.uncachedInput * DEFAULT_STAGE2_INPUT_PER_M +
        toks.cacheRead * DEFAULT_STAGE2_CACHE_READ_PER_M +
        toks.output * DEFAULT_STAGE2_OUTPUT_PER_M) /
      1_000_000
    );
  }
  return (
    (toks.uncachedInput * DEFAULT_STAGE3_INPUT_PER_M +
      toks.cacheRead * DEFAULT_STAGE3_CACHE_READ_PER_M +
      toks.output * DEFAULT_STAGE3_OUTPUT_PER_M) /
    1_000_000
  );
}

export function parseDurationMs(body: string): number {
  const idx = body.indexOf('duration=');
  if (idx < 0) return 0;
  const tail = body.slice(idx + 'duration='.length);
  const rawMatch = tail.match(/^[^\s,]+/);
  if (!rawMatch) return 0;
  const raw = rawMatch[0];

  let totalSeconds = 0;
  const tokenRegex = /(\d+(?:\.\d+)?)([a-zA-Zµμ]+)/g;
  let match: RegExpExecArray | null;
  while ((match = tokenRegex.exec(raw)) !== null) {
    const val = Number(match[1]);
    if (!Number.isFinite(val)) continue;
    const unit = match[2];
    if (unit === 'h') totalSeconds += val * 3600;
    else if (unit === 'm') totalSeconds += val * 60;
    else if (unit === 's') totalSeconds += val;
    else if (unit === 'ms') totalSeconds += val / 1_000;
    else if (unit === 'µs' || unit === 'μs' || unit === 'us') totalSeconds += val / 1_000_000;
    else if (unit === 'ns') totalSeconds += val / 1_000_000_000;
  }

  const ms = totalSeconds * 1000;
  if (!Number.isFinite(ms) || ms <= 0) return 0;
  return Math.max(0, Math.round(ms));
}

function extractTrailingInt(marker: string, text: string): number | null {
  const idx = text.indexOf(marker);
  if (idx < 0) return null;
  const tail = text.slice(idx + marker.length).trimStart();
  const match = tail.match(/^(\d+)/);
  if (!match) return null;
  const n = Number.parseInt(match[1], 10);
  return Number.isSafeInteger(n) ? n : null;
}

function extractParenthesizedValue(marker: string, text: string): string | null {
  const idx = text.indexOf(marker);
  if (idx < 0) return null;
  const tail = text.slice(idx + marker.length);
  const closeIdx = tail.indexOf(')');
  if (closeIdx < 0) return null;
  const val = tail.slice(0, closeIdx).trim();
  return val || null;
}

function extractQuotedField(marker: string, text: string): string | null {
  const idx = text.indexOf(marker);
  if (idx < 0) return null;
  const after = text.slice(idx + marker.length);
  if (!after.startsWith('"')) return null;
  const closeIdx = after.indexOf('"', 1);
  if (closeIdx < 0) return null;
  return after.slice(1, closeIdx);
}

interface GlogHeader {
  timestampSec: number;
  tid: string;
  body: string;
}

export function parseGlogHeader(line: string, referenceDate: Date): GlogHeader | null {
  const bracketIdx = line.indexOf('] ');
  if (bracketIdx < 0) return null;
  let headerSlice = line.slice(0, bracketIdx);
  const body = line.slice(bracketIdx + 2);

  const initIdx = headerSlice.indexOf('google.Init: ');
  if (initIdx >= 0) {
    headerSlice = headerSlice.slice(initIdx + 'google.Init: '.length);
  }

  const parts = headerSlice.trim().split(/[ \t]+/);
  if (parts.length < 3) return null;
  const [dateTok, timeTok, tidTok] = parts;
  if (dateTok.length !== 5) return null;
  const level = dateTok[0];
  if (level !== 'I' && level !== 'W' && level !== 'E' && level !== 'F') return null;

  const month = Number.parseInt(dateTok.slice(1, 3), 10);
  const day = Number.parseInt(dateTok.slice(3, 5), 10);
  if (
    !Number.isInteger(month) ||
    !Number.isInteger(day) ||
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > 31
  ) {
    return null;
  }

  const timeParts = timeTok.split(':');
  if (timeParts.length !== 3) return null;
  const hour = Number.parseInt(timeParts[0], 10);
  const minute = Number.parseInt(timeParts[1], 10);
  const secParts = timeParts[2].split('.');
  const second = Number.parseInt(secParts[0], 10);
  if (!Number.isInteger(hour) || !Number.isInteger(minute) || !Number.isInteger(second)) {
    return null;
  }

  let fracSeconds = 0;
  if (secParts.length === 2) {
    const digitsMatch = secParts[1].match(/^(\d{1,9})/);
    if (digitsMatch) {
      const digits = digitsMatch[1];
      const val = Number(digits);
      if (Number.isFinite(val)) {
        fracSeconds = val / 10 ** digits.length;
      }
    }
  }

  const refYear = referenceDate.getFullYear();
  let baseDate = new Date(refYear, month - 1, day, hour, minute, second, 0);
  if (baseDate.getTime() > referenceDate.getTime() + 86_400_000) {
    baseDate = new Date(refYear - 1, month - 1, day, hour, minute, second, 0);
  }
  const ts = baseDate.getTime() / 1000 + fracSeconds;
  if (!Number.isFinite(ts)) return null;

  return {
    timestampSec: Math.round(ts * 1_000_000) / 1_000_000,
    tid: tidTok,
    body,
  };
}

interface PendingCall {
  inputChars: number;
  outputChars: number;
  model: string | null;
  rateLimited: boolean;
  failureKind: string | null;
  fallback: boolean;
  startedAt: number;
}

interface PendingFallback {
  ts: number;
  tid: string;
}

export interface SafetyAuditParseState {
  pendingStage2ByTid: Map<string, PendingCall>;
  pendingStage3ByTid: Map<string, PendingCall>;
  pendingParentFallbacks: PendingFallback[];
  partialLine: string;
}

export function createParseState(): SafetyAuditParseState {
  return {
    pendingStage2ByTid: new Map(),
    pendingStage3ByTid: new Map(),
    pendingParentFallbacks: [],
    partialLine: '',
  };
}

function prunePendingFallbacks(queue: PendingFallback[], nowSec: number): void {
  let write = 0;
  for (let i = 0; i < queue.length; i += 1) {
    const delta = nowSec - queue[i].ts;
    if (delta <= 30 && delta >= -5) {
      queue[write] = queue[i];
      write += 1;
    }
  }
  queue.length = write;
}

function popMatchingFallback(
  queue: PendingFallback[],
  preferredTid: string,
  nowSec: number,
  maxAgeSec: number,
): boolean {
  prunePendingFallbacks(queue, nowSec);
  const exactIdx = queue.findIndex(
    (item) => item.tid === preferredTid && nowSec - item.ts >= -2 && nowSec - item.ts <= maxAgeSec,
  );
  if (exactIdx >= 0) {
    queue.splice(exactIdx, 1);
    return true;
  }
  const fifoIdx = queue.findIndex((item) => nowSec - item.ts >= -2 && nowSec - item.ts <= maxAgeSec);
  if (fifoIdx >= 0) {
    queue.splice(fifoIdx, 1);
    return true;
  }
  return false;
}

function extractHTTPStatusCode(text: string): number | null {
  const re = /(?:\(code |HTTP |status |code=|code: )(\d{3})/g;
  let match: RegExpExecArray | null;
  while ((match = re.exec(text)) !== null) {
    const code = Number.parseInt(match[1], 10);
    if (code >= 400 && code <= 599) {
      return code;
    }
  }
  return null;
}

export function classifyFailureKind(text: string): string | null {
  if (
    text.includes('RESOURCE_EXHAUSTED') ||
    text.includes('(code 429)') ||
    text.includes('HTTP 429') ||
    text.includes('status 429') ||
    text.includes('code=429') ||
    text.includes('code: 429') ||
    text.includes('Too Many Requests')
  ) {
    return '429';
  }
  const code = extractHTTPStatusCode(text);
  if (code !== null) {
    if (code === 429) return '429';
    if (code >= 400 && code <= 499) return '4xx';
    if (code >= 500 && code <= 599) return '5xx';
  }
  const lower = text.toLowerCase();
  if (lower.includes('deadline exceeded') || text.includes('LLM_CALL_TIMEOUT') || lower.includes('timed out')) {
    return 'timeout';
  }
  if (text.includes('UNMARSHAL') || lower.includes('unmarshal')) {
    return 'unmarshal';
  }
  if (lower.includes('context canceled') || text.includes('CANCELLED') || text.includes('CANCELED')) {
    return 'canceled';
  }
  if (text.includes('OUT_OF_RANGE')) {
    return '4xx';
  }
  if (text.includes('LLM_CALL_FAILED') || text.includes('LLM_MONITOR_') || lower.startsWith('failed:')) {
    return 'other';
  }
  return null;
}

function resolveFailureKind(
  pendingFK: string | null | undefined,
  reasonFK: string | null,
  pendingRateLimited: boolean,
  outChars: number,
): string | null {
  if (reasonFK && reasonFK !== 'other') return reasonFK;
  if (pendingFK && pendingFK !== 'other') return pendingFK;
  return pendingFK ?? reasonFK ?? (pendingRateLimited && outChars === 0 ? '429' : null);
}

function classifyFailureReason(rawReason: string | null | undefined): string | null {
  if (!rawReason) return null;
  const trimmed = rawReason.trim();
  if (!trimmed) return null;
  const lower = trimmed.toLowerCase();
  const isStructuredFailure =
    lower.startsWith('failed:') ||
    trimmed.includes('LLM_MONITOR_') ||
    trimmed.includes('LLM_CALL_') ||
    trimmed.includes('RESOURCE_EXHAUSTED') ||
    lower.includes('(code ') ||
    lower.includes('deadline exceeded') ||
    lower.includes('context canceled');
  if (!isStructuredFailure) return null;
  return classifyFailureKind(trimmed) ?? 'other';
}

function popMatchingPending(
  map: Map<string, PendingCall>,
  preferredTid: string,
  nowSec: number,
): PendingCall | null {
  const exact = map.get(preferredTid);
  if (exact) {
    map.delete(preferredTid);
    return exact;
  }
  let bestKey: string | null = null;
  let bestStart = Number.POSITIVE_INFINITY;
  for (const [k, v] of map.entries()) {
    const delta = nowSec - v.startedAt;
    if (delta >= -2 && delta <= 90 && v.startedAt < bestStart) {
      bestStart = v.startedAt;
      bestKey = k;
    }
  }
  if (bestKey !== null) {
    const matched = map.get(bestKey) ?? null;
    map.delete(bestKey);
    return matched;
  }
  return null;
}

export function parseSafetyAuditChunk(
  chunk: string,
  source: SafetyAuditSource,
  referenceDate: Date,
  state: SafetyAuditParseState,
): SafetyAuditEvent[] {
  if (!chunk) return [];
  const combined = state.partialLine ? state.partialLine + chunk : chunk;
  const endsWithNewline = combined.endsWith('\n') || combined.endsWith('\r');

  let hasCandidate = false;
  for (const marker of FAST_MARKERS) {
    if (combined.includes(marker)) {
      hasCandidate = true;
      break;
    }
  }
  if (!hasCandidate) {
    if (endsWithNewline) {
      state.partialLine = '';
    } else {
      const lastNL = Math.max(combined.lastIndexOf('\n'), combined.lastIndexOf('\r'));
      state.partialLine = lastNL >= 0 ? combined.slice(lastNL + 1) : combined;
    }
    return [];
  }

  const lines = combined.split(/\r?\n/);
  if (!endsWithNewline) {
    state.partialLine = lines.pop() ?? '';
  } else {
    state.partialLine = '';
  }

  const events: SafetyAuditEvent[] = [];

  for (const line of lines) {
    if (!line) continue;

    const isMonitorLine =
      line.includes('agy_tool_safety') ||
      line.includes('sir_flash_lite') ||
      line.includes('severe_internal_risks_agy') ||
      line.includes('llm_monitor.go') ||
      line.includes('LLM_MONITOR_');
    const isRateLimitLine =
      line.includes('RESOURCE_EXHAUSTED') ||
      line.includes('status 429') ||
      line.includes('HTTP 429') ||
      line.includes('(code 429)') ||
      line.includes('code=429') ||
      line.includes('code: 429') ||
      line.includes('Too Many Requests');
    const isMonitorErrorLine =
      line.includes('LLM_CALL_') ||
      line.includes('deadline exceeded') ||
      line.includes('UNMARSHAL');

    if (!isMonitorLine && !isRateLimitLine && !isMonitorErrorLine) continue;

    const header = parseGlogHeader(line, referenceDate);
    if (!header) continue;
    const { timestampSec: ts, tid, body } = header;

    if (body.includes('Monitor agy_tool_safety FINISHED:')) {
      const trig = body.includes('triggered=true');
      const durMs = parseDurationMs(body);
      const reasonTag = trig ? sanitizeStage1Reason(extractQuotedField('reason=', body)) : null;
      events.push({
        t: ts,
        s: 's1',
        src: source,
        trig,
        inChars: 0,
        outChars: 0,
        durMs,
        model: null,
        fallback: false,
        rateLimited: false,
        reasonTag,
        fk: null,
      });
      continue;
    }

    if (body.includes('parent sir_flash_lite failed')) {
      prunePendingFallbacks(state.pendingParentFallbacks, ts);
      state.pendingParentFallbacks.push({ ts, tid });
      continue;
    }

    if (body.includes('LLM Monitor sir_flash_lite:')) {
      let pending: PendingCall =
        state.pendingStage2ByTid.get(tid) ?? {
          inputChars: 0,
          outputChars: 0,
          model: null,
          rateLimited: false,
          failureKind: null,
          fallback: false,
          startedAt: ts,
        };
      if (body.includes('Starting evaluation')) {
        pending = {
          inputChars: 0,
          outputChars: 0,
          model: null,
          rateLimited: false,
          failureKind: null,
          fallback: false,
          startedAt: ts,
        };
      } else {
        const len = extractTrailingInt('Trajectory formatted, length: ', body);
        const model = extractParenthesizedValue('Calling LLM (model: ', body);
        const respLen = extractTrailingInt('LLM response received, length: ', body);
        if (len !== null) pending.inputChars = len;
        else if (model !== null) pending.model = model;
        else if (respLen !== null) {
          pending.outputChars = respLen;
          pending.failureKind = null;
        } else {
          const fk = classifyFailureKind(body);
          if (fk) {
            pending.failureKind = fk;
            if (fk === '429') pending.rateLimited = true;
          }
        }
      }
      state.pendingStage2ByTid.set(tid, pending);
      continue;
    }

    if (body.includes('Monitor sir_flash_lite FINISHED:')) {
      const trig = body.includes('triggered=true');
      const durMs = parseDurationMs(body);
      const pending = popMatchingPending(state.pendingStage2ByTid, tid, ts);
      const rawReason = extractQuotedField('reason=', body);
      const reasonFK = !trig ? classifyFailureReason(rawReason) : null;
      const outChars = pending?.outputChars ?? 0;
      const fk = resolveFailureKind(
        pending?.failureKind,
        reasonFK,
        Boolean(pending?.rateLimited),
        outChars,
      );
      const has429 = fk === '429' || Boolean(pending?.rateLimited);
      events.push({
        t: ts,
        s: 's2',
        src: source,
        trig,
        inChars: pending?.inputChars ?? 0,
        outChars,
        durMs,
        model: pending?.model ?? 'MODEL_TIER_FLASH_LITE',
        fallback: false,
        rateLimited: has429,
        reasonTag: null,
        fk,
      });
      continue;
    }

    if (body.includes('LLM Monitor severe_internal_risks_agy:')) {
      let pending: PendingCall =
        state.pendingStage3ByTid.get(tid) ?? {
          inputChars: 0,
          outputChars: 0,
          model: null,
          rateLimited: false,
          failureKind: null,
          fallback: false,
          startedAt: ts,
        };
      if (body.includes('Starting evaluation')) {
        pending = {
          inputChars: 0,
          outputChars: 0,
          model: null,
          rateLimited: false,
          failureKind: null,
          fallback: popMatchingFallback(state.pendingParentFallbacks, tid, ts, 2.5),
          startedAt: ts,
        };
      } else {
        const len = extractTrailingInt('Trajectory formatted, length: ', body);
        const model = extractParenthesizedValue('Calling LLM (model: ', body);
        const respLen = extractTrailingInt('LLM response received, length: ', body);
        if (len !== null) pending.inputChars = len;
        else if (model !== null) pending.model = model;
        else if (respLen !== null) {
          pending.outputChars = respLen;
          pending.failureKind = null;
        } else {
          const fk = classifyFailureKind(body);
          if (fk) {
            pending.failureKind = fk;
            if (fk === '429') pending.rateLimited = true;
          }
        }
      }
      state.pendingStage3ByTid.set(tid, pending);
      continue;
    }

    if (body.includes('Monitor severe_internal_risks_agy FINISHED:')) {
      const trig = body.includes('triggered=true');
      const durMs = parseDurationMs(body);
      const pending = popMatchingPending(state.pendingStage3ByTid, tid, ts);
      const isFallback = pending?.fallback
        ? true
        : popMatchingFallback(state.pendingParentFallbacks, tid, ts, 30);
      const rawReason = extractQuotedField('reason=', body);
      const reasonFK = !trig ? classifyFailureReason(rawReason) : null;
      const outChars = pending?.outputChars ?? 0;
      const fk = resolveFailureKind(
        pending?.failureKind,
        reasonFK,
        Boolean(pending?.rateLimited),
        outChars,
      );
      const has429 = fk === '429' || Boolean(pending?.rateLimited);
      events.push({
        t: ts,
        s: 's3',
        src: source,
        trig,
        inChars: pending?.inputChars ?? 0,
        outChars,
        durMs,
        model: pending?.model ?? 'gemini-4-hydrogen-sonar',
        fallback: isFallback,
        rateLimited: has429,
        reasonTag: null,
        fk,
      });
      continue;
    }

    const standaloneFK = classifyFailureKind(body);
    if (standaloneFK) {
      const p2 = state.pendingStage2ByTid.get(tid);
      const p3 = state.pendingStage3ByTid.get(tid);
      if (p2) {
        p2.failureKind = standaloneFK;
        if (standaloneFK === '429') p2.rateLimited = true;
      } else if (p3) {
        p3.failureKind = standaloneFK;
        if (standaloneFK === '429') p3.rateLimited = true;
      } else if (standaloneFK === '429' && isMonitorLine) {
        const stage: SafetyAuditStage = body.includes('severe_internal_risks_agy') ? 's3' : 's2';
        events.push({
          t: ts,
          s: stage,
          src: source,
          trig: false,
          inChars: 0,
          outChars: 0,
          durMs: 0,
          model: null,
          fallback: false,
          rateLimited: true,
          reasonTag: null,
          fk: '429',
        });
      }
    }
  }

  if (events.length > 0) {
    const latestTs = events[events.length - 1].t;
    for (const [k, v] of state.pendingStage2ByTid.entries()) {
      if (latestTs - v.startedAt > 120) state.pendingStage2ByTid.delete(k);
    }
    for (const [k, v] of state.pendingStage3ByTid.entries()) {
      if (latestTs - v.startedAt > 120) state.pendingStage3ByTid.delete(k);
    }
    prunePendingFallbacks(state.pendingParentFallbacks, latestTs);
  }

  return events;
}

interface SafetyAuditLedgerFile {
  version: number;
  updatedAt: string;
  dedupeRev?: number;
  events: SafetyAuditEvent[];
}

function validateSafetyAuditLedger(raw: unknown): SafetyAuditLedgerFile | null {
  if (!raw || typeof raw !== 'object') return null;
  const obj = raw as Record<string, unknown>;
  if (obj.version !== 1 || !Array.isArray(obj.events)) return null;
  const events: SafetyAuditEvent[] = [];
  for (const item of obj.events) {
    if (!item || typeof item !== 'object') return null;
    const e = item as Record<string, unknown>;
    if (
      typeof e.t !== 'number' ||
      !Number.isFinite(e.t) ||
      (e.s !== 's1' && e.s !== 's2' && e.s !== 's3') ||
      (e.src !== 'desktop' && e.src !== 'cli') ||
      typeof e.trig !== 'boolean'
    ) {
      return null;
    }
    events.push({
      t: e.t,
      s: e.s,
      src: e.src,
      trig: e.trig,
      inChars: typeof e.inChars === 'number' && Number.isFinite(e.inChars) ? Math.max(0, Math.trunc(e.inChars)) : 0,
      outChars: typeof e.outChars === 'number' && Number.isFinite(e.outChars) ? Math.max(0, Math.trunc(e.outChars)) : 0,
      durMs: typeof e.durMs === 'number' && Number.isFinite(e.durMs) ? Math.max(0, Math.trunc(e.durMs)) : 0,
      model: typeof e.model === 'string' ? e.model : null,
      fallback: Boolean(e.fallback),
      rateLimited: Boolean(e.rateLimited),
      reasonTag: typeof e.reasonTag === 'string' ? sanitizeStage1Reason(e.reasonTag) : null,
      fk: sanitizeFailureKind(e.fk),
    });
  }
  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    dedupeRev: typeof obj.dedupeRev === 'number' && Number.isInteger(obj.dedupeRev) ? obj.dedupeRev : undefined,
    events,
  };
}

function buildLegacyMillisecondBuckets(events: SafetyAuditEvent[]): Map<string, number[]> {
  const buckets = new Map<string, number[]>();
  for (let i = 0; i < events.length; i += 1) {
    const ev = events[i];
    if (!isLegacyMillisecondAligned(ev.t)) continue;
    const ck = legacyCoarseKey(ev, roundedEpochMilliseconds(ev.t));
    let list = buckets.get(ck);
    if (!list) {
      list = [];
      buckets.set(ck, list);
    }
    list.push(i);
  }
  return buckets;
}

function popMatchingLegacyIndex(
  preciseEvent: SafetyAuditEvent,
  legacyBuckets: Map<string, number[]>,
): number | null {
  const baseMs = roundedEpochMilliseconds(preciseEvent.t);
  for (const candidateMs of [baseMs, baseMs - 1, baseMs + 1]) {
    const ck = legacyCoarseKey(preciseEvent, candidateMs);
    const list = legacyBuckets.get(ck);
    if (list && list.length > 0) {
      const idx = list.shift()!;
      if (list.length === 0) legacyBuckets.delete(ck);
      return idx;
    }
  }
  return null;
}

function shouldPreferVariant(candidate: SafetyAuditEvent, existing: SafetyAuditEvent): boolean {
  const candScore =
    (candidate.fk ? 4 : 0) + (candidate.fallback ? 2 : 0) + (candidate.trig && !candidate.rateLimited ? 1 : 0);
  const existScore =
    (existing.fk ? 4 : 0) + (existing.fallback ? 2 : 0) + (existing.trig && !existing.rateLimited ? 1 : 0);
  return candScore > existScore;
}

function buildVariantIndex(events: SafetyAuditEvent[]): Map<string, number> {
  const index = new Map<string, number>();
  for (let i = 0; i < events.length; i += 1) {
    index.set(variantKeyForEvent(events[i]), i);
  }
  return index;
}

export function deduplicateLegacyMillisecondEvents(events: SafetyAuditEvent[]): {
  events: SafetyAuditEvent[];
  removedCount: number;
} {
  const unique: SafetyAuditEvent[] = [];
  const seen = new Set<string>();
  let exactRemoved = 0;
  for (const ev of events) {
    const k = dedupeKeyForEvent(ev);
    if (!seen.has(k)) {
      seen.add(k);
      unique.push(ev);
    } else {
      exactRemoved += 1;
    }
  }

  const legacyBuckets = buildLegacyMillisecondBuckets(unique);
  const dropped = new Set<number>();
  if (legacyBuckets.size > 0) {
    for (const ev of unique) {
      if (isLegacyMillisecondAligned(ev.t)) continue;
      const matchedIdx = popMatchingLegacyIndex(ev, legacyBuckets);
      if (matchedIdx !== null) {
        dropped.add(matchedIdx);
      }
    }
  }

  const kept = dropped.size > 0 ? unique.filter((_, idx) => !dropped.has(idx)) : unique;

  const merged: SafetyAuditEvent[] = [];
  const byVariant = new Map<string, number>();
  let variantRemoved = 0;
  for (const ev of kept) {
    const vk = variantKeyForEvent(ev);
    const existingIdx = byVariant.get(vk);
    if (existingIdx !== undefined) {
      if (shouldPreferVariant(ev, merged[existingIdx])) {
        merged[existingIdx] = ev;
      }
      variantRemoved += 1;
    } else {
      byVariant.set(vk, merged.length);
      merged.push(ev);
    }
  }

  const totalRemoved = exactRemoved + dropped.size + variantRemoved;
  if (totalRemoved > exactRemoved) {
    merged.sort((a, b) => a.t - b.t);
  }
  return { events: merged, removedCount: totalRemoved };
}

function summarizeWindow(
  windowKey: AuditWindowKey,
  events: SafetyAuditEvent[],
  visibleGeminiCostUSD: number,
  visibleGeminiUncachedInputTokens: number,
): SafetyAuditWindowItem {
  let stage1Total = 0;
  let stage1Triggered = 0;
  let stage2Calls = 0;
  let stage2Failed = 0;
  let stage2InputChars = 0;
  const stage2FailByKind: Record<string, number> = {};
  let stage3Calls = 0;
  let stage3Failed = 0;
  let stage3FalsePositives = 0;
  let stage3ParentFallbackCalls = 0;
  let stage3InputChars = 0;
  let totalDurMs = 0;
  let rateLimit429Count = 0;
  let estimatedInputTokens = 0;
  let estimatedExtraCostUSD = 0;
  let stage3ExtraCostUSD = 0;
  const reasonCounts = new Map<string, number>();

  for (const ev of events) {
    if (ev.rateLimited) rateLimit429Count += 1;
    if (ev.s === 's1') {
      stage1Total += 1;
      if (ev.trig) {
        stage1Triggered += 1;
        if (ev.reasonTag) {
          reasonCounts.set(ev.reasonTag, (reasonCounts.get(ev.reasonTag) ?? 0) + 1);
        }
      }
    } else if (ev.s === 's2') {
      stage2Calls += 1;
      const kind = effectiveFailureKind(ev);
      if (kind) {
        stage2Failed += 1;
        stage2FailByKind[kind] = (stage2FailByKind[kind] ?? 0) + 1;
      }
      stage2InputChars += ev.inChars;
      totalDurMs += ev.durMs;
      const toks = estimateAuditEventTokens(ev);
      estimatedInputTokens += toks.uncachedInput;
      estimatedExtraCostUSD += estimateAuditEventCostUSD(ev);
    } else if (ev.s === 's3') {
      stage3Calls += 1;
      if (isAuditEventFailed(ev)) {
        stage3Failed += 1;
      } else if (!ev.trig) {
        stage3FalsePositives += 1;
      }
      if (ev.fallback) stage3ParentFallbackCalls += 1;
      stage3InputChars += ev.inChars;
      totalDurMs += ev.durMs;
      const toks = estimateAuditEventTokens(ev);
      estimatedInputTokens += toks.uncachedInput;
      const evCost = estimateAuditEventCostUSD(ev);
      estimatedExtraCostUSD += evCost;
      stage3ExtraCostUSD += evCost;
    }
  }

  const stage2AvgChars = stage2Calls > 0 ? Math.floor(stage2InputChars / stage2Calls) : 0;
  const stage3AvgChars = stage3Calls > 0 ? Math.floor(stage3InputChars / stage3Calls) : 0;
  const safeVisible = Math.max(0, Number.isFinite(visibleGeminiCostUSD) ? visibleGeminiCostUSD : 0);
  const safeHidden = Math.max(0, Number.isFinite(estimatedExtraCostUSD) ? estimatedExtraCostUSD : 0);
  const safeHiddenS3 = Math.max(0, Number.isFinite(stage3ExtraCostUSD) ? stage3ExtraCostUSD : 0);
  const denom = safeVisible + safeHidden;
  const hiddenShare = denom > 1e-9 ? safeHidden / denom : 0;
  const denomS3 = safeVisible + safeHiddenS3;
  const hiddenShareS3 = denomS3 > 1e-9 ? safeHiddenS3 / denomS3 : 0;
  const burnMultiplier = safeVisible > 1e-6 ? (safeVisible + safeHidden) / safeVisible : null;
  const uncachedInputRatio =
    visibleGeminiUncachedInputTokens > 0
      ? estimatedInputTokens / visibleGeminiUncachedInputTokens
      : null;

  const topStage1Reasons: SafetyAuditReasonItem[] = Array.from(reasonCounts.entries())
    .sort((a, b) => (b[1] !== a[1] ? b[1] - a[1] : a[0].localeCompare(b[0])))
    .slice(0, 5)
    .map(([reason, count]) => ({ reason, count }));

  return {
    window: windowKey,
    stage1Total,
    stage1Triggered,
    stage2Calls,
    stage2Failed,
    stage2FailByKind,
    stage2InputChars,
    stage2AvgChars,
    stage3Calls,
    stage3Failed,
    stage3FalsePositives,
    stage3InputChars,
    stage3AvgChars,
    estimatedInputTokens,
    estimatedExtraCostUSD: safeHidden,
    stage3ExtraCostUSD: safeHiddenS3,
    hiddenShare,
    hiddenShareS3,
    burnMultiplier,
    uncachedInputRatio,
    rateLimit429Count,
    stage3ParentFallbackCalls,
    totalBlockedSeconds: totalDurMs / 1000,
    topStage1Reasons,
  };
}

interface LogFileCursor {
  ino: number;
  byteOffset: number;
  mtimeMs: number;
  headFingerprint: bigint;
  headFingerprintLength: number;
  pendingTailBytes: Buffer;
  parseState: SafetyAuditParseState;
}

export class SafetyAuditMonitor {
  private readonly desktopLogCandidates: string[];
  private readonly cliLogDir: string;
  private readonly ledgerPath: string;
  private readonly legacyReadOnlyPath: string | null;

  private cursors = new Map<string, LogFileCursor>();
  private events: SafetyAuditEvent[] = [];
  private seenKeys = new Set<string>();
  private loadedLedger = false;
  private readOnlyFutureVersion = false;
  private hasUnflushedChanges = false;
  private lastFlushMs = 0;

  constructor(options: {
    desktopLogCandidates: string[];
    cliLogDir: string;
    ledgerPath: string;
    legacyReadOnlyPath?: string | null;
  }) {
    this.desktopLogCandidates = options.desktopLogCandidates;
    this.cliLogDir = options.cliLogDir;
    this.ledgerPath = options.ledgerPath;
    this.legacyReadOnlyPath = options.legacyReadOnlyPath ?? null;
  }

  public reset(): void {
    this.cursors.clear();
  }

  public refresh(options: {
    now?: Date;
    selectedWindow?: AuditWindowKey;
    officialFiveHourResetMs?: number | null;
    officialWeeklyResetMs?: number | null;
    visiblePeriods: Record<
      '5h' | 'today' | 'week',
      Pick<PeriodSummary, 'estimatedCostUSD'> & {
        geminiCostUSD?: number;
        geminiUncachedInputTokens?: number;
        uncachedInputTokens?: number;
      }
    >;
    hasGemini4Usage?: boolean;
    forceRescan?: boolean;
  }): SafetyAuditPayload {
    const now = options.now ?? new Date();
    const selectedWindow: AuditWindowKey = options.selectedWindow ?? 'today';
    if (options.forceRescan) {
      this.cursors.clear();
    }

    const canPersist = this.ensureLedgerLoaded(now);
    const parsedEvents: SafetyAuditEvent[] = [];
    let foundLogSource = false;

    for (const desktopLogPath of this.desktopLogCandidates) {
      const scan = this.scanLogFile(desktopLogPath, 'desktop');
      if (scan.exists) {
        foundLogSource = true;
        parsedEvents.push(...scan.events);
      }
    }

    const cliScan = this.scanCLILogDir(now);
    if (cliScan.foundAny) {
      foundLogSource = true;
      parsedEvents.push(...cliScan.events);
    }

    let changedAny = false;
    if (parsedEvents.length > 0) {
      const legacyBuckets = buildLegacyMillisecondBuckets(this.events);
      const variantIndex = buildVariantIndex(this.events);
      for (const ev of parsedEvents) {
        const key = dedupeKeyForEvent(ev);
        const vk = variantKeyForEvent(ev);
        if (!this.seenKeys.has(key)) {
          const existingIdx = variantIndex.get(vk);
          if (existingIdx !== undefined) {
            const oldKey = dedupeKeyForEvent(this.events[existingIdx]);
            this.seenKeys.delete(oldKey);
            this.events[existingIdx] = ev;
            this.seenKeys.add(key);
            changedAny = true;
            continue;
          }
          if (!isLegacyMillisecondAligned(ev.t)) {
            const replacedIdx = popMatchingLegacyIndex(ev, legacyBuckets);
            if (replacedIdx !== null) {
              const oldEv = this.events[replacedIdx];
              this.seenKeys.delete(dedupeKeyForEvent(oldEv));
              variantIndex.delete(variantKeyForEvent(oldEv));
              this.events[replacedIdx] = ev;
              this.seenKeys.add(key);
              variantIndex.set(vk, replacedIdx);
              changedAny = true;
              continue;
            }
          }
          this.seenKeys.add(key);
          this.events.push(ev);
          const newIdx = this.events.length - 1;
          variantIndex.set(vk, newIdx);
          if (isLegacyMillisecondAligned(ev.t)) {
            const ck = legacyCoarseKey(ev, roundedEpochMilliseconds(ev.t));
            let list = legacyBuckets.get(ck);
            if (!list) {
              list = [];
              legacyBuckets.set(ck, list);
            }
            list.push(newIdx);
          }
          changedAny = true;
        } else if (ev.fk) {
          const existingIdx = variantIndex.get(vk);
          if (existingIdx !== undefined && !this.events[existingIdx].fk) {
            this.events[existingIdx] = ev;
            changedAny = true;
          }
        }
      }
    }

    if (changedAny) {
      this.pruneOldEvents(now);
      this.hasUnflushedChanges = true;
    }

    const nowMs = now.getTime();
    if (
      canPersist &&
      !this.readOnlyFutureVersion &&
      this.hasUnflushedChanges &&
      (options.forceRescan || nowMs - this.lastFlushMs >= 3000)
    ) {
      this.persistLedger(now);
    }

    const nowSec = nowMs / 1000 + 60;
    const startOfToday = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime() / 1000;
    const fiveHourStartSec =
      options.officialFiveHourResetMs && options.officialFiveHourResetMs > nowMs
        ? options.officialFiveHourResetMs / 1000 - 5 * 3600
        : nowMs / 1000 - 5 * 3600;
    const weekStartSec =
      options.officialWeeklyResetMs && options.officialWeeklyResetMs > nowMs
        ? options.officialWeeklyResetMs / 1000 - 7 * 86400
        : nowMs / 1000 - 7 * 86400;

    const ev5h: SafetyAuditEvent[] = [];
    const evToday: SafetyAuditEvent[] = [];
    const evWeek: SafetyAuditEvent[] = [];
    let lastStage3Ts = -1;
    let lastStage3Chars = 0;

    for (const ev of this.events) {
      if (ev.t > nowSec) continue;
      if (ev.t >= fiveHourStartSec) ev5h.push(ev);
      if (ev.t >= startOfToday) evToday.push(ev);
      if (ev.t >= weekStartSec) evWeek.push(ev);
      if (ev.s === 's3' && ev.t > lastStage3Ts) {
        lastStage3Ts = ev.t;
        lastStage3Chars = ev.inChars;
      }
    }

    const visibleCost = (p: { estimatedCostUSD: number; geminiCostUSD?: number }): number =>
      typeof p.geminiCostUSD === 'number' && Number.isFinite(p.geminiCostUSD)
        ? p.geminiCostUSD
        : p.estimatedCostUSD;
    const visibleUncached = (p: {
      geminiUncachedInputTokens?: number;
      uncachedInputTokens?: number;
    }): number =>
      typeof p.geminiUncachedInputTokens === 'number' && Number.isFinite(p.geminiUncachedInputTokens)
        ? p.geminiUncachedInputTokens
        : typeof p.uncachedInputTokens === 'number' && Number.isFinite(p.uncachedInputTokens)
          ? p.uncachedInputTokens
          : 0;

    const windows: Record<AuditWindowKey, SafetyAuditWindowItem> = {
      '5h': summarizeWindow(
        '5h',
        ev5h,
        visibleCost(options.visiblePeriods['5h']),
        visibleUncached(options.visiblePeriods['5h']),
      ),
      today: summarizeWindow(
        'today',
        evToday,
        visibleCost(options.visiblePeriods.today),
        visibleUncached(options.visiblePeriods.today),
      ),
      week: summarizeWindow(
        'week',
        evWeek,
        visibleCost(options.visiblePeriods.week),
        visibleUncached(options.visiblePeriods.week),
      ),
    };

    const hasActivity = this.events.length > 0;
    const available = foundLogSource || hasActivity;
    const shouldDisplay = hasActivity || Boolean(options.hasGemini4Usage);

    return {
      available,
      shouldDisplay,
      selectedWindow,
      lastStage3At: lastStage3Ts > 0 ? new Date(lastStage3Ts * 1000).toISOString() : null,
      lastStage3Chars,
      windows,
    };
  }

  private scanCLILogDir(now: Date): { foundAny: boolean; events: SafetyAuditEvent[] } {
    let entries: fs.Dirent[];
    try {
      entries = fs.readdirSync(this.cliLogDir, { withFileTypes: true });
    } catch {
      return { foundAny: false, events: [] };
    }

    const cutoffMs = now.getTime() - 14 * 86400 * 1000;
    const activeCliPaths = new Set<string>();
    const desktopSet = new Set(this.desktopLogCandidates);
    const collected: SafetyAuditEvent[] = [];
    let foundAny = false;

    for (const entry of entries) {
      if (entry.name.startsWith('.') || entry.isSymbolicLink() || !entry.isFile()) continue;
      if (!entry.name.endsWith('.log')) continue;
      if (!entry.name.startsWith('cli-') && !entry.name.startsWith('acp-server-')) continue;

      const fullPath = path.join(this.cliLogDir, entry.name);
      try {
        const st = fs.lstatSync(fullPath);
        if (st.isSymbolicLink() || !st.isFile()) continue;
        if (st.mtimeMs < cutoffMs) continue;
      } catch {
        continue;
      }

      foundAny = true;
      activeCliPaths.add(fullPath);
      const scan = this.scanLogFile(fullPath, 'cli');
      if (scan.events.length > 0) {
        collected.push(...scan.events);
      }
    }

    for (const key of this.cursors.keys()) {
      if (!desktopSet.has(key) && !activeCliPaths.has(key)) {
        this.cursors.delete(key);
      }
    }

    return { foundAny, events: collected };
  }

  private scanLogFile(
    filePath: string,
    source: SafetyAuditSource,
  ): { exists: boolean; events: SafetyAuditEvent[] } {
    const opened = openRegularFileReadOnly(filePath);
    if (!opened) return { exists: false, events: [] };
    const { fd, stat } = opened;

    try {
      const ino = stat.ino;
      const fileSize = Math.max(0, stat.size);
      const mtimeMs = stat.mtimeMs;

      let cursor = this.cursors.get(filePath);
      if (
        cursor &&
        cursor.ino === ino &&
        cursor.byteOffset === fileSize &&
        cursor.mtimeMs === mtimeMs
      ) {
        return { exists: true, events: [] };
      }

      const headData = preadBytes(fd, 0, HEAD_FINGERPRINT_CAP) ?? Buffer.alloc(0);
      let headMismatch = false;
      if (cursor && cursor.byteOffset > 0 && cursor.headFingerprintLength > 0) {
        const compareLen = Math.min(cursor.headFingerprintLength, HEAD_FINGERPRINT_CAP);
        if (headData.length < compareLen) {
          headMismatch = true;
        } else {
          const prefixHash = fnv1a64(headData.subarray(0, compareLen));
          headMismatch = prefixHash !== cursor.headFingerprint;
        }
      }

      const upgradedHash = fnv1a64(headData);
      const upgradedLen = headData.length;
      const wasRewritten =
        !cursor || cursor.ino !== ino || fileSize < cursor.byteOffset || headMismatch;

      if (wasRewritten) {
        cursor = {
          ino,
          byteOffset: 0,
          mtimeMs,
          headFingerprint: upgradedHash,
          headFingerprintLength: upgradedLen,
          pendingTailBytes: Buffer.alloc(0),
          parseState: createParseState(),
        };
      }

      if (!cursor || fileSize <= cursor.byteOffset) {
        if (cursor) {
          cursor.mtimeMs = mtimeMs;
          cursor.headFingerprint = upgradedHash;
          cursor.headFingerprintLength = upgradedLen;
          this.cursors.set(filePath, cursor);
        }
        return { exists: true, events: [] };
      }

      const refDate = new Date(mtimeMs);
      const chunkSize = 1_048_576;
      let offset = cursor.byteOffset;
      let pendingTailBytes = cursor.pendingTailBytes;
      const parseState = cursor.parseState;
      const collected: SafetyAuditEvent[] = [];

      while (offset < fileSize) {
        const remaining = Math.min(chunkSize, fileSize - offset);
        if (remaining <= 0) break;
        const chunkData = preadBytes(fd, offset, remaining);
        if (!chunkData || chunkData.length === 0) break;
        offset += chunkData.length;

        const working =
          pendingTailBytes.length === 0
            ? chunkData
            : Buffer.concat([pendingTailBytes, chunkData]);

        const lastNL = working.lastIndexOf(0x0a);
        if (lastNL >= 0) {
          const completeSlice = working.subarray(0, lastNL + 1);
          const tailSlice = working.subarray(lastNL + 1);
          pendingTailBytes =
            tailSlice.length > 0 && tailSlice.length <= MAX_PENDING_TAIL_BYTES
              ? Buffer.from(tailSlice)
              : Buffer.alloc(0);

          const text = completeSlice.toString('utf8');
          const parsed = parseSafetyAuditChunk(text, source, refDate, parseState);
          if (parsed.length > 0) collected.push(...parsed);
        } else {
          pendingTailBytes =
            working.length <= MAX_PENDING_TAIL_BYTES
              ? Buffer.from(working)
              : Buffer.alloc(0);
        }
      }

      cursor.byteOffset = offset;
      cursor.mtimeMs = mtimeMs;
      cursor.headFingerprint = upgradedHash;
      cursor.headFingerprintLength = upgradedLen;
      cursor.pendingTailBytes = pendingTailBytes;
      cursor.parseState = parseState;
      this.cursors.set(filePath, cursor);

      return { exists: true, events: collected };
    } finally {
      try {
        fs.closeSync(fd);
      } catch {
        // ignore close error
      }
    }
  }

  private pruneOldEvents(now: Date): void {
    const cutoffSec = now.getTime() / 1000 - RETENTION_SECONDS;
    if (!this.events.some((e) => e.t < cutoffSec)) return;
    this.events = this.events.filter((e) => e.t >= cutoffSec);
    this.seenKeys = new Set(this.events.map(dedupeKeyForEvent));
  }

  private ensureLedgerLoaded(now: Date): boolean {
    if (this.loadedLedger) {
      return !this.readOnlyFutureVersion;
    }

    const res = loadVersionedJson<SafetyAuditLedgerFile>(
      this.ledgerPath,
      1,
      validateSafetyAuditLedger,
      { now },
    );

    if (res.kind === 'unreadable') {
      return false;
    }
    if (res.kind === 'futureVersion') {
      this.readOnlyFutureVersion = true;
      this.loadedLedger = true;
      return false;
    }
    let loadedDedupeRev = 0;
    if (res.kind === 'loaded') {
      loadedDedupeRev = res.data.dedupeRev ?? 0;
      for (const ev of res.data.events) {
        const key = dedupeKeyForEvent(ev);
        if (!this.seenKeys.has(key)) {
          this.seenKeys.add(key);
          this.events.push(ev);
        }
      }
    }

    // Strictly read-only merge from macOS menu-bar App safety audit ledger.
    if (this.legacyReadOnlyPath && this.legacyReadOnlyPath !== this.ledgerPath) {
      const legacy = loadVersionedJson<SafetyAuditLedgerFile>(
        this.legacyReadOnlyPath,
        1,
        validateSafetyAuditLedger,
        { now, readOnly: true },
      );
      if (legacy.kind === 'loaded') {
        for (const ev of legacy.data.events) {
          const key = dedupeKeyForEvent(ev);
          if (!this.seenKeys.has(key)) {
            this.seenKeys.add(key);
            this.events.push(ev);
            this.hasUnflushedChanges = true;
          }
        }
      }
    }

    const deduped = deduplicateLegacyMillisecondEvents(this.events);
    if (deduped.removedCount > 0 || (res.kind === 'loaded' && loadedDedupeRev < 2)) {
      this.events = deduped.events;
      this.seenKeys = new Set(this.events.map(dedupeKeyForEvent));
      this.hasUnflushedChanges = true;
    }

    this.pruneOldEvents(now);
    this.loadedLedger = true;
    return true;
  }

  private persistLedger(now: Date): void {
    const payload: SafetyAuditLedgerFile = {
      version: 1,
      updatedAt: now.toISOString(),
      dedupeRev: 2,
      events: this.events,
    };
    if (savePrivateFileAtomic(this.ledgerPath, JSON.stringify(payload))) {
      this.lastFlushMs = now.getTime();
      this.hasUnflushedChanges = false;
    }
  }
}
