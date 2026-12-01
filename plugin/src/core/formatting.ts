import type { Currency } from '../shared/types.ts';

const MAX_SAFE_INT = 4_503_599_627_370_496; // 2^52

export function clamp01(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.min(1, value));
}

export function safeNonNegativeInt(value: number): number {
  if (!Number.isFinite(value) || value <= 0) return 0;
  if (value >= MAX_SAFE_INT) return MAX_SAFE_INT;
  return Math.floor(value);
}

export function finiteOrZero(value: number): number {
  return Number.isFinite(value) ? value : 0;
}

export function countdown(seconds: number | null | undefined, zh: boolean): string {
  if (seconds === null || seconds === undefined || !Number.isFinite(seconds)) {
    return zh ? '即将重置' : 'resetting';
  }
  const total = safeNonNegativeInt(seconds);
  const days = Math.floor(total / 86400);
  const hours = Math.floor((total % 86400) / 3600);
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

export function relativeAge(seconds: number | null | undefined, zh: boolean): string {
  if (seconds === null || seconds === undefined || !Number.isFinite(seconds)) {
    return zh ? '刚刚' : 'just now';
  }
  const total = safeNonNegativeInt(seconds);
  if (total < 60) {
    return zh ? '刚刚' : 'just now';
  }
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

export function compactTokens(count: number): string {
  if (!Number.isFinite(count)) return '0';
  const sign = count < 0 ? '-' : '';
  const abs = Math.abs(count);
  if (abs >= 1_000_000_000) {
    return `${sign}${(abs / 1_000_000_000).toFixed(2)}B`;
  }
  if (abs >= 1_000_000) {
    return `${sign}${(abs / 1_000_000).toFixed(2)}M`;
  }
  if (abs >= 1_000) {
    return `${sign}${(abs / 1_000).toFixed(1)}K`;
  }
  return `${Math.trunc(count)}`;
}

export function formatMoney(usdAmount: number, currency: Currency, cnyRate: number): string {
  const safeUsd = finiteOrZero(usdAmount);
  const effectiveRate =
    currency === 'CNY'
      ? Number.isFinite(cnyRate) && cnyRate > 0
        ? Math.max(0.0001, cnyRate)
        : 7.2
      : 1.0;
  const converted = finiteOrZero(safeUsd * effectiveRate);
  const symbol = currency === 'CNY' ? '¥' : '$';
  const abs = Math.abs(converted);
  if (abs > 0 && abs < 0.01) {
    return `${symbol}${converted.toFixed(4)}`;
  }
  const digits = abs >= 10_000 ? 0 : 2;
  const formatted = new Intl.NumberFormat('en-US', {
    minimumFractionDigits: digits,
    maximumFractionDigits: digits,
  }).format(converted);
  return `${symbol}${formatted}`;
}

export function formatPercentage(fraction: number): string {
  const clamped = clamp01(fraction);
  return `${Math.floor(clamped * 100 + 1e-9)}%`;
}

export function formatMonthDay(date: Date, zh: boolean): string {
  const month = date.getMonth() + 1;
  const day = date.getDate();
  if (zh) {
    return `${month}月${day}日`;
  }
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return `${months[date.getMonth()] ?? 'Jan'} ${day}`;
}

/**
 * Formats a period boundary with HH:mm:ss precision matching Swift
 * `CachedFormatters.zhPeriodDateTime` ("M月d日 HH:mm:ss") and
 * `CachedFormatters.enPeriodDateTime` ("MMM d, HH:mm:ss").
 */
export function formatPeriodDateTime(date: Date, zh: boolean): string {
  const hh = String(date.getHours()).padStart(2, '0');
  const mm = String(date.getMinutes()).padStart(2, '0');
  const ss = String(date.getSeconds()).padStart(2, '0');
  if (zh) {
    return `${formatMonthDay(date, true)} ${hh}:${mm}:${ss}`;
  }
  return `${formatMonthDay(date, false)}, ${hh}:${mm}:${ss}`;
}

export function formatDayKey(date: Date): string {
  const y = String(Math.max(0, date.getFullYear())).padStart(4, '0');
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}
