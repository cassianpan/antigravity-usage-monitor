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
  showCollapsedPeakCost?: boolean;
  routingReadEventKeys?: string[];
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

export type CollaborationMode = 'solo' | 'swarm' | 'teamwork' | 'subagent';

export interface ModelSourceSharePayload {
  mode: CollaborationMode;
  share: number;
  costUSD: number;
  totalTokens: number;
  requestCount: number;
  conversationCount: number;
}

export interface CollaborationModeSummaryPayload {
  mode: CollaborationMode;
  costUSD: number;
  share: number;
  totalTokens: number;
  requestCount: number;
  conversationCount: number;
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
  sourceBreakdown?: ModelSourceSharePayload[];
  hasNonSoloSources?: boolean;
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

export interface SessionContextSummaryPayload {
  currentTokens: number;
  contextWindowTokens: number;
  peakContextTokens: number;
  latestCacheReadTokens: number;
  latestUncachedInputTokens: number;
  latestThinkingTokens: number;
  latestReplyTokens: number;
  compactionCount: number;
}

export interface SessionPeakRequestSummaryPayload {
  turnIndex: number;
  timestampMs: number;
  model: string;
  displayModel: string;
  estimatedCostUSD: number;
  uncachedInputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  shareOfSessionCost: number;
}

export type RoutingEventSeverity = 'hard' | 'suspected' | 'switch';

export type RoutingEventKind =
  | 'model_field_mismatch'
  | 'thinking_dropped'
  | 'transient_downgrade_dip'
  | 'telemetry_drift'
  | 'model_switch';

export interface RoutingEventPayload {
  severity: RoutingEventSeverity;
  kind: RoutingEventKind;
  turnIndex: number;
  affectedTurns: number[];
  anchorTimestampMs: number;
  modelKey: string;
  summaryZh: string;
  summaryEn: string;
  detailZh?: string;
  detailEn?: string;
  withCacheCliff?: boolean;
  suspectedTargetModel?: string;
}

export interface SessionRoutingHealthPayload {
  status: 'ok' | 'suspected' | 'hard';
  hardCount: number;
  suspectedCount: number;
  switchCount: number;
  latestAnomaly?: RoutingEventPayload;
  anomalyEventKeys?: string[];
  unreadStatus?: 'ok' | 'suspected' | 'hard';
  unreadHardCount?: number;
  unreadSuspectedCount?: number;
  unreadLatestAnomaly?: RoutingEventPayload;
  unreadEventKeys?: string[];
  evidenceRevision: string;
}

export interface DashboardRoutingSummaryPayload {
  status: 'ok' | 'suspected' | 'hard';
  hardCount: number;
  suspectedCount: number;
  affectedSessionCount: number;
  latestSessionId?: string;
  latestSessionTitle?: string;
  latestAnomaly?: RoutingEventPayload;
}

export interface SessionRequestItemPayload {
  turnIndex: number;
  timestampMs: number;
  model: string;
  displayModel: string;
  uncachedInputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  replyTokens: number;
  contextTokens: number;
  cacheHitRate: number;
  estimatedCostUSD: number;
  cacheSavingsUSD: number;
  isUnpriced: boolean;
  ttftMs?: number;
  streamingMs?: number;
  tokensPerSec?: number;
  isPeakCost: boolean;
  compactionFromTokens?: number;
  compactionToTokens?: number;
  routingEvent?: RoutingEventPayload;
}

export interface SessionRequestsPayload {
  schemaVersion: 1;
  conversationId: string;
  shortId: string;
  title: string;
  totalCount: number;
  estimatedCostUSD: number;
  compactionCount: number;
  peakTurnIndex: number | null;
  requests: SessionRequestItemPayload[];
  routingSummary?: SessionRoutingHealthPayload;
}

export type SessionSource = 'desktop' | 'cli' | 'external';

export interface SessionChildPayload {
  conversationId: string;
  shortId: string;
  title: string;
  agentName: string;
  mode: CollaborationMode;
  primaryModel: string;
  displayModel: string;
  estimatedCostUSD: number;
  uncachedInputCostUSD?: number;
  outputCostUSD?: number;
  cacheReadCostUSD?: number;
  cacheSavingsUSD?: number;
  uncachedInputTokens?: number;
  cacheReadTokens?: number;
  outputTokens?: number;
  thinkingTokens?: number;
  thinkingShare?: number;
  cacheHitRate?: number;
  totalTokens: number;
  turnCount: number;
  lastUpdatedAt: string;
  isRunning: boolean;
  outputSpeed?: SessionOutputSpeedPayload | null;
  contextSummary?: SessionContextSummaryPayload | null;
  peakRequest?: SessionPeakRequestSummaryPayload | null;
  routingHealth?: SessionRoutingHealthPayload;
}

export interface SessionUsagePayload {
  conversationId: string;
  shortId: string;
  title: string;
  source?: SessionSource;
  sourceLabel?: string;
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
  contextSummary?: SessionContextSummaryPayload | null;
  peakRequest?: SessionPeakRequestSummaryPayload | null;
  collaborationMode?: CollaborationMode;
  agentName?: string;
  parentConversationId?: string;
  rootConversationId?: string;
  childSessions?: SessionChildPayload[];
  subtreeEstimatedCostUSD?: number;
  subtreeTotalTokens?: number;
  subtreeTurnCount?: number;
  subtreeLastUpdatedAt?: string;
  dominantChildMode?: CollaborationMode;
  childPrimaryModel?: string;
  childPrimaryDisplayModel?: string;
  hasModelDrift?: boolean;
  routingHealth?: SessionRoutingHealthPayload;
}

export interface RunningAgentsPayload {
  available: boolean;
  totalCount: number;
  desktopCount: number;
  cliCount: number;
  externalCount?: number;
  externalLabels?: string[];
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
  collaborationByPeriod?: Record<PeriodKey, CollaborationModeSummaryPayload[]>;
  dailyTrend: DailyTrendPointPayload[];
  activeSession: SessionUsagePayload | null;
  activeSessionExplicit?: boolean;
  sessions: SessionUsagePayload[];
  runningAgents: RunningAgentsPayload;
  routingSummary?: DashboardRoutingSummaryPayload;
  baselineRevision?: string;
}

export type RequestFilterMode = 'all' | 'top5' | 'compactions' | 'anomalies';

export type AuxRequestListMode = 'top5' | 'compactions' | 'anomalies';

export type RequestSortKey = 'turn' | 'input' | 'cache' | 'output' | 'cost';

export interface SessionRequestsCacheEntry {
  cacheKey: string;
  loading: boolean;
  error: string | null;
  data: SessionRequestsPayload | null;
}

export interface UIState {
  period: PeriodKey;
  sessionQuery: string;
  narrowSessionQuery: string;
  onlyRunningSessions: boolean;
  sessionGroupingMode: 'grouped' | 'flat';
  expandedSessionTrees: Set<string>;
  sessionSortBy: SessionSortKey;
  sessionSortDir: SortDirection;
  selectedSessionId: string | null;
  auxPickerOpen: boolean;
  openSelectId: string | null;
  showAllModels: boolean;
  showSpeedDotChart: boolean;
  sessionsExpanded: boolean;
  collapsedSections: Set<CollapsibleSectionId>;
  expandedUnusedQuotaGroups: Set<string>;
  wideRequestsExpanded: boolean;
  auxRequestsExpanded: boolean;
  requestFilterMode: RequestFilterMode;
  auxRequestListMode: AuxRequestListMode;
  requestSortBy: RequestSortKey;
  requestSortDir: SortDirection;
  selectedRequestTurn: number | null;
  requestsByConversationId: Record<string, SessionRequestsCacheEntry>;
  localReadRoutingEventKeys: Set<string>;
  isLoading: boolean;
  isRefreshing: boolean;
  isSavingPref: boolean;
  copiedHint: boolean;
  copiedSessionId: string | null;
  errorMessage: string | null;
  viewportWidth: number;
}
