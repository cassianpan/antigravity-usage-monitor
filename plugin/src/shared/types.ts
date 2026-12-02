export type ViewMode =
  | 'dashboard'
  | 'inline_summary'
  | 'inline_session'
  | 'inline_quota';

export type PeriodKey = '5h' | 'today' | 'week' | 'month' | 'all';

export type AuditWindowKey = '5h' | 'today' | 'week';

export type Language = 'zh' | 'en';

export type Currency = 'USD' | 'CNY';

export type QuotaWindowKind = 'fiveHour' | 'weekly' | 'other';

export type CollapsibleSectionId =
  | 'quota'
  | 'safety-audit'
  | 'output-speed'
  | 'spend'
  | 'models'
  | 'sessions';

export type BillingDaySource = 'mac_app' | 'plugin';

export type SessionSource = 'desktop' | 'cli';

export interface Preferences {
  language: Language;
  currency: Currency;
  billingDay: number;
  cnyRate: number;
  collapsedSections?: CollapsibleSectionId[];
  billingDaySource?: BillingDaySource;
  macAppBillingDay?: number;
}

export interface QuotaBucketItem {
  bucketId: string;
  windowKind: QuotaWindowKind;
  displayNameZh: string;
  displayNameEn: string;
  usedFraction: number;
  usedPercentageInt: number;
  remainingPercentageInt: number;
  safeLineFraction: number | null;
  safeLinePercentageInt: number | null;
  isOverPace: boolean;
  isResetElapsed: boolean;
  remainingSecondsUntilReset: number | null;
  resetInZh: string;
  resetInEn: string;
}

export interface OfficialQuotaPayload {
  hasSnapshot: boolean;
  planTier: string | null;
  email: string | null;
  isStale: boolean;
  staleAgeSeconds: number | null;
  syncedAgeZh: string;
  syncedAgeEn: string;
  buckets: QuotaBucketItem[];
  setupHintCommand: string;
}

export interface PeriodSummary {
  key: PeriodKey;
  labelZh: string;
  labelEn: string;
  periodRangeZh: string;
  periodRangeEn: string;
  elapsedDays: number;
  totalDays: number;
  estimatedCostUSD: number;
  projectedCostUSD: number | null;
  projectedTokens?: number | null;
  projectionIsRunRate?: boolean;
  cacheSavingsUSD: number;
  uncachedInputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  thinkingShare?: number;
  totalTokens: number;
  cacheHitRate: number;
  requestCount: number;
  hasUnpricedModels: boolean;
  unpricedModels: string[];
  geminiCostUSD?: number;
  geminiUncachedInputTokens?: number;
}

export interface ModelBreakdownItem {
  modelId: string;
  displayName: string;
  costUSD: number;
  share: number;
  totalTokens: number;
  uncachedInputTokens?: number;
  cacheReadTokens?: number;
  outputTokens?: number;
  thinkingTokens?: number;
  thinkingShare?: number;
  cacheSavingsUSD?: number;
  cacheHitRate: number;
  requestCount: number;
  isUnpriced: boolean;
}

export interface DailyTrendPoint {
  dayKey: string;
  costUSD: number;
  totalTokens: number;
  requestCount: number;
}

export interface OutputSpeedSample {
  id: number;
  timestampMs: number;
  tokensPerSec: number;
  outputTokens: number;
  modelDisplayName: string;
  ttftMs?: number;
  isExact: boolean;
}

export interface SessionOutputSpeed {
  recent5mTokPerSec: number | null;
  sessionTokPerSec: number | null;
  displayTokPerSec: number | null;
  replyCount: number;
  latestModelName: string | null;
  samples: OutputSpeedSample[];
  isRecentlyActive: boolean;
  lastResponseAgeSeconds: number | null;
  isExact: boolean;
  averageTtftMs: number | null;
  exactSampleCount: number;
}

export interface SessionUsageItem {
  conversationId: string;
  shortId: string;
  title: string;
  source?: SessionSource;
  primaryModel: string;
  displayModel: string;
  estimatedCostUSD: number;
  uncachedInputCostUSD?: number;
  outputCostUSD?: number;
  cacheReadCostUSD?: number;
  cacheSavingsUSD: number;
  uncachedInputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  thinkingShare?: number;
  totalTokens: number;
  cacheHitRate: number;
  turnCount: number;
  lastUpdatedAt: string;
  isRunning: boolean;
  subagentCount: number;
  outputSpeed?: SessionOutputSpeed | null;
}

export interface SafetyAuditReasonItem {
  reason: string;
  count: number;
}

export interface SafetyAuditWindowItem {
  window: AuditWindowKey;
  stage1Total: number;
  stage1Triggered: number;
  stage2Calls: number;
  stage2Failed?: number;
  stage2FailByKind?: Record<string, number>;
  stage2InputChars?: number;
  stage2AvgChars?: number;
  stage3Calls: number;
  stage3Failed?: number;
  stage3FalsePositives: number;
  stage3InputChars?: number;
  stage3AvgChars: number;
  estimatedInputTokens: number;
  estimatedExtraCostUSD: number;
  stage3ExtraCostUSD?: number;
  hiddenShare: number;
  hiddenShareS3?: number;
  burnMultiplier: number | null;
  uncachedInputRatio?: number | null;
  rateLimit429Count: number;
  stage3ParentFallbackCalls: number;
  totalBlockedSeconds: number;
  topStage1Reasons: SafetyAuditReasonItem[];
}

export interface SafetyAuditPayload {
  available: boolean;
  shouldDisplay: boolean;
  selectedWindow: AuditWindowKey;
  lastStage3At?: string | null;
  lastStage3Chars?: number;
  windows: Record<AuditWindowKey, SafetyAuditWindowItem>;
}

export interface RunningAgentsPayload {
  available: boolean;
  totalCount: number;
  desktopCount: number;
  cliCount: number;
}

export interface DashboardPayload {
  schemaVersion: 1;
  pluginVersion: string;
  /** Disk `plugin.json` version observed when the running MCP server booted. */
  runningPluginVersion?: string;
  /** Present when disk `plugin.json` version differs from the running server's boot version. */
  pendingPluginVersion?: string;
  platform: string;
  generatedAt: string;
  viewMode: ViewMode;
  selectedPeriod: PeriodKey;
  preferences: Preferences;
  officialQuota: OfficialQuotaPayload;
  periods: Record<PeriodKey, PeriodSummary>;
  modelsByPeriod: Record<PeriodKey, ModelBreakdownItem[]>;
  dailyTrend: DailyTrendPoint[];
  activeSession: SessionUsageItem | null;
  sessions: SessionUsageItem[];
  safetyAudit: SafetyAuditPayload;
  runningAgents: RunningAgentsPayload;
}

export interface TranscriptRecord {
  timestampMs: number;
  model: string;
  inputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  conversationId: string;
  thinkingTokens?: number;
  ttftMs?: number;
  streamingMs?: number;
}
