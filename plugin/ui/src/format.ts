import type { Currency, Language, Stage1ReasonItem } from './types';

const FALLBACK_CNY_RATE = 7.2;
const MAX_SAFE_SECONDS = 4_503_599_627_370_496;

const HTML_ESCAPE_MAP: Record<string, string> = {
  '&': '&amp;',
  '<': '&lt;',
  '>': '&gt;',
  '"': '&quot;',
  "'": '&#39;',
  '`': '&#96;',
};

export function escapeHtml(value: unknown): string {
  if (value === null || value === undefined) {
    return '';
  }
  return String(value).replace(/[&<>"'`]/g, (ch) => HTML_ESCAPE_MAP[ch] ?? ch);
}

export function safeFinite(value: unknown, fallback = 0): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
}

export function clamp01(value: number): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  if (value <= 0) {
    return 0;
  }
  if (value >= 1) {
    return 1;
  }
  return value;
}

export function safeRate(currency: Currency, cnyRate: number): number {
  if (currency === 'USD') {
    return 1;
  }
  if (!Number.isFinite(cnyRate) || cnyRate <= 0) {
    return FALLBACK_CNY_RATE;
  }
  return Math.max(0.0001, cnyRate);
}

function currencySymbol(currency: Currency): string {
  return currency === 'CNY' ? '¥' : '$';
}

function formatGroupedDecimal(absValue: number, digits: number): string {
  const safe = Number.isFinite(absValue) ? Math.abs(absValue) : 0;
  const fixed = safe.toFixed(digits);
  const parts = fixed.split('.');
  const intPart = parts[0] ?? '0';
  const fracPart = parts[1];
  const grouped = intPart.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  return fracPart !== undefined ? `${grouped}.${fracPart}` : grouped;
}

export function formatMoney(
  usdAmount: number,
  currency: Currency,
  cnyRate = FALLBACK_CNY_RATE,
): string {
  const safeAmount = safeFinite(usdAmount, 0);
  const rate = safeRate(currency, cnyRate);
  const rawConverted = safeAmount * rate;
  const converted = Number.isFinite(rawConverted) ? rawConverted : 0;
  const symbol = currencySymbol(currency);
  const absVal = Math.abs(converted);
  const sign = converted < 0 && absVal > 0 ? '-' : '';

  if (absVal > 0 && absVal < 0.01) {
    return `${sign}${symbol}${absVal.toFixed(4)}`;
  }
  const digits = absVal >= 10_000 ? 0 : 2;
  return `${sign}${symbol}${formatGroupedDecimal(absVal, digits)}`;
}

export function formatMoneyCompact(
  usdAmount: number,
  currency: Currency,
  cnyRate = FALLBACK_CNY_RATE,
): string {
  const safeAmount = safeFinite(usdAmount, 0);
  const rate = safeRate(currency, cnyRate);
  const rawConverted = safeAmount * rate;
  const converted = Number.isFinite(rawConverted) ? rawConverted : 0;
  const symbol = currencySymbol(currency);
  const absVal = Math.abs(converted);
  const sign = converted < 0 && absVal > 0 ? '-' : '';

  if (absVal >= 1_000_000) {
    return `${sign}${symbol}${(absVal / 1_000_000).toFixed(2)}M`;
  }
  if (absVal >= 10_000) {
    return `${sign}${symbol}${(absVal / 1_000).toFixed(1)}k`;
  }
  if (absVal >= 100) {
    return `${sign}${symbol}${formatGroupedDecimal(Math.round(absVal), 0)}`;
  }
  return formatMoney(safeAmount, currency, rate);
}

export function formatCompactTokens(count: number): string {
  const safe = safeFinite(count, 0);
  const rounded = Math.trunc(safe);
  const sign = rounded < 0 ? '-' : '';
  const absCount = Math.abs(rounded);

  if (absCount >= 1_000_000_000) {
    return `${sign}${(absCount / 1_000_000_000).toFixed(2)}B`;
  }
  if (absCount >= 1_000_000) {
    return `${sign}${(absCount / 1_000_000).toFixed(2)}M`;
  }
  if (absCount >= 1_000) {
    return `${sign}${(absCount / 1_000).toFixed(1)}K`;
  }
  return `${rounded}`;
}

export function formatCompactChars(count: number): string {
  const safe = safeFinite(count, 0);
  const rounded = Math.trunc(safe);
  const sign = rounded < 0 ? '-' : '';
  const absCount = Math.abs(rounded);

  if (absCount >= 1_000_000) {
    return `${sign}${(absCount / 1_000_000).toFixed(2)}M`;
  }
  if (absCount >= 1_000) {
    return `${sign}${Math.round(absCount / 1_000)}K`;
  }
  return `${rounded}`;
}

export function formatPercent(fraction: number, decimals = 0): string {
  const clamped = clamp01(fraction);
  if (decimals <= 0) {
    return `${Math.floor(clamped * 100 + 1e-9)}%`;
  }
  const d = Math.min(Math.max(Math.trunc(decimals), 1), 2);
  return `${(clamped * 100).toFixed(d)}%`;
}

export function formatMultiplier(multiplier: number | null | undefined): string {
  if (multiplier === null || multiplier === undefined) {
    return '—';
  }
  if (!Number.isFinite(multiplier) || multiplier < 1) {
    return '1.00×';
  }
  if (multiplier >= 10) {
    return `${multiplier.toFixed(1)}×`;
  }
  return `${multiplier.toFixed(2)}×`;
}

export function formatDuration(seconds: number, language: Language): string {
  const zh = language === 'zh';
  if (!Number.isFinite(seconds) || seconds <= 0) {
    return zh ? '0 秒' : '0s';
  }
  if (seconds < 10) {
    const rounded = Math.round(seconds * 10) / 10;
    const text = Number.isInteger(rounded) ? `${rounded}` : rounded.toFixed(1);
    return zh ? `${text} 秒` : `${text}s`;
  }
  const total = Math.min(Math.floor(seconds), MAX_SAFE_SECONDS);
  if (total < 60) {
    return zh ? `${total} 秒` : `${total}s`;
  }
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remSeconds = total % 60;
  if (hours > 0) {
    return zh ? `${hours}小时 ${minutes}分` : `${hours}h ${minutes}m`;
  }
  if (remSeconds > 0 && minutes < 10) {
    return zh ? `${minutes}分 ${remSeconds}秒` : `${minutes}m ${remSeconds}s`;
  }
  return zh ? `${minutes} 分钟` : `${minutes}m`;
}

export function formatCountdown(
  seconds: number | null | undefined,
  language: Language,
): string {
  const zh = language === 'zh';
  if (seconds === null || seconds === undefined || !Number.isFinite(seconds) || seconds <= 0) {
    return zh ? '即将重置' : 'resetting';
  }
  const total = Math.min(Math.floor(seconds), MAX_SAFE_SECONDS);
  const days = Math.floor(total / 86_400);
  const hours = Math.floor((total % 86_400) / 3600);
  const minutes = Math.floor((total % 3600) / 60);

  if (days > 0) {
    return zh ? `${days}天 ${hours}小时` : `${days}d ${hours}h`;
  }
  if (hours > 0) {
    return zh ? `${hours}小时 ${minutes}分` : `${hours}h ${minutes}m`;
  }
  if (minutes > 0) {
    return zh ? `${minutes}分钟` : `${minutes}m`;
  }
  return zh ? '即将重置' : 'resetting';
}

export function formatRelativeAgeSeconds(
  seconds: number,
  language: Language,
): string {
  const zh = language === 'zh';
  if (!Number.isFinite(seconds) || seconds < 60) {
    return zh ? '刚刚' : 'just now';
  }
  const total = Math.min(Math.floor(seconds), MAX_SAFE_SECONDS);
  const minutes = Math.floor(total / 60);
  if (minutes < 60) {
    return zh ? `${minutes} 分钟前` : `${minutes}m ago`;
  }
  const hours = Math.floor(minutes / 60);
  if (hours < 24) {
    return zh ? `${hours} 小时前` : `${hours}h ago`;
  }
  const days = Math.floor(hours / 24);
  return zh ? `${days} 天前` : `${days}d ago`;
}

export function formatRelativeTime(
  input: string | number | null | undefined,
  language: Language,
  nowMs = Date.now(),
): string {
  if (input === null || input === undefined || input === '') {
    return '—';
  }
  let targetMs = NaN;
  if (typeof input === 'number') {
    if (!Number.isFinite(input) || input <= 0) {
      return '—';
    }
    targetMs = input < 1e12 ? input * 1000 : input;
  } else {
    targetMs = Date.parse(input);
  }
  if (!Number.isFinite(targetMs)) {
    return '—';
  }
  const diffSeconds = Math.max(0, (nowMs - targetMs) / 1000);
  return formatRelativeAgeSeconds(diffSeconds, language);
}

export function formatShortDay(dayKey: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dayKey.trim());
  if (!match) {
    return dayKey.slice(0, 10);
  }
  return `${match[2]}/${match[3]}`;
}

export function formatTtftMs(ms: number | null | undefined): string | null {
  if (typeof ms !== 'number' || !Number.isFinite(ms) || ms < 0) {
    return null;
  }
  if (ms >= 1000) {
    return `${(ms / 1000).toFixed(1)}s`;
  }
  return `${Math.round(ms)}ms`;
}

export function formatClockHHMM(timestampMs: number, includeDate = false): string {
  if (!Number.isFinite(timestampMs)) {
    return '--:--';
  }
  const d = new Date(timestampMs);
  if (Number.isNaN(d.getTime())) {
    return '--:--';
  }
  const hh = String(d.getHours()).padStart(2, '0');
  const mm = String(d.getMinutes()).padStart(2, '0');
  if (!includeDate) {
    return `${hh}:${mm}`;
  }
  const mo = String(d.getMonth() + 1).padStart(2, '0');
  const da = String(d.getDate()).padStart(2, '0');
  return `${mo}/${da} ${hh}:${mm}`;
}

export function normalizeStage1Reason(
  item: Stage1ReasonItem,
): { reason: string; count: number | null } {
  if (typeof item === 'string') {
    return { reason: item, count: null };
  }
  if (Array.isArray(item)) {
    const count =
      typeof item[1] === 'number' && Number.isFinite(item[1]) ? item[1] : null;
    return { reason: String(item[0] ?? ''), count };
  }
  if (item && typeof item === 'object') {
    const reason =
      'reason' in item
        ? String(item.reason ?? '')
        : 'label' in item
          ? String(item.label ?? '')
          : '';
    const rawCount = 'count' in item ? item.count : null;
    const count =
      typeof rawCount === 'number' && Number.isFinite(rawCount)
        ? rawCount
        : null;
    return { reason, count };
  }
  return { reason: '', count: null };
}

/**
 * Normalizes a user-typed or pasted session reference by stripping whitespace and
 * `conversation://` URI wrappers (including markdown link syntax like `[chat](conversation://<uuid>)`).
 */
export function extractSessionNeedle(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed) {
    return '';
  }
  const uriMatch = /conversation:\/\/([^\s)\]"'<>#?/]+)/i.exec(trimmed);
  if (uriMatch && uriMatch[1]) {
    return uriMatch[1].trim();
  }
  return trimmed.replace(/^conversation:\/\//i, '').trim();
}
