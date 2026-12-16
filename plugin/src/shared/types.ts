export type ViewMode =
  | 'dashboard'
  | 'inline_summary'
  | 'inline_session'
  | 'inline_quota';

export type PeriodKey = '5h' | 'today' | 'week' | 'month' | 'all';

export type Language = 'zh' | 'en';

export type Currency = 'USD' | 'CNY';

export type QuotaWindowKind = 'fiveHour' | 'weekly' | 'other';

export type CollapsibleSectionId =
  | 'quota'
  | 'output-speed'
  | 'spend'
  | 'models'
  | 'sessions';

export type BillingDaySource = 'mac_app' | 'plugin';

export type SessionSource = 'desktop' | 'cli' | 'external';

export type ThinkingAccountingState = 'positive' | 'explicit_zero' | 'unknown';

export type TelemetryMatchConfidence = 'exact_unique' | 'ambiguous' | 'unmatched';

export interface TurnSwitchSignal {
  precededByUserInput: boolean;
  hasEnterPlanMode: boolean;
  hasExitPlanMode: boolean;
  precededByEnterPlanMode?: boolean;
  precededByExitPlanMode?: boolean;
}

export interface TurnTelemetryEvidence {
  dbRowIdx?: number;
  matchConfidence: TelemetryMatchConfidence;
  nominalModel: string;
  thinkingState: ThinkingAccountingState;
  thinkingTokens?: number;
  chatModelEnum?: number;
  usageModelEnum?: number;
  executionModelEnum?: number;
  rawModelId?: string;
  displayModelName?: string;
}

export type RoutingEventSeverity = 'hard' | 'suspected' | 'switch';

export type RoutingEventKind =
  | 'model_field_mismatch'
  | 'thinking_dropped'
  | 'transient_downgrade_dip'
  | 'telemetry_drift'
  | 'model_switch';

export interface RoutingEvent {
  severity: RoutingEventSeverity;
  kind: RoutingEventKind;
  /** 1-based chronological turn index where this event starts/triggers. */
  turnIndex: number;
  /** All 1-based turn indices covered by this event (e.g. dip or drift run). */
  affectedTurns: number[];
  /** Stable anchor timestamp (ms) of the triggering turn (used for notification dedup). */
  anchorTimestampMs: number;
  /** Stable canonical model key for dedup & baseline display. */
  modelKey: string;
  summaryZh: string;
  summaryEn: string;
  detailZh?: string;
  detailEn?: string;
  withCacheCliff?: boolean;
  suspectedTargetModel?: string;
}

export interface SessionRoutingHealth {
  status: 'ok' | 'suspected' | 'hard';
  hardCount: number;
  suspectedCount: number;
  switchCount: number;
  latestAnomaly?: RoutingEvent;
  /** Stable event keys for all hard and suspected anomalies in this session. */
  anomalyEventKeys?: string[];
  /** Unread projection computed against acknowledged event keys when read state is active. */
  unreadStatus?: 'ok' | 'suspected' | 'hard';
  unreadHardCount?: number;
  unreadSuspectedCount?: number;
  unreadLatestAnomaly?: RoutingEvent;
  /** Stable event keys for currently unread hard and suspected anomalies. */
  unreadEventKeys?: string[];
  /** Monotonic signature incorporating DB evidence + baseline revision for UI cache invalidation. */
  evidenceRevision: string;
}

export interface DashboardRoutingSummary {
  status: 'ok' | 'suspected' | 'hard';
  hardCount: number;
  suspectedCount: number;
  affectedSessionCount: number;
  latestSessionId?: string;
  latestSessionTitle?: string;
  latestAnomaly?: RoutingEvent;
}

export interface Preferences {
  language: Language;
  currency: Currency;
  billingDay: number;
  cnyRate: number;
  collapsedSections?: CollapsibleSectionId[];
  billingDaySource?: BillingDaySource;
  macAppBillingDay?: number;
  showCollapsedPeakCost?: boolean;
  /** Stable event keys of routing anomalies acknowledged by the user (plugin + macOS app union). */
  routingReadEventKeys?: string[];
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

export interface ModelSourceShare {
  mode: CollaborationMode;
  share: number;
  costUSD: number;
  totalTokens: number;
  requestCount: number;
  conversationCount: number;
}

export interface CollaborationModeSummary {
  mode: CollaborationMode;
  costUSD: number;
  share: number;
  totalTokens: number;
  requestCount: number;
  conversationCount: number;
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
  sourceBreakdown?: ModelSourceShare[];
  hasNonSoloSources?: boolean;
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

export interface SessionContextSummary {
  /** Latest turn total occupied tokens: cacheRead + uncachedInput + output. */
  currentTokens: number;
  /** Context window denominator in tokens (default 1_000_000, model-aware & auto-scaled if exceeded). */
  contextWindowTokens: number;
  /** Peak prompt context (uncachedInput + cacheRead) across chronological turns in this session. */
  peakContextTokens: number;
  /** Latest turn breakdown for the single segmented context bar. */
  latestCacheReadTokens: number;
  latestUncachedInputTokens: number;
  latestThinkingTokens: number;
  latestReplyTokens: number;
  /** Detected context compaction events count. */
  compactionCount: number;
}

export interface SessionPeakRequestSummary {
  /** 1-based chronological turn index within the session. */
  turnIndex: number;
  timestampMs: number;
  model: string;
  displayModel: string;
  estimatedCostUSD: number;
  uncachedInputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  /** Peak request cost / session total cost (0..1). */
  shareOfSessionCost: number;
}

export interface SessionRequestItem {
  /** 1-based chronological turn index within the session. */
  turnIndex: number;
  timestampMs: number;
  model: string;
  displayModel: string;
  uncachedInputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  thinkingTokens?: number;
  replyTokens: number;
  /** Prompt context length for this turn: uncachedInputTokens + cacheReadTokens. */
  contextTokens: number;
  /** cacheReadTokens / (uncachedInputTokens + cacheReadTokens), or 0. */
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
  routingEvent?: RoutingEvent;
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
  routingSummary?: SessionRoutingHealth;
  requests: SessionRequestItem[];
}

export interface SessionChildItem {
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
  outputSpeed?: SessionOutputSpeed | null;
  contextSummary?: SessionContextSummary;
  peakRequest?: SessionPeakRequestSummary;
  routingHealth?: SessionRoutingHealth;
}

export interface SessionUsageItem {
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
  lastUpdatedAt: string;
  isRunning: boolean;
  subagentCount: number;
  outputSpeed?: SessionOutputSpeed | null;
  contextSummary?: SessionContextSummary;
  peakRequest?: SessionPeakRequestSummary;
  collaborationMode?: CollaborationMode;
  agentName?: string;
  parentConversationId?: string;
  rootConversationId?: string;
  childSessions?: SessionChildItem[];
  subtreeEstimatedCostUSD?: number;
  subtreeTotalTokens?: number;
  subtreeTurnCount?: number;
  subtreeLastUpdatedAt?: string;
  dominantChildMode?: CollaborationMode;
  childPrimaryModel?: string;
  childPrimaryDisplayModel?: string;
  hasModelDrift?: boolean;
  routingHealth?: SessionRoutingHealth;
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
  collaborationByPeriod?: Record<PeriodKey, CollaborationModeSummary[]>;
  dailyTrend: DailyTrendPoint[];
  activeSession: SessionUsageItem | null;
  /** True only when `activeSession` was explicitly matched from a caller-provided `conversationId`. */
  activeSessionExplicit?: boolean;
  sessions: SessionUsageItem[];
  runningAgents: RunningAgentsPayload;
  routingSummary?: DashboardRoutingSummary;
  baselineRevision?: string;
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
