export type ViewMode =
  | 'dashboard'
  | 'inline_summary'
  | 'inline_session'
  | 'inline_quota';

export type PeriodKey = '5h' | 'today' | 'week' | 'month' | 'all';

export type Language = 'zh' | 'en';

export type Currency = 'USD' | 'CNY';

export type CollapsibleSectionId =
  | 'quota'
  | 'output-speed'
  | 'spend'
  | 'models'
  | 'sessions';

export type BillingDaySource = 'mac_app' | 'plugin';

export interface PreferencesPayload {
  language: Language;
  currency: Currency;
  billingDay: number;
  cnyRate: number;
  collapsedSections?: CollapsibleSectionId[];
  billingDaySource?: BillingDaySource;
  macAppBillingDay?: number;
}

export interface QuotaBucketPayload {
  bucketId: string;
  windowKind: 'fiveHour' | 'weekly' | 'other' | string;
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
  buckets: QuotaBucketPayload[];
  setupHintCommand: string;
}

export interface PeriodSummaryPayload {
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
  projectedRemainingCostUSD?: number | null;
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

export interface ModelBreakdownPayload {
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

export interface DailyTrendPointPayload {
  dayKey: string;
  costUSD: number;
  totalTokens: number;
  requestCount: number;
}

export type SessionSortKey = 'updated' | 'cost' | 'tokens' | 'cache';

export type SortDirection = 'desc' | 'asc';

export interface OutputSpeedSamplePayload {
  id: number;
  timestampMs: number;
  tokensPerSec: number;
  outputTokens: number;
  modelDisplayName: string;
  ttftMs?: number;
  isExact: boolean;
}

export interface SessionOutputSpeedPayload {
  recent5mTokPerSec: number | null;
  sessionTokPerSec: number | null;
  displayTokPerSec: number | null;
  replyCount: number;
  latestModelName: string | null;
  samples: OutputSpeedSamplePayload[];
  isRecentlyActive: boolean;
  lastResponseAgeSeconds: number | null;
  isExact: boolean;
  averageTtftMs: number | null;
  exactSampleCount: number;
}

export type SessionSource = 'desktop' | 'cli';

export interface SessionUsagePayload {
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
  lastUpdatedAt: string | number;
  isRunning: boolean;
  subagentCount: number;
  outputSpeed?: SessionOutputSpeedPayload | null;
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
  runningPluginVersion?: string;
  pendingPluginVersion?: string;
  platform: string;
  generatedAt: string;
  viewMode: ViewMode;
  selectedPeriod: PeriodKey;
  preferences: PreferencesPayload;
  officialQuota: OfficialQuotaPayload;
  periods: Record<PeriodKey, PeriodSummaryPayload>;
  modelsByPeriod: Record<PeriodKey, ModelBreakdownPayload[]>;
  dailyTrend: DailyTrendPointPayload[];
  activeSession: SessionUsagePayload | null;
  sessions: SessionUsagePayload[];
  runningAgents: RunningAgentsPayload;
}

export interface UIState {
  period: PeriodKey;
  sessionQuery: string;
  narrowSessionQuery: string;
  onlyRunningSessions: boolean;
  sessionSortBy: SessionSortKey;
  sessionSortDir: SortDirection;
  selectedSessionId: string | null;
  auxPickerOpen: boolean;
  showAllModels: boolean;
  showSpeedDotChart: boolean;
  sessionsExpanded: boolean;
  collapsedSections: Set<CollapsibleSectionId>;
  expandedUnusedQuotaGroups: Set<string>;
  isLoading: boolean;
  isRefreshing: boolean;
  isSavingPref: boolean;
  copiedHint: boolean;
  copiedSessionId: string | null;
  errorMessage: string | null;
  viewportWidth: number;
}
