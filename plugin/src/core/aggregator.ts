import type {
  DailyTrendPoint,
  ModelBreakdownItem,
  PeriodKey,
  PeriodSummary,
  SessionUsageItem,
  TranscriptRecord,
} from '../shared/types.ts';
import { formatDayKey, formatMonthDay } from './formatting.ts';
import { cacheSavingsUSD, costUSD, displayName, priceFor } from './pricing.ts';
import type { ConversationMeta } from './runningAgents.ts';

export interface AggregationInput {
  records: TranscriptRecord[];
  now?: Date;
  officialFiveHourResetMs?: number | null;
  officialWeeklyResetMs?: number | null;
  billingDay: number;
  conversationsById?: Map<string, ConversationMeta>;
  snapshotConversationId?: string | null;
  snapshotConversationTitle?: string | null;
  sessionLimit?: number;
  focusConversationId?: string | null;
}

export interface AggregationResult {
  periods: Record<PeriodKey, PeriodSummary>;
  modelsByPeriod: Record<PeriodKey, ModelBreakdownItem[]>;
  dailyTrend: DailyTrendPoint[];
  sessions: SessionUsageItem[];
  activeSession: SessionUsageItem | null;
}

function daysInMonth(year: number, monthIndex0: number): number {
  return new Date(year, monthIndex0 + 1, 0).getDate();
}

function resolveBillingMonthBounds(
  now: Date,
  billingDay: number,
  clockReferenceMs?: number | null,
): { start: Date; end: Date } {
  const year = now.getFullYear();
  const month = now.getMonth(); // 0..11

  // billingDay === 0 means calendar month (1st 00:00:00 to last day 23:59:59).
  if (!Number.isInteger(billingDay) || billingDay <= 0 || billingDay > 31) {
    const start = new Date(year, month, 1, 0, 0, 0, 0);
    const nextStart = new Date(year, month + 1, 1, 0, 0, 0, 0);
    return { start, end: new Date(nextStart.getTime() - 1000) };
  }

  const clock = clockReferenceMs ? new Date(clockReferenceMs) : null;
  const hour = clock ? clock.getHours() : 0;
  const minute = clock ? clock.getMinutes() : 0;
  const second = clock ? clock.getSeconds() : 0;

  const clampedAnchor = (y: number, m0: number): Date => {
    const maxDay = daysInMonth(y, m0);
    const d = Math.min(billingDay, maxDay);
    return new Date(y, m0, d, hour, minute, second, 0);
  };

  const thisAnchor = clampedAnchor(year, month);
  if (now.getTime() >= thisAnchor.getTime()) {
    const nextDate = new Date(year, month + 1, 1);
    const nextAnchor = clampedAnchor(nextDate.getFullYear(), nextDate.getMonth());
    return { start: thisAnchor, end: new Date(nextAnchor.getTime() - 1000) };
  }
  const prevDate = new Date(year, month - 1, 1);
  const prevAnchor = clampedAnchor(prevDate.getFullYear(), prevDate.getMonth());
  return { start: prevAnchor, end: new Date(thisAnchor.getTime() - 1000) };
}

function computeElapsedAndTotalDays(
  startMs: number,
  endMs: number,
  nowMs: number,
  fallbackDays: number,
): { elapsedDays: number; totalDays: number } {
  const totalSec = Math.max(86400, (endMs - startMs) / 1000 + 1);
  const totalDays = Math.max(1, Math.round(totalSec / 86400)) || fallbackDays;
  const elapsedSec = Math.max(0, (nowMs - startMs) / 1000);
  const elapsedDays = Math.min(totalDays, Math.max(1, Math.floor(elapsedSec / 86400) + 1));
  return { elapsedDays, totalDays };
}

function summarizeRecords(
  key: PeriodKey,
  records: TranscriptRecord[],
  meta: {
    labelZh: string;
    labelEn: string;
    periodRangeZh: string;
    periodRangeEn: string;
    elapsedDays: number;
    totalDays: number;
    projectedFraction?: number | null;
  },
): PeriodSummary {
  let uncached = 0;
  let cacheRead = 0;
  let output = 0;
  let cost = 0;
  let savings = 0;
  const unpriced = new Set<string>();

  for (const rec of records) {
    uncached += rec.inputTokens;
    cacheRead += rec.cacheReadTokens;
    output += rec.outputTokens;
    const price = priceFor(rec.model, rec.timestampMs);
    if (price) {
      cost += costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
      savings += cacheSavingsUSD(price, rec.cacheReadTokens, rec.inputTokens);
    } else {
      unpriced.add(rec.model);
    }
  }

  const totalInput = uncached + cacheRead;
  const totalTokens = totalInput + output;
  const cacheHitRate = totalInput > 0 ? cacheRead / totalInput : 0;

  let projectedCostUSD: number | null = null;
  if (
    meta.projectedFraction !== null &&
    meta.projectedFraction !== undefined &&
    meta.projectedFraction > 0.05 &&
    meta.projectedFraction < 1 &&
    cost > 0
  ) {
    projectedCostUSD = cost / meta.projectedFraction;
  }

  return {
    key,
    labelZh: meta.labelZh,
    labelEn: meta.labelEn,
    periodRangeZh: meta.periodRangeZh,
    periodRangeEn: meta.periodRangeEn,
    elapsedDays: meta.elapsedDays,
    totalDays: meta.totalDays,
    estimatedCostUSD: cost,
    projectedCostUSD,
    cacheSavingsUSD: savings,
    uncachedInputTokens: uncached,
    cacheReadTokens: cacheRead,
    outputTokens: output,
    totalTokens,
    cacheHitRate,
    requestCount: records.length,
    hasUnpricedModels: unpriced.size > 0,
    unpricedModels: Array.from(unpriced).sort(),
  };
}

function summarizeByModel(records: TranscriptRecord[]): ModelBreakdownItem[] {
  interface Acc {
    uncached: number;
    cacheRead: number;
    output: number;
    count: number;
    costUSD: number;
    anyPriced: boolean;
  }

  const grouped = new Map<string, Acc>();
  for (const rec of records) {
    let acc = grouped.get(rec.model);
    if (!acc) {
      acc = { uncached: 0, cacheRead: 0, output: 0, count: 0, costUSD: 0, anyPriced: false };
      grouped.set(rec.model, acc);
    }
    acc.uncached += rec.inputTokens;
    acc.cacheRead += rec.cacheReadTokens;
    acc.output += rec.outputTokens;
    acc.count += 1;

    const price = priceFor(rec.model, rec.timestampMs);
    if (price) {
      acc.anyPriced = true;
      acc.costUSD += costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
    }
  }

  const rows = Array.from(grouped.entries()).map(([modelId, acc]) => {
    const totalInput = acc.uncached + acc.cacheRead;
    const totalTokens = totalInput + acc.output;
    return {
      modelId,
      displayName: displayName(modelId),
      costUSD: acc.anyPriced ? acc.costUSD : 0,
      totalTokens,
      cacheHitRate: totalInput > 0 ? acc.cacheRead / totalInput : 0,
      requestCount: acc.count,
      isUnpriced: !acc.anyPriced,
    };
  });

  rows.sort((a, b) => {
    const ca = a.isUnpriced ? -1 : a.costUSD;
    const cb = b.isUnpriced ? -1 : b.costUSD;
    if (Math.abs(ca - cb) > 1e-9) return cb - ca;
    if (a.totalTokens !== b.totalTokens) return b.totalTokens - a.totalTokens;
    return a.modelId.localeCompare(b.modelId);
  });

  const totalCost = rows.reduce((s, r) => s + r.costUSD, 0);
  const totalTok = rows.reduce((s, r) => s + r.totalTokens, 0);
  const useCostWeight = totalCost > 1e-9;

  return rows.map((r) => ({
    ...r,
    share: useCostWeight
      ? r.costUSD / totalCost
      : totalTok > 0
        ? r.totalTokens / totalTok
        : 0,
  }));
}

function buildDailyTrend(records: TranscriptRecord[], now: Date, days = 14): DailyTrendPoint[] {
  const todayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const dayDates: Date[] = [];
  for (let offset = -(days - 1); offset <= 0; offset += 1) {
    dayDates.push(new Date(todayStart.getFullYear(), todayStart.getMonth(), todayStart.getDate() + offset));
  }
  const earliestMs = dayDates[0].getTime();
  const nowMs = now.getTime();

  const buckets = new Map<string, { costUSD: number; totalTokens: number; requestCount: number }>();
  for (const rec of records) {
    if (rec.timestampMs < earliestMs || rec.timestampMs > nowMs) continue;
    const key = formatDayKey(new Date(rec.timestampMs));
    let b = buckets.get(key);
    if (!b) {
      b = { costUSD: 0, totalTokens: 0, requestCount: 0 };
      buckets.set(key, b);
    }
    b.totalTokens += rec.inputTokens + rec.cacheReadTokens + rec.outputTokens;
    b.requestCount += 1;
    const price = priceFor(rec.model, rec.timestampMs);
    if (price) {
      b.costUSD += costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
    }
  }

  return dayDates.map((d) => {
    const dayKey = formatDayKey(d);
    const b = buckets.get(dayKey);
    return {
      dayKey,
      costUSD: b?.costUSD ?? 0,
      totalTokens: b?.totalTokens ?? 0,
      requestCount: b?.requestCount ?? 0,
    };
  });
}

function buildSessions(
  records: TranscriptRecord[],
  conversationsById: Map<string, ConversationMeta>,
  snapshotConversationId: string | null,
  snapshotConversationTitle: string | null,
  sessionLimit: number,
  focusConversationId: string | null,
): { sessions: SessionUsageItem[]; activeSession: SessionUsageItem | null } {
  interface SessionAcc {
    uncached: number;
    cacheRead: number;
    output: number;
    costUSD: number;
    savingsUSD: number;
    turnCount: number;
    lastUpdatedMs: number;
    modelCostOrTokens: Map<string, number>;
    latestModel: string;
  }

  const byConv = new Map<string, SessionAcc>();
  for (const rec of records) {
    let acc = byConv.get(rec.conversationId);
    if (!acc) {
      acc = {
        uncached: 0,
        cacheRead: 0,
        output: 0,
        costUSD: 0,
        savingsUSD: 0,
        turnCount: 0,
        lastUpdatedMs: 0,
        modelCostOrTokens: new Map(),
        latestModel: rec.model,
      };
      byConv.set(rec.conversationId, acc);
    }
    acc.uncached += rec.inputTokens;
    acc.cacheRead += rec.cacheReadTokens;
    acc.output += rec.outputTokens;
    acc.turnCount += 1;
    if (rec.timestampMs >= acc.lastUpdatedMs) {
      acc.lastUpdatedMs = rec.timestampMs;
      acc.latestModel = rec.model;
    }

    const price = priceFor(rec.model, rec.timestampMs);
    let weight = rec.inputTokens + rec.cacheReadTokens + rec.outputTokens;
    if (price) {
      const c = costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
      const s = cacheSavingsUSD(price, rec.cacheReadTokens, rec.inputTokens);
      acc.costUSD += c;
      acc.savingsUSD += s;
      weight = c > 0 ? c * 1_000_000 : weight;
    }
    acc.modelCostOrTokens.set(rec.model, (acc.modelCostOrTokens.get(rec.model) ?? 0) + weight);
  }

  const allSessions: SessionUsageItem[] = Array.from(byConv.entries()).map(([conversationId, acc]) => {
    let primaryModel = acc.latestModel;
    let bestWeight = -1;
    for (const [model, w] of acc.modelCostOrTokens.entries()) {
      if (w > bestWeight) {
        bestWeight = w;
        primaryModel = model;
      }
    }

    const meta = conversationsById.get(conversationId);
    const shortId = conversationId.slice(0, 8);
    const title =
      meta?.title ||
      (snapshotConversationId === conversationId && snapshotConversationTitle
        ? snapshotConversationTitle
        : shortId);

    const totalInput = acc.uncached + acc.cacheRead;
    const totalTokens = totalInput + acc.output;

    return {
      conversationId,
      shortId,
      title,
      primaryModel,
      displayModel: displayName(primaryModel),
      estimatedCostUSD: acc.costUSD,
      cacheSavingsUSD: acc.savingsUSD,
      uncachedInputTokens: acc.uncached,
      cacheReadTokens: acc.cacheRead,
      outputTokens: acc.output,
      totalTokens,
      cacheHitRate: totalInput > 0 ? acc.cacheRead / totalInput : 0,
      turnCount: acc.turnCount,
      lastUpdatedAt: new Date(acc.lastUpdatedMs).toISOString(),
      isRunning: meta?.isRunning ?? false,
      subagentCount: meta?.subagentCount ?? 0,
    };
  });

  allSessions.sort((a, b) => {
    const cmp = b.lastUpdatedAt.localeCompare(a.lastUpdatedAt);
    if (cmp !== 0) return cmp;
    return b.estimatedCostUSD - a.estimatedCostUSD;
  });

  let activeSession: SessionUsageItem | null = null;
  if (focusConversationId) {
    const needle = focusConversationId.trim().toLowerCase();
    activeSession =
      allSessions.find((s) => s.conversationId.toLowerCase() === needle) ??
      allSessions.find((s) => s.conversationId.toLowerCase().startsWith(needle)) ??
      allSessions.find((s) => s.title.toLowerCase().includes(needle)) ??
      null;
  }
  if (!activeSession && snapshotConversationId) {
    activeSession =
      allSessions.find((s) => s.conversationId === snapshotConversationId) ?? null;
  }
  if (!activeSession) {
    activeSession = allSessions.find((s) => s.isRunning) ?? allSessions[0] ?? null;
  }

  const limited = allSessions.slice(0, Math.max(1, sessionLimit));
  if (activeSession && !limited.some((s) => s.conversationId === activeSession!.conversationId)) {
    limited.unshift(activeSession);
  }

  return { sessions: limited, activeSession };
}

export function aggregateUsage(input: AggregationInput): AggregationResult {
  const now = input.now ?? new Date();
  const nowMs = now.getTime();
  const startOfToday = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const startOfTodayMs = startOfToday.getTime();

  const fiveHourStartMs =
    input.officialFiveHourResetMs && input.officialFiveHourResetMs > nowMs
      ? input.officialFiveHourResetMs - 5 * 3600 * 1000
      : nowMs - 5 * 3600 * 1000;
  const fiveHourEndMs =
    input.officialFiveHourResetMs && input.officialFiveHourResetMs > nowMs
      ? input.officialFiveHourResetMs
      : nowMs;

  const weekStartMs =
    input.officialWeeklyResetMs && input.officialWeeklyResetMs > nowMs
      ? input.officialWeeklyResetMs - 7 * 86400 * 1000
      : nowMs - 7 * 86400 * 1000;
  const weekEndMs =
    input.officialWeeklyResetMs && input.officialWeeklyResetMs > nowMs
      ? input.officialWeeklyResetMs - 1000
      : nowMs;

  const monthBounds = resolveBillingMonthBounds(
    now,
    input.billingDay,
    input.officialWeeklyResetMs,
  );

  const records5h: TranscriptRecord[] = [];
  const recordsToday: TranscriptRecord[] = [];
  const recordsWeek: TranscriptRecord[] = [];
  const recordsMonth: TranscriptRecord[] = [];
  let earliestMs: number | null = null;

  for (const rec of input.records) {
    if (earliestMs === null || rec.timestampMs < earliestMs) {
      earliestMs = rec.timestampMs;
    }
    if (rec.timestampMs > nowMs) continue;
    if (rec.timestampMs >= fiveHourStartMs) records5h.push(rec);
    if (rec.timestampMs >= startOfTodayMs) recordsToday.push(rec);
    if (rec.timestampMs >= weekStartMs) recordsWeek.push(rec);
    if (rec.timestampMs >= monthBounds.start.getTime()) recordsMonth.push(rec);
  }

  const weekDays = computeElapsedAndTotalDays(weekStartMs, weekEndMs, nowMs, 7);
  const monthDays = computeElapsedAndTotalDays(
    monthBounds.start.getTime(),
    monthBounds.end.getTime(),
    nowMs,
    30,
  );
  const allDays = earliestMs !== null
    ? computeElapsedAndTotalDays(earliestMs, nowMs, nowMs, 1)
    : { elapsedDays: 1, totalDays: 1 };

  const fiveHourFraction =
    input.officialFiveHourResetMs && input.officialFiveHourResetMs > nowMs
      ? Math.max(0, Math.min(1, (nowMs - fiveHourStartMs) / (5 * 3600 * 1000)))
      : null;
  const weekFraction =
    input.officialWeeklyResetMs && input.officialWeeklyResetMs > nowMs
      ? Math.max(0, Math.min(1, (nowMs - weekStartMs) / (7 * 86400 * 1000)))
      : null;
  const monthTotalMs = Math.max(86400_000, monthBounds.end.getTime() - monthBounds.start.getTime() + 1000);
  const monthFraction = Math.max(0, Math.min(1, (nowMs - monthBounds.start.getTime()) / monthTotalMs));

  const periods: Record<PeriodKey, PeriodSummary> = {
    '5h': summarizeRecords('5h', records5h, {
      labelZh: '5 小时',
      labelEn: '5h Window',
      periodRangeZh:
        input.officialFiveHourResetMs && input.officialFiveHourResetMs > nowMs
          ? `当前 5h 窗口（至 ${new Date(fiveHourEndMs).toTimeString().slice(0, 5)}）`
          : '最近 5 小时',
      periodRangeEn:
        input.officialFiveHourResetMs && input.officialFiveHourResetMs > nowMs
          ? `Current 5h window (until ${new Date(fiveHourEndMs).toTimeString().slice(0, 5)})`
          : 'Last 5 hours',
      elapsedDays: 1,
      totalDays: 1,
      projectedFraction: fiveHourFraction,
    }),
    today: summarizeRecords('today', recordsToday, {
      labelZh: '今日',
      labelEn: 'Today',
      periodRangeZh: formatMonthDay(now, true),
      periodRangeEn: formatMonthDay(now, false),
      elapsedDays: 1,
      totalDays: 1,
      projectedFraction: null,
    }),
    week: summarizeRecords('week', recordsWeek, {
      labelZh: '本周',
      labelEn: 'This Week',
      periodRangeZh: `${formatMonthDay(new Date(weekStartMs), true)} – ${formatMonthDay(new Date(weekEndMs), true)}`,
      periodRangeEn: `${formatMonthDay(new Date(weekStartMs), false)} – ${formatMonthDay(new Date(weekEndMs), false)}`,
      elapsedDays: weekDays.elapsedDays,
      totalDays: weekDays.totalDays,
      projectedFraction: weekFraction,
    }),
    month: summarizeRecords('month', recordsMonth, {
      labelZh: input.billingDay > 0 ? '账单周期' : '本月',
      labelEn: input.billingDay > 0 ? 'Billing Cycle' : 'This Month',
      periodRangeZh: `${formatMonthDay(monthBounds.start, true)} – ${formatMonthDay(monthBounds.end, true)}`,
      periodRangeEn: `${formatMonthDay(monthBounds.start, false)} – ${formatMonthDay(monthBounds.end, false)}`,
      elapsedDays: monthDays.elapsedDays,
      totalDays: monthDays.totalDays,
      projectedFraction: monthFraction,
    }),
    all: summarizeRecords('all', input.records, {
      labelZh: '全部历史',
      labelEn: 'All Time',
      periodRangeZh:
        earliestMs !== null
          ? `${formatDayKey(new Date(earliestMs))} – ${formatDayKey(now)}`
          : formatDayKey(now),
      periodRangeEn:
        earliestMs !== null
          ? `${formatDayKey(new Date(earliestMs))} – ${formatDayKey(now)}`
          : formatDayKey(now),
      elapsedDays: allDays.elapsedDays,
      totalDays: allDays.totalDays,
      projectedFraction: null,
    }),
  };

  const modelsByPeriod: Record<PeriodKey, ModelBreakdownItem[]> = {
    '5h': summarizeByModel(records5h),
    today: summarizeByModel(recordsToday),
    week: summarizeByModel(recordsWeek),
    month: summarizeByModel(recordsMonth),
    all: summarizeByModel(input.records),
  };

  const dailyTrend = buildDailyTrend(input.records, now, 14);
  const { sessions, activeSession } = buildSessions(
    input.records,
    input.conversationsById ?? new Map(),
    input.snapshotConversationId ?? null,
    input.snapshotConversationTitle ?? null,
    input.sessionLimit ?? 30,
    input.focusConversationId ?? null,
  );

  return {
    periods,
    modelsByPeriod,
    dailyTrend,
    sessions,
    activeSession,
  };
}
