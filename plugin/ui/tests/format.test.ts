import assert from 'node:assert/strict';
import test from 'node:test';
import {
  computeDropdownPlacement,
  findSelectedOptionIndex,
  renderSelectMenu,
  renderSelectTrigger,
  resolveNextSelectIndex,
} from '../src/dropdown';
import {
  clamp01,
  escapeHtml,
  extractSessionNeedle,
  formatClockHHMM,
  formatCompactChars,
  formatCompactTokens,
  formatCountdown,
  formatDuration,
  formatMoney,
  formatMoneyCompact,
  formatMultiplier,
  formatPercent,
  formatRelativeTime,
  formatShortDay,
  formatTtftMs,
  safeRate,
} from '../src/format';
import {
  computeSessionRequestsCacheKey,
  computeSparklinePoints,
  computeSpeedDotPoints,
  createInitialUIState,
  filterSessions,
  findUniqueSessionByIdNeedle,
  formatDotSampleCaption,
  formatSparkSampleCaption,
  getVisibleAuxRequests,
  getVisibleWideRequests,
  orderedSessions,
  renderDashboard,
  renderErrorState,
  renderLoading,
  resolveFocusedSession,
  renderOutputSpeedSection,
  renderSessionSourceTag,
  renderSessionsTableBody,
  renderTipBubble,
  resolveBillingDaySelectSpec,
  resolveHoverTip,
  resolveSelectSpec,
  resolveVisibleRoutingHealth,
  sortSessions,
} from '../src/render';
import type {
  DashboardPayload,
  PeriodSummaryPayload,
  SessionContextSummaryPayload,
  SessionPeakRequestSummaryPayload,
  SessionRequestItemPayload,
  SessionRequestsPayload,
} from '../src/types';

function makePeriod(
  key: PeriodSummaryPayload['key'],
  costUSD: number,
  tokens: number,
): PeriodSummaryPayload {
  return {
    key,
    labelZh: key,
    labelEn: key,
    periodRangeZh: '2026/11/01 – 2026/12/01',
    periodRangeEn: 'Nov 1 – Dec 1, 2026',
    elapsedDays: 10,
    totalDays: 30,
    estimatedCostUSD: costUSD,
    projectedCostUSD: key === 'month' ? costUSD * 3 : null,
    cacheSavingsUSD: costUSD * 0.4,
    uncachedInputTokens: Math.round(tokens * 0.3),
    cacheReadTokens: Math.round(tokens * 0.5),
    outputTokens: Math.round(tokens * 0.2),
    totalTokens: tokens,
    cacheHitRate: 0.625,
    requestCount: 42,
    hasUnpricedModels: false,
    unpricedModels: [],
  };
}

function makePayload(overrides: Partial<DashboardPayload> = {}): DashboardPayload {
  const base: DashboardPayload = {
    schemaVersion: 1,
    pluginVersion: '0.4.0',
    platform: 'darwin',
    generatedAt: '2026-12-01T10:00:00.000Z',
    viewMode: 'dashboard',
    selectedPeriod: 'today',
    preferences: {
      language: 'zh',
      currency: 'USD',
      billingDay: 15,
      cnyRate: 7.2,
    },
    officialQuota: {
      hasSnapshot: true,
      planTier: 'Pro',
      email: 'dev@example.com',
      isStale: false,
      staleAgeSeconds: 30,
      syncedAgeZh: '刚刚',
      syncedAgeEn: 'just now',
      buckets: [
        {
          bucketId: 'gemini-5h',
          windowKind: 'fiveHour',
          displayNameZh: '5 小时限额',
          displayNameEn: '5-hour limit',
          usedFraction: 0.42,
          usedPercentageInt: 42,
          remainingPercentageInt: 58,
          safeLineFraction: 0.35,
          safeLinePercentageInt: 35,
          isOverPace: true,
          isResetElapsed: false,
          remainingSecondsUntilReset: 7500,
          resetInZh: '2小时 5分',
          resetInEn: '2h 5m',
        },
        {
          bucketId: 'gemini-weekly',
          windowKind: 'weekly',
          displayNameZh: '周限额',
          displayNameEn: 'Weekly limit',
          usedFraction: 0.28,
          usedPercentageInt: 28,
          remainingPercentageInt: 72,
          safeLineFraction: 0.43,
          safeLinePercentageInt: 43,
          isOverPace: false,
          isResetElapsed: false,
          remainingSecondsUntilReset: 345600,
          resetInZh: '4天 0小时',
          resetInEn: '4d 0h',
        },
      ],
      setupHintCommand: 'agy statusline --install',
    },
    periods: {
      '5h': makePeriod('5h', 1.85, 320_000),
      today: makePeriod('today', 4.5, 980_000),
      week: makePeriod('week', 21.4, 4_200_000),
      month: makePeriod('month', 68.25, 14_500_000),
      all: makePeriod('all', 142.9, 31_000_000),
    },
    modelsByPeriod: {
      '5h': [],
      today: [
        {
          modelId: 'gemini-3-pro',
          displayName: 'Gemini 3 Pro',
          costUSD: 3.1,
          share: 0.69,
          totalTokens: 650_000,
          cacheHitRate: 0.68,
          requestCount: 25,
          isUnpriced: false,
        },
        {
          modelId: 'claude-sonnet-4-5',
          displayName: 'Claude Sonnet 4.5',
          costUSD: 1.4,
          share: 0.31,
          totalTokens: 330_000,
          cacheHitRate: 0.52,
          requestCount: 17,
          isUnpriced: false,
        },
      ],
      week: [],
      month: [
        {
          modelId: 'gemini-3-pro',
          displayName: 'Gemini 3 Pro',
          costUSD: 47.1,
          share: 0.69,
          totalTokens: 9_650_000,
          cacheHitRate: 0.68,
          requestCount: 25,
          isUnpriced: false,
        },
        {
          modelId: 'claude-sonnet-4-5',
          displayName: 'Claude Sonnet 4.5',
          costUSD: 14.3,
          share: 0.21,
          totalTokens: 3_330_000,
          cacheHitRate: 0.52,
          requestCount: 17,
          isUnpriced: false,
        },
        {
          modelId: 'gemini-3-flash',
          displayName: 'Gemini 3 Flash',
          costUSD: 4.1,
          share: 0.06,
          totalTokens: 1_020_000,
          cacheHitRate: 0.72,
          requestCount: 12,
          isUnpriced: false,
        },
        {
          modelId: 'gpt-oss-120b',
          displayName: 'GPT-OSS 120B',
          costUSD: 2.75,
          share: 0.04,
          totalTokens: 500_000,
          cacheHitRate: 0.45,
          requestCount: 6,
          isUnpriced: false,
        },
      ],
      all: [],
    },
    dailyTrend: [
      { dayKey: '2026-11-28', costUSD: 2.1, totalTokens: 400_000, requestCount: 18 },
      { dayKey: '2026-11-29', costUSD: 0, totalTokens: 0, requestCount: 0 },
      { dayKey: '2026-11-30', costUSD: 5.4, totalTokens: 1_100_000, requestCount: 44 },
      { dayKey: '2026-12-01', costUSD: 4.5, totalTokens: 980_000, requestCount: 42 },
    ],
    activeSession: {
      conversationId: '370705ab-91c2-4f08-9e12-77b10c92a401',
      shortId: '370705ab',
      title: 'Refactor MCP App UI',
      primaryModel: 'gemini-3-pro',
      displayModel: 'Gemini 3 Pro',
      estimatedCostUSD: 1.25,
      uncachedInputCostUSD: 0.3,
      outputCostUSD: 0.55,
      cacheReadCostUSD: 0.4,
      cacheSavingsUSD: 0.48,
      uncachedInputTokens: 120_000,
      cacheReadTokens: 200_000,
      outputTokens: 35_000,
      totalTokens: 355_000,
      cacheHitRate: 0.625,
      turnCount: 12,
      lastUpdatedAt: '2026-12-01T09:58:00.000Z',
      isRunning: true,
      subagentCount: 2,
    },
    sessions: [
      {
        conversationId: '370705ab-91c2-4f08-9e12-77b10c92a401',
        shortId: '370705ab',
        title: 'Refactor MCP App UI',
        primaryModel: 'gemini-3-pro',
        displayModel: 'Gemini 3 Pro',
        estimatedCostUSD: 1.25,
        uncachedInputCostUSD: 0.3,
        outputCostUSD: 0.55,
        cacheReadCostUSD: 0.4,
        cacheSavingsUSD: 0.48,
        uncachedInputTokens: 120_000,
        cacheReadTokens: 200_000,
        outputTokens: 35_000,
        totalTokens: 355_000,
        cacheHitRate: 0.625,
        turnCount: 12,
        lastUpdatedAt: '2026-12-01T09:58:00.000Z',
        isRunning: true,
        subagentCount: 2,
      },
      {
        conversationId: '2875c74e-1433-45ac-b26f-71a2a8ead014',
        shortId: '2875c74e',
        title: 'Fix SQLite read-only path',
        primaryModel: 'claude-sonnet-4-5',
        displayModel: 'Claude Sonnet 4.5',
        estimatedCostUSD: 0.85,
        uncachedInputCostUSD: 0.25,
        outputCostUSD: 0.35,
        cacheReadCostUSD: 0.25,
        cacheSavingsUSD: 0.2,
        uncachedInputTokens: 80_000,
        cacheReadTokens: 90_000,
        outputTokens: 20_000,
        totalTokens: 190_000,
        cacheHitRate: 0.53,
        turnCount: 7,
        lastUpdatedAt: '2026-12-01T08:15:00.000Z',
        isRunning: false,
        subagentCount: 0,
      },
    ],
    runningAgents: {
      available: true,
      totalCount: 2,
      desktopCount: 1,
      cliCount: 1,
    },
  };
  return { ...base, ...overrides };
}

test('formatMoney handles USD/CNY boundaries and NaN/Infinity safely', () => {
  assert.equal(formatMoney(12.345, 'USD'), '$12.35');
  assert.equal(formatMoney(10, 'CNY', 7.25), '¥72.50');
  assert.equal(formatMoney(0.0042, 'USD'), '$0.0042');
  assert.equal(formatMoney(-0.0042, 'USD'), '-$0.0042');
  assert.equal(formatMoney(12345.67, 'USD'), '$12,346');
  assert.equal(formatMoney(Number.NaN, 'USD'), '$0.00');
  assert.equal(formatMoney(Number.POSITIVE_INFINITY, 'CNY', 7.2), '¥0.00');
  assert.equal(formatMoney(Number.NEGATIVE_INFINITY, 'USD'), '$0.00');
  assert.equal(formatMoney(10, 'CNY', Number.NaN), '¥72.00');
  assert.equal(safeRate('CNY', -3), 7.2);
  assert.equal(safeRate('USD', 999), 1);
});

test('formatMoneyCompact & formatCompactTokens handle ranges and non-finite inputs', () => {
  assert.equal(formatMoneyCompact(1_500_000, 'USD'), '$1.50M');
  assert.equal(formatMoneyCompact(15_400, 'USD'), '$15.4k');
  assert.equal(formatMoneyCompact(128.4, 'USD'), '$128');
  assert.equal(formatMoneyCompact(4.25, 'USD'), '$4.25');
  assert.equal(formatMoneyCompact(Number.NaN, 'CNY', 7.2), '¥0.00');

  assert.equal(formatCompactTokens(2_450_000_000), '2.45B');
  assert.equal(formatCompactTokens(4_200_000), '4.20M');
  assert.equal(formatCompactTokens(12_340), '12.3K');
  assert.equal(formatCompactTokens(999), '999');
  assert.equal(formatCompactTokens(-1500), '-1.5K');
  assert.equal(formatCompactTokens(Number.NaN), '0');
  assert.equal(formatCompactTokens(Number.POSITIVE_INFINITY), '0');
});

test('percent, multiplier, duration, countdown, relativeTime, shortDay guard edge values', () => {
  assert.equal(clamp01(Number.NaN), 0);
  assert.equal(clamp01(-0.5), 0);
  assert.equal(clamp01(1.8), 1);

  assert.equal(formatPercent(0.625, 0), '62%');
  assert.equal(formatPercent(0.625, 1), '62.5%');
  assert.equal(formatPercent(Number.NaN, 1), '0.0%');

  assert.equal(formatMultiplier(1.523), '1.52×');
  assert.equal(formatMultiplier(0.4), '1.00×');
  assert.equal(formatMultiplier(Number.NaN), '1.00×');
  assert.equal(formatMultiplier(null), '—');

  assert.equal(formatDuration(0, 'zh'), '0 秒');
  assert.equal(formatDuration(Number.NaN, 'en'), '0s');
  assert.equal(formatDuration(4.24, 'en'), '4.2s');
  assert.equal(formatDuration(74, 'zh'), '1分 14秒');
  assert.equal(formatDuration(3720, 'en'), '1h 2m');

  assert.equal(formatCountdown(Number.NaN, 'zh'), '即将重置');
  assert.equal(formatCountdown(0, 'en'), 'resetting');
  assert.equal(formatCountdown(90000, 'en'), '1d 1h');
  assert.equal(formatCountdown(7500, 'zh'), '2小时 5分');

  const now = Date.parse('2026-12-01T10:00:00.000Z');
  assert.equal(formatRelativeTime('2026-12-01T09:59:30.000Z', 'zh', now), '刚刚');
  assert.equal(formatRelativeTime('2026-12-01T09:55:00.000Z', 'en', now), '5m ago');
  assert.equal(formatRelativeTime('invalid-date', 'zh', now), '—');
  assert.equal(formatRelativeTime(Number.NaN, 'en', now), '—');

  assert.equal(formatShortDay('2026-12-01'), '12/01');
});

test('escapeHtml and renderDashboard neutralize XSS payloads across all untrusted fields', () => {
  const xss = `<script>alert("xss")</script><img src=x onerror='alert(1)'>`;
  assert.equal(
    escapeHtml(xss),
    '&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt;&lt;img src=x onerror=&#39;alert(1)&#39;&gt;',
  );

  const payload = makePayload({
    officialQuota: {
      hasSnapshot: false,
      planTier: `<img src=x onerror=alert('plan')>`,
      email: `user"onmouseover="alert(1)@example.com`,
      isStale: false,
      staleAgeSeconds: null,
      syncedAgeZh: '',
      syncedAgeEn: '',
      buckets: [],
      setupHintCommand: `agy statusline && <script>evil()</script>`,
    },
    activeSession: {
      conversationId: 'conv-xss',
      shortId: '<svg onload=alert(1)>',
      title: xss,
      primaryModel: '<b>bad-model</b>',
      displayModel: `<script>modelXss()</script>`,
      estimatedCostUSD: 1.5,
      cacheSavingsUSD: 0.2,
      uncachedInputTokens: 1000,
      cacheReadTokens: 2000,
      outputTokens: 500,
      totalTokens: 3500,
      cacheHitRate: 0.66,
      turnCount: 3,
      lastUpdatedAt: '2026-12-01T09:59:00.000Z',
      isRunning: false,
      subagentCount: 0,
    },
    sessions: [],
  });
  payload.modelsByPeriod.today = [
    {
      modelId: '<script>id()</script>',
      displayName: '<img src=x onerror=alert(2)>',
      costUSD: 2.0,
      share: 1,
      totalTokens: 5000,
      cacheHitRate: 0.5,
      requestCount: 4,
      isUnpriced: false,
    },
  ];

  const wideState = {
    ...createInitialUIState(1024),
    isLoading: false,
    sessionQuery: '',
    errorMessage: `<img src=x onerror=alert('err')>`,
  };

  const html = renderDashboard(payload, wideState);
  assert.doesNotMatch(html, /<script>/i);
  assert.doesNotMatch(html, /<img\s+src=x/i);
  assert.doesNotMatch(html, /<svg\s+onload=/i);
  assert.match(html, /&lt;script&gt;alert\(&quot;xss&quot;\)&lt;\/script&gt;/);
  assert.match(html, /&lt;script&gt;modelXss\(\)&lt;\/script&gt;/);
  assert.match(html, /data-action="copy-hint"/);

  const queryXssHtml = renderDashboard(payload, {
    ...wideState,
    sessionQuery: `"><script>q()</script>`,
  });
  assert.doesNotMatch(queryXssHtml, /<script>/i);
  assert.match(queryXssHtml, /&quot;&gt;&lt;script&gt;q\(\)&lt;\/script&gt;/);

  const errHtml = renderErrorState(xss, 'zh');
  assert.doesNotMatch(errHtml, /<script>/i);
});

test('renders all three responsive states cleanly (inline, narrow side pane, wide full screen)', () => {
  const payload = makePayload();

  // 1. Inline summary
  const inlineSummaryHtml = renderDashboard(
    { ...payload, viewMode: 'inline_summary' },
    createInitialUIState(520),
  );
  assert.match(inlineSummaryHtml, /data-view="inline_summary"/);
  assert.match(inlineSummaryHtml, /inline-cols/);
  assert.match(inlineSummaryHtml, /inline-pace/);
  assert.match(inlineSummaryHtml, /42%/);
  assert.match(inlineSummaryHtml, /缓存命中 62%/);

  // 2. Inline session
  const inlineSessionHtml = renderDashboard(
    { ...payload, viewMode: 'inline_session' },
    createInitialUIState(520),
  );
  assert.match(inlineSessionHtml, /data-view="inline_session"/);
  assert.match(inlineSessionHtml, /Refactor MCP App UI/);
  assert.match(inlineSessionHtml, /Fix SQLite read-only path/);

  // 3. Narrow side pane (< 680px): Current session pinned FIRST above quota/spend
  const narrowState = { ...createInitialUIState(420), isLoading: false };
  const narrowHtml = renderDashboard(payload, narrowState);
  assert.match(narrowHtml, /data-view="dashboard-narrow"/);
  assert.match(narrowHtml, /data-section="sessions"/);
  assert.match(narrowHtml, /data-section="quota"/);
  assert.doesNotMatch(narrowHtml, /data-section="safety-audit"/);
  assert.match(narrowHtml, /data-section="spend"/);
  assert.match(narrowHtml, /data-section="models"/);
  assert.match(narrowHtml, /2 运行中/);
  assert.ok(
    narrowHtml.indexOf('data-section="sessions"') < narrowHtml.indexOf('data-section="quota"'),
    'Narrow sidebar must pin Current Session above Quota',
  );
  // Per-category session costs & copyable session ID button
  assert.match(narrowHtml, /\$0\.30/);
  assert.match(narrowHtml, /\$0\.55/);
  assert.match(narrowHtml, /\$0\.40/);
  assert.match(narrowHtml, /data-action="copy-session-id"/);
  // Pure 3-column model breakdown without blue progress bars, Top 2 + 其他 when > 3 models
  assert.match(narrowHtml, /69\.0%/);
  assert.match(narrowHtml, />其他<\/span>/);
  assert.match(narrowHtml, /10\.0%/);
  assert.doesNotMatch(narrowHtml, /model-bar-fill/);
  // Client-aligned 3 spend tabs (本月周期 / 本周期 / 每日), no 全部 tab and no currency/language toggle buttons
  assert.match(narrowHtml, /data-period="month"[^>]*>本月周期<\/button>/);
  assert.match(narrowHtml, /data-period="week"[^>]*>本周期<\/button>/);
  assert.match(narrowHtml, /data-period="today"[^>]*>每日<\/button>/);
  assert.doesNotMatch(narrowHtml, /data-period="all"/);
  assert.doesNotMatch(narrowHtml, />全部/);
  assert.doesNotMatch(narrowHtml, /data-action="toggle-currency"/);
  assert.doesNotMatch(narrowHtml, /data-action="toggle-language"/);
  // Footer drops "纯本地只读" and shows version
  assert.doesNotMatch(narrowHtml, /纯本地只读/);
  assert.doesNotMatch(narrowHtml, /Local read-only/i);
  assert.match(narrowHtml, /v0\.4\.0/);
  assert.doesNotMatch(narrowHtml, /Fix SQLite read-only path/);

  // Opening narrow inline session switcher reveals picker search & second session
  const narrowExpandedHtml = renderDashboard(payload, {
    ...narrowState,
    auxPickerOpen: true,
  });
  assert.match(narrowExpandedHtml, /data-narrow-session-search/);
  assert.match(narrowExpandedHtml, /Fix SQLite read-only path/);

  // 4. Wide full screen (>= 680px): 356px left rail + right focus session & sortable table
  const wideState = { ...createInitialUIState(1080), isLoading: false };
  const wideHtml = renderDashboard(payload, wideState);
  assert.match(wideHtml, /data-view="dashboard-wide"/);
  assert.match(wideHtml, /wide-grid/);
  assert.match(wideHtml, /wide-col-left/);
  assert.match(wideHtml, /wide-col-right/);
  assert.match(wideHtml, /data-section="focus-session"/);
  assert.match(wideHtml, /stacked-thin/);
  assert.match(wideHtml, /data-section="models"/);
  assert.match(wideHtml, /data-section="sessions-table"/);
  assert.match(wideHtml, /data-session-search/);
  assert.match(wideHtml, /data-action="toggle-only-running"/);
  assert.match(wideHtml, /data-action="sort-sessions" data-sort-by="cost"/);
  assert.match(wideHtml, /dev@example\.com/);
  assert.doesNotMatch(wideHtml, /纯本地只读/);
  assert.doesNotMatch(inlineSummaryHtml, /纯本地只读/);
  assert.doesNotMatch(inlineSummaryHtml, /Local read-only/i);

  // Live session filtering
  assert.equal(filterSessions(payload, 'sqlite').length, 1);
  const { tbodyHtml, countText } = renderSessionsTableBody(payload, 'sqlite');
  assert.equal(countText, '1 / 2');
  assert.match(tbodyHtml, /Fix SQLite read-only path/);
  assert.doesNotMatch(tbodyHtml, /Refactor MCP App UI/);

  // Loading view
  assert.match(renderLoading('en'), /Loading local usage metrics/);
});

test('graceful degradation: shows read-only hint without snapshot', () => {
  const payload = makePayload({
    preferences: { language: 'en', currency: 'CNY', billingDay: 0, cnyRate: 7.2 },
    officialQuota: {
      hasSnapshot: false,
      planTier: null,
      email: null,
      isStale: false,
      staleAgeSeconds: null,
      syncedAgeZh: '',
      syncedAgeEn: '',
      buckets: [],
      setupHintCommand: 'agy statusline',
    },
    runningAgents: {
      available: false,
      totalCount: 0,
      desktopCount: 0,
      cliCount: 0,
    },
  });

  const html = renderDashboard(payload, {
    ...createInitialUIState(420),
    period: 'today',
    isLoading: false,
  });
  assert.doesNotMatch(html, /data-section="safety-audit"/);
  assert.match(html, /strictly read-only/i);
  assert.match(html, /data-action="copy-hint"/);
  assert.match(html, /¥32\.40/);
  assert.doesNotMatch(html, /active<\/span>/);

  const inlineQuotaHtml = renderDashboard(
    { ...payload, viewMode: 'inline_quota' },
    createInitialUIState(520),
  );
  assert.match(inlineQuotaHtml, /data-view="inline_quota"/);
  assert.match(inlineQuotaHtml, /No official statusLine snapshot/);
  assert.match(inlineQuotaHtml, /Cache 62%/);
});

test('handles nullable safeLineFraction and inactive/elapsed quota buckets cleanly', () => {
  const base = makePayload();
  const payload = makePayload({
    officialQuota: {
      ...base.officialQuota,
      buckets: [
        {
          bucketId: 'third-party-bucket',
          windowKind: 'other',
          displayNameZh: '3P 模型限额',
          displayNameEn: '3P Model Limit',
          usedFraction: 0,
          usedPercentageInt: 0,
          remainingPercentageInt: 100,
          safeLineFraction: null,
          safeLinePercentageInt: null,
          isOverPace: false,
          isResetElapsed: false,
          remainingSecondsUntilReset: null,
          resetInZh: '-',
          resetInEn: '-',
        },
        {
          bucketId: 'gemini-5h-elapsed',
          windowKind: 'fiveHour',
          displayNameZh: '5 小时限额',
          displayNameEn: '5-hour limit',
          usedFraction: 0.6,
          usedPercentageInt: 60,
          remainingPercentageInt: 40,
          safeLineFraction: null,
          safeLinePercentageInt: null,
          isOverPace: false,
          isResetElapsed: true,
          remainingSecondsUntilReset: null,
          resetInZh: '-',
          resetInEn: '-',
        },
      ],
    },
  });

  // Narrow dashboard (zh) — unused 3p group auto-collapses by default, expands when toggled
  const zhCollapsedGroupHtml = renderDashboard(payload, { ...createInitialUIState(420), isLoading: false });
  assert.match(zhCollapsedGroupHtml, /第三方模型/);
  assert.match(zhCollapsedGroupHtml, /本周期未使用/);

  const zhHtml = renderDashboard(payload, {
    ...createInitialUIState(420),
    isLoading: false,
    expandedUnusedQuotaGroups: new Set(['3p']),
  });
  assert.doesNotMatch(zhHtml, /class="safe-marker"/);
  assert.doesNotMatch(zhHtml, /安全配速线 0%/);
  assert.doesNotMatch(zhHtml, /- 后重置/);
  assert.match(zhHtml, /无配速基准/);
  assert.match(zhHtml, /未激活/);
  assert.match(zhHtml, /已到重置时间/);
  assert.match(zhHtml, /等待重置刷新/);

  // Narrow dashboard (en)
  const enPayload: DashboardPayload = {
    ...payload,
    preferences: { ...payload.preferences, language: 'en' },
  };
  const enHtml = renderDashboard(enPayload, {
    ...createInitialUIState(420),
    isLoading: false,
    expandedUnusedQuotaGroups: new Set(['3p']),
  });
  assert.doesNotMatch(enHtml, /class="safe-marker"/);
  assert.doesNotMatch(enHtml, /Safe pace 0%/);
  assert.doesNotMatch(enHtml, /Resets in -/);
  assert.match(enHtml, /No pace baseline/);
  assert.match(enHtml, /Inactive/);
  assert.match(enHtml, /Window elapsed/);
  assert.match(enHtml, /Reset elapsed/);

  // Inline pace strip with nullable safeLineFraction & inactive/elapsed buckets
  const inlineHtml = renderDashboard(
    { ...payload, viewMode: 'inline_summary' },
    createInitialUIState(520),
  );
  assert.doesNotMatch(inlineHtml, /class="safe-marker"/);
  assert.match(inlineHtml, /0% · 未激活/);
  assert.match(inlineHtml, /60% · 已到重置/);
  assert.match(inlineHtml, /缓存命中 62%/);
});

test('collapsible sections hide body and render compact inline summaries when collapsed', () => {
  const payload = makePayload();
  const collapsedState = {
    ...createInitialUIState(420),
    isLoading: false,
    collapsedSections: new Set<'quota' | 'spend' | 'models' | 'sessions'>([
      'quota',
      'spend',
      'sessions',
    ]),
  };
  const narrowCollapsed = renderDashboard(payload, collapsedState);
  assert.match(narrowCollapsed, /data-section="quota"[^>]*is-collapsed|section is-collapsed" data-section="quota"/);
  assert.doesNotMatch(narrowCollapsed, /class="quota-list"/);
  assert.doesNotMatch(narrowCollapsed, /class="spend-hero-row"/);
  assert.doesNotMatch(narrowCollapsed, /class="aux-sess-trigger"/);

  // Wide mode models & sessions collapse
  const wideCollapsed = renderDashboard(payload, {
    ...collapsedState,
    viewportWidth: 960,
    collapsedSections: new Set(['models', 'sessions']),
  });
  assert.doesNotMatch(wideCollapsed, /class="model-list"/);
  assert.doesNotMatch(wideCollapsed, /class="session-table"/);
});

test('aligns macOS app palette levels, PlanTagView capsules, inverted Antigravity brand mark, dual share bar, and token dots', () => {
  const base = makePayload();
  const b0 = base.officialQuota.buckets[0]!;
  const b1 = base.officialQuota.buckets[1]!;
  const ultraPayload = makePayload({
    officialQuota: {
      ...base.officialQuota,
      planTier: 'Google AI Ultra',
      buckets: [
        { ...b0, bucketId: 'gemini-5h', usedFraction: 0.2, usedPercentageInt: 20, isOverPace: false, safeLineFraction: 0.3, safeLinePercentageInt: 30 },
        { ...b1, bucketId: 'gemini-weekly', usedFraction: 0.45, usedPercentageInt: 45, isOverPace: false, safeLineFraction: 0.5, safeLinePercentageInt: 50 },
        { ...b1, bucketId: 'claude-5h', usedFraction: 0.62, usedPercentageInt: 62, isOverPace: false, safeLineFraction: 0.7, safeLinePercentageInt: 70 },
        { ...b1, bucketId: 'gpt-5h', usedFraction: 0.8, usedPercentageInt: 80, isOverPace: false, safeLineFraction: 0.85, safeLinePercentageInt: 85 },
        { ...b0, bucketId: 'other-5h', usedFraction: 0.5, usedPercentageInt: 50, isOverPace: true, safeLineFraction: 0.35, safeLinePercentageInt: 35 },
      ],
    },
  });

  const html = renderDashboard(ultraPayload, { ...createInitialUIState(420), isLoading: false });
  // Inverted colorful Antigravity BrandMarkView (static when idle, flowing when refreshing/loading)
  assert.match(html, /M126\.248 12\.938C133\.748 7\.312 144\.998 11\.062/);
  assert.match(html, /#3891FF/);
  assert.match(html, /#3BCC61/);
  assert.match(html, /#FFD124/);
  assert.match(html, /#FC4D3D/);
  assert.doesNotMatch(html, /class="brand-icon is-flowing"/);
  const refreshingHtml = renderDashboard(ultraPayload, {
    ...createInitialUIState(420),
    isLoading: false,
    isRefreshing: true,
  });
  assert.match(refreshingHtml, /class="brand-icon is-flowing"/);
  const loadingHtml = renderLoading('zh');
  assert.match(loadingHtml, /class="brand-icon is-flowing"/);
  // PlanTagView capsules
  assert.match(html, /class="plan-tag plan-ultra">Ultra<\/span>/);
  assert.match(
    renderDashboard(
      makePayload({ officialQuota: { ...base.officialQuota, planTier: 'Max' } }),
      { ...createInitialUIState(420), isLoading: false },
    ),
    /class="plan-tag plan-max">Max<\/span>/,
  );
  assert.match(
    renderDashboard(base, { ...createInitialUIState(420), isLoading: false }),
    /class="plan-tag plan-pro">Pro<\/span>/,
  );
  // 5-step quota level classes + ThinBar crimson exceed gradient
  assert.match(html, /lvl-safe/);
  assert.match(html, /lvl-lime/);
  assert.match(html, /lvl-warn/);
  assert.match(html, /lvl-orange/);
  assert.match(html, /lvl-crit/);
  assert.match(html, /linear-gradient\(to right,var\(--aum-bar-lime\)/);
  // Spend hero 14-day mini bars (today highlighted) + 3-dot token breakdown + cache hit bar
  assert.match(html, /class="mini-bar today"/);
  assert.match(html, /class="token-dot input"/);
  assert.match(html, /class="token-dot output"/);
  assert.match(html, /class="token-dot cache"/);
  assert.match(html, /class="cache-bar-fill"/);
});

test('supports bidirectional session ID copy/paste, table sorting, only-running filter, and macOS billing day inheritance', () => {
  const payload = makePayload({
    preferences: {
      language: 'zh',
      currency: 'USD',
      billingDay: 23,
      cnyRate: 7.2,
      billingDaySource: 'mac_app',
      macAppBillingDay: 23,
    },
  });

  // 1. extractSessionNeedle strips conversation:// URI, markdown link, and whitespace
  assert.equal(
    extractSessionNeedle('  conversation://370705ab-91c2-4f08-9e12-77b10c92a401  '),
    '370705ab-91c2-4f08-9e12-77b10c92a401',
  );
  assert.equal(
    extractSessionNeedle('[Ref](conversation://2875c74e-1433-45ac-b26f-71a2a8ead014)'),
    '2875c74e-1433-45ac-b26f-71a2a8ead014',
  );
  assert.equal(extractSessionNeedle('  2875c74e  '), '2875c74e');
  assert.equal(extractSessionNeedle('   '), '');

  // 2. findUniqueSessionByIdNeedle matches UUID, 8-char prefix, and conversation:// URI, ignores < 8 chars
  const all = orderedSessions(payload);
  assert.equal(findUniqueSessionByIdNeedle(all, '2875c74')?.conversationId ?? null, null);
  assert.equal(
    findUniqueSessionByIdNeedle(all, '2875c74e')?.conversationId,
    '2875c74e-1433-45ac-b26f-71a2a8ead014',
  );
  assert.equal(
    findUniqueSessionByIdNeedle(all, 'conversation://2875c74e-1433-45ac-b26f-71a2a8ead014')?.conversationId,
    '2875c74e-1433-45ac-b26f-71a2a8ead014',
  );

  // 3. Selecting non-default session locks focus session, highlights selected row, and shows "跟随最新"
  const lockedWideHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    selectedSessionId: '2875c74e-1433-45ac-b26f-71a2a8ead014',
    copiedSessionId: '2875c74e-1433-45ac-b26f-71a2a8ead014',
  });
  assert.match(lockedWideHtml, /<h2 class="focus-title truncate"[^>]*>Fix SQLite read-only path<\/h2>/);
  assert.match(lockedWideHtml, /data-action="follow-latest">跟随最新<\/button>/);
  assert.match(lockedWideHtml, /✓ 已复制/);
  assert.match(
    lockedWideHtml,
    /class="selected" data-action="select-session" data-session-id="2875c74e-1433-45ac-b26f-71a2a8ead014"/,
  );

  // Narrow manual lock also shows "跟随最新"
  const lockedNarrowHtml = renderDashboard(payload, {
    ...createInitialUIState(400),
    isLoading: false,
    selectedSessionId: '2875c74e-1433-45ac-b26f-71a2a8ead014',
  });
  assert.match(lockedNarrowHtml, /data-action="follow-latest">跟随最新<\/button>/);
  assert.match(lockedNarrowHtml, /Fix SQLite read-only path/);

  // 4. Table sorting (asc/desc) and onlyRunning filter
  const ascByCost = sortSessions(all, 'cost', 'asc');
  assert.equal(ascByCost[0]?.shortId, '2875c74e');
  const descByTokens = sortSessions(all, 'tokens', 'desc');
  assert.equal(descByTokens[0]?.shortId, '370705ab');
  const ascByCache = sortSessions(all, 'cache', 'asc');
  assert.equal(ascByCache[0]?.shortId, '2875c74e');

  const runningOnly = renderSessionsTableBody(payload, '', { onlyRunning: true });
  assert.equal(runningOnly.countText, '1 / 2');
  assert.match(runningOnly.tbodyHtml, /Refactor MCP App UI/);
  assert.doesNotMatch(runningOnly.tbodyHtml, /Fix SQLite read-only path/);

  // 5. Billing day custom dropdown shows macOS app follow option selected when billingDaySource === 'mac_app'
  assert.doesNotMatch(lockedWideHtml, /<select\b/i);
  assert.match(lockedWideHtml, /data-select-trigger="billing-day"/);
  assert.match(lockedWideHtml, /data-select-value="-1"/);
  assert.match(lockedWideHtml, /跟随客户端（每月 23 日）/);
  const followSpec = resolveBillingDaySelectSpec(payload);
  assert.equal(followSpec.value, '-1');
  assert.equal(followSpec.options[0]?.value, '-1');
  assert.equal(followSpec.options[0]?.label, '跟随客户端（每月 23 日）');
  const followMenuHtml = renderSelectMenu({
    id: followSpec.id,
    options: followSpec.options,
    value: followSpec.value,
    activeIndex: 0,
    ariaLabelledBy: followSpec.ariaLabelledBy,
  });
  assert.match(
    followMenuHtml,
    /aria-selected="true"[^>]*data-select-option-idx="0"[^>]*data-select-option-value="-1"[^>]*>[\s\S]*跟随客户端（每月 23 日）/,
  );

  const pluginOverridePayload = makePayload({
    preferences: {
      language: 'zh',
      currency: 'USD',
      billingDay: 10,
      cnyRate: 7.2,
      billingDaySource: 'plugin',
      macAppBillingDay: 0,
    },
  });
  const pluginOverrideHtml = renderDashboard(
    pluginOverridePayload,
    { ...createInitialUIState(420), isLoading: false },
  );
  assert.doesNotMatch(pluginOverrideHtml, /<select\b/i);
  assert.match(pluginOverrideHtml, /data-select-value="10"/);
  assert.match(pluginOverrideHtml, /每月 10 日/);
  const overrideSpec = resolveBillingDaySelectSpec(pluginOverridePayload);
  assert.equal(overrideSpec.value, '10');
  assert.equal(overrideSpec.options[0]?.value, '-1');
  assert.equal(overrideSpec.options[0]?.label, '跟随客户端（自然月）');
  const overrideMenuHtml = renderSelectMenu({
    id: overrideSpec.id,
    options: overrideSpec.options,
    value: overrideSpec.value,
    activeIndex: 11,
    ariaLabelledBy: overrideSpec.ariaLabelledBy,
  });
  assert.match(
    overrideMenuHtml,
    /aria-selected="false"[^>]*data-select-option-value="-1"[^>]*>[\s\S]*跟随客户端（自然月）/,
  );
  assert.match(
    overrideMenuHtml,
    /aria-selected="true"[^>]*data-select-option-value="10"[^>]*>[\s\S]*每月 10 日/,
  );
});

test('resolves and renders data hover tips safely (mini bars, model rows, projected spend)', () => {
  const base = makePayload();
  const payload = makePayload({
    periods: {
      ...base.periods,
      month: {
        ...base.periods.month,
        projectedCostUSD: 245.5,
        projectedTokens: 52_000_000,
        projectionIsRunRate: false,
      },
      week: {
        ...base.periods.week,
        projectedCostUSD: 49.0,
        projectedTokens: 9_800_000,
        projectionIsRunRate: true,
      },
    },
    modelsByPeriod: {
      ...base.modelsByPeriod,
      month: base.modelsByPeriod.month.map((m, i) =>
        i === 0
          ? {
              ...m,
              uncachedInputTokens: 1_200_000,
              outputTokens: 450_000,
              cacheReadTokens: 8_000_000,
              cacheSavingsUSD: 18.4,
            }
          : m,
      ),
    },
  });
  const state = { ...createInitialUIState(420), isLoading: false };

  // 1. 14-day mini bar tip
  const barTip = resolveHoverTip(payload, state, 'bar:3');
  assert.ok(barTip);
  assert.equal(barTip.title, '2026-12-01');
  const barBubble = renderTipBubble(barTip);
  assert.match(barBubble, /980\.0K/);
  assert.match(barBubble, /\$4\.50/);

  // 2. Single model breakdown & Other group breakdown
  const modelTip = resolveHoverTip(payload, state, 'model:0');
  assert.ok(modelTip);
  const modelBubble = renderTipBubble(modelTip);
  assert.match(modelBubble, /Gemini 3 Pro/);
  assert.match(modelBubble, /1\.20M/);
  assert.match(modelBubble, /8\.00M/);
  assert.match(modelBubble, /\$18\.40/);

  const otherTip = resolveHoverTip(payload, state, 'model:other');
  assert.ok(otherTip);
  assert.equal(otherTip.title, '其他 2 个模型');
  const otherBubble = renderTipBubble(otherTip);
  assert.match(otherBubble, /Gemini 3 Flash/);
  assert.match(otherBubble, /GPT-OSS 120B/);

  // 4. Projected spend basis (calibrated vs run-rate) + XSS escaping
  const projCalibrated = resolveHoverTip(payload, state, 'projected');
  assert.ok(projCalibrated);
  assert.equal(projCalibrated.title, '满额预计用量');
  assert.match(renderTipBubble(projCalibrated), /~52\.00M/);

  const projRunRate = resolveHoverTip(payload, { ...state, period: 'week' }, 'projected');
  assert.ok(projRunRate);
  assert.equal(projRunRate.title, '按当前节奏预计');

  const xssBubble = renderTipBubble({
    title: '<script>alert(1)</script>',
    rows: [{ label: '<img onerror=alert(2)>', value: '100' }],
    note: '<b>raw</b>',
  });
  assert.doesNotMatch(xssBubble, /<script>|<img|<b>/);
});

test('formats multiplier >=10x and compact chars cleanly', () => {
  assert.equal(formatMultiplier(12.34), '12.3×');
  assert.equal(formatCompactChars(299_500), '300K');
  assert.equal(formatCompactChars(1_250_000), '1.25M');
});

test('model tooltip and focus session render thinking token breakdown only when thinkingTokens > 0', () => {
  const base = makePayload();
  const baseModel = base.modelsByPeriod.month[0]!;
  const baseSession = base.sessions[0]!;
  const withoutThinking = makePayload({
    modelsByPeriod: {
      ...base.modelsByPeriod,
      month: [
        {
          ...baseModel,
          outputTokens: 1000,
          thinkingTokens: undefined,
        },
      ],
    },
  });
  const tipNoThink = resolveHoverTip(withoutThinking, { ...createInitialUIState(420), period: 'month' }, 'model:0');
  assert.ok(tipNoThink);
  assert.doesNotMatch(renderTipBubble(tipNoThink), /思考 Token|Thinking/);

  const withThinking = makePayload({
    modelsByPeriod: {
      ...base.modelsByPeriod,
      month: [
        {
          ...baseModel,
          outputTokens: 1000,
          thinkingTokens: 420,
          thinkingShare: 0.42,
        },
      ],
    },
    sessions: [
      {
        ...baseSession,
        outputTokens: 1000,
        thinkingTokens: 420,
        thinkingShare: 0.42,
      },
    ],
    activeSession: {
      ...baseSession,
      outputTokens: 1000,
      thinkingTokens: 420,
      thinkingShare: 0.42,
    },
  });
  const tipThink = resolveHoverTip(withThinking, { ...createInitialUIState(420), period: 'month' }, 'model:0');
  assert.ok(tipThink);
  assert.match(renderTipBubble(tipThink), /思考 Token/);
  assert.match(renderTipBubble(tipThink), /420 \(42%\)/);

  const wideHtml = renderDashboard(withThinking, { ...createInitialUIState(900), isLoading: false });
  assert.match(wideHtml, /含思考 420 \(42%\)/);
  assert.doesNotMatch(wideHtml, /update-banner/);

  const withPending = makePayload({ runningPluginVersion: '0.3.1-beta.1', pendingPluginVersion: '0.3.1' });
  const bannerHtml = renderDashboard(withPending, { ...createInitialUIState(900), isLoading: false });
  assert.match(bannerHtml, /class="update-banner"/);
  assert.match(bannerHtml, /v0\.3\.1/);
  assert.match(bannerHtml, /v0\.3\.1-beta\.1/);
});

test('narrow and wide-rail output speed section tracks focused session, toggles dot plot, collapses cleanly, and sanitizes XSS', () => {
  assert.equal(formatTtftMs(420), '420ms');
  assert.equal(formatTtftMs(9720), '9.7s');
  assert.equal(formatTtftMs(-5), null);
  assert.equal(formatTtftMs(null), null);
  assert.match(formatClockHHMM(Date.parse('2026-12-02T08:13:00Z')), /^\d{2}:\d{2}$/);
  assert.match(formatClockHHMM(Date.parse('2026-12-02T08:13:00Z'), true), /^\d{2}\/\d{2} \d{2}:\d{2}$/);

  const base = makePayload();
  const s1Speed = {
    recent5mTokPerSec: 151.4,
    sessionTokPerSec: 148.2,
    displayTokPerSec: 151.4,
    replyCount: 163,
    latestModelName: 'Gemini 4 Neon High',
    samples: [
      {
        id: 0,
        timestampMs: Date.parse('2026-12-01T09:10:00.000Z'),
        tokensPerSec: 120.5,
        outputTokens: 320,
        modelDisplayName: 'Gemini 4 Neon High',
        ttftMs: 1800,
        isExact: true,
      },
      {
        id: 1,
        timestampMs: Date.parse('2026-12-01T09:40:00.000Z'),
        tokensPerSec: 182.0,
        outputTokens: 840,
        modelDisplayName: 'Gemini 4 Neon High',
        ttftMs: 900,
        isExact: true,
      },
      {
        id: 2,
        timestampMs: Date.parse('2026-12-01T09:59:45.000Z'),
        tokensPerSec: 151.4,
        outputTokens: 436,
        modelDisplayName: 'Gemini 4 Neon High',
        ttftMs: 9700,
        isExact: true,
      },
    ],
    isRecentlyActive: true,
    lastResponseAgeSeconds: 15,
    isExact: true,
    averageTtftMs: 9700,
    exactSampleCount: 163,
  };
  const s2Speed = {
    recent5mTokPerSec: null,
    sessionTokPerSec: 64.2,
    displayTokPerSec: 64.2,
    replyCount: 7,
    latestModelName: 'Claude Sonnet 4.5',
    samples: [
      {
        id: 0,
        timestampMs: Date.parse('2026-12-01T08:00:00.000Z'),
        tokensPerSec: 58.0,
        outputTokens: 500,
        modelDisplayName: 'Claude Sonnet 4.5',
        isExact: false,
      },
      {
        id: 1,
        timestampMs: Date.parse('2026-12-01T08:15:00.000Z'),
        tokensPerSec: 70.4,
        outputTokens: 650,
        modelDisplayName: 'Claude Sonnet 4.5',
        isExact: false,
      },
    ],
    isRecentlyActive: false,
    lastResponseAgeSeconds: 6300,
    isExact: false,
    averageTtftMs: null,
    exactSampleCount: 0,
  };

  const payload = makePayload({
    activeSession: { ...base.sessions[0]!, outputSpeed: s1Speed },
    sessions: [
      { ...base.sessions[0]!, outputSpeed: s1Speed },
      { ...base.sessions[1]!, outputSpeed: s2Speed },
    ],
  });

  // 1. Narrow sidebar places Output Speed between Current Session and Quota with compact sparkline by default
  const narrowHtml = renderDashboard(payload, { ...createInitialUIState(420), isLoading: false });
  assert.match(narrowHtml, /data-section="output-speed"/);
  assert.ok(
    narrowHtml.indexOf('data-section="sessions"') <
      narrowHtml.indexOf('data-section="output-speed"') &&
      narrowHtml.indexOf('data-section="output-speed"') <
        narrowHtml.indexOf('data-section="quota"'),
  );
  assert.match(narrowHtml, />151<\/span>/);
  assert.match(narrowHtml, /TTFT 9\.7s/);
  assert.match(narrowHtml, /生成活跃 · 15s 前/);
  assert.match(narrowHtml, /data-speed-sparkline/);
  assert.doesNotMatch(narrowHtml, /data-speed-dot-chart/);

  // 2. Expanding dot plot renders scatter dots + session summary button
  const dotHtml = renderDashboard(payload, {
    ...createInitialUIState(420),
    isLoading: false,
    showSpeedDotChart: true,
  });
  assert.match(dotHtml, /data-speed-dot-chart/);
  assert.match(dotHtml, /data-dot-idx="2"/);
  assert.match(dotHtml, /148 tok\/s/);
  assert.match(dotHtml, /本会话 · 163 次/);
  assert.doesNotMatch(dotHtml, /data-speed-sparkline/);

  // 3. Wide view places narrow Output Speed inside left rail and follows clicked session selection
  const wideDefaultHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    showSpeedDotChart: true,
  });
  assert.ok(
    wideDefaultHtml.indexOf('class="wide-col-left"') <
      wideDefaultHtml.indexOf('data-section="output-speed"') &&
      wideDefaultHtml.indexOf('data-section="output-speed"') <
        wideDefaultHtml.indexOf('class="wide-col-right"'),
  );
  assert.match(wideDefaultHtml, />151<\/span>/);

  const wideSelectedSecond = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    showSpeedDotChart: true,
    selectedSessionId: base.sessions[1]!.conversationId,
  });
  assert.match(wideSelectedSecond, />~64<\/span>/);
  assert.match(wideSelectedSecond, /Claude Sonnet 4\.5/);
  assert.match(wideSelectedSecond, /本会话 · 7 次/);
  assert.doesNotMatch(wideSelectedSecond, /TTFT 9\.7s/);
  assert.match(wideSelectedSecond, /Fix SQLite read-only path/);

  // 4. Collapsing output-speed shows compact inline summary and hides chart body
  const collapsedHtml = renderOutputSpeedSection(
    payload,
    {
      ...createInitialUIState(420),
      isLoading: false,
      collapsedSections: new Set(['output-speed']),
    },
    false,
  );
  assert.match(collapsedHtml, /is-collapsed/);
  assert.match(collapsedHtml, /151/);
  assert.match(collapsedHtml, /9\.7s/);
  assert.doesNotMatch(collapsedHtml, /class="speed-body"/);

  // 5. Sparkline & dot geometry + hover captions + speed hover tip
  assert.equal(computeSparklinePoints(s1Speed.samples).length, 3);
  const dotPts = computeSpeedDotPoints(s1Speed.samples);
  assert.equal(dotPts.length, 3);
  assert.equal(dotPts[2]!.isLatest, true);
  assert.match(formatSparkSampleCaption(s1Speed.samples[2]!), /151 tok\/s · 436 · TTFT 9\.7s/);
  assert.match(
    formatDotSampleCaption(s1Speed.samples[2]!),
    /151 tok\/s · 436 tokens · Gemini 4 Neon High/,
  );

  const speedTip = resolveHoverTip(payload, { ...createInitialUIState(420), isLoading: false }, 'speed');
  assert.ok(speedTip);
  const tipHtml = renderTipBubble(speedTip);
  assert.match(tipHtml, /流式输出速度/);
  assert.match(tipHtml, /近 5 分钟均值/);
  assert.match(tipHtml, /本会话均值/);
  assert.match(tipHtml, /平均首字延迟 \(TTFT\)/);

  // 6. Empty speed state & XSS sanitization
  const noSpeedPayload = makePayload({
    activeSession: { ...base.sessions[0]!, outputSpeed: null },
    sessions: [{ ...base.sessions[0]!, outputSpeed: null }],
  });
  const emptySpeedHtml = renderOutputSpeedSection(
    noSpeedPayload,
    { ...createInitialUIState(420), isLoading: false },
    false,
  );
  assert.match(emptySpeedHtml, /当前会话暂无输出速度样本/);

  const xssPayload = makePayload({
    activeSession: {
      ...base.sessions[0]!,
      outputSpeed: {
        ...s1Speed,
        latestModelName: '<script>speedXss()</script>',
      },
    },
    sessions: [
      {
        ...base.sessions[0]!,
        outputSpeed: {
          ...s1Speed,
          latestModelName: '<script>speedXss()</script>',
        },
      },
    ],
  });
  const xssHtml = renderOutputSpeedSection(
    xssPayload,
    { ...createInitialUIState(420), isLoading: false },
    false,
  );
  assert.doesNotMatch(xssHtml, /<script>/i);
  assert.match(xssHtml, /&lt;script&gt;speedXss\(\)&lt;\/script&gt;/);
});

test('renderDashboard renders CLI and Desktop session source tags and supports filtering by source', () => {
  const base = makePayload();
  const baseSession = base.sessions[0]!;
  const cliSession = {
    ...baseSession,
    conversationId: 'cli-conv-11112222',
    shortId: 'cli-conv',
    title: 'Headless Harness Run',
    source: 'cli' as const,
  };
  const desktopSession = {
    ...baseSession,
    conversationId: 'desk-conv-33334444',
    shortId: 'desk-con',
    title: 'Desktop Workspace Chat',
    source: 'desktop' as const,
  };
  const payload = makePayload({
    activeSession: cliSession,
    sessions: [cliSession, desktopSession],
  });

  const wideHtml = renderDashboard(payload, { ...createInitialUIState(900), isLoading: false });
  assert.match(wideHtml, /class="source-tag source-cli mono"/);
  assert.match(wideHtml, />CLI</);
  assert.match(wideHtml, /class="source-tag source-desktop"/);
  assert.match(wideHtml, />桌面</);

  const narrowHtml = renderDashboard(payload, { ...createInitialUIState(420), isLoading: false, auxPickerOpen: true });
  assert.match(narrowHtml, /class="source-tag source-cli mono"/);
  assert.match(narrowHtml, /class="source-tag source-desktop"/);

  const cliFiltered = filterSessions(payload, 'cli');
  assert.equal(cliFiltered.length, 1);
  assert.equal(cliFiltered[0]?.conversationId, 'cli-conv-11112222');

  const desktopFiltered = filterSessions(payload, '桌面');
  assert.equal(desktopFiltered.length, 1);
  assert.equal(desktopFiltered[0]?.conversationId, 'desk-conv-33334444');
});

test('wide sessions table emits semantic column classes and inline responsive model label safely', () => {
  const base = makePayload();
  const xssSession = {
    ...base.sessions[0]!,
    primaryModel: '<b>raw</b>',
    displayModel: '<script>inlineModelXss()</script>',
  };
  const payload = makePayload({
    activeSession: xssSession,
    sessions: [xssSession, base.sessions[1]!],
  });

  const narrowWideHtml = renderDashboard(payload, {
    ...createInitialUIState(775),
    isLoading: false,
  });
  assert.match(narrowWideHtml, /data-view="dashboard-wide"/);
  assert.doesNotMatch(narrowWideHtml, /<colgroup>/);
  assert.match(narrowWideHtml, /<th class="col-sess">/);
  assert.match(narrowWideHtml, /<th class="col-model">/);
  assert.match(narrowWideHtml, /<th class="num col-tokens">/);
  assert.match(narrowWideHtml, /<th class="num col-cache">/);
  assert.match(narrowWideHtml, /<th class="num col-cost">/);
  assert.match(narrowWideHtml, /<th class="num col-updated">/);
  assert.match(narrowWideHtml, /<td class="col-sess">/);
  assert.match(narrowWideHtml, /<td class="col-model">/);
  assert.match(narrowWideHtml, /<span class="cell-sess-suffix truncate">/);
  assert.match(
    narrowWideHtml,
    /<span class="cell-sess-model truncate" title="&lt;b&gt;raw&lt;\/b&gt;">&lt;script&gt;inlineModelXss\(\)&lt;\/script&gt;<\/span>/,
  );
  assert.doesNotMatch(narrowWideHtml, /<script>/i);
});

test('renders projection copy, prefers projectedRemainingCostUSD, and keeps tooltips concise', () => {
  const base = makePayload();
  const payloadZh = makePayload({
    preferences: { ...base.preferences, language: 'zh', currency: 'USD' },
    periods: {
      ...base.periods,
      month: {
        ...base.periods.month,
        elapsedDays: 17,
        totalDays: 30,
        estimatedCostUSD: 1946,
        projectedCostUSD: 3580,
        projectedTokens: 8_200_000_000,
        projectedRemainingCostUSD: 1634,
        projectionIsRunRate: true,
      },
      week: {
        ...base.periods.week,
        elapsedDays: 4,
        totalDays: 7,
        estimatedCostUSD: 900, // includes Claude spend; 2400 - 900 = 1500 != 1800
        projectedCostUSD: 2400,
        projectedTokens: 6_800_000_000,
        projectedRemainingCostUSD: 1800,
        projectionIsRunRate: false,
      },
    },
  });

  // 1. Month run-rate (zh)
  const monthZhHtml = renderDashboard(payloadZh, {
    ...createInitialUIState(420),
    period: 'month',
    isLoading: false,
  });
  assert.match(monthZhHtml, /预计 \$3,580/);
  assert.match(monthZhHtml, /第 17 \/ 30 天 · 预计还剩 \$1,634/);

  // 2. Week calibrated full-limit (zh): prefers projectedRemainingCostUSD ($1,800 over $1,500)
  const weekZhHtml = renderDashboard(payloadZh, {
    ...createInitialUIState(420),
    period: 'week',
    isLoading: false,
  });
  assert.match(weekZhHtml, /预计 \$2,400/);
  assert.match(weekZhHtml, /第 4 \/ 7 天 · 预计还剩 \$1,800/);
  assert.doesNotMatch(weekZhHtml, /\$1,500/);

  // 3. English copy for both modes
  const payloadEn = {
    ...payloadZh,
    preferences: { ...payloadZh.preferences, language: 'en' as const },
  };
  const monthEnHtml = renderDashboard(payloadEn, {
    ...createInitialUIState(420),
    period: 'month',
    isLoading: false,
  });
  assert.match(monthEnHtml, /→ \$3,580/);
  assert.match(monthEnHtml, /Day 17 of 30 · \$1,634 left/);

  const weekEnHtml = renderDashboard(payloadEn, {
    ...createInitialUIState(420),
    period: 'week',
    isLoading: false,
  });
  assert.match(weekEnHtml, /→ \$2,400/);
  assert.match(weekEnHtml, /Day 4 of 7 · \$1,800 left/);

  // 4. Explicit projectedRemainingCostUSD = 0 is respected (does NOT fall back to projected - spent)
  const zeroLeftPayload = makePayload({
    periods: {
      ...payloadZh.periods,
      week: {
        ...payloadZh.periods.week,
        projectedRemainingCostUSD: 0,
      },
    },
  });
  const zeroLeftHtml = renderDashboard(zeroLeftPayload, {
    ...createInitialUIState(420),
    period: 'week',
    isLoading: false,
  });
  assert.match(zeroLeftHtml, /预计还剩 \$0/);

  // 5. Fallback when projectedRemainingCostUSD is omitted (legacy payload compatibility)
  const legacyPayload = makePayload({
    periods: {
      ...payloadZh.periods,
      week: {
        ...payloadZh.periods.week,
        projectedRemainingCostUSD: undefined,
      },
    },
  });
  const legacyHtml = renderDashboard(legacyPayload, {
    ...createInitialUIState(420),
    period: 'week',
    isLoading: false,
  });
  assert.match(legacyHtml, /预计还剩 \$1,500/);

  // 6. Hover tooltips (zh & en) for month run-rate, week calibrated, and week run-rate
  const monthTipZh = resolveHoverTip(
    payloadZh,
    { ...createInitialUIState(420), period: 'month', isLoading: false },
    'projected',
  );
  assert.ok(monthTipZh);
  assert.equal(monthTipZh.title, '按当前节奏预计');
  assert.equal(monthTipZh.note, '按本周期日均消耗推算。');

  const monthTipEn = resolveHoverTip(
    payloadEn,
    { ...createInitialUIState(420), period: 'month', isLoading: false },
    'projected',
  );
  assert.ok(monthTipEn);
  assert.equal(monthTipEn.title, 'Projected at current pace');
  assert.equal(monthTipEn.note, 'Extrapolated from current daily pace.');

  const weekCalibTipZh = resolveHoverTip(
    payloadZh,
    { ...createInitialUIState(420), period: 'week', isLoading: false },
    'projected',
  );
  assert.ok(weekCalibTipZh);
  assert.equal(weekCalibTipZh.title, '满额预计用量');
  assert.equal(
    weekCalibTipZh.note,
    '结合多点斜率与历史周期先验推算用满 100% 周额度时的大致总量，仅供体感参考。',
  );

  const weekCalibTipEn = resolveHoverTip(
    payloadEn,
    { ...createInitialUIState(420), period: 'week', isLoading: false },
    'projected',
  );
  assert.ok(weekCalibTipEn);
  assert.equal(weekCalibTipEn.title, 'Projected full-limit usage');
  assert.equal(
    weekCalibTipEn.note,
    'Calibrated from active-cycle slope and prior-cycle history assuming 100% weekly quota usage.',
  );

  const weekRunRatePayloadZh = makePayload({
    preferences: { ...base.preferences, language: 'zh', currency: 'USD' },
    periods: {
      ...payloadZh.periods,
      week: {
        ...payloadZh.periods.week,
        projectionIsRunRate: true,
      },
    },
  });
  const weekRunRateTipZh = resolveHoverTip(
    weekRunRatePayloadZh,
    { ...createInitialUIState(420), period: 'week', isLoading: false },
    'projected',
  );
  assert.ok(weekRunRateTipZh);
  assert.equal(weekRunRateTipZh.title, '按当前节奏预计');
  assert.equal(
    weekRunRateTipZh.note,
    '本周有效配额样本尚不足，暂按本周期日均消耗推算。',
  );

  const weekRunRateTipEn = resolveHoverTip(
    {
      ...weekRunRatePayloadZh,
      preferences: { ...weekRunRatePayloadZh.preferences, language: 'en' as const },
    },
    { ...createInitialUIState(420), period: 'week', isLoading: false },
    'projected',
  );
  assert.ok(weekRunRateTipEn);
  assert.equal(weekRunRateTipEn.title, 'Projected at current pace');
  assert.equal(
    weekRunRateTipEn.note,
    'Not enough weekly quota samples yet; extrapolated from current daily pace.',
  );
});

function makeContextFixture(
  overrides: Partial<SessionContextSummaryPayload> = {},
): SessionContextSummaryPayload {
  return {
    currentTokens: 274_150,
    contextWindowTokens: 1_000_000,
    peakContextTokens: 518_000,
    latestCacheReadTokens: 248_400,
    latestUncachedInputTokens: 19_600,
    latestThinkingTokens: 4_320,
    latestReplyTokens: 1_830,
    compactionCount: 2,
    ...overrides,
  };
}

function makePeakRequestFixture(
  overrides: Partial<SessionPeakRequestSummaryPayload> = {},
): SessionPeakRequestSummaryPayload {
  return {
    turnIndex: 4,
    timestampMs: Date.parse('2026-12-01T09:26:52.000Z'),
    model: 'gemini-4-neon-xhigh',
    displayModel: 'Gemini 4 Neon XHigh',
    estimatedCostUSD: 3.14,
    uncachedInputTokens: 44_600,
    cacheReadTokens: 473_400,
    outputTokens: 18_940,
    thinkingTokens: 14_620,
    shareOfSessionCost: 0.452,
    ...overrides,
  };
}

function makeSessionRequestsFixture(conversationId: string): SessionRequestsPayload {
  const requests: SessionRequestItemPayload[] = [
    {
      turnIndex: 1,
      timestampMs: Date.parse('2026-12-01T09:02:11.000Z'),
      model: 'gemini-4-neon-high',
      displayModel: 'Gemini 4 Neon High',
      uncachedInputTokens: 42_800,
      cacheReadTokens: 0,
      outputTokens: 3_820,
      replyTokens: 3_820,
      contextTokens: 42_800,
      cacheHitRate: 0,
      estimatedCostUSD: 0.41,
      cacheSavingsUSD: 0,
      isUnpriced: false,
      isPeakCost: false,
    },
    {
      turnIndex: 2,
      timestampMs: Date.parse('2026-12-01T09:08:03.000Z'),
      model: 'gemini-4-neon-high',
      displayModel: 'Gemini 4 Neon High',
      uncachedInputTokens: 24_600,
      cacheReadTokens: 152_100,
      outputTokens: 4_650,
      thinkingTokens: 3_120,
      replyTokens: 1_530,
      contextTokens: 176_700,
      cacheHitRate: 0.861,
      estimatedCostUSD: 0.62,
      cacheSavingsUSD: 0.27,
      isUnpriced: false,
      ttftMs: 4_900,
      streamingMs: 16_200,
      tokensPerSec: 287.0,
      isPeakCost: false,
    },
    {
      turnIndex: 3,
      timestampMs: Date.parse('2026-12-01T09:17:19.000Z'),
      model: 'gemini-4-neon-xhigh',
      displayModel: 'Gemini 4 Neon XHigh',
      uncachedInputTokens: 31_400,
      cacheReadTokens: 329_000,
      outputTokens: 8_420,
      thinkingTokens: 6_180,
      replyTokens: 2_240,
      contextTokens: 360_400,
      cacheHitRate: 0.913,
      estimatedCostUSD: 1.42,
      cacheSavingsUSD: 0.59,
      isUnpriced: false,
      ttftMs: 7_100,
      streamingMs: 26_100,
      tokensPerSec: 322.6,
      isPeakCost: false,
    },
    {
      turnIndex: 4,
      timestampMs: Date.parse('2026-12-01T09:26:52.000Z'),
      model: 'gemini-4-neon-xhigh',
      displayModel: 'Gemini 4 Neon XHigh',
      uncachedInputTokens: 44_600,
      cacheReadTokens: 473_400,
      outputTokens: 18_940,
      thinkingTokens: 14_620,
      replyTokens: 4_320,
      contextTokens: 518_000,
      cacheHitRate: 0.914,
      estimatedCostUSD: 3.14,
      cacheSavingsUSD: 0.85,
      isUnpriced: false,
      ttftMs: 11_400,
      streamingMs: 54_200,
      tokensPerSec: 349.4,
      isPeakCost: true,
    },
    {
      turnIndex: 5,
      timestampMs: Date.parse('2026-12-01T09:29:15.000Z'),
      model: 'gemini-4-neon-xhigh',
      displayModel: 'Gemini 4 Neon XHigh',
      uncachedInputTokens: 16_200,
      cacheReadTokens: 28_400,
      outputTokens: 4_120,
      thinkingTokens: 2_840,
      replyTokens: 1_280,
      contextTokens: 44_600,
      cacheHitRate: 0.637,
      estimatedCostUSD: 0.35,
      cacheSavingsUSD: 0.05,
      isUnpriced: false,
      ttftMs: 4_100,
      streamingMs: 13_200,
      tokensPerSec: 312.1,
      isPeakCost: false,
      compactionFromTokens: 518_000,
      compactionToTokens: 44_600,
    },
    {
      turnIndex: 6,
      timestampMs: Date.parse('2026-12-01T09:42:10.000Z'),
      model: 'gemini-4-neon-high',
      displayModel: 'Gemini 4 Neon High',
      uncachedInputTokens: 19_600,
      cacheReadTokens: 248_400,
      outputTokens: 6_150,
      thinkingTokens: 4_320,
      replyTokens: 1_830,
      contextTokens: 268_000,
      cacheHitRate: 0.927,
      estimatedCostUSD: 1.01,
      cacheSavingsUSD: 0.45,
      isUnpriced: false,
      ttftMs: 6_500,
      streamingMs: 18_900,
      tokensPerSec: 325.4,
      isPeakCost: false,
      compactionFromTokens: 410_000,
      compactionToTokens: 268_000,
    },
  ];
  return {
    schemaVersion: 1,
    conversationId,
    shortId: conversationId.slice(0, 8),
    title: 'Refactor MCP App UI',
    totalCount: requests.length,
    estimatedCostUSD: 6.95,
    compactionCount: 2,
    peakTurnIndex: 4,
    requests,
  };
}

test('single-bar session context summary renders 4-segment bar, peak tick, compaction copy, and avoids single-char abbreviations in zh and en', () => {
  const base = makePayload();
  const baseSession = base.sessions[0]!;
  const sessionWithCtx = {
    ...baseSession,
    turnCount: 6,
    contextSummary: makeContextFixture(),
    peakRequest: makePeakRequestFixture(),
  };
  const uncompactedSession = {
    ...base.sessions[1]!,
    turnCount: 3,
    contextSummary: makeContextFixture({
      currentTokens: 110_000,
      contextWindowTokens: 400_000,
      peakContextTokens: 110_000,
      latestCacheReadTokens: 80_000,
      latestUncachedInputTokens: 20_000,
      latestThinkingTokens: 6_000,
      latestReplyTokens: 4_000,
      compactionCount: 0,
    }),
    peakRequest: null,
  };

  const payloadZh = makePayload({
    activeSession: sessionWithCtx,
    sessions: [sessionWithCtx, uncompactedSession],
  });

  // 1. Wide Chinese: full labels, single segmented bar, peak tick, clickable "已压缩 2 次", remaining free tokens
  const wideZh = renderDashboard(payloadZh, {
    ...createInitialUIState(1080),
    isLoading: false,
  });
  assert.match(wideZh, /data-context-summary="wide"/);
  assert.match(wideZh, /当前上下文/);
  assert.match(wideZh, /data-action="wide-open-compactions">已压缩 2 次<\/button>/);
  assert.match(wideZh, />274K<\/strong><span> \/ 1M \(27\.4%\) · 峰值 518K<\/span>/);
  assert.match(wideZh, /class="ctx-seg-cache"/);
  assert.match(wideZh, /class="ctx-seg-input"/);
  assert.match(wideZh, /class="ctx-seg-thinking"/);
  assert.match(wideZh, /class="ctx-seg-reply"/);
  assert.match(wideZh, /class="ctx-peak-marker" style="left:51\.8%"/);
  assert.match(wideZh, />历史缓存<\/span>/);
  assert.match(wideZh, />新增输入<\/span>/);
  assert.match(wideZh, />思考过程<\/span>/);
  assert.match(wideZh, />模型回复<\/span>/);
  assert.match(wideZh, /剩余 726K/);
  assert.doesNotMatch(wideZh, />[缓入思回峰]</);

  // 2. Narrow Chinese: "上下文", clickable "已压缩 2 次" (NOT "压缩 2 次"), 2x2 grid with full labels
  const narrowZh = renderDashboard(payloadZh, {
    ...createInitialUIState(400),
    isLoading: false,
  });
  assert.match(narrowZh, /data-context-summary="narrow"/);
  assert.match(narrowZh, /<span class="ctx-label">上下文<\/span>/);
  assert.match(narrowZh, /data-action="aux-open-compactions">已压缩 2 次<\/button>/);
  assert.doesNotMatch(narrowZh, />压缩 2 次<\/button>/);
  assert.match(narrowZh, />274K<\/strong><span> \/ 1M · 峰值 518K<\/span>/);
  assert.match(narrowZh, /class="ctx-legend-narrow"/);
  assert.match(narrowZh, />历史缓存<\/span>/);
  assert.match(narrowZh, />新增输入<\/span>/);
  assert.match(narrowZh, />思考过程<\/span>/);
  assert.match(narrowZh, />模型回复<\/span>/);
  assert.doesNotMatch(narrowZh, />[缓入思回峰]</);

  // 3. Zero compactions renders muted "未压缩" / "No compactions" and respects 400K window
  const wideUncompactedZh = renderDashboard(payloadZh, {
    ...createInitialUIState(1080),
    isLoading: false,
    selectedSessionId: uncompactedSession.conversationId,
  });
  assert.match(wideUncompactedZh, /class="ctx-uncompacted">未压缩<\/span>/);
  assert.doesNotMatch(wideUncompactedZh, /data-action="wide-open-compactions"/);
  assert.match(wideUncompactedZh, / \/ 400K \(27\.5%\) · 峰值 110K/);
  assert.match(wideUncompactedZh, /剩余 290K/);

  // 4. English copy for both wide & narrow (compacted & uncompacted)
  const payloadEn: DashboardPayload = {
    ...payloadZh,
    preferences: { ...payloadZh.preferences, language: 'en' },
  };
  const wideEn = renderDashboard(payloadEn, {
    ...createInitialUIState(1080),
    isLoading: false,
  });
  assert.match(wideEn, /Current context/);
  assert.match(wideEn, /Compacted 2×/);
  assert.match(wideEn, /Peak 518K/);
  assert.match(wideEn, />Cache<\/span>/);
  assert.match(wideEn, />New input<\/span>/);
  assert.match(wideEn, />Thinking<\/span>/);
  assert.match(wideEn, />Reply<\/span>/);
  assert.match(wideEn, /Free 726K/);

  const narrowEn = renderDashboard(payloadEn, {
    ...createInitialUIState(400),
    isLoading: false,
    selectedSessionId: uncompactedSession.conversationId,
  });
  assert.match(narrowEn, /<span class="ctx-label">Context<\/span>/);
  assert.match(narrowEn, /No compactions/);

  // 5. Omitted cleanly when contextSummary is missing or currentTokens === 0
  const noCtxPayload = makePayload({
    activeSession: { ...baseSession, contextSummary: null },
    sessions: [{ ...baseSession, contextSummary: null }],
  });
  const noCtxHtml = renderDashboard(noCtxPayload, {
    ...createInitialUIState(1080),
    isLoading: false,
  });
  assert.doesNotMatch(noCtxHtml, /data-context-summary/);
});

test('request details panel defaults to collapsed and honors showCollapsedPeakCost preference', () => {
  const initState = createInitialUIState(1080);
  assert.equal(initState.wideRequestsExpanded, false);
  assert.equal(initState.auxRequestsExpanded, false);
  assert.equal(initState.requestFilterMode, 'all');
  assert.equal(initState.auxRequestListMode, 'top5');
  assert.equal(initState.requestSortBy, 'turn');
  assert.equal(initState.requestSortDir, 'desc');
  assert.equal(initState.selectedRequestTurn, null);
  assert.deepEqual(initState.requestsByConversationId, {});

  const base = makePayload();
  const sess = {
    ...base.sessions[0]!,
    turnCount: 6,
    contextSummary: makeContextFixture(),
    peakRequest: makePeakRequestFixture(),
  };

  // Default (showCollapsedPeakCost omitted -> true) shows amber peak summary on collapsed bar
  const payloadDefault = makePayload({
    activeSession: sess,
    sessions: [sess],
  });
  const wideCollapsedShow = renderDashboard(payloadDefault, {
    ...createInitialUIState(1080),
    isLoading: false,
  });
  assert.match(wideCollapsedShow, /单次请求明细/);
  assert.match(wideCollapsedShow, /<span class="table-count mono">6<\/span>/);
  assert.match(wideCollapsedShow, /data-action="wide-open-peak" data-turn="4">最贵 \$3\.14 \(#4\)<\/button>/);
  assert.match(wideCollapsedShow, /data-action="toggle-wide-requests"[^>]*aria-expanded="false">[\s\S]*class="chevron is-collapsed"/);
  assert.doesNotMatch(wideCollapsedShow, /req-arrow|>展开查看<\/button>/);
  assert.doesNotMatch(wideCollapsedShow, /data-wide-requests-body/);
  assert.doesNotMatch(wideCollapsedShow, /class="req-table"/);

  const narrowCollapsedShow = renderDashboard(payloadDefault, {
    ...createInitialUIState(400),
    isLoading: false,
  });
  assert.match(narrowCollapsedShow, /单次请求明细/);
  assert.match(narrowCollapsedShow, /最贵 \$3\.14/);
  assert.doesNotMatch(narrowCollapsedShow, /data-aux-requests-body/);

  // Explicitly showCollapsedPeakCost: false hides peak cost hint in both wide & narrow collapsed bars
  const payloadHidePeak = makePayload({
    preferences: { ...base.preferences, showCollapsedPeakCost: false },
    activeSession: sess,
    sessions: [sess],
  });
  const wideCollapsedHide = renderDashboard(payloadHidePeak, {
    ...createInitialUIState(1080),
    isLoading: false,
  });
  assert.match(wideCollapsedHide, /单次请求明细/);
  assert.doesNotMatch(wideCollapsedHide, /data-action="wide-open-peak"/);
  assert.doesNotMatch(wideCollapsedHide, /最贵 \$3\.14/);

  const narrowCollapsedHide = renderDashboard(payloadHidePeak, {
    ...createInitialUIState(400),
    isLoading: false,
  });
  assert.match(narrowCollapsedHide, /单次请求明细/);
  assert.doesNotMatch(narrowCollapsedHide, /最贵 \$3\.14/);
  assert.match(narrowCollapsedHide, /data-action="toggle-aux-requests"[^>]*aria-expanded="false">[\s\S]*class="chevron is-collapsed"/);
  assert.match(narrowCollapsedHide, /<span class="section-meta mono">6<\/span>/);
  assert.doesNotMatch(narrowCollapsedHide, /req-arrow|>展开<\/span>/);
});

test('wide expanded 6-column request table supports sorting, filtering, 1-line detail footer, async states, and XSS escaping', () => {
  const base = makePayload();
  const sess = {
    ...base.sessions[0]!,
    turnCount: 6,
    contextSummary: makeContextFixture(),
    peakRequest: makePeakRequestFixture(),
  };
  const payload = makePayload({
    activeSession: sess,
    sessions: [sess],
  });
  const reqData = makeSessionRequestsFixture(sess.conversationId);
  const cacheKey = computeSessionRequestsCacheKey(sess);
  assert.ok(cacheKey.startsWith(`${sess.conversationId}:6:${sess.lastUpdatedAt}:`));

  // 1. Loading, error, empty states
  const loadingHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    requestsByConversationId: {
      [sess.conversationId]: { cacheKey, loading: true, error: null, data: null },
    },
  });
  assert.match(loadingHtml, /正在加载单次请求明细/);

  const errorHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    requestsByConversationId: {
      [sess.conversationId]: {
        cacheKey,
        loading: false,
        error: '<script>errXss()</script>',
        data: null,
      },
    },
  });
  assert.match(errorHtml, /data-action="retry-session-requests"/);
  assert.match(errorHtml, /&lt;script&gt;errXss\(\)&lt;\/script&gt;/);
  assert.doesNotMatch(errorHtml, /<script>/i);

  const emptyHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    requestsByConversationId: {
      [sess.conversationId]: {
        cacheKey,
        loading: false,
        error: null,
        data: { ...reqData, totalCount: 0, compactionCount: 0, peakTurnIndex: null, requests: [] },
      },
    },
  });
  assert.match(emptyHtml, /该会话暂无单次请求记录/);

  // 2. Loaded wide table: 6 columns, peak jump button, 3 filter pills, default selected peak footer
  const loadedWideHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    requestsByConversationId: {
      [sess.conversationId]: { cacheKey, loading: false, error: null, data: reqData },
    },
  });
  assert.match(loadedWideHtml, /data-action="wide-jump-peak" data-turn="4"/);
  assert.match(loadedWideHtml, /最贵单次/);
  assert.match(loadedWideHtml, /占 45\.2%/);
  assert.match(loadedWideHtml, /data-filter="all"[^>]*>全部 \(6\)<\/button>/);
  assert.match(loadedWideHtml, /data-filter="top5"[^>]*>最贵 Top 5<\/button>/);
  assert.match(loadedWideHtml, /data-filter="compactions"[^>]*>压缩 \(2\)<\/button>/);
  assert.match(loadedWideHtml, /class="req-table-scroll scroll-y"/);
  assert.match(loadedWideHtml, /data-sort-by="turn"/);
  assert.match(loadedWideHtml, /data-sort-by="input"/);
  assert.match(loadedWideHtml, /data-sort-by="cache"/);
  assert.match(loadedWideHtml, /data-sort-by="output"/);
  assert.match(loadedWideHtml, /data-sort-by="cost"/);
  assert.match(loadedWideHtml, /data-wide-request-detail/);
  assert.match(loadedWideHtml, /思考 15K \(77%\) · 349 tok\/s · 首字 11\.4s · 省 \$0\.85/);
  assert.doesNotMatch(loadedWideHtml, /NaN|undefined/);

  // 3. Selecting turn #1 (missing thinking/ttft/tps/savings) omits missing metrics cleanly with no NaN/undefined
  const turn1SelectedHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    selectedRequestTurn: 1,
    requestsByConversationId: {
      [sess.conversationId]: { cacheKey, loading: false, error: null, data: reqData },
    },
  });
  assert.match(turn1SelectedHtml, /上下文 43K/);
  assert.doesNotMatch(turn1SelectedHtml, /NaN|undefined/);

  // 4. Filtering by compactions selects visible compaction row and renders compaction transition note
  const compactionsWideHtml = renderDashboard(payload, {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    requestFilterMode: 'compactions',
    requestsByConversationId: {
      [sess.conversationId]: { cacheKey, loading: false, error: null, data: reqData },
    },
  });
  assert.match(compactionsWideHtml, /data-req-row="6"/);
  assert.match(compactionsWideHtml, /data-req-row="5"/);
  assert.doesNotMatch(compactionsWideHtml, /data-req-row="1"/);
  assert.match(compactionsWideHtml, /（上下文 410K → 268K）/);

  // 5. Pure sorting & filtering helpers
  const byCostDesc = getVisibleWideRequests(reqData.requests, 'all', 'cost', 'desc');
  assert.equal(byCostDesc[0]?.turnIndex, 4);
  const byInputAsc = getVisibleWideRequests(reqData.requests, 'all', 'input', 'asc');
  assert.equal(byInputAsc[0]?.turnIndex, 5);
  const top5 = getVisibleWideRequests(reqData.requests, 'top5', 'turn', 'asc');
  assert.equal(top5.length, 5);
  assert.equal(top5[0]?.turnIndex, 4);
  assert.equal(top5[1]?.turnIndex, 3);
  const compOnly = getVisibleWideRequests(reqData.requests, 'compactions', 'turn', 'asc');
  assert.deepEqual(
    compOnly.map((r) => r.turnIndex),
    [5, 6],
  );
});

test('narrow expanded request list switches between Top 5 and Compactions cleanly in zh and en', () => {
  const base = makePayload();
  const sess = {
    ...base.sessions[0]!,
    turnCount: 6,
    contextSummary: makeContextFixture(),
    peakRequest: makePeakRequestFixture(),
  };
  const reqData = makeSessionRequestsFixture(sess.conversationId);
  const cacheKey = computeSessionRequestsCacheKey(sess);

  const payloadZh = makePayload({
    activeSession: sess,
    sessions: [sess],
  });

  // 1. Narrow Top 5 mode (zh)
  const auxTop5Html = renderDashboard(payloadZh, {
    ...createInitialUIState(400),
    isLoading: false,
    auxRequestsExpanded: true,
    auxRequestListMode: 'top5',
    requestsByConversationId: {
      [sess.conversationId]: { cacheKey, loading: false, error: null, data: reqData },
    },
  });
  assert.match(auxTop5Html, /class="aux-peak-card"/);
  assert.match(auxTop5Html, /data-mode="top5"[^>]*>最贵 Top 5<\/button>/);
  assert.match(auxTop5Html, /data-mode="compactions"[^>]*>压缩 \(2\)<\/button>/);
  assert.match(auxTop5Html, /class="aux-req-list scroll-y"/);
  assert.match(auxTop5Html, /上下文 518K · 输入 45K · 输出 19K/);
  assert.equal(getVisibleAuxRequests(reqData.requests, 'top5').length, 5);
  assert.equal(getVisibleAuxRequests(reqData.requests, 'top5')[0]?.turnIndex, 4);

  // 2. Narrow Compactions mode (en)
  const payloadEn: DashboardPayload = {
    ...payloadZh,
    preferences: { ...payloadZh.preferences, language: 'en' },
  };
  const auxCompEnHtml = renderDashboard(payloadEn, {
    ...createInitialUIState(400),
    isLoading: false,
    auxRequestsExpanded: true,
    auxRequestListMode: 'compactions',
    requestsByConversationId: {
      [sess.conversationId]: { cacheKey, loading: false, error: null, data: reqData },
    },
  });
  assert.match(auxCompEnHtml, /Request details/);
  assert.match(auxCompEnHtml, /Top 5 cost/);
  assert.match(auxCompEnHtml, /Compacted \(2\)/);
  assert.match(auxCompEnHtml, /518K→45K/);
  assert.match(auxCompEnHtml, /Context 45K · Input 16K · Output 4\.1K/);
  assert.deepEqual(
    getVisibleAuxRequests(reqData.requests, 'compactions').map((r) => r.turnIndex),
    [5, 6],
  );
});

test('request details cache key invalidates on telemetry enrichment, surfaces stale-data refresh errors, and keeps wide selection within filtered rows', () => {
  const base = makePayload();
  const sess = {
    ...base.sessions[0]!,
    turnCount: 6,
    primaryModel: 'unknown-model',
    estimatedCostUSD: 0,
    thinkingTokens: 0,
    contextSummary: makeContextFixture(),
    peakRequest: makePeakRequestFixture({ estimatedCostUSD: 0 }),
  };

  // 1. Telemetry enrichment changes cache key even when turnCount and lastUpdatedAt stay identical
  const keyBefore = computeSessionRequestsCacheKey(sess);
  const enrichedSess = {
    ...sess,
    primaryModel: 'gemini-4-neon-xhigh',
    estimatedCostUSD: 6.95,
    thinkingTokens: 31_080,
    peakRequest: makePeakRequestFixture({ estimatedCostUSD: 3.14 }),
  };
  const keyAfter = computeSessionRequestsCacheKey(enrichedSess);
  assert.notEqual(keyBefore, keyAfter);

  const reqData = makeSessionRequestsFixture(enrichedSess.conversationId);
  const payload = makePayload({
    activeSession: enrichedSess,
    sessions: [enrichedSess],
  });

  // 2. Refresh error alongside cached data renders error banner + Retry in both wide & narrow views
  const wideStaleErrHtml = renderDashboard(payload, {
    ...createInitialUIState(1180),
    isLoading: false,
    wideRequestsExpanded: true,
    requestsByConversationId: {
      [enrichedSess.conversationId]: {
        cacheKey: keyBefore,
        loading: false,
        error: 'Request timed out',
        data: reqData,
      },
    },
  });
  assert.match(wideStaleErrHtml, /刷新失败（当前显示旧数据）：Request timed out/);
  assert.match(wideStaleErrHtml, /data-action="retry-session-requests"/);
  assert.match(wideStaleErrHtml, /class="req-table"/);

  const auxStaleErrHtml = renderDashboard(payload, {
    ...createInitialUIState(400),
    isLoading: false,
    auxRequestsExpanded: true,
    requestsByConversationId: {
      [enrichedSess.conversationId]: {
        cacheKey: keyBefore,
        loading: false,
        error: 'Request timed out',
        data: reqData,
      },
    },
  });
  assert.match(auxStaleErrHtml, /刷新失败：Request timed out/);
  assert.match(auxStaleErrHtml, /data-action="retry-session-requests"/);
  assert.match(auxStaleErrHtml, /class="aux-req-list scroll-y"/);

  // 3. Selecting non-compaction turn #4 and switching to compactions filter falls back to visible compaction row #5/#6
  const wideCompFilteredHtml = renderDashboard(payload, {
    ...createInitialUIState(1180),
    isLoading: false,
    wideRequestsExpanded: true,
    requestFilterMode: 'compactions',
    selectedRequestTurn: 4,
    requestsByConversationId: {
      [enrichedSess.conversationId]: {
        cacheKey: keyAfter,
        loading: false,
        error: null,
        data: reqData,
      },
    },
  });
  const detailMatch = wideCompFilteredHtml.match(/data-wide-request-detail>([\s\S]*?)<\/div>/);
  assert.ok(detailMatch, 'expected wide request detail footer');
  assert.doesNotMatch(detailMatch[1]!, /#4\b/);
  assert.match(detailMatch[1]!, /#(5|6)\b/);
  assert.match(detailMatch[1]!, /上下文/);
});

test('collaboration strip, model hover attribution, and grouped/flat session tree rendering', () => {
  const base = makePayload();
  const rootSess = {
    ...base.sessions[0]!,
    conversationId: 'root-m30',
    shortId: 'root-m30',
    title: 'M30 多设备同步',
    primaryModel: 'gemini-4-carbon-high',
    displayModel: 'Gemini 4 Carbon High',
    estimatedCostUSD: 59.85,
    totalTokens: 168_370_000,
    subtreeEstimatedCostUSD: 105.75,
    subtreeTotalTokens: 399_380_000,
    dominantChildMode: 'teamwork' as const,
    childPrimaryModel: 'gemini-4-hydrogen-tiered-high',
    childPrimaryDisplayModel: 'Gemini 4 Hydrogen Tiered High',
    hasModelDrift: true,
    childSessions: [
      {
        conversationId: 'child-tw-1',
        shortId: 'child-tw',
        title: 'Workstation A',
        agentName: 'teamwork_implementer',
        mode: 'teamwork' as const,
        primaryModel: 'gemini-4-hydrogen-tiered-high',
        displayModel: 'Gemini 4 Hydrogen Tiered High',
        estimatedCostUSD: 45.9,
        totalTokens: 231_010_000,
        turnCount: 104,
        lastUpdatedAt: base.sessions[0]!.lastUpdatedAt as string,
        isRunning: false,
        contextSummary: makeContextFixture(),
        peakRequest: makePeakRequestFixture({ estimatedCostUSD: 4.5 }),
      },
    ],
  };

  const modelsWithSource = [
    ...base.modelsByPeriod.month,
    {
      modelId: 'gemini-4-hydrogen-tiered-high',
      displayName: 'Gemini 4 Hydrogen Tiered High',
      costUSD: 47.39,
      share: 0.172,
      totalTokens: 234_620_000,
      cacheHitRate: 0.946,
      requestCount: 1164,
      isUnpriced: false,
      hasNonSoloSources: true,
      sourceBreakdown: [
        { mode: 'teamwork' as const, share: 0.985, costUSD: 45.9, totalTokens: 231_010_000, requestCount: 1111, conversationCount: 24 },
        { mode: 'subagent' as const, share: 0.015, costUSD: 1.48, totalTokens: 3_620_000, requestCount: 53, conversationCount: 2 },
      ],
    },
  ];
  // Ensure >3 models so model:other triggers
  while (modelsWithSource.length < 4) {
    modelsWithSource.splice(1, 0, {
      modelId: `extra-model-${modelsWithSource.length}`,
      displayName: `Extra Model ${modelsWithSource.length}`,
      costUSD: 10,
      share: 0.05,
      totalTokens: 1_000_000,
      cacheHitRate: 0.5,
      requestCount: 10,
      isUnpriced: false,
      hasNonSoloSources: false,
      sourceBreakdown: [
        { mode: 'solo' as const, share: 1, costUSD: 10, totalTokens: 1_000_000, requestCount: 10, conversationCount: 1 },
      ],
    });
  }

  const payload = makePayload({
    activeSession: rootSess,
    sessions: [rootSess],
    modelsByPeriod: {
      ...base.modelsByPeriod,
      month: modelsWithSource,
    },
    collaborationByPeriod: {
      '5h': [],
      today: [],
      week: [],
      all: [],
      month: [
        { mode: 'solo', costUSD: 166.92, share: 0.606, totalTokens: 400_000_000, requestCount: 1200, conversationCount: 5 },
        { mode: 'teamwork', costUSD: 45.9, share: 0.394, totalTokens: 231_010_000, requestCount: 1111, conversationCount: 24 },
      ],
    },
  });

  const stateCollapsed = {
    ...createInitialUIState(1180),
    isLoading: false,
    period: 'month' as const,
  };
  const htmlGrouped = renderDashboard(payload, stateCollapsed);
  assert.match(htmlGrouped, /class="collab-strip"/);
  assert.match(htmlGrouped, /Teamwork · 1/);
  assert.match(htmlGrouped, /class="drift-badge"[^>]*Gemini 4 Hydrogen Tiered High[^>]*>模型不一致</);
  assert.doesNotMatch(htmlGrouped, /class="session-child-row"/);

  // Expanding tree reveals child session row with agent_name
  const stateExpanded = {
    ...stateCollapsed,
    expandedSessionTrees: new Set(['root-m30']),
  };
  const htmlExpanded = renderDashboard(payload, stateExpanded);
  assert.match(htmlExpanded, /class="session-child-row"/);
  assert.match(htmlExpanded, /teamwork_implementer/);

  // Flat mode flattens root + child without collapse arrow
  const flatRes = renderSessionsTableBody(payload, '', { groupingMode: 'flat' });
  assert.equal(flatRes.countText, '2');
  assert.match(flatRes.tbodyHtml, /Workstation A/);
  assert.doesNotMatch(flatRes.tbodyHtml, /data-action="toggle-session-tree"/);

  // Model hover tip shows source attribution only for non-solo models
  const otherTip = resolveHoverTip(payload, stateCollapsed, 'model:other');
  assert.ok(otherTip);
  const hydRow = otherTip.rows.find((r) => r.label.includes('Hydrogen'));
  assert.ok(hydRow?.subtitle?.includes('Teamwork 98.5%（24 子会话）'));
  assert.equal(hydRow?.subtitleTone, 'warn');

  // Selecting an attached child resolves cleanly instead of falling back to default session
  const resolvedChild = resolveFocusedSession(payload, 'child-tw-1');
  assert.equal(resolvedChild.session?.conversationId, 'child-tw-1');
  assert.equal(resolvedChild.isManualLock, true);
  assert.ok(resolvedChild.session?.contextSummary);
  assert.equal(resolvedChild.session?.peakRequest?.estimatedCostUSD, 4.5);

  // Grouped sorting follows displayed subtree cost/tokens while Flat sorting uses per-row values
  const cheapRootWithBigChild = {
    ...rootSess,
    conversationId: 'cheap-root',
    shortId: 'cheap-rt',
    title: 'Cheap Root Big Tree',
    estimatedCostUSD: 1,
    totalTokens: 1_000,
    subtreeEstimatedCostUSD: 101,
    subtreeTotalTokens: 200_000,
    childSessions: [
      {
        ...rootSess.childSessions[0]!,
        conversationId: 'big-child',
        shortId: 'big-chld',
        estimatedCostUSD: 100,
        totalTokens: 199_000,
      },
    ],
  };
  const standaloneMid = {
    ...base.sessions[0]!,
    conversationId: 'mid-solo',
    shortId: 'mid-solo',
    title: 'Mid Solo',
    estimatedCostUSD: 10,
    totalTokens: 50_000,
  };
  const sortPayload = makePayload({
    activeSession: standaloneMid,
    sessions: [standaloneMid, cheapRootWithBigChild],
  });
  const groupedSorted = renderSessionsTableBody(sortPayload, '', {
    groupingMode: 'grouped',
    sortBy: 'cost',
    sortDir: 'desc',
  });
  assert.ok(
    groupedSorted.tbodyHtml.indexOf('Cheap Root Big Tree') < groupedSorted.tbodyHtml.indexOf('Mid Solo'),
    'Grouped mode must sort by displayed subtree cost ($101 > $10)',
  );
  const flatSorted = renderSessionsTableBody(sortPayload, '', {
    groupingMode: 'flat',
    sortBy: 'cost',
    sortDir: 'desc',
  });
  assert.ok(
    flatSorted.tbodyHtml.indexOf('Mid Solo') < flatSorted.tbodyHtml.indexOf('Cheap Root Big Tree'),
    'Flat mode must sort root by its own cost ($10 > $1)',
  );
});

test('custom dropdown component renders safely, computes upward/downward placement, and resolves keyboard navigation', () => {
  // 1. Billing day options without macOS app (e.g. Windows) in zh and en
  const winPayloadZh = makePayload({
    platform: 'win32',
    preferences: { language: 'zh', currency: 'USD', billingDay: 0, cnyRate: 7.2 },
  });
  const zhSpec = resolveSelectSpec('billing-day', winPayloadZh);
  assert.ok(zhSpec);
  assert.equal(zhSpec.options.length, 32); // 0 + 1..31
  assert.equal(zhSpec.value, '0');
  assert.equal(zhSpec.options[0]?.label, '自然月');
  assert.equal(zhSpec.options[9]?.label, '每月 9 日');
  assert.equal(zhSpec.options[31]?.label, '每月 31 日');
  assert.equal(resolveSelectSpec('unknown-id', winPayloadZh), null);

  const winPayloadEn = makePayload({
    platform: 'win32',
    preferences: { language: 'en', currency: 'USD', billingDay: 9, cnyRate: 7.2 },
  });
  const enSpec = resolveBillingDaySelectSpec(winPayloadEn);
  assert.equal(enSpec.value, '9');
  assert.equal(enSpec.options[0]?.label, 'Calendar month');
  assert.equal(enSpec.options[9]?.label, 'Day 9');

  // 2. Trigger and menu escape untrusted labels/values and wire ARIA state properly
  const xssOpts = [
    { value: 'a" onclick="alert(1)', label: '<script>evil()</script>' },
    { value: 'b', label: 'Safe Option', disabled: true },
    { value: 'c', label: 'Third Option' },
  ];
  const triggerHtml = renderSelectTrigger({
    id: 'test-sel',
    options: xssOpts,
    value: 'a" onclick="alert(1)',
    open: true,
    disabled: false,
    ariaLabel: 'Billing <day>',
    className: 'billing-select',
  });
  assert.doesNotMatch(triggerHtml, /<script>/i);
  assert.match(triggerHtml, /aria-expanded="true"/);
  assert.match(triggerHtml, /role="combobox"/);
  assert.match(triggerHtml, /aria-label="Billing &lt;day&gt;"/);
  assert.match(triggerHtml, /is-open/);

  const menuHtml = renderSelectMenu({
    id: 'test-sel',
    options: xssOpts,
    value: 'c',
    activeIndex: 2,
    ariaLabel: 'Billing <day>',
  });
  assert.doesNotMatch(menuHtml, /<script>/i);
  assert.match(menuHtml, /role="listbox"/);
  assert.match(menuHtml, /aria-activedescendant="aum-select-opt-test-sel-2"/);
  assert.match(menuHtml, /aum-select-check/);
  assert.match(menuHtml, /is-disabled" role="option" aria-selected="false" tabindex="-1" data-select-option-idx="1"[^>]*disabled/);

  // 3. Placement prefers opening upward from bottom footer and clamps horizontally in narrow viewports
  const footerPlacement = computeDropdownPlacement(
    { left: 72, top: 660, right: 152, bottom: 682, width: 80, height: 22 },
    { width: 1080, height: 700 },
    { preferredWidthPx: 148, estimatedContentHeightPx: 400 },
  );
  assert.equal(footerPlacement.direction, 'up');
  assert.equal(footerPlacement.top, null);
  assert.equal(footerPlacement.bottom, 46); // 700 - 660 + 6
  assert.equal(footerPlacement.width, 148);
  assert.equal(footerPlacement.maxHeight, 260);
  assert.equal(footerPlacement.left, 72);

  // Near top edge flips downward
  const topPlacement = computeDropdownPlacement(
    { left: 20, top: 12, right: 120, bottom: 34, width: 100, height: 22 },
    { width: 400, height: 500 },
    { preferredWidthPx: 140, estimatedContentHeightPx: 260 },
  );
  assert.equal(topPlacement.direction, 'down');
  assert.equal(topPlacement.bottom, null);
  assert.equal(topPlacement.top, 40); // 34 + 6

  // Near right edge clamps left inside viewport margin
  const rightEdgePlacement = computeDropdownPlacement(
    { left: 260, top: 460, right: 330, bottom: 482, width: 70, height: 22 },
    { width: 340, height: 500 },
    { preferredWidthPx: 180, estimatedContentHeightPx: 260 },
  );
  assert.equal(rightEdgePlacement.left, 152); // 340 - 8 - 180

  // 4. Keyboard navigation skips disabled items and clamps cleanly at ends
  assert.equal(findSelectedOptionIndex(xssOpts, 'c'), 2);
  assert.equal(findSelectedOptionIndex(xssOpts, 'missing'), 0);
  assert.equal(resolveNextSelectIndex(xssOpts, 0, 'ArrowDown'), 2); // skips disabled index 1
  assert.equal(resolveNextSelectIndex(xssOpts, 2, 'ArrowDown'), 2); // clamps at end
  assert.equal(resolveNextSelectIndex(xssOpts, 2, 'ArrowUp'), 0); // skips disabled index 1
  assert.equal(resolveNextSelectIndex(xssOpts, 0, 'ArrowUp'), 0); // clamps at start
  assert.equal(resolveNextSelectIndex(xssOpts, 0, 'End'), 2);
  assert.equal(resolveNextSelectIndex(xssOpts, 2, 'Home'), 0);
  assert.equal(resolveNextSelectIndex(zhSpec.options, 0, 'PageDown'), 8);
  assert.equal(resolveNextSelectIndex(zhSpec.options, 30, 'PageDown'), 31);
  assert.equal(resolveNextSelectIndex(zhSpec.options, 5, 'PageUp'), 0);
  assert.equal(resolveNextSelectIndex([], 0, 'ArrowDown'), -1);
});

test('T4 routing anomaly UI: zero noise when ok, badges/filters/tips in wide & narrow, cache invalidation, and XSS escape', () => {
  const base = makePayload();
  const baseSession = base.sessions[0]!;

  // 1. Healthy sessions render zero routing badges
  const healthyHtml = renderDashboard(base, { ...createInitialUIState(1080), isLoading: false });
  assert.doesNotMatch(healthyHtml, /routing-badge/);
  assert.doesNotMatch(healthyHtml, /aux-routing-strip/);

  // 2. Cache key invalidates cleanly when routingHealth evidenceRevision or status changes (DB-only update)
  const k1 = computeSessionRequestsCacheKey({
    ...baseSession,
    routingHealth: {
      status: 'ok',
      hardCount: 0,
      suspectedCount: 0,
      switchCount: 0,
      evidenceRevision: '1|v1:m1:s25|c1',
    },
  });
  const k1CatalogBumped = computeSessionRequestsCacheKey({
    ...baseSession,
    routingHealth: {
      status: 'ok',
      hardCount: 0,
      suspectedCount: 0,
      switchCount: 0,
      evidenceRevision: '1|v1:m1:s25|c2',
    },
  });
  const k2 = computeSessionRequestsCacheKey({
    ...baseSession,
    routingHealth: {
      status: 'hard',
      hardCount: 1,
      suspectedCount: 0,
      switchCount: 0,
      evidenceRevision: '2|v1:m1:s25|c2',
    },
  });
  assert.notEqual(k1, k1CatalogBumped, 'Catalog hot-update generation suffix must invalidate open session detail cache');
  assert.notEqual(k1, k2);

  // 3. Hard + suspected + switch events render cleanly across wide focus, narrow sidebar, table, request details, and hover tip
  const hardEv = {
    severity: 'hard' as const,
    kind: 'model_field_mismatch' as const,
    turnIndex: 2,
    affectedTurns: [2],
    anchorTimestampMs: Date.parse('2026-12-01T09:50:00Z'),
    modelKey: 'gemini-4-neon:xhigh',
    summaryZh: '模型不符：<script>alert(1)</script> ≠ Hydrogen',
    summaryEn: 'Model mismatch: <script> ≠ Hydrogen',
    detailZh: '请求模型为 <script>，计费模型为 Hydrogen',
    detailEn: 'Requested model is <script>, while Billed model is Hydrogen',
  };
  const suspectedEv = {
    severity: 'suspected' as const,
    kind: 'telemetry_drift' as const,
    turnIndex: 3,
    affectedTurns: [3],
    anchorTimestampMs: Date.parse('2026-12-01T09:55:00Z'),
    modelKey: 'gemini-4-neon:xhigh',
    summaryZh: '连续 3 轮与 Gemini 4 Neon (XHigh) 平时表现不符',
    summaryEn: '3 turns diverged from typical Gemini 4 Neon (XHigh) behavior',
    detailZh: '思考占比 7%（平时 50%）· 缓存突然失效',
    detailEn: 'thinking 7% (typical 50%) · cache dropped',
    withCacheCliff: true,
  };
  const switchEv = {
    severity: 'switch' as const,
    kind: 'model_switch' as const,
    turnIndex: 4,
    affectedTurns: [4],
    anchorTimestampMs: Date.parse('2026-12-01T09:58:00Z'),
    modelKey: 'gemini-4-neon:xhigh->gemini-4-carbon:high',
    summaryZh: '切换模型：Neon → Carbon',
    summaryEn: 'Switched model: Neon → Carbon',
  };

  const anomalousSession = {
    ...baseSession,
    routingHealth: {
      status: 'hard' as const,
      hardCount: 1,
      suspectedCount: 1,
      switchCount: 1,
      latestAnomaly: hardEv,
      evidenceRevision: '5|v1:m1:s30',
    },
  };
  const payload = makePayload({
    activeSession: anomalousSession,
    sessions: [anomalousSession, base.sessions[1]!],
  });

  const requestsPayload = {
    schemaVersion: 1 as const,
    conversationId: anomalousSession.conversationId,
    shortId: anomalousSession.shortId,
    title: anomalousSession.title,
    totalCount: 4,
    estimatedCostUSD: 4.5,
    compactionCount: 0,
    peakTurnIndex: 2,
    routingSummary: anomalousSession.routingHealth,
    requests: [
      {
        turnIndex: 1,
        timestampMs: Date.parse('2026-12-01T09:45:00Z'),
        model: 'gemini-4-neon-xhigh',
        displayModel: 'Gemini 4 Neon XHigh',
        uncachedInputTokens: 2000,
        cacheReadTokens: 30000,
        outputTokens: 300,
        thinkingTokens: 150,
        replyTokens: 150,
        contextTokens: 32000,
        cacheHitRate: 0.93,
        estimatedCostUSD: 0.8,
        cacheSavingsUSD: 1.0,
        isUnpriced: false,
        isPeakCost: false,
      },
      {
        turnIndex: 2,
        timestampMs: Date.parse('2026-12-01T09:50:00Z'),
        model: 'gemini-4-neon-xhigh',
        displayModel: 'Gemini 4 Neon XHigh',
        uncachedInputTokens: 2000,
        cacheReadTokens: 32000,
        outputTokens: 400,
        thinkingTokens: 200,
        replyTokens: 200,
        contextTokens: 34000,
        cacheHitRate: 0.94,
        estimatedCostUSD: 1.5,
        cacheSavingsUSD: 1.1,
        isUnpriced: false,
        isPeakCost: true,
        routingEvent: hardEv,
      },
      {
        turnIndex: 3,
        timestampMs: Date.parse('2026-12-01T09:55:00Z'),
        model: 'gemini-4-neon-xhigh',
        displayModel: 'Gemini 4 Neon XHigh',
        uncachedInputTokens: 35000,
        cacheReadTokens: 0,
        outputTokens: 360,
        thinkingTokens: 25,
        replyTokens: 335,
        contextTokens: 35000,
        cacheHitRate: 0,
        estimatedCostUSD: 1.2,
        cacheSavingsUSD: 0,
        isUnpriced: false,
        isPeakCost: false,
        routingEvent: suspectedEv,
      },
      {
        turnIndex: 4,
        timestampMs: Date.parse('2026-12-01T09:58:00Z'),
        model: 'gemini-4-carbon-high',
        displayModel: 'Gemini 4 Carbon High',
        uncachedInputTokens: 36000,
        cacheReadTokens: 0,
        outputTokens: 300,
        thinkingTokens: 120,
        replyTokens: 180,
        contextTokens: 36000,
        cacheHitRate: 0,
        estimatedCostUSD: 1.0,
        cacheSavingsUSD: 0,
        isUnpriced: false,
        isPeakCost: false,
        routingEvent: switchEv,
      },
    ],
  };

  const cacheEntry = {
    cacheKey: computeSessionRequestsCacheKey(anomalousSession),
    loading: false,
    error: null,
    data: requestsPayload,
  };

  const wideState = {
    ...createInitialUIState(1080),
    isLoading: false,
    wideRequestsExpanded: true,
    requestFilterMode: 'anomalies' as const,
    selectedRequestTurn: 2,
    requestsByConversationId: { [anomalousSession.conversationId]: cacheEntry },
  };
  const wideHtml = renderDashboard(payload, wideState);
  assert.match(wideHtml, /routing-badge routing-hard is-interactive/);
  assert.match(wideHtml, /data-action="wide-open-anomalies"/);
  assert.match(wideHtml, /data-filter="anomalies"/);
  assert.match(wideHtml, /模型异常 \(2\)/);
  assert.match(wideHtml, /req-badge-routing-hard/);
  assert.match(wideHtml, /模型不符/);
  assert.match(wideHtml, /req-badge-routing-suspected/);
  assert.match(wideHtml, /疑似降级/);
  assert.match(wideHtml, /req-routing-detail is-hard/);
  // XSS strictly escaped
  assert.doesNotMatch(wideHtml, /<script>alert\(1\)<\/script>/);
  assert.match(wideHtml, /&lt;script&gt;alert\(1\)&lt;\/script&gt;/);

  // 'anomalies' filter hides normal turn #1 and neutral switch turn #4 when hard/suspected exist
  const visibleAnomalies = getVisibleWideRequests(requestsPayload.requests, 'anomalies', 'turn', 'asc');
  assert.deepEqual(
    visibleAnomalies.map((r) => r.turnIndex),
    [2, 3],
  );
  const visibleAuxAnomalies = getVisibleAuxRequests(requestsPayload.requests, 'anomalies');
  assert.deepEqual(
    visibleAuxAnomalies.map((r) => r.turnIndex),
    [2, 3],
  );

  // Narrow sidebar renders routing strip + anomalies tab
  const narrowState = {
    ...createInitialUIState(420),
    isLoading: false,
    auxRequestsExpanded: true,
    auxRequestListMode: 'anomalies' as const,
    requestsByConversationId: { [anomalousSession.conversationId]: cacheEntry },
  };
  const narrowHtml = renderDashboard(payload, narrowState);
  assert.match(narrowHtml, /aux-routing-strip/);
  assert.match(narrowHtml, /data-action="aux-open-anomalies"/);
  assert.match(narrowHtml, /data-mode="anomalies"/);
  assert.match(narrowHtml, /aux-req-routing is-hard/);
  assert.doesNotMatch(narrowHtml, /<script>alert\(1\)<\/script>/);

  // Hover tip for focused routing badge
  const routingTip = resolveHoverTip(payload, wideState, 'routing:focus');
  assert.ok(routingTip);
  assert.equal(routingTip.title, '模型状态');
  const tipHtml = renderTipBubble(routingTip);
  assert.match(tipHtml, /确认异常/);
  assert.match(tipHtml, /疑似降级/);
  assert.match(tipHtml, /切换模型/);
  assert.match(tipHtml, /最近一次 \(#2\)/);
  assert.match(tipHtml, /点击展开异常请求并标为已读/);
  assert.doesNotMatch(tipHtml, /<script>/);

  // Marking session read hides header badge, narrow strip, table badge, and hover tip,
  // while keeping per-request anomaly filter and row badges accessible in request details
  const hardKey = `v1|${anomalousSession.conversationId}|${hardEv.kind}|${hardEv.anchorTimestampMs}|${hardEv.modelKey}`;
  const suspectedKey = `v1|${anomalousSession.conversationId}|${suspectedEv.kind}|${suspectedEv.anchorTimestampMs}|${suspectedEv.modelKey}`;
  const keyedSession = {
    ...anomalousSession,
    routingHealth: {
      ...anomalousSession.routingHealth,
      anomalyEventKeys: [hardKey, suspectedKey],
    },
  };
  const keyedPayload = makePayload({
    ...payload,
    activeSession: keyedSession,
    sessions: [keyedSession, base.sessions[1]!],
  });
  const readWideState = {
    ...wideState,
    localReadRoutingEventKeys: new Set([hardKey, suspectedKey]),
  };
  const readWideHtml = renderDashboard(keyedPayload, readWideState);
  assert.doesNotMatch(readWideHtml, /routing-badge routing-hard/);
  assert.doesNotMatch(readWideHtml, /data-action="wide-open-anomalies"/);
  assert.match(readWideHtml, /data-filter="anomalies"/);
  assert.match(readWideHtml, /模型异常 \(2\)/);
  assert.equal(resolveHoverTip(keyedPayload, readWideState, 'routing:focus'), null);

  const readNarrowHtml = renderDashboard(keyedPayload, {
    ...narrowState,
    localReadRoutingEventKeys: new Set([hardKey, suspectedKey]),
  });
  assert.doesNotMatch(readNarrowHtml, /aux-routing-strip/);

  // Inherited persisted readEventKeys (plugin + macOS app) also hide acknowledged anomalies
  const persistedReadPayload = makePayload({
    ...keyedPayload,
    preferences: { ...keyedPayload.preferences, routingReadEventKeys: [hardKey, suspectedKey] },
  });
  assert.equal(
    resolveVisibleRoutingHealth(
      keyedSession.routingHealth,
      keyedSession.conversationId,
      persistedReadPayload.preferences,
    ),
    undefined,
  );

  // Unseen newer anomaly (or late-confirmed anomaly with a new key) re-surfaces with unread projection
  const newerSuspectedTs = suspectedEv.anchorTimestampMs + 60_000;
  const newerSuspectedEv = { ...suspectedEv, turnIndex: 5, anchorTimestampMs: newerSuspectedTs };
  const newerKey = `v1|${keyedSession.conversationId}|${newerSuspectedEv.kind}|${newerSuspectedTs}|${newerSuspectedEv.modelKey}`;
  const resurfaced = resolveVisibleRoutingHealth(
    {
      ...keyedSession.routingHealth,
      anomalyEventKeys: [hardKey, suspectedKey, newerKey],
      unreadStatus: 'suspected',
      unreadHardCount: 0,
      unreadSuspectedCount: 1,
      unreadLatestAnomaly: newerSuspectedEv,
      unreadEventKeys: [newerKey],
    },
    keyedSession.conversationId,
    persistedReadPayload.preferences,
  );
  assert.ok(resurfaced);
  assert.equal(resurfaced.status, 'suspected');
  assert.equal(resurfaced.hardCount, 0);
  assert.equal(resurfaced.suspectedCount, 1);
  assert.equal(resurfaced.latestAnomaly?.turnIndex, 5);
  assert.deepEqual(resurfaced.unreadEventKeys, [newerKey]);
});

test('renders external source badge safely, filters sessions by sourceLabel, and shows external agent tooltip', () => {
  const tagHtml = renderSessionSourceTag('external', true, 'T3 Code');
  assert.match(tagHtml, /source-tag source-external/);
  assert.match(tagHtml, /来源：T3 Code/);
  assert.match(tagHtml, />T3 Code</);

  const fallbackEn = renderSessionSourceTag('external', false, '');
  assert.match(fallbackEn, /Source: External/);
  assert.match(fallbackEn, />External</);

  const xssTag = renderSessionSourceTag('external', true, '<img src=x onerror=alert(1)>');
  assert.doesNotMatch(xssTag, /<img/);
  assert.match(xssTag, /&lt;img src=x onerror=alert\(1\)&gt;/);

  const extSession = {
    conversationId: 'ext-1',
    shortId: 'ext1',
    title: 'Build Repo',
    source: 'external' as const,
    sourceLabel: 'T3 Code',
    primaryModel: 'gemini-4-neon-high',
    displayModel: 'Gemini 4 Neon',
    estimatedCostUSD: 1.2,
    cacheSavingsUSD: 0.2,
    uncachedInputTokens: 2000,
    cacheReadTokens: 0,
    outputTokens: 300,
    totalTokens: 2300,
    cacheHitRate: 0,
    turnCount: 2,
    lastUpdatedAt: '2026-12-01T09:50:00.000Z',
    isRunning: true,
    subagentCount: 0,
  };

  const payload = makePayload({
    runningAgents: {
      available: true,
      totalCount: 3,
      desktopCount: 1,
      cliCount: 1,
      externalCount: 1,
      externalLabels: ['T3 Code'],
    },
    activeSession: extSession,
    sessions: [
      {
        conversationId: 'desk-1',
        shortId: 'desk1',
        title: 'Desktop Chat',
        source: 'desktop',
        primaryModel: 'gemini-4-neon-high',
        displayModel: 'Gemini 4 Neon',
        estimatedCostUSD: 0.5,
        cacheSavingsUSD: 0.1,
        uncachedInputTokens: 1000,
        cacheReadTokens: 0,
        outputTokens: 200,
        totalTokens: 1200,
        cacheHitRate: 0,
        turnCount: 1,
        lastUpdatedAt: '2026-12-01T09:00:00.000Z',
        isRunning: false,
        subagentCount: 0,
      },
      extSession,
    ],
  });

  const filteredByLabel = filterSessions(payload, 't3 code');
  assert.equal(filteredByLabel.length, 1);
  assert.equal(filteredByLabel[0]?.conversationId, 'ext-1');

  const filteredByZh = filterSessions(payload, '外部');
  assert.equal(filteredByZh.length, 1);
  assert.equal(filteredByZh[0]?.conversationId, 'ext-1');

  const dashHtml = renderDashboard(payload, createInitialUIState());
  assert.match(dashHtml, /source-tag source-external/);
  assert.match(dashHtml, /T3 Code/);
  assert.match(dashHtml, /桌面端 1 · CLI 1 · T3 Code 1/);

  const tableRes = renderSessionsTableBody(payload, 't3 code');
  assert.match(tableRes.tbodyHtml, /source-tag source-external/);
  assert.match(tableRes.tbodyHtml, />T3 Code</);
});

test('Honest focus copy (最新/最近会话/已选会话 vs explicit 当前) and CLI caller source tag', () => {
  const cliSession = {
    conversationId: '8b9b7296-0000-4000-8000-000000000001',
    shortId: '8b9b7296',
    title: '8b9b7296',
    source: 'cli' as const,
    sourceLabel: 'task-review',
    primaryModel: 'claude-opus-5-5-high',
    displayModel: 'Claude Opus 5.5 (High)',
    estimatedCostUSD: 1.45,
    cacheSavingsUSD: 0.4,
    uncachedInputTokens: 2000,
    cacheReadTokens: 10000,
    outputTokens: 400,
    totalTokens: 12400,
    cacheHitRate: 0.83,
    turnCount: 11,
    lastUpdatedAt: '2026-12-16T06:10:00.000Z',
    isRunning: true,
    subagentCount: 2,
  };
  const deskSession = {
    conversationId: '1b4fe8b6-0000-4000-8000-000000000002',
    shortId: '1b4fe8b6',
    title: '减少 AI 痕迹优化文本',
    source: 'desktop' as const,
    primaryModel: 'gemini-4-neon-xhigh',
    displayModel: 'Gemini 4 Neon (XHigh)',
    estimatedCostUSD: 3.2,
    cacheSavingsUSD: 1.1,
    uncachedInputTokens: 5000,
    cacheReadTokens: 40000,
    outputTokens: 1200,
    totalTokens: 46200,
    cacheHitRate: 0.89,
    turnCount: 24,
    lastUpdatedAt: '2026-12-16T06:09:00.000Z',
    isRunning: false,
    subagentCount: 0,
  };

  // Auto-followed (non-explicit) side pane: shows 最新 / 最近会话, and CLI caller tag CLI · task-review
  const autoPayload = makePayload({
    activeSession: deskSession,
    sessions: [deskSession, cliSession],
  });
  const narrowAutoState = createInitialUIState();
  narrowAutoState.viewportWidth = 420;
  const narrowAutoHtml = renderDashboard(autoPayload, narrowAutoState);
  assert.match(narrowAutoHtml, />最近会话</);
  assert.doesNotMatch(narrowAutoHtml, />当前会话</);

  const wideTableAuto = renderSessionsTableBody(autoPayload, '');
  assert.match(wideTableAuto.tbodyHtml, />最新</);
  assert.doesNotMatch(wideTableAuto.tbodyHtml, />当前</);
  assert.match(wideTableAuto.tbodyHtml, /CLI · task-review/);
  assert.match(wideTableAuto.tbodyHtml, /来源：agy CLI（task-review）/);

  // Manual selection lock switches narrow header to 已选会话
  const narrowLockedState = createInitialUIState();
  narrowLockedState.viewportWidth = 420;
  narrowLockedState.selectedSessionId = cliSession.conversationId;
  const narrowLockedHtml = renderDashboard(autoPayload, narrowLockedState);
  assert.match(narrowLockedHtml, />已选会话</);
  assert.match(narrowLockedHtml, /CLI · task-review/);

  // Explicitly focused dashboard (conversationId passed): shows 当前 / 当前会话
  const explicitPayload = makePayload({
    activeSession: deskSession,
    activeSessionExplicit: true,
    sessions: [deskSession, cliSession],
  });
  const narrowExplicitHtml = renderDashboard(explicitPayload, narrowAutoState);
  assert.match(narrowExplicitHtml, />当前会话</);
  const wideTableExplicit = renderSessionsTableBody(explicitPayload, '');
  assert.match(wideTableExplicit.tbodyHtml, />当前</);
});
