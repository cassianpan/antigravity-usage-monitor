import type {
  SessionContextSummary,
  SessionPeakRequestSummary,
  SessionRequestItem,
  SessionRoutingHealth,
  TranscriptRecord,
} from '../shared/types.ts';
import { getActiveCatalog, type CompiledModelCatalog } from './catalogStore.ts';
import type { SessionRoutingAnalysis } from './routingAnomaly.ts';
import {
  cacheSavingsUSD,
  costUSD,
  displayName,
  isGeminiQuotaFamily,
  normalizePricingKey,
  priceFor,
} from './pricing.ts';

const DEFAULT_CONTEXT_WINDOW_TOKENS = 1_000_000;
const UPSCALE_WINDOW_TIERS = [1_000_000, 2_000_000, 4_000_000, 8_000_000] as const;

const COMPACTION_MIN_PREV_TOKENS = 60_000;
const COMPACTION_MIN_DROP_TOKENS = 35_000;

export interface CompactionEvent {
  fromTokens: number;
  toTokens: number;
}

export interface SessionDetailsBuildResult {
  items: SessionRequestItem[];
  contextSummary: SessionContextSummary | undefined;
  peakRequest: SessionPeakRequestSummary | undefined;
  totalCostUSD: number;
  compactionCount: number;
  peakTurnIndex: number | null;
  routingSummary?: SessionRoutingHealth;
}

function nonNegInt(value: number | undefined): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) return 0;
  return Math.trunc(value);
}

/**
 * Resolves the base context window for a model and auto-scales up to the next
 * standard tier if `observedMaxTokens` exceeds the base window.
 */
export function contextWindowForModel(
  modelId: string,
  observedMaxTokens?: number,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): number {
  const key = normalizePricingKey(modelId, catalog);
  let base = DEFAULT_CONTEXT_WINDOW_TOKENS;

  if (key) {
    const tokens = new Set<string>(key.split(' ').filter(Boolean));
    if (tokens.has('claude')) {
      if (tokens.has('haiku')) {
        base = 200_000;
      } else if (tokens.has('5.5') && (tokens.has('opus') || tokens.has('sonnet'))) {
        base = 1_000_000;
      } else {
        let isLegacyClaude = false;
        let isFivePlus = false;
        for (const tok of tokens) {
          if (tok === '3' || tok.startsWith('3.') || tok === '4' || tok.startsWith('4.')) {
            isLegacyClaude = true;
          } else if (tok === '5' || tok.startsWith('5.')) {
            isFivePlus = true;
          }
        }
        base = isLegacyClaude || !isFivePlus ? 200_000 : 1_000_000;
      }
    } else if (key === 'gpt 5' || key.startsWith('gpt 5 ') || key.startsWith('gpt 5.')) {
      base = 400_000;
    } else if (key === 'gpt 4.1' || key.startsWith('gpt 4.1 ')) {
      base = 1_000_000;
    } else if (
      key === 'gpt 4o' ||
      key.startsWith('gpt 4o ') ||
      key === 'o1' ||
      key.startsWith('o1 ') ||
      key === 'o3' ||
      key.startsWith('o3 ') ||
      key === 'o4' ||
      key.startsWith('o4 ')
    ) {
      base = 200_000;
    } else if (isGeminiQuotaFamily(modelId, catalog)) {
      base = 1_000_000;
    }
  }

  if (
    typeof observedMaxTokens === 'number' &&
    Number.isFinite(observedMaxTokens) &&
    observedMaxTokens > base
  ) {
    for (const tier of UPSCALE_WINDOW_TIERS) {
      if (tier > base && tier >= observedMaxTokens) {
        return tier;
      }
    }
    return Math.ceil(observedMaxTokens / 1_000_000) * 1_000_000;
  }

  return base;
}

/**
 * Stably sorts session transcript records by `timestampMs` ascending without mutating input.
 */
export function sortSessionRecordsChronologically(
  records: TranscriptRecord[],
): TranscriptRecord[] {
  return records
    .map((rec, index) => ({ rec, index }))
    .sort((a, b) => {
      if (a.rec.timestampMs !== b.rec.timestampMs) {
        return a.rec.timestampMs - b.rec.timestampMs;
      }
      return a.index - b.index;
    })
    .map((entry) => entry.rec);
}

/**
 * Detects context compaction drops across chronologically sorted turns.
 * Keys in the returned Map are 1-based `turnIndex` values.
 */
export function detectContextCompactions(
  chronologicalRecords: TranscriptRecord[],
): Map<number, CompactionEvent> {
  const events = new Map<number, CompactionEvent>();
  const n = chronologicalRecords.length;
  if (n < 2) return events;

  const promptTokens = chronologicalRecords.map(
    (rec) => nonNegInt(rec.inputTokens) + nonNegInt(rec.cacheReadTokens),
  );

  for (let i = 1; i < n; i += 1) {
    const prev = promptTokens[i - 1];
    const cur = promptTokens[i];
    const next = i + 1 < n ? promptTokens[i + 1] : cur;

    if (
      prev >= COMPACTION_MIN_PREV_TOKENS &&
      prev - cur >= COMPACTION_MIN_DROP_TOKENS &&
      cur * 100 <= prev * 70 &&
      next * 100 <= prev * 85
    ) {
      events.set(i + 1, { fromTokens: prev, toTokens: cur });
    }
  }

  return events;
}

/**
 * Builds per-turn request items, latest context summary, and peak request summary
 * from purely numeric transcript metadata (strictly no prompts, replies, or paths).
 */
export function buildSessionRequestItems(
  records: TranscriptRecord[],
  routingAnalysis?: SessionRoutingAnalysis,
  catalog: CompiledModelCatalog = getActiveCatalog(),
): SessionDetailsBuildResult {
  if (records.length === 0) {
    return {
      items: [],
      contextSummary: undefined,
      peakRequest: undefined,
      totalCostUSD: 0,
      compactionCount: 0,
      peakTurnIndex: null,
      ...(routingAnalysis ? { routingSummary: routingAnalysis.health } : {}),
    };
  }

  const ordered = sortSessionRecordsChronologically(records);
  const compactions = detectContextCompactions(ordered);

  const items: SessionRequestItem[] = [];
  let totalCostUSD = 0;
  let peakContextTokens = 0;

  for (let i = 0; i < ordered.length; i += 1) {
    const rec = ordered[i];
    const turnIndex = i + 1;
    const uncachedInputTokens = nonNegInt(rec.inputTokens);
    const cacheReadTokens = nonNegInt(rec.cacheReadTokens);
    const outputTokens = nonNegInt(rec.outputTokens);
    const thinkingTokens =
      typeof rec.thinkingTokens === 'number' &&
      Number.isFinite(rec.thinkingTokens) &&
      rec.thinkingTokens > 0
        ? Math.trunc(rec.thinkingTokens)
        : undefined;
    const replyTokens = Math.max(0, outputTokens - (thinkingTokens ?? 0));
    const contextTokens = uncachedInputTokens + cacheReadTokens;
    const cacheHitRate = contextTokens > 0 ? cacheReadTokens / contextTokens : 0;

    if (contextTokens > peakContextTokens) {
      peakContextTokens = contextTokens;
    }

    const price = priceFor(rec.model, rec.timestampMs, catalog);
    const isUnpriced = price === null;
    const estimatedCostUSD = price
      ? costUSD(price, uncachedInputTokens, cacheReadTokens, outputTokens)
      : 0;
    const savingsUSD = price
      ? cacheSavingsUSD(price, cacheReadTokens, uncachedInputTokens)
      : 0;
    totalCostUSD += estimatedCostUSD;

    const item: SessionRequestItem = {
      turnIndex,
      timestampMs: rec.timestampMs,
      model: rec.model,
      displayModel: displayName(rec.model),
      uncachedInputTokens,
      cacheReadTokens,
      outputTokens,
      replyTokens,
      contextTokens,
      cacheHitRate,
      estimatedCostUSD,
      cacheSavingsUSD: savingsUSD,
      isUnpriced,
      isPeakCost: false,
    };

    if (thinkingTokens !== undefined) {
      item.thinkingTokens = thinkingTokens;
    }
    if (typeof rec.ttftMs === 'number' && Number.isFinite(rec.ttftMs) && rec.ttftMs >= 0) {
      item.ttftMs = Math.round(rec.ttftMs);
    }
    if (
      typeof rec.streamingMs === 'number' &&
      Number.isFinite(rec.streamingMs) &&
      rec.streamingMs > 0
    ) {
      item.streamingMs = rec.streamingMs;
      if (outputTokens > 0) {
        const rate = outputTokens / (rec.streamingMs / 1000);
        if (Number.isFinite(rate) && rate > 0) {
          item.tokensPerSec = Math.round(rate * 10) / 10;
        }
      }
    }

    const compaction = compactions.get(turnIndex);
    if (compaction) {
      item.compactionFromTokens = compaction.fromTokens;
      item.compactionToTokens = compaction.toTokens;
    }

    const routingEvent = routingAnalysis?.eventsByTurn.get(turnIndex);
    if (routingEvent) {
      item.routingEvent = routingEvent;
    }

    items.push(item);
  }

  let peakIdx = -1;
  for (let i = 0; i < items.length; i += 1) {
    const cur = items[i];
    if (cur.isUnpriced || !(cur.estimatedCostUSD > 0)) continue;
    if (peakIdx === -1) {
      peakIdx = i;
      continue;
    }
    const best = items[peakIdx];
    if (cur.estimatedCostUSD > best.estimatedCostUSD + 1e-12) {
      peakIdx = i;
    } else if (Math.abs(cur.estimatedCostUSD - best.estimatedCostUSD) <= 1e-12) {
      const curTotal = cur.uncachedInputTokens + cur.cacheReadTokens + cur.outputTokens;
      const bestTotal = best.uncachedInputTokens + best.cacheReadTokens + best.outputTokens;
      if (curTotal >= bestTotal) {
        peakIdx = i;
      }
    }
  }

  let peakTurnIndex: number | null = null;
  let peakRequest: SessionPeakRequestSummary | undefined;
  if (peakIdx >= 0) {
    const peakItem = items[peakIdx];
    peakItem.isPeakCost = true;
    peakTurnIndex = peakItem.turnIndex;
    peakRequest = {
      turnIndex: peakItem.turnIndex,
      timestampMs: peakItem.timestampMs,
      model: peakItem.model,
      displayModel: peakItem.displayModel,
      estimatedCostUSD: peakItem.estimatedCostUSD,
      uncachedInputTokens: peakItem.uncachedInputTokens,
      cacheReadTokens: peakItem.cacheReadTokens,
      outputTokens: peakItem.outputTokens,
      ...(peakItem.thinkingTokens !== undefined ? { thinkingTokens: peakItem.thinkingTokens } : {}),
      shareOfSessionCost:
        totalCostUSD > 0 ? Math.min(1, Math.max(0, peakItem.estimatedCostUSD / totalCostUSD)) : 0,
    };
  }

  const latest = items[items.length - 1];
  const latestThinkingTokens = Math.min(latest.outputTokens, latest.thinkingTokens ?? 0);
  const latestReplyTokens = Math.max(0, latest.outputTokens - latestThinkingTokens);
  const currentTokens =
    latest.cacheReadTokens + latest.uncachedInputTokens + latest.outputTokens;
  const contextWindowTokens = contextWindowForModel(
    latest.model,
    Math.max(currentTokens, peakContextTokens),
    catalog,
  );

  const contextSummary: SessionContextSummary = {
    currentTokens,
    contextWindowTokens,
    peakContextTokens,
    latestCacheReadTokens: latest.cacheReadTokens,
    latestUncachedInputTokens: latest.uncachedInputTokens,
    latestThinkingTokens,
    latestReplyTokens,
    compactionCount: compactions.size,
  };

  return {
    items,
    contextSummary,
    peakRequest,
    totalCostUSD,
    compactionCount: compactions.size,
    peakTurnIndex,
    ...(routingAnalysis ? { routingSummary: routingAnalysis.health } : {}),
  };
}
