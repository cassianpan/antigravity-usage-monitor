import type {
  CollaborationMode,
  CollaborationModeSummary,
  DailyTrendPoint,
  DashboardRoutingSummary,
  ModelBreakdownItem,
  ModelSourceShare,
  OutputSpeedSample,
  PeriodKey,
  PeriodSummary,
  SessionChildItem,
  SessionOutputSpeed,
  SessionSource,
  SessionUsageItem,
  TranscriptRecord,
  TurnSwitchSignal,
  TurnTelemetryEvidence,
} from '../shared/types.ts';
import { getActiveCatalog, type CompiledModelCatalog } from './catalogStore.ts';
import { formatDayKey, formatMonthDay, formatPeriodDateTime } from './formatting.ts';
import {
  cacheSavingsUSD,
  costUSD,
  displayName,
  effectiveRates,
  isGeminiQuotaFamily,
  normalizePricingKey,
  priceFor,
} from './pricing.ts';
import {
  analyzeSessionRouting,
  applySessionRoutingReadKeys,
  buildModelBaselineIndex,
  summarizeDashboardRouting,
  type ModelBaselineIndex,
  type SessionRoutingAnalysis,
} from './routingAnomaly.ts';
import type { ConversationMeta } from './runningAgents.ts';
import { buildSessionRequestItems } from './sessionDetails.ts';

export interface AggregationInput {
  records: TranscriptRecord[];
  now?: Date;
  officialFiveHourResetMs?: number | null;
  officialWeeklyResetMs?: number | null;
  officialWeeklyUsedFraction?: number | null;
  officialQuotaIsStale?: boolean;
  officialWeeklyResetElapsed?: boolean;
  billingDay: number;
  savedFullWeekCostUSD?: number | null;
  savedFullWeekTokens?: number | null;
  conversationsById?: Map<string, ConversationMeta>;
  sourcesByConversationId?: Map<string, SessionSource>;
  sourceLabelsByConversationId?: Map<string, string>;
  snapshotConversationId?: string | null;
  snapshotConversationTitle?: string | null;
  sessionLimit?: number;
  focusConversationId?: string | null;
  evidenceByConversationId?: ReadonlyMap<string, ReadonlyMap<string, TurnTelemetryEvidence>>;
  switchSignalsByConversationId?: ReadonlyMap<string, ReadonlyMap<string, TurnSwitchSignal>>;
  evidenceRevision?: number;
  calibrationExcludedConversationIds?: ReadonlySet<string>;
  routingReadEventKeys?: ReadonlySet<string>;
  catalog?: CompiledModelCatalog;
}

export interface AggregationResult {
  periods: Record<PeriodKey, PeriodSummary>;
  modelsByPeriod: Record<PeriodKey, ModelBreakdownItem[]>;
  collaborationByPeriod: Record<PeriodKey, CollaborationModeSummary[]>;
  dailyTrend: DailyTrendPoint[];
  sessions: SessionUsageItem[];
  activeSession: SessionUsageItem | null;
  activeSessionExplicit: boolean;
  routingSummary: DashboardRoutingSummary;
  baselineRevision: string;
}

function daysInMonth(year: number, monthIndex0: number): number {
  return new Date(year, monthIndex0 + 1, 0).getDate();
}

function resolveBillingMonthBounds(
  now: Date,
  billingDay: number,
  clockReferenceMs?: number | null,
): { start: Date; end: Date } | null {
  // Match Swift UsageAggregator.resolveBillingMonthBounds: billingDay outside 1...31
  // means unset (rolling 30-day window).
  if (!Number.isInteger(billingDay) || billingDay <= 0 || billingDay > 31) {
    return null;
  }

  const year = now.getFullYear();
  const month = now.getMonth(); // 0..11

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
): { elapsedDays: number; totalDays: number; elapsedDaysExact: number } {
  const totalSec = Math.max(86400, (endMs - startMs) / 1000 + 1);
  const totalDays = Math.max(1, Math.round(totalSec / 86400)) || fallbackDays;
  const elapsedMs = Math.max(0, nowMs - startMs);
  const elapsedSec = elapsedMs / 1000;
  const elapsedDays = Math.min(totalDays, Math.max(1, Math.floor(elapsedSec / 86400) + 1));
  const elapsedDaysExact = Math.min(totalDays, Math.max(0, elapsedMs / 86_400_000));
  return { elapsedDays, totalDays, elapsedDaysExact };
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
    computeProjection?: (
      estimatedCostUSD: number,
      totalTokens: number,
      geminiCostUSD: number,
    ) => {
      costUSD: number;
      tokens: number | null;
      remainingCostUSD: number;
      isRunRate: boolean;
    } | null;
  },
  catalog: CompiledModelCatalog = getActiveCatalog(),
): PeriodSummary {
  let uncached = 0;
  let cacheRead = 0;
  let output = 0;
  let thinking = 0;
  let cost = 0;
  let savings = 0;
  let geminiCost = 0;
  let geminiUncached = 0;
  const unpriced = new Set<string>();

  for (const rec of records) {
    uncached += rec.inputTokens;
    cacheRead += rec.cacheReadTokens;
    output += rec.outputTokens;
    if (typeof rec.thinkingTokens === 'number' && rec.thinkingTokens > 0) {
      thinking += rec.thinkingTokens;
    }
    const isGemini = isGeminiQuotaFamily(rec.model, catalog);
    if (isGemini) {
      geminiUncached += rec.inputTokens;
    }
    const price = priceFor(rec.model, rec.timestampMs, catalog);
    if (price) {
      const recCost = costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
      cost += recCost;
      if (isGemini) {
        geminiCost += recCost;
      }
      savings += cacheSavingsUSD(price, rec.cacheReadTokens, rec.inputTokens);
    } else {
      unpriced.add(rec.model);
    }
  }

  const totalInput = uncached + cacheRead;
  const totalTokens = totalInput + output;
  const cacheHitRate = totalInput > 0 ? cacheRead / totalInput : 0;

  const proj = meta.computeProjection ? meta.computeProjection(cost, totalTokens, geminiCost) : null;
  const projectedCostUSD =
    proj && Number.isFinite(proj.costUSD) && proj.costUSD > 0 ? proj.costUSD : null;
  const projectedTokens =
    projectedCostUSD !== null &&
    proj &&
    typeof proj.tokens === 'number' &&
    Number.isFinite(proj.tokens) &&
    proj.tokens > 0
      ? Math.round(proj.tokens)
      : null;
  const projectedRemainingCostUSD =
    projectedCostUSD !== null &&
    proj &&
    typeof proj.remainingCostUSD === 'number' &&
    Number.isFinite(proj.remainingCostUSD)
      ? Math.max(0, proj.remainingCostUSD)
      : null;

  const summary: PeriodSummary = {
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
    geminiCostUSD: geminiCost,
    geminiUncachedInputTokens: geminiUncached,
  };
  if (thinking > 0) {
    summary.thinkingTokens = thinking;
    summary.thinkingShare = output > 0 ? Math.min(1, thinking / output) : 0;
  }
  if (projectedCostUSD !== null && proj) {
    summary.projectedTokens = projectedTokens;
    summary.projectedRemainingCostUSD = projectedRemainingCostUSD;
    summary.projectionIsRunRate = proj.isRunRate;
  }
  return summary;
}

function summarizeByModel(
  records: TranscriptRecord[],
  conversationsById: Map<string, ConversationMeta> = new Map(),
  catalog: CompiledModelCatalog = getActiveCatalog(),
): ModelBreakdownItem[] {
  interface ModeBucket {
    tokens: number;
    count: number;
    costUSD: number;
    conversationIds: Set<string>;
  }

  interface Acc {
    uncached: number;
    cacheRead: number;
    output: number;
    thinking: number;
    count: number;
    costUSD: number;
    savingsUSD: number;
    anyPriced: boolean;
    byMode: Map<CollaborationMode, ModeBucket>;
  }

  const grouped = new Map<string, Acc>();
  for (const rec of records) {
    let acc = grouped.get(rec.model);
    if (!acc) {
      acc = {
        uncached: 0,
        cacheRead: 0,
        output: 0,
        thinking: 0,
        count: 0,
        costUSD: 0,
        savingsUSD: 0,
        anyPriced: false,
        byMode: new Map(),
      };
      grouped.set(rec.model, acc);
    }
    acc.uncached += rec.inputTokens;
    acc.cacheRead += rec.cacheReadTokens;
    acc.output += rec.outputTokens;
    if (typeof rec.thinkingTokens === 'number' && rec.thinkingTokens > 0) {
      acc.thinking += rec.thinkingTokens;
    }
    acc.count += 1;

    const mode: CollaborationMode = conversationsById.get(rec.conversationId)?.collaborationMode ?? 'solo';
    let modeBucket = acc.byMode.get(mode);
    if (!modeBucket) {
      modeBucket = { tokens: 0, count: 0, costUSD: 0, conversationIds: new Set() };
      acc.byMode.set(mode, modeBucket);
    }
    modeBucket.tokens += rec.inputTokens + rec.cacheReadTokens + rec.outputTokens;
    modeBucket.count += 1;
    modeBucket.conversationIds.add(rec.conversationId);

    const price = priceFor(rec.model, rec.timestampMs, catalog);
    if (price) {
      const recCost = costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
      acc.anyPriced = true;
      acc.costUSD += recCost;
      acc.savingsUSD += cacheSavingsUSD(price, rec.cacheReadTokens, rec.inputTokens);
      modeBucket.costUSD += recCost;
    }
  }

  const rows = Array.from(grouped.entries()).map(([modelId, acc]) => {
    const totalInput = acc.uncached + acc.cacheRead;
    const totalTokens = totalInput + acc.output;
    const useModeCost = acc.anyPriced && acc.costUSD > 1e-9;
    const modeWeightDenom = useModeCost ? acc.costUSD : Math.max(1, totalTokens);
    const sourceBreakdown: ModelSourceShare[] = Array.from(acc.byMode.entries())
      .map(([mode, b]) => {
        const w = useModeCost ? b.costUSD : b.tokens;
        return {
          mode,
          share: Math.min(1, Math.max(0, w / modeWeightDenom)),
          costUSD: acc.anyPriced ? b.costUSD : 0,
          totalTokens: b.tokens,
          requestCount: b.count,
          conversationCount: b.conversationIds.size,
        };
      })
      .sort((a, b) => {
        if (Math.abs(a.share - b.share) > 1e-6) return b.share - a.share;
        if (a.totalTokens !== b.totalTokens) return b.totalTokens - a.totalTokens;
        return a.mode < b.mode ? -1 : a.mode > b.mode ? 1 : 0;
      });

    const item: Omit<ModelBreakdownItem, 'share'> = {
      modelId,
      displayName: displayName(modelId),
      costUSD: acc.anyPriced ? acc.costUSD : 0,
      totalTokens,
      uncachedInputTokens: acc.uncached,
      cacheReadTokens: acc.cacheRead,
      outputTokens: acc.output,
      cacheSavingsUSD: acc.anyPriced ? acc.savingsUSD : 0,
      cacheHitRate: totalInput > 0 ? acc.cacheRead / totalInput : 0,
      requestCount: acc.count,
      isUnpriced: !acc.anyPriced,
      sourceBreakdown,
      hasNonSoloSources: sourceBreakdown.some((s) => s.mode !== 'solo'),
    };
    if (acc.thinking > 0) {
      item.thinkingTokens = acc.thinking;
      item.thinkingShare = acc.output > 0 ? Math.min(1, acc.thinking / acc.output) : 0;
    }
    return item;
  });

  rows.sort((a, b) => {
    const ca = a.isUnpriced ? -1 : a.costUSD;
    const cb = b.isUnpriced ? -1 : b.costUSD;
    if (Math.abs(ca - cb) > 1e-9) return cb - ca;
    if (a.totalTokens !== b.totalTokens) return b.totalTokens - a.totalTokens;
    return a.modelId < b.modelId ? -1 : a.modelId > b.modelId ? 1 : 0;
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

function summarizeByCollaboration(
  records: TranscriptRecord[],
  conversationsById: Map<string, ConversationMeta> = new Map(),
  catalog: CompiledModelCatalog = getActiveCatalog(),
): CollaborationModeSummary[] {
  interface Bucket {
    costUSD: number;
    totalTokens: number;
    requestCount: number;
    conversationIds: Set<string>;
  }
  const byMode = new Map<CollaborationMode, Bucket>();
  for (const rec of records) {
    const mode: CollaborationMode = conversationsById.get(rec.conversationId)?.collaborationMode ?? 'solo';
    let b = byMode.get(mode);
    if (!b) {
      b = { costUSD: 0, totalTokens: 0, requestCount: 0, conversationIds: new Set() };
      byMode.set(mode, b);
    }
    b.totalTokens += rec.inputTokens + rec.cacheReadTokens + rec.outputTokens;
    b.requestCount += 1;
    b.conversationIds.add(rec.conversationId);
    const price = priceFor(rec.model, rec.timestampMs, catalog);
    if (price) {
      b.costUSD += costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
    }
  }

  const totalCost = Array.from(byMode.values()).reduce((s, b) => s + b.costUSD, 0);
  const totalTok = Array.from(byMode.values()).reduce((s, b) => s + b.totalTokens, 0);
  const useCost = totalCost > 1e-9;

  return Array.from(byMode.entries())
    .map(([mode, b]) => ({
      mode,
      costUSD: b.costUSD,
      share: useCost ? b.costUSD / totalCost : totalTok > 0 ? b.totalTokens / totalTok : 0,
      totalTokens: b.totalTokens,
      requestCount: b.requestCount,
      conversationCount: b.conversationIds.size,
    }))
    .sort((a, b) => {
      if (Math.abs(a.share - b.share) > 1e-6) return b.share - a.share;
      if (a.totalTokens !== b.totalTokens) return b.totalTokens - a.totalTokens;
      return a.mode < b.mode ? -1 : a.mode > b.mode ? 1 : 0;
    });
}

function buildDailyTrend(
  records: TranscriptRecord[],
  now: Date,
  days = 14,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): DailyTrendPoint[] {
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
    const price = priceFor(rec.model, rec.timestampMs, catalog);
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

const MAX_SESSION_SPEED_SAMPLES = 120;

function medianSorted(sorted: number[]): number {
  const mid = Math.floor(sorted.length / 2);
  if (sorted.length % 2 === 1) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

/**
 * Computes output speed metrics focused on a single conversation.
 * Exact streaming telemetry & MAD approximate fallback rules mirror Swift
 * `UsageAggregator.estimateOutputSpeed`, scoped to one conversation's turns.
 */
export function estimateSessionOutputSpeed(
  records: TranscriptRecord[],
  nowMs: number,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): SessionOutputSpeed | null {
  const sorted = records
    .filter((rec) => rec.timestampMs <= nowMs && rec.outputTokens > 0)
    .sort((a, b) => a.timestampMs - b.timestampMs);

  if (sorted.length === 0) {
    return null;
  }

  const latest = sorted[sorted.length - 1];
  const lastResponseAgeSeconds = Math.max(0, (nowMs - latest.timestampMs) / 1000);
  const isRecentlyActive = lastResponseAgeSeconds <= 60;
  const fiveMinutesAgoMs = nowMs - 300_000;
  const latestModelName = displayName(latest.model);

  const exactRecords = sorted.filter((rec) => {
    if (typeof rec.streamingMs !== 'number' || !Number.isFinite(rec.streamingMs) || rec.streamingMs <= 0) {
      return false;
    }
    const rate = (rec.outputTokens * 1000) / rec.streamingMs;
    return Number.isFinite(rate) && rate > 0;
  });

  const meetsExactThreshold =
    exactRecords.length >= 3 ||
    (exactRecords.length > 0 && exactRecords.length * 2 >= sorted.length);

  if (meetsExactThreshold) {
    let totalTokensAll = 0;
    let totalMsAll = 0;
    let totalTokens5m = 0;
    let totalMs5m = 0;
    let ttftSum = 0;
    let ttftCount = 0;

    for (const rec of exactRecords) {
      const ms = rec.streamingMs as number;
      totalTokensAll += rec.outputTokens;
      totalMsAll += ms;
      if (rec.timestampMs >= fiveMinutesAgoMs) {
        totalTokens5m += rec.outputTokens;
        totalMs5m += ms;
      }
      if (typeof rec.ttftMs === 'number' && Number.isFinite(rec.ttftMs) && rec.ttftMs >= 0) {
        ttftSum += rec.ttftMs;
        ttftCount += 1;
      }
    }

    const recentSlice =
      exactRecords.length > MAX_SESSION_SPEED_SAMPLES
        ? exactRecords.slice(-MAX_SESSION_SPEED_SAMPLES)
        : exactRecords;

    const samples: OutputSpeedSample[] = recentSlice.map((rec, idx) => {
      const ms = rec.streamingMs as number;
      const rate = (rec.outputTokens * 1000) / ms;
      const sample: OutputSpeedSample = {
        id: idx,
        timestampMs: rec.timestampMs,
        tokensPerSec: Math.round(rate * 10) / 10,
        outputTokens: rec.outputTokens,
        modelDisplayName: displayName(rec.model),
        isExact: true,
      };
      if (typeof rec.ttftMs === 'number' && Number.isFinite(rec.ttftMs) && rec.ttftMs >= 0) {
        sample.ttftMs = Math.round(rec.ttftMs);
      }
      return sample;
    });

    const recent5mTokPerSec = totalMs5m > 0 ? (totalTokens5m * 1000) / totalMs5m : null;
    const sessionTokPerSec = totalMsAll > 0 ? (totalTokensAll * 1000) / totalMsAll : null;
    const displayTokPerSec = recent5mTokPerSec ?? sessionTokPerSec;
    const averageTtftMs = ttftCount > 0 ? ttftSum / ttftCount : null;

    return {
      recent5mTokPerSec,
      sessionTokPerSec,
      displayTokPerSec,
      replyCount: exactRecords.length,
      latestModelName,
      samples,
      isRecentlyActive,
      lastResponseAgeSeconds,
      isExact: true,
      averageTtftMs,
      exactSampleCount: exactRecords.length,
    };
  }

  interface RawSpeedSample {
    timestampMs: number;
    rate: number;
    outputTokens: number;
    modelKey: string;
    modelDisplayName: string;
  }

  const rawSamples: RawSpeedSample[] = [];
  for (let i = 0; i < sorted.length; i += 1) {
    const rec = sorted[i];
    const dt =
      i > 0
        ? (rec.timestampMs - sorted[i - 1].timestampMs) / 1000
        : Math.max(3.0, rec.outputTokens / 45.0);
    if (dt < 2.0 || dt > 90.0) continue;
    const rate = rec.outputTokens / dt;
    if (!Number.isFinite(rate) || rate < 1.0 || rate > 400.0) continue;
    rawSamples.push({
      timestampMs: rec.timestampMs,
      rate,
      outputTokens: rec.outputTokens,
      modelKey: normalizePricingKey(rec.model, catalog),
      modelDisplayName: displayName(rec.model),
    });
  }

  if (rawSamples.length === 0) {
    return null;
  }

  const byModel = new Map<string, number[]>();
  for (const item of rawSamples) {
    let list = byModel.get(item.modelKey);
    if (!list) {
      list = [];
      byModel.set(item.modelKey, list);
    }
    list.push(item.rate);
  }

  const modelUpperBound = new Map<string, number>();
  for (const [modelKey, rates] of byModel.entries()) {
    if (rates.length < 5) continue;
    const sortedRates = rates.slice().sort((a, b) => a - b);
    const med = medianSorted(sortedRates);
    const deviations = sortedRates.map((r) => Math.abs(r - med)).sort((a, b) => a - b);
    const mad = medianSorted(deviations);
    modelUpperBound.set(modelKey, Math.max(8.0 * med, med + 12.0 * mad));
  }

  const kept: RawSpeedSample[] = [];
  for (const item of rawSamples) {
    const bound = modelUpperBound.get(item.modelKey);
    if (bound !== undefined && item.rate > bound) continue;
    kept.push(item);
  }

  if (kept.length === 0) {
    return null;
  }

  let sumAll = 0;
  let sum5m = 0;
  let count5m = 0;
  for (const item of kept) {
    sumAll += item.rate;
    if (item.timestampMs >= fiveMinutesAgoMs) {
      sum5m += item.rate;
      count5m += 1;
    }
  }

  const recent5mTokPerSec = count5m > 0 ? sum5m / count5m : null;
  const sessionTokPerSec = sumAll / kept.length;
  const displayTokPerSec = recent5mTokPerSec ?? sessionTokPerSec;

  const recentSlice =
    kept.length > MAX_SESSION_SPEED_SAMPLES ? kept.slice(-MAX_SESSION_SPEED_SAMPLES) : kept;
  const samples: OutputSpeedSample[] = recentSlice.map((item, idx) => ({
    id: idx,
    timestampMs: item.timestampMs,
    tokensPerSec: Math.round(item.rate * 10) / 10,
    outputTokens: item.outputTokens,
    modelDisplayName: item.modelDisplayName,
    isExact: false,
  }));

  return {
    recent5mTokPerSec,
    sessionTokPerSec,
    displayTokPerSec,
    replyCount: kept.length,
    latestModelName,
    samples,
    isRecentlyActive,
    lastResponseAgeSeconds,
    isExact: false,
    averageTtftMs: null,
    exactSampleCount: 0,
  };
}

function buildSessions(
  records: TranscriptRecord[],
  nowMs: number,
  conversationsById: Map<string, ConversationMeta>,
  sourcesByConversationId: Map<string, SessionSource>,
  sourceLabelsByConversationId: Map<string, string>,
  snapshotConversationId: string | null,
  snapshotConversationTitle: string | null,
  sessionLimit: number,
  focusConversationId: string | null,
  baselineIndex: ModelBaselineIndex,
  evidenceByConversationId?: ReadonlyMap<string, ReadonlyMap<string, TurnTelemetryEvidence>>,
  evidenceRevision?: number,
  switchSignalsByConversationId?: ReadonlyMap<string, ReadonlyMap<string, TurnSwitchSignal>>,
  routingReadEventKeys?: ReadonlySet<string>,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): {
  sessions: SessionUsageItem[];
  activeSession: SessionUsageItem | null;
  activeSessionExplicit: boolean;
  routingSummary: DashboardRoutingSummary;
} {
  interface SessionAcc {
    records: TranscriptRecord[];
    uncached: number;
    cacheRead: number;
    output: number;
    thinking: number;
    costUSD: number;
    uncachedInputCostUSD: number;
    outputCostUSD: number;
    cacheReadCostUSD: number;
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
        records: [],
        uncached: 0,
        cacheRead: 0,
        output: 0,
        thinking: 0,
        costUSD: 0,
        uncachedInputCostUSD: 0,
        outputCostUSD: 0,
        cacheReadCostUSD: 0,
        savingsUSD: 0,
        turnCount: 0,
        lastUpdatedMs: 0,
        modelCostOrTokens: new Map(),
        latestModel: rec.model,
      };
      byConv.set(rec.conversationId, acc);
    }
    acc.records.push(rec);
    acc.uncached += rec.inputTokens;
    acc.cacheRead += rec.cacheReadTokens;
    acc.output += rec.outputTokens;
    if (typeof rec.thinkingTokens === 'number' && rec.thinkingTokens > 0) {
      acc.thinking += rec.thinkingTokens;
    }
    acc.turnCount += 1;
    if (rec.timestampMs >= acc.lastUpdatedMs) {
      acc.lastUpdatedMs = rec.timestampMs;
      acc.latestModel = rec.model;
    }

    const price = priceFor(rec.model, rec.timestampMs, catalog);
    let weight = rec.inputTokens + rec.cacheReadTokens + rec.outputTokens;
    if (price) {
      const rates = effectiveRates(price, rec.inputTokens + rec.cacheReadTokens);
      const inCost = (rec.inputTokens * rates.input) / 1_000_000;
      const cacheCost = (rec.cacheReadTokens * rates.cacheRead) / 1_000_000;
      const outCost = (rec.outputTokens * rates.output) / 1_000_000;
      const c = inCost + cacheCost + outCost;
      const s = cacheSavingsUSD(price, rec.cacheReadTokens, rec.inputTokens);
      acc.uncachedInputCostUSD += inCost;
      acc.cacheReadCostUSD += cacheCost;
      acc.outputCostUSD += outCost;
      acc.costUSD += c;
      acc.savingsUSD += s;
      weight = c > 0 ? c * 1_000_000 : weight;
    }
    acc.modelCostOrTokens.set(rec.model, (acc.modelCostOrTokens.get(rec.model) ?? 0) + weight);
  }

  const routingByConv = new Map<string, SessionRoutingAnalysis>();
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

    const analysis = analyzeSessionRouting({
      conversationId,
      records: acc.records,
      evidenceByKey: evidenceByConversationId?.get(conversationId),
      switchSignalsByKey: switchSignalsByConversationId?.get(conversationId),
      baselineIndex,
      knownEnums: catalog.modelEnums,
      evidenceRevision,
      catalog,
    });
    routingByConv.set(conversationId, analysis);
    const projectedHealth = applySessionRoutingReadKeys(
      conversationId,
      analysis,
      routingReadEventKeys,
    );

    const source = sourcesByConversationId.get(conversationId) ?? meta?.source;
    const sourceLabel = sourceLabelsByConversationId.get(conversationId) ?? meta?.sourceLabel;
    const collaborationMode: CollaborationMode = meta?.collaborationMode ?? 'solo';
    const rootConversationId = meta?.rootConversationId ?? conversationId;
    const item: SessionUsageItem = {
      conversationId,
      shortId,
      title,
      ...(source ? { source } : {}),
      ...((source === 'external' || source === 'cli') && sourceLabel ? { sourceLabel } : {}),
      primaryModel,
      displayModel: displayName(primaryModel),
      estimatedCostUSD: acc.costUSD,
      uncachedInputCostUSD: acc.uncachedInputCostUSD,
      outputCostUSD: acc.outputCostUSD,
      cacheReadCostUSD: acc.cacheReadCostUSD,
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
      collaborationMode,
      ...(meta?.agentName ? { agentName: meta.agentName } : {}),
      ...(meta?.parentConversationId ? { parentConversationId: meta.parentConversationId } : {}),
      rootConversationId,
      routingHealth: projectedHealth,
    };
    if (acc.thinking > 0) {
      item.thinkingTokens = acc.thinking;
      item.thinkingShare = acc.output > 0 ? Math.min(1, acc.thinking / acc.output) : 0;
    }
    return item;
  });

  // Attach child sessions to their top-level root session and compute subtree totals + model drift.
  const sessionById = new Map<string, SessionUsageItem>();
  for (const s of allSessions) {
    sessionById.set(s.conversationId, s);
  }
  const childrenByRoot = new Map<string, SessionUsageItem[]>();
  const attachedChildIds = new Set<string>();
  for (const s of allSessions) {
    const rootId = s.rootConversationId ?? s.conversationId;
    if (rootId !== s.conversationId && sessionById.has(rootId)) {
      let list = childrenByRoot.get(rootId);
      if (!list) {
        list = [];
        childrenByRoot.set(rootId, list);
      }
      list.push(s);
      attachedChildIds.add(s.conversationId);
    }
  }

  for (const [rootId, children] of childrenByRoot.entries()) {
    const root = sessionById.get(rootId);
    if (!root || children.length === 0) continue;
    children.sort((a, b) => {
      if (Math.abs(a.estimatedCostUSD - b.estimatedCostUSD) > 1e-6) {
        return b.estimatedCostUSD - a.estimatedCostUSD;
      }
      return b.totalTokens - a.totalTokens;
    });

    const childItems: SessionChildItem[] = children.map((c) => ({
      conversationId: c.conversationId,
      shortId: c.shortId,
      title: c.title,
      agentName: c.agentName ?? '',
      mode: c.collaborationMode ?? 'subagent',
      primaryModel: c.primaryModel,
      displayModel: c.displayModel,
      estimatedCostUSD: c.estimatedCostUSD,
      uncachedInputCostUSD: c.uncachedInputCostUSD,
      outputCostUSD: c.outputCostUSD,
      cacheReadCostUSD: c.cacheReadCostUSD,
      cacheSavingsUSD: c.cacheSavingsUSD,
      uncachedInputTokens: c.uncachedInputTokens,
      cacheReadTokens: c.cacheReadTokens,
      outputTokens: c.outputTokens,
      ...(typeof c.thinkingTokens === 'number' ? { thinkingTokens: c.thinkingTokens } : {}),
      ...(typeof c.thinkingShare === 'number' ? { thinkingShare: c.thinkingShare } : {}),
      cacheHitRate: c.cacheHitRate,
      totalTokens: c.totalTokens,
      turnCount: c.turnCount,
      lastUpdatedAt: c.lastUpdatedAt,
      isRunning: c.isRunning,
      ...(c.routingHealth ? { routingHealth: c.routingHealth } : {}),
    }));

    const modeTokens = new Map<CollaborationMode, number>();
    const modelTokens = new Map<string, number>();
    let subtreeCost = root.estimatedCostUSD;
    let subtreeTokens = root.totalTokens;
    let subtreeTurns = root.turnCount;
    let subtreeLastUpdatedAt = root.lastUpdatedAt;

    for (const c of children) {
      subtreeCost += c.estimatedCostUSD;
      subtreeTokens += c.totalTokens;
      subtreeTurns += c.turnCount;
      if (c.lastUpdatedAt > subtreeLastUpdatedAt) {
        subtreeLastUpdatedAt = c.lastUpdatedAt;
      }
      const cm: CollaborationMode = c.collaborationMode ?? 'subagent';
      modeTokens.set(cm, (modeTokens.get(cm) ?? 0) + Math.max(1, c.totalTokens));
      modelTokens.set(c.primaryModel, (modelTokens.get(c.primaryModel) ?? 0) + Math.max(1, c.totalTokens));
    }

    let dominantChildMode: CollaborationMode = 'subagent';
    let bestModeTok = -1;
    for (const [m, t] of modeTokens.entries()) {
      if (t > bestModeTok) {
        bestModeTok = t;
        dominantChildMode = m;
      }
    }

    let childPrimaryModel = children[0].primaryModel;
    let bestModelTok = -1;
    for (const [m, t] of modelTokens.entries()) {
      if (t > bestModelTok) {
        bestModelTok = t;
        childPrimaryModel = m;
      }
    }

    const parentKey = normalizePricingKey(root.primaryModel, catalog);
    const childKey = normalizePricingKey(childPrimaryModel, catalog);
    const hasModelDrift = Boolean(parentKey && childKey && parentKey !== childKey);

    root.childSessions = childItems;
    root.subtreeEstimatedCostUSD = subtreeCost;
    root.subtreeTotalTokens = subtreeTokens;
    root.subtreeTurnCount = subtreeTurns;
    root.subtreeLastUpdatedAt = subtreeLastUpdatedAt;
    root.dominantChildMode = dominantChildMode;
    root.childPrimaryModel = childPrimaryModel;
    root.childPrimaryDisplayModel = displayName(childPrimaryModel);
    root.hasModelDrift = hasModelDrift;
  }

  allSessions.sort((a, b) => {
    const cmp = b.lastUpdatedAt.localeCompare(a.lastUpdatedAt);
    if (cmp !== 0) return cmp;
    return b.estimatedCostUSD - a.estimatedCostUSD;
  });

  const rootOrOrphanSessions = allSessions
    .filter((s) => !attachedChildIds.has(s.conversationId))
    .sort((a, b) => {
      const aTime = a.subtreeLastUpdatedAt ?? a.lastUpdatedAt;
      const bTime = b.subtreeLastUpdatedAt ?? b.lastUpdatedAt;
      const cmp = bTime.localeCompare(aTime);
      if (cmp !== 0) return cmp;
      const aCost = a.subtreeEstimatedCostUSD ?? a.estimatedCostUSD;
      const bCost = b.subtreeEstimatedCostUSD ?? b.estimatedCostUSD;
      return bCost - aCost;
    });

  let activeSession: SessionUsageItem | null = null;
  let activeSessionExplicit = false;
  if (focusConversationId) {
    const needle = focusConversationId
      .trim()
      .replace(/^conversation:\/\//i, '')
      .toLowerCase();
    if (needle) {
      activeSession =
        allSessions.find((s) => s.conversationId.toLowerCase() === needle) ??
        allSessions.find((s) => s.conversationId.toLowerCase().startsWith(needle)) ??
        allSessions.find((s) => s.title.toLowerCase().includes(needle)) ??
        null;
      if (activeSession) {
        activeSessionExplicit = true;
      }
    }
  }
  if (!activeSession) {
    const topLevelSessions = rootOrOrphanSessions.filter((s) => {
      const meta = conversationsById.get(s.conversationId);
      return (meta?.nestingDepth ?? 0) === 0;
    });
    const DESKTOP_RECENT_PREFERENCE_MS = 2 * 3600 * 1000;
    const isSubtreeRunning = (s: SessionUsageItem): boolean =>
      s.isRunning || Boolean(s.childSessions?.some((c) => c.isRunning));
    const isRecentDesktop = (s: SessionUsageItem): boolean => {
      if (s.source !== 'desktop') return false;
      const subtreeMs = s.subtreeLastUpdatedAt ? Date.parse(s.subtreeLastUpdatedAt) : NaN;
      const ownMs = byConv.get(s.conversationId)?.lastUpdatedMs ?? Date.parse(s.lastUpdatedAt);
      const updatedMs = Number.isFinite(subtreeMs)
        ? Number.isFinite(ownMs)
          ? Math.max(ownMs, subtreeMs)
          : subtreeMs
        : ownMs;
      return Number.isFinite(updatedMs) && nowMs - updatedMs <= DESKTOP_RECENT_PREFERENCE_MS;
    };
    const snapshotSession = snapshotConversationId
      ? (allSessions.find((s) => s.conversationId === snapshotConversationId) ?? null)
      : null;

    // Prefer Desktop running -> recently active Desktop (within 2h, including derived/subagent children)
    // so background CLI scripts do not hijack the Desktop side pane, while CLI-only users still auto-follow live CLI runs.
    activeSession =
      topLevelSessions.find((s) => s.source === 'desktop' && isSubtreeRunning(s)) ??
      topLevelSessions.find((s) => isRecentDesktop(s)) ??
      topLevelSessions.find((s) => isSubtreeRunning(s)) ??
      snapshotSession ??
      topLevelSessions[0] ??
      rootOrOrphanSessions.find((s) => s.source === 'desktop' && isSubtreeRunning(s)) ??
      rootOrOrphanSessions.find((s) => isSubtreeRunning(s)) ??
      rootOrOrphanSessions[0] ??
      allSessions.find((s) => s.isRunning) ??
      allSessions[0] ??
      null;
  }

  const limited = rootOrOrphanSessions.slice(0, Math.max(1, sessionLimit));
  if (activeSession && !limited.some((s) => s.conversationId === activeSession!.conversationId)) {
    limited.unshift(activeSession);
  }

  for (const session of limited) {
    const convRecords = byConv.get(session.conversationId)?.records;
    if (convRecords && convRecords.length > 0) {
      const speed = estimateSessionOutputSpeed(convRecords, nowMs, catalog);
      if (speed) {
        session.outputSpeed = speed;
      }
      const details = buildSessionRequestItems(
        convRecords,
        routingByConv.get(session.conversationId),
        catalog,
      );
      if (details.contextSummary) {
        session.contextSummary = details.contextSummary;
      }
      if (details.peakRequest) {
        session.peakRequest = details.peakRequest;
      }
    }
    for (const child of session.childSessions ?? []) {
      const childRecords = byConv.get(child.conversationId)?.records;
      if (childRecords && childRecords.length > 0) {
        const childSpeed = estimateSessionOutputSpeed(childRecords, nowMs, catalog);
        if (childSpeed) {
          child.outputSpeed = childSpeed;
        }
        const childDetails = buildSessionRequestItems(
          childRecords,
          routingByConv.get(child.conversationId),
          catalog,
        );
        if (childDetails.contextSummary) {
          child.contextSummary = childDetails.contextSummary;
        }
        if (childDetails.peakRequest) {
          child.peakRequest = childDetails.peakRequest;
        }
      }
    }
  }

  const routingSummary = summarizeDashboardRouting(
    allSessions.map((s) => ({
      conversationId: s.conversationId,
      title: s.title,
      lastUpdatedMs: byConv.get(s.conversationId)?.lastUpdatedMs ?? 0,
      health: s.routingHealth,
    })),
    nowMs,
  );

  return { sessions: limited, activeSession, activeSessionExplicit, routingSummary };
}

export function aggregateUsage(input: AggregationInput): AggregationResult {
  const activeCatalog = input.catalog ?? getActiveCatalog();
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

  const WEEK_MS = 7 * 86_400 * 1000;
  let weekStartMs: number;
  let weekEndMs: number;
  if (
    typeof input.officialWeeklyResetMs === 'number' &&
    Number.isFinite(input.officialWeeklyResetMs) &&
    input.officialWeeklyResetMs > 0
  ) {
    let nextResetMs = input.officialWeeklyResetMs;
    if (nextResetMs <= nowMs) {
      const weeksToAdvance = Math.floor((nowMs - nextResetMs) / WEEK_MS) + 1;
      nextResetMs += weeksToAdvance * WEEK_MS;
      while (nextResetMs <= nowMs) {
        nextResetMs += WEEK_MS;
      }
    }
    weekStartMs = nextResetMs - WEEK_MS;
    weekEndMs = nextResetMs - 1000;
  } else {
    weekStartMs = nowMs - WEEK_MS;
    weekEndMs = nowMs;
  }

  const monthBounds = resolveBillingMonthBounds(
    now,
    input.billingDay,
    input.officialWeeklyResetMs,
  );
  const monthStartMs = monthBounds
    ? monthBounds.start.getTime()
    : nowMs - 30 * 86400 * 1000;
  const monthEndMs = monthBounds ? monthBounds.end.getTime() : nowMs;

  const trailing7dStartMs = nowMs - WEEK_MS;
  let trailing7dCostUSD = 0;
  let trailing7dTokens = 0;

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
    if (rec.timestampMs >= monthStartMs) recordsMonth.push(rec);
    if (rec.timestampMs >= trailing7dStartMs) {
      trailing7dTokens += rec.inputTokens + rec.cacheReadTokens + rec.outputTokens;
      const price = priceFor(rec.model, rec.timestampMs, activeCatalog);
      if (price) {
        trailing7dCostUSD += costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens);
      }
    }
  }

  const weekDays = computeElapsedAndTotalDays(weekStartMs, weekEndMs, nowMs, 7);
  const monthDays = monthBounds
    ? computeElapsedAndTotalDays(monthStartMs, monthEndMs, nowMs, 30)
    : { elapsedDays: 30, totalDays: 30, elapsedDaysExact: 30 };
  const allDays = earliestMs !== null
    ? computeElapsedAndTotalDays(earliestMs, nowMs, nowMs, 1)
    : { elapsedDays: 1, totalDays: 1, elapsedDaysExact: 1 };

  const fiveHourFraction =
    input.officialFiveHourResetMs && input.officialFiveHourResetMs > nowMs
      ? Math.max(0, Math.min(1, (nowMs - fiveHourStartMs) / (5 * 3600 * 1000)))
      : null;

  const fullWeekCostUSD =
    typeof input.savedFullWeekCostUSD === 'number' &&
    Number.isFinite(input.savedFullWeekCostUSD) &&
    input.savedFullWeekCostUSD > 0
      ? input.savedFullWeekCostUSD
      : null;
  const fullWeekTokens =
    typeof input.savedFullWeekTokens === 'number' &&
    Number.isFinite(input.savedFullWeekTokens) &&
    input.savedFullWeekTokens > 0
      ? input.savedFullWeekTokens
      : null;

  const hasFreshOfficialWeekly =
    typeof input.officialWeeklyUsedFraction === 'number' &&
    Number.isFinite(input.officialWeeklyUsedFraction) &&
    input.officialWeeklyUsedFraction >= 0 &&
    input.officialWeeklyUsedFraction <= 1 &&
    !input.officialQuotaIsStale &&
    !input.officialWeeklyResetElapsed;

  const calibrationWeekGeminiCostUSD =
    input.calibrationExcludedConversationIds && input.calibrationExcludedConversationIds.size > 0
      ? recordsWeek.reduce((acc, rec) => {
          if (input.calibrationExcludedConversationIds!.has(rec.conversationId)) return acc;
          if (!isGeminiQuotaFamily(rec.model, activeCatalog)) return acc;
          const price = priceFor(rec.model, rec.timestampMs, activeCatalog);
          return price
            ? acc + costUSD(price, rec.inputTokens, rec.cacheReadTokens, rec.outputTokens)
            : acc;
        }, 0)
      : null;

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
      computeProjection: (cost, tok) => {
        if (fiveHourFraction !== null && fiveHourFraction > 0.05 && fiveHourFraction < 1 && cost > 0) {
          const projCost = cost / fiveHourFraction;
          return {
            costUSD: projCost,
            tokens: tok / fiveHourFraction,
            remainingCostUSD: Math.max(0, projCost - cost),
            isRunRate: true,
          };
        }
        return null;
      },
    }, activeCatalog),
    today: summarizeRecords('today', recordsToday, {
      labelZh: '今日',
      labelEn: 'Today',
      periodRangeZh: formatMonthDay(now, true),
      periodRangeEn: formatMonthDay(now, false),
      elapsedDays: 1,
      totalDays: 1,
    }, activeCatalog),
    week: summarizeRecords('week', recordsWeek, {
      labelZh: '本周',
      labelEn: 'This Week',
      periodRangeZh: `${formatPeriodDateTime(new Date(weekStartMs), true)} – ${formatPeriodDateTime(new Date(weekEndMs), true)}`,
      periodRangeEn: `${formatPeriodDateTime(new Date(weekStartMs), false)} – ${formatPeriodDateTime(new Date(weekEndMs), false)}`,
      elapsedDays: weekDays.elapsedDays,
      totalDays: weekDays.totalDays,
      computeProjection: (cost, tok, weekGeminiCostUSD) => {
        if (fullWeekCostUSD !== null) {
          const calWeekGeminiCost = calibrationWeekGeminiCostUSD ?? weekGeminiCostUSD;
          const remainingCostUSD = hasFreshOfficialWeekly
            ? Math.max(0, (1 - (input.officialWeeklyUsedFraction as number)) * fullWeekCostUSD)
            : Math.max(0, fullWeekCostUSD - calWeekGeminiCost);
          return {
            costUSD: fullWeekCostUSD,
            tokens: fullWeekTokens,
            remainingCostUSD,
            isRunRate: false,
          };
        }
        if (cost > 0) {
          const denom = Math.max(weekDays.elapsedDaysExact, 1);
          const scale = weekDays.totalDays / denom;
          const projCost = cost * scale;
          return {
            costUSD: projCost,
            tokens: tok * scale,
            remainingCostUSD: Math.max(0, projCost - cost),
            isRunRate: true,
          };
        }
        return null;
      },
    }, activeCatalog),
    month: summarizeRecords('month', recordsMonth, {
      labelZh: monthBounds ? '本月周期' : '近 30 天',
      labelEn: monthBounds ? 'Billing Cycle' : 'Last 30 Days',
      periodRangeZh: `${formatPeriodDateTime(new Date(monthStartMs), true)} – ${formatPeriodDateTime(new Date(monthEndMs), true)}`,
      periodRangeEn: `${formatPeriodDateTime(new Date(monthStartMs), false)} – ${formatPeriodDateTime(new Date(monthEndMs), false)}`,
      elapsedDays: monthDays.elapsedDays,
      totalDays: monthDays.totalDays,
      computeProjection: (cost, tok) => {
        if (monthBounds === null) return null;
        const elapsed = monthDays.elapsedDaysExact;
        const total = monthDays.totalDays;
        const remDays = Math.max(0, total - elapsed);
        if (elapsed >= 3) {
          if (!(cost > 0)) return null;
          const dailyCost = cost / elapsed;
          const dailyTok = tok / elapsed;
          const projCost = dailyCost * total;
          return {
            costUSD: projCost,
            tokens: dailyTok * total,
            remainingCostUSD: Math.max(0, projCost - cost),
            isRunRate: true,
          };
        }
        if (trailing7dCostUSD > 0) {
          const dailyCost = trailing7dCostUSD / 7;
          const dailyTok = trailing7dTokens / 7;
          const projCost = cost + dailyCost * remDays;
          return {
            costUSD: projCost,
            tokens: tok + dailyTok * remDays,
            remainingCostUSD: Math.max(0, projCost - cost),
            isRunRate: true,
          };
        }
        if (cost > 0) {
          const denom = Math.max(elapsed, 1);
          const scale = total / denom;
          const projCost = cost * scale;
          return {
            costUSD: projCost,
            tokens: tok * scale,
            remainingCostUSD: Math.max(0, projCost - cost),
            isRunRate: true,
          };
        }
        return null;
      },
    }, activeCatalog),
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
    }, activeCatalog),
  };

  const convMap = input.conversationsById ?? new Map();
  const modelsByPeriod: Record<PeriodKey, ModelBreakdownItem[]> = {
    '5h': summarizeByModel(records5h, convMap, activeCatalog),
    today: summarizeByModel(recordsToday, convMap, activeCatalog),
    week: summarizeByModel(recordsWeek, convMap, activeCatalog),
    month: summarizeByModel(recordsMonth, convMap, activeCatalog),
    all: summarizeByModel(input.records, convMap, activeCatalog),
  };

  const collaborationByPeriod: Record<PeriodKey, CollaborationModeSummary[]> = {
    '5h': summarizeByCollaboration(records5h, convMap, activeCatalog),
    today: summarizeByCollaboration(recordsToday, convMap, activeCatalog),
    week: summarizeByCollaboration(recordsWeek, convMap, activeCatalog),
    month: summarizeByCollaboration(recordsMonth, convMap, activeCatalog),
    all: summarizeByCollaboration(input.records, convMap, activeCatalog),
  };

  const dailyTrend = buildDailyTrend(input.records, now, 14, activeCatalog);
  const baselineIndex = buildModelBaselineIndex(
    input.records,
    nowMs,
    input.evidenceByConversationId,
    activeCatalog.modelEnums,
    activeCatalog,
  );
  const { sessions, activeSession, activeSessionExplicit, routingSummary } = buildSessions(
    input.records,
    nowMs,
    convMap,
    input.sourcesByConversationId ?? new Map(),
    input.sourceLabelsByConversationId ?? new Map(),
    input.snapshotConversationId ?? null,
    input.snapshotConversationTitle ?? null,
    input.sessionLimit ?? 30,
    input.focusConversationId ?? null,
    baselineIndex,
    input.evidenceByConversationId,
    input.evidenceRevision,
    input.switchSignalsByConversationId,
    input.routingReadEventKeys,
    activeCatalog,
  );

  return {
    periods,
    modelsByPeriod,
    collaborationByPeriod,
    dailyTrend,
    sessions,
    activeSession,
    activeSessionExplicit,
    routingSummary,
    baselineRevision: baselineIndex.revision,
  };
}
