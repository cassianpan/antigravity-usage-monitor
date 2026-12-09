import type {
  OfficialQuotaPayload,
  QuotaBucketItem,
  QuotaWindowKind,
} from '../shared/types.ts';
import { clamp01, countdown, relativeAge } from './formatting.ts';
import { readRegularFileLimited } from './fsSafe.ts';
import { parseISO8601Ms } from './transcript.ts';

export const MAX_SNAPSHOT_BYTES = 2 * 1024 * 1024;
export const FIVE_HOUR_SETTLING_SHARE = 0.1;
const MIN_VALID_RESET_MS = 946_684_800_000; // 2000-01-01T00:00:00Z

export interface RawStatusLineBucket {
  remaining_fraction?: number;
  remaining_amount?: number;
  reset_time?: string;
  reset_in_seconds?: number;
  disabled?: boolean;
}

export interface RawStatusLineSnapshot {
  conversation_id?: string;
  conversation_title?: string;
  model?: { id?: string; display_name?: string; effort?: string };
  version?: string;
  quota?: Record<string, RawStatusLineBucket>;
  agent_state?: string;
  plan_tier?: string;
  email?: string;
  _captured_at?: string | number;
}

export interface EvaluatedQuotaContext {
  payload: OfficialQuotaPayload;
  primaryFiveHourResetMs: number | null;
  primaryWeeklyResetMs: number | null;
  primaryWeeklyUsedFraction: number | null;
  primaryWeeklyResetElapsed: boolean;
  snapshotConversationId: string | null;
  snapshotConversationTitle: string | null;
  activeModelName: string | null;
}

export function buildSetupHintCommand(platform: NodeJS.Platform = process.platform): string {
  if (platform === 'win32') {
    return 'agy --help # 在 %USERPROFILE%\\.gemini\\antigravity-cli\\settings.json 配置 statusLine 导出 usage-monitor-snapshot.json';
  }
  return 'agy # 在 ~/.gemini/antigravity-cli/settings.json 配置 statusLine 桥接脚本写入 ~/.gemini/antigravity-cli/usage-monitor-snapshot.json';
}

export function classifyWindow(
  bucketId: string,
  resetInSeconds?: number | null,
): QuotaWindowKind {
  const lower = bucketId.toLowerCase();
  if (
    lower.includes('5h') ||
    lower.includes('5-hour') ||
    lower.includes('five_hour') ||
    lower.includes('five-hour') ||
    lower.includes('session') ||
    lower.includes('rolling')
  ) {
    return 'fiveHour';
  }
  if (lower.includes('week') || lower.includes('7d') || lower.includes('7-day')) {
    return 'weekly';
  }
  if (typeof resetInSeconds === 'number' && Number.isFinite(resetInSeconds)) {
    if (resetInSeconds > 0 && resetInSeconds <= 6 * 3600) {
      return 'fiveHour';
    }
    if (resetInSeconds > 24 * 3600 && resetInSeconds <= 8 * 24 * 3600) {
      return 'weekly';
    }
  }
  return 'other';
}

export function windowDurationSeconds(kind: QuotaWindowKind): number | null {
  if (kind === 'fiveHour') return 5 * 3600;
  if (kind === 'weekly') return 7 * 24 * 3600;
  return null;
}

export function computeSafeLine(
  windowKind: QuotaWindowKind,
  resetMs: number | null,
  nowMs: number,
  isResetElapsed: boolean,
): { fraction: number; settling: boolean } | null {
  const durationSec = windowDurationSeconds(windowKind);
  if (isResetElapsed || resetMs === null || durationSec === null) {
    return null;
  }
  const windowStartMs = resetMs - durationSec * 1000;
  const elapsedSec = (nowMs - windowStartMs) / 1000;
  if (elapsedSec < 0) {
    return { fraction: 0, settling: windowKind === 'fiveHour' };
  }
  if (windowKind === 'fiveHour') {
    const frac = clamp01(elapsedSec / durationSec);
    const settling = elapsedSec < durationSec * FIVE_HOUR_SETTLING_SHARE;
    return { fraction: frac, settling };
  }
  if (windowKind === 'weekly') {
    const dayIndex = Math.min(7, Math.floor(elapsedSec / 86400) + 1);
    return { fraction: clamp01(dayIndex / 7), settling: false };
  }
  return null;
}

export function bucketDisplayName(
  bucketId: string,
  kind: QuotaWindowKind,
  zh: boolean,
): string {
  const lower = bucketId.toLowerCase();
  let group: string;
  if (lower.includes('gemini')) {
    group = 'Gemini';
  } else if (lower.includes('3p') || lower.includes('third')) {
    group = zh ? '第三方模型' : '3P Models';
  } else if (lower.includes('claude')) {
    group = 'Claude';
  } else if (lower.includes('gpt')) {
    group = 'GPT';
  } else {
    group = bucketId
      .replace(/-5h/gi, '')
      .replace(/-weekly/gi, '')
      .replace(/[-_]+/g, ' ')
      .trim()
      .replace(/\b\w/g, (c) => c.toUpperCase());
  }

  if (kind === 'fiveHour') return zh ? `5 小时 · ${group}` : `5h · ${group}`;
  if (kind === 'weekly') return zh ? `本周 · ${group}` : `Weekly · ${group}`;
  return group;
}

function resolveCapturedAtMs(raw: RawStatusLineSnapshot, mtimeMs: number): number {
  const cap = raw._captured_at;
  if (typeof cap === 'number' && Number.isFinite(cap)) {
    // Support both epoch seconds (from Swift/CLI) and epoch ms.
    return cap > 1e12 ? cap : Math.round(cap * 1000);
  }
  if (typeof cap === 'string') {
    const parsed = parseISO8601Ms(cap);
    if (parsed !== null) return parsed;
  }
  return mtimeMs;
}

function resolveResetMs(rawBucket: RawStatusLineBucket, capturedAtMs: number): number | null {
  if (typeof rawBucket.reset_time === 'string') {
    const parsed = parseISO8601Ms(rawBucket.reset_time);
    if (parsed !== null && parsed >= MIN_VALID_RESET_MS) {
      return parsed;
    }
  }
  if (
    typeof rawBucket.reset_in_seconds === 'number' &&
    Number.isFinite(rawBucket.reset_in_seconds) &&
    rawBucket.reset_in_seconds > 0
  ) {
    return capturedAtMs + rawBucket.reset_in_seconds * 1000;
  }
  return null;
}

export class QuotaEvaluator {
  public readonly staleThresholdSeconds: number;
  private readonly platform: NodeJS.Platform;

  constructor(options?: { staleThresholdSeconds?: number; platform?: NodeJS.Platform }) {
    this.staleThresholdSeconds = options?.staleThresholdSeconds ?? 30 * 60;
    this.platform = options?.platform ?? process.platform;
  }

  public loadAndEvaluate(
    snapshotPath: string,
    now: Date = new Date(),
  ): EvaluatedQuotaContext {
    const read = readRegularFileLimited(snapshotPath, MAX_SNAPSHOT_BYTES);
    if (!read) {
      return this.emptyContext();
    }

    let raw: RawStatusLineSnapshot;
    try {
      const parsed: unknown = JSON.parse(read.data.toString('utf8'));
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
        return this.emptyContext();
      }
      raw = parsed as RawStatusLineSnapshot;
    } catch {
      return this.emptyContext();
    }

    return this.evaluate(raw, read.stat.mtimeMs, now);
  }

  public evaluate(
    raw: RawStatusLineSnapshot,
    fallbackMtimeMs: number,
    now: Date = new Date(),
  ): EvaluatedQuotaContext {
    const nowMs = now.getTime();
    const capturedAtMs = resolveCapturedAtMs(raw, fallbackMtimeMs);
    const staleAgeSeconds = Math.max(0, (nowMs - capturedAtMs) / 1000);
    const isStale = staleAgeSeconds > this.staleThresholdSeconds;

    interface InternalBucket {
      item: QuotaBucketItem;
      resetMs: number | null;
      isDisabled: boolean;
    }

    const evaluated: InternalBucket[] = [];
    if (raw.quota && typeof raw.quota === 'object' && !Array.isArray(raw.quota)) {
      for (const [bucketId, rawBucket] of Object.entries(raw.quota)) {
        if (!rawBucket || typeof rawBucket !== 'object') continue;
        const kind = classifyWindow(bucketId, rawBucket.reset_in_seconds);
        const resetMs = resolveResetMs(rawBucket, capturedAtMs);
        let remainingSecondsUntilReset: number | null = null;
        let isResetElapsed = false;

        if (resetMs !== null) {
          const deltaSec = (resetMs - nowMs) / 1000;
          isResetElapsed = deltaSec <= 0;
          remainingSecondsUntilReset = Math.max(0, deltaSec);
        }

        const rawRemaining = clamp01(
          typeof rawBucket.remaining_fraction === 'number' ? rawBucket.remaining_fraction : 1.0,
        );
        const usedFraction = isResetElapsed ? 0.0 : clamp01(1.0 - rawRemaining);
        const usedPercentageInt = Math.floor(usedFraction * 100 + 1e-9);
        const remainingPercentageInt = Math.max(0, 100 - usedPercentageInt);

        const pace = computeSafeLine(kind, resetMs, nowMs, isResetElapsed);
        const safeLineFraction = pace ? pace.fraction : null;
        const safeLinePercentageInt =
          safeLineFraction !== null ? Math.floor(clamp01(safeLineFraction) * 100 + 1e-9) : null;
        const isPaceSettling = pace?.settling ?? false;
        const isOverPace =
          !isPaceSettling &&
          !isResetElapsed &&
          safeLinePercentageInt !== null &&
          usedPercentageInt > safeLinePercentageInt;

        evaluated.push({
          item: {
            bucketId,
            windowKind: kind,
            displayNameZh: bucketDisplayName(bucketId, kind, true),
            displayNameEn: bucketDisplayName(bucketId, kind, false),
            usedFraction,
            usedPercentageInt,
            remainingPercentageInt,
            safeLineFraction,
            safeLinePercentageInt,
            isOverPace,
            isResetElapsed,
            remainingSecondsUntilReset,
            resetInZh:
              remainingSecondsUntilReset !== null
                ? countdown(remainingSecondsUntilReset, true)
                : isResetElapsed
                  ? '即将重置'
                  : '-',
            resetInEn:
              remainingSecondsUntilReset !== null
                ? countdown(remainingSecondsUntilReset, false)
                : isResetElapsed
                  ? 'resetting'
                  : '-',
          },
          resetMs,
          isDisabled: Boolean(rawBucket.disabled),
        });
      }
    }

    const kindOrder: Record<QuotaWindowKind, number> = {
      fiveHour: 0,
      weekly: 1,
      other: 2,
    };

    evaluated.sort((a, b) => {
      const ka = kindOrder[a.item.windowKind];
      const kb = kindOrder[b.item.windowKind];
      if (ka !== kb) return ka - kb;
      const aGemini = a.item.bucketId.toLowerCase().includes('gemini');
      const bGemini = b.item.bucketId.toLowerCase().includes('gemini');
      if (aGemini !== bGemini) return aGemini ? -1 : 1;
      return a.item.bucketId.localeCompare(b.item.bucketId);
    });

    const primaryFiveHour =
      evaluated.find((b) => b.item.windowKind === 'fiveHour' && !b.isDisabled) ??
      evaluated.find((b) => b.item.windowKind === 'fiveHour') ??
      null;
    const primaryWeekly =
      evaluated.find((b) => b.item.windowKind === 'weekly' && !b.isDisabled) ??
      evaluated.find((b) => b.item.windowKind === 'weekly') ??
      null;

    return {
      payload: {
        hasSnapshot: true,
        planTier: typeof raw.plan_tier === 'string' && raw.plan_tier.trim() ? raw.plan_tier.trim() : null,
        email: typeof raw.email === 'string' && raw.email.trim() ? raw.email.trim() : null,
        isStale,
        staleAgeSeconds,
        syncedAgeZh: relativeAge(staleAgeSeconds, true),
        syncedAgeEn: relativeAge(staleAgeSeconds, false),
        buckets: evaluated.map((b) => b.item),
        setupHintCommand: buildSetupHintCommand(this.platform),
      },
      primaryFiveHourResetMs: primaryFiveHour?.resetMs ?? null,
      primaryWeeklyResetMs: primaryWeekly?.resetMs ?? null,
      primaryWeeklyUsedFraction: primaryWeekly?.item.usedFraction ?? null,
      primaryWeeklyResetElapsed: primaryWeekly?.item.isResetElapsed ?? false,
      snapshotConversationId:
        typeof raw.conversation_id === 'string' && raw.conversation_id.trim()
          ? raw.conversation_id.trim()
          : null,
      snapshotConversationTitle:
        typeof raw.conversation_title === 'string' && raw.conversation_title.trim()
          ? raw.conversation_title.trim()
          : null,
      activeModelName:
        raw.model?.display_name?.trim() || raw.model?.id?.trim() || null,
    };
  }

  private emptyContext(): EvaluatedQuotaContext {
    return {
      payload: {
        hasSnapshot: false,
        planTier: null,
        email: null,
        isStale: true,
        staleAgeSeconds: null,
        syncedAgeZh: '未同步',
        syncedAgeEn: 'Not synced',
        buckets: [],
        setupHintCommand: buildSetupHintCommand(this.platform),
      },
      primaryFiveHourResetMs: null,
      primaryWeeklyResetMs: null,
      primaryWeeklyUsedFraction: null,
      primaryWeeklyResetElapsed: false,
      snapshotConversationId: null,
      snapshotConversationTitle: null,
      activeModelName: null,
    };
  }
}
