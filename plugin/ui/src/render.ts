import {
  renderSelectTrigger,
  type SelectOption,
} from './dropdown';
import {
  clamp01,
  escapeHtml,
  extractSessionNeedle,
  formatClockHHMM,
  formatCompactTokens,
  formatCountdown,
  formatMoney,
  formatMoneyCompact,
  formatPercent,
  formatRelativeTime,
  formatTtftMs,
  safeFinite,
} from './format';
import type {
  AuxRequestListMode,
  CollaborationMode,
  CollaborationModeSummaryPayload,
  CollapsibleSectionId,
  Currency,
  DailyTrendPointPayload,
  DashboardPayload,
  Language,
  ModelBreakdownPayload,
  OutputSpeedSamplePayload,
  PeriodKey,
  PeriodSummaryPayload,
  PreferencesPayload,
  QuotaBucketPayload,
  RequestFilterMode,
  RequestSortKey,
  RoutingEventPayload,
  SessionChildPayload,
  SessionContextSummaryPayload,
  SessionOutputSpeedPayload,
  SessionRequestItemPayload,
  SessionRoutingHealthPayload,
  SessionSortKey,
  SessionUsagePayload,
  SortDirection,
  UIState,
} from './types';

export const WIDE_BREAKPOINT_PX = 680;

/**
 * Exact match for `BrandMarkView` + `AntigravityMarkRenderer` in `Theme.swift`:
 * Vertically inverted Antigravity arch in zero-origin optically-centered `0 0 144 144` viewBox,
 * filled with luminous blue base and four soft radial color lobes (green/yellow/red/orange)
 * that orbit clockwise inside the clipped silhouette when `flowing` is active.
 */
const INVERTED_ANTIGRAVITY_PATH =
  'M126.248 12.938C133.748 7.312 144.998 11.062 134.685 21.375C103.748 51.375 110.31 133.875 71.873 133.875C33.435 133.875 39.998 51.375 9.06 21.375C-2.19 10.125 9.998 7.312 17.498 12.938C46.56 32.625 44.685 67.313 71.873 67.313C99.06 67.313 97.185 32.625 126.248 12.938Z';

function renderBrandMark(idPrefix: string, flowing = false): string {
  const cls = flowing ? 'brand-icon is-flowing' : 'brand-icon';
  const rBoost = flowing ? 1.08 : 1;
  return `<svg class="${cls}" viewBox="0 0 144 144" fill="none" aria-hidden="true"><defs><clipPath id="${idPrefix}Clip"><path d="${INVERTED_ANTIGRAVITY_PATH}"/></clipPath><linearGradient id="${idPrefix}Base" x1="72" y1="8" x2="72" y2="136" gradientUnits="userSpaceOnUse"><stop offset="0%" stop-color="#3891FF"/><stop offset="100%" stop-color="#4294FF"/></linearGradient><radialGradient id="${idPrefix}G" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#3BCC61" stop-opacity="0.98"/><stop offset="42%" stop-color="#33BD85" stop-opacity="0.68"/><stop offset="76%" stop-color="#30A8CC" stop-opacity="0.22"/><stop offset="100%" stop-color="#3894FA" stop-opacity="0"/></radialGradient><radialGradient id="${idPrefix}Y" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#FFD124" stop-opacity="1"/><stop offset="40%" stop-color="#F0C230" stop-opacity="0.82"/><stop offset="74%" stop-color="#ADBA52" stop-opacity="0.30"/><stop offset="100%" stop-color="#8CB373" stop-opacity="0"/></radialGradient><radialGradient id="${idPrefix}R" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#FC4D3D" stop-opacity="1"/><stop offset="36%" stop-color="#F2594F" stop-opacity="0.84"/><stop offset="68%" stop-color="#BD739E" stop-opacity="0.34"/><stop offset="100%" stop-color="#5285FA" stop-opacity="0"/></radialGradient><radialGradient id="${idPrefix}O" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#FC8A29" stop-opacity="0.92"/><stop offset="55%" stop-color="#F57A38" stop-opacity="0.36"/><stop offset="100%" stop-color="#F57A38" stop-opacity="0"/></radialGradient><radialGradient id="${idPrefix}C" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#61B8FF" stop-opacity="0.65"/><stop offset="55%" stop-color="#4799FF" stop-opacity="0.25"/><stop offset="100%" stop-color="#3D8FFF" stop-opacity="0"/></radialGradient></defs><g clip-path="url(#${idPrefix}Clip)"><rect x="0" y="0" width="144" height="144" fill="url(#${idPrefix}Base)"/><g class="brand-flow-orbit"><circle cx="36" cy="88" r="${(62 * rBoost).toFixed(1)}" fill="url(#${idPrefix}G)"/><circle cx="58" cy="126" r="${(52 * rBoost).toFixed(1)}" fill="url(#${idPrefix}Y)"/><circle cx="100" cy="114" r="${(60 * rBoost).toFixed(1)}" fill="url(#${idPrefix}R)"/><circle cx="78" cy="133" r="${(32 * rBoost).toFixed(1)}" fill="url(#${idPrefix}O)"/><circle cx="72" cy="16" r="${(54 * rBoost).toFixed(1)}" fill="url(#${idPrefix}C)"/></g></g></svg>`;
}

/** SF Symbol `arrow.clockwise` */
const REFRESH_SVG = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13.2 8a5.2 5.2 0 1 1-1.28-3.42"/><path d="M13.2 2.9v2.6h-2.6"/></svg>`;

/** SF Symbol `chevron.forward.square` (used in `QuietNoticeRow` terminal prompt) */
const TERMINAL_SVG = `<svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="2.5" width="12" height="11" rx="2.5"/><path d="M5.5 6l2.2 2-2.2 2"/><path d="M8.8 10h2"/></svg>`;

/** SF Symbol `doc.on.doc` / `checkmark` */
const COPY_SVG = `<svg width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="5.5" y="5.5" width="8" height="8.5" rx="1.6"/><path d="M3.5 10.5H3a1.5 1.5 0 0 1-1.5-1.5V3.5A1.5 1.5 0 0 1 3 2h5.5A1.5 1.5 0 0 1 10 3.5v.5"/></svg>`;
const CHECK_SVG = `<svg width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 8.5l3.2 3.2L13 4.8"/></svg>`;

/** SF Symbol `slider.horizontal.3` */
const SLIDERS_SVG = `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" aria-hidden="true"><path d="M2 4h7M11.5 4H14"/><circle cx="10" cy="4" r="1.4"/><path d="M2 8h2.5M7.5 8H14"/><circle cx="6" cy="8" r="1.4"/><path d="M2 12h8M12.5 12H14"/><circle cx="11" cy="12" r="1.4"/></svg>`;

/** SF Symbol `magnifyingglass` */
const SEARCH_SVG = `<svg class="search-icon" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" aria-hidden="true"><circle cx="7.1" cy="7.1" r="4.4"/><path d="M10.5 10.5L13.6 13.6"/></svg>`;

/** SF Symbol `waveform.path.ecg` */
const WAVEFORM_SVG = `<svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M1.5 8.5h2.4l1.5-4.3 2.4 7.6 1.8-4.8 1.2 1.5h3.7"/></svg>`;

const SORT_DESC_SVG = `<svg width="9" height="9" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.2 3.6L5 6.8L7.8 3.6"/></svg>`;
const SORT_ASC_SVG = `<svg width="9" height="9" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.2 6.4L5 3.2L7.8 6.4"/></svg>`;

function renderChevron(collapsed: boolean): string {
  return `<svg class="chevron${collapsed ? ' is-collapsed' : ''}" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 4.5L6 8l3.5-3.5"/></svg>`;
}

function renderGroupChevron(expanded: boolean): string {
  return `<svg class="chevron${expanded ? ' is-flipped' : ''}" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 4.5L6 8l3.5-3.5"/></svg>`;
}

type LevelKey = 'safe' | 'lime' | 'warn' | 'orange' | 'crit';

/** Exact 5-step `Palette.levelHex(for:overPace:)` from `Theme.swift` */
function quotaLevelKey(fraction: number, overPace = false): LevelKey {
  const safeFrac = Number.isFinite(fraction) ? fraction : 0;
  if (overPace || safeFrac >= 0.9) return 'crit';
  if (safeFrac >= 0.75) return 'orange';
  if (safeFrac >= 0.55) return 'warn';
  if (safeFrac >= 0.35) return 'lime';
  return 'safe';
}

function quotaLevelBarVar(key: LevelKey): string {
  switch (key) {
    case 'crit':
      return 'var(--aum-bar-critical)';
    case 'orange':
      return 'var(--aum-bar-orange)';
    case 'warn':
      return 'var(--aum-bar-warning)';
    case 'lime':
      return 'var(--aum-bar-lime)';
    case 'safe':
      return 'var(--aum-bar-safe)';
  }
}

/** Exact `ThinBar` fill from `Theme.swift`: 5-step level color + crimson segment past safeLine when exceeded */
function renderQuotaBarFill(
  usedFrac: number,
  safeFrac: number | null,
  isOverPace: boolean,
  isResetElapsed = false,
): string {
  if (isResetElapsed) {
    return `<div class="bar-fill bar-lvl-safe" style="width:${(usedFrac * 100).toFixed(1)}%"></div>`;
  }
  const baseLevel = quotaLevelKey(usedFrac, false);
  if (isOverPace && safeFrac !== null && usedFrac > safeFrac && usedFrac > 0) {
    const splitPct = Math.max(0, Math.min(100, (safeFrac / usedFrac) * 100)).toFixed(1);
    const baseVar = quotaLevelBarVar(baseLevel);
    return `<div class="bar-fill" style="width:${(usedFrac * 100).toFixed(
      1,
    )}%;background:linear-gradient(to right,${baseVar} 0% ${splitPct}%,var(--aum-bar-critical) ${splitPct}% 100%)"></div>`;
  }
  const finalLevel = isOverPace ? 'crit' : baseLevel;
  return `<div class="bar-fill bar-lvl-${finalLevel}" style="width:${(usedFrac * 100).toFixed(1)}%"></div>`;
}

/** Exact `PlanTagView` tier capsule from `Theme.swift` */
function renderPlanTag(rawTier: string | null): string {
  if (!rawTier || !rawTier.trim()) {
    return '';
  }
  const trimmed = rawTier.trim();
  const lower = trimmed.toLowerCase();
  if (lower.includes('ultra')) {
    return `<span class="plan-tag plan-ultra">Ultra</span>`;
  }
  if (lower.includes('max')) {
    return `<span class="plan-tag plan-max">Max</span>`;
  }
  if (lower.includes('pro')) {
    return `<span class="plan-tag plan-pro">Pro</span>`;
  }
  return `<span class="plan-tag plan-other">${escapeHtml(trimmed)}</span>`;
}

function isSectionCollapsed(state: UIState, id: CollapsibleSectionId): boolean {
  return state.collapsedSections.has(id);
}

const PERIOD_ORDER: PeriodKey[] = ['month', 'week', 'today'];

export function createInitialUIState(viewportWidth = 400): UIState {
  return {
    period: 'month',
    sessionQuery: '',
    narrowSessionQuery: '',
    onlyRunningSessions: false,
    sessionGroupingMode: 'grouped',
    expandedSessionTrees: new Set<string>(),
    sessionSortBy: 'updated',
    sessionSortDir: 'desc',
    selectedSessionId: null,
    auxPickerOpen: false,
    openSelectId: null,
    showAllModels: false,
    showSpeedDotChart: false,
    sessionsExpanded: false,
    collapsedSections: new Set<CollapsibleSectionId>(),
    expandedUnusedQuotaGroups: new Set<string>(),
    wideRequestsExpanded: false,
    auxRequestsExpanded: false,
    requestFilterMode: 'all',
    auxRequestListMode: 'top5',
    requestSortBy: 'turn',
    requestSortDir: 'desc',
    selectedRequestTurn: null,
    requestsByConversationId: {},
    localReadRoutingEventKeys: new Set<string>(),
    isLoading: true,
    isRefreshing: false,
    isSavingPref: false,
    copiedHint: false,
    copiedSessionId: null,
    errorMessage: null,
    viewportWidth,
  };
}

export function renderLoading(language: Language = 'zh'): string {
  const zh = language === 'zh';
  return `<div class="shell state-shell" data-view="loading">
    <div class="state-title">
      ${renderBrandMark('aumGradLoad', true)}
      <span class="pulse-dot"></span>
      <span>${escapeHtml(zh ? '正在读取本地用量数据…' : 'Loading local usage metrics…')}</span>
    </div>
    <button type="button" class="mini-btn" data-action="refresh">
      ${REFRESH_SVG}
      <span>${escapeHtml(zh ? '刷新' : 'Refresh')}</span>
    </button>
  </div>`;
}

export function renderErrorState(message: string, language: Language = 'zh'): string {
  const zh = language === 'zh';
  return `<div class="shell" data-view="error">
    <div class="error-bar">
      <span>${escapeHtml(message)}</span>
      <button type="button" class="mini-btn" data-action="refresh">
        ${REFRESH_SVG}
        <span>${escapeHtml(zh ? '重试' : 'Retry')}</span>
      </button>
    </div>
  </div>`;
}

function periodShortLabel(key: PeriodKey, zh: boolean): string {
  switch (key) {
    case 'month':
      return zh ? '本月周期' : 'This month';
    case 'week':
      return zh ? '本周期' : 'This week';
    case 'today':
      return zh ? '每日' : 'Today';
    case '5h':
      return '5h';
    case 'all':
      return zh ? '全部' : 'All';
  }
}

function getPeriodSummary(
  payload: DashboardPayload,
  key: PeriodKey,
): PeriodSummaryPayload {
  return (
    payload.periods[key] ??
    payload.periods[payload.selectedPeriod] ??
    payload.periods.today
  );
}

function renderCopySessionIdButton(
  session: SessionUsagePayload,
  copiedSessionId: string | null,
  zh: boolean,
): string {
  const isCopied = copiedSessionId === session.conversationId;
  const label = isCopied
    ? zh
      ? '✓ 已复制'
      : '✓ Copied'
    : `${escapeHtml(session.shortId)}<span class="copy-glyph" aria-hidden="true">⧉</span>`;
  const tip = zh
    ? `点击复制完整会话 ID：${session.conversationId}`
    : `Copy full session ID: ${session.conversationId}`;
  return `<button type="button" class="copy-id-btn mono${isCopied ? ' is-copied' : ''}" data-action="copy-session-id" data-session-id="${escapeHtml(
    session.conversationId,
  )}" title="${escapeHtml(tip)}">${label}</button>`;
}

export function renderSessionSourceTag(
  source: SessionUsagePayload['source'],
  zh: boolean,
  sourceLabel?: string,
): string {
  if (source === 'external') {
    const cleanLabel = sourceLabel?.trim() || (zh ? '外部' : 'External');
    const tip = zh ? `来源：${cleanLabel}` : `Source: ${cleanLabel}`;
    return `<span class="source-tag source-external" title="${escapeHtml(tip)}">${escapeHtml(cleanLabel)}</span>`;
  }
  if (source === 'cli') {
    const cleanLabel = sourceLabel?.trim();
    if (cleanLabel && cleanLabel.toLowerCase() !== 'cli' && cleanLabel.toLowerCase() !== 'agy cli') {
      const tip = zh ? `来源：agy CLI（${cleanLabel}）` : `Source: agy CLI (${cleanLabel})`;
      return `<span class="source-tag source-cli mono" title="${escapeHtml(tip)}">${escapeHtml(`CLI · ${cleanLabel}`)}</span>`;
    }
    const tip = zh ? '来源：agy CLI' : 'Source: agy CLI';
    return `<span class="source-tag source-cli mono" title="${escapeHtml(tip)}">CLI</span>`;
  }
  if (source === 'desktop') {
    const label = zh ? '桌面' : 'Desktop';
    const tip = zh ? '来源：Antigravity 桌面端' : 'Source: Antigravity Desktop';
    return `<span class="source-tag source-desktop" title="${escapeHtml(tip)}">${escapeHtml(label)}</span>`;
  }
  return '';
}

export function orderedSessions(payload: DashboardPayload): SessionUsagePayload[] {
  const result: SessionUsagePayload[] = [];
  const seen = new Set<string>();
  if (payload.activeSession) {
    result.push(payload.activeSession);
    seen.add(payload.activeSession.conversationId);
  }
  for (const s of payload.sessions ?? []) {
    if (!seen.has(s.conversationId)) {
      result.push(s);
      seen.add(s.conversationId);
    }
  }
  return result;
}

export function findUniqueSessionByIdNeedle(
  sessions: SessionUsagePayload[],
  raw: string,
): SessionUsagePayload | null {
  const needle = extractSessionNeedle(raw).toLowerCase();
  if (needle.length < 8) {
    return null;
  }
  const exact = sessions.find((s) => s.conversationId.toLowerCase() === needle);
  if (exact) {
    return exact;
  }
  const prefixMatches = sessions.filter(
    (s) =>
      s.conversationId.toLowerCase().startsWith(needle) ||
      s.shortId.toLowerCase() === needle,
  );
  return prefixMatches.length === 1 ? prefixMatches[0]! : null;
}

function childToFlatSession(parent: SessionUsagePayload, child: SessionChildPayload): SessionUsagePayload {
  return {
    conversationId: child.conversationId,
    shortId: child.shortId,
    title: child.title,
    source: parent.source,
    ...(parent.sourceLabel ? { sourceLabel: parent.sourceLabel } : {}),
    primaryModel: child.primaryModel,
    displayModel: child.displayModel,
    estimatedCostUSD: child.estimatedCostUSD,
    uncachedInputCostUSD: child.uncachedInputCostUSD,
    outputCostUSD: child.outputCostUSD,
    cacheReadCostUSD: child.cacheReadCostUSD,
    cacheSavingsUSD: child.cacheSavingsUSD ?? 0,
    uncachedInputTokens: child.uncachedInputTokens ?? 0,
    cacheReadTokens: child.cacheReadTokens ?? 0,
    outputTokens: child.outputTokens ?? 0,
    ...(typeof child.thinkingTokens === 'number' ? { thinkingTokens: child.thinkingTokens } : {}),
    ...(typeof child.thinkingShare === 'number' ? { thinkingShare: child.thinkingShare } : {}),
    totalTokens: child.totalTokens,
    cacheHitRate: child.cacheHitRate ?? 0,
    turnCount: child.turnCount,
    lastUpdatedAt: child.lastUpdatedAt,
    isRunning: child.isRunning,
    subagentCount: 0,
    ...(child.outputSpeed !== undefined ? { outputSpeed: child.outputSpeed } : {}),
    ...(child.contextSummary !== undefined ? { contextSummary: child.contextSummary } : {}),
    ...(child.peakRequest !== undefined ? { peakRequest: child.peakRequest } : {}),
    ...(child.routingHealth !== undefined ? { routingHealth: child.routingHealth } : {}),
    collaborationMode: child.mode,
    agentName: child.agentName,
    parentConversationId: parent.conversationId,
    rootConversationId: parent.conversationId,
  };
}

export function resolveFocusedSession(
  payload: DashboardPayload,
  selectedSessionId: string | null,
): {
  session: SessionUsagePayload | null;
  isManualLock: boolean;
  defaultSessionId: string | null;
} {
  const all = orderedSessions(payload);
  const defaultSession = payload.activeSession ?? all[0] ?? null;
  const defaultSessionId = defaultSession?.conversationId ?? null;
  if (selectedSessionId) {
    const found = all.find((s) => s.conversationId === selectedSessionId);
    if (found) {
      return {
        session: found,
        isManualLock: found.conversationId !== defaultSessionId,
        defaultSessionId,
      };
    }
    for (const parent of all) {
      const child = (parent.childSessions ?? []).find((c) => c.conversationId === selectedSessionId);
      if (child) {
        return {
          session: childToFlatSession(parent, child),
          isManualLock: child.conversationId !== defaultSessionId,
          defaultSessionId,
        };
      }
    }
  }
  return {
    session: defaultSession,
    isManualLock: false,
    defaultSessionId,
  };
}

export function filterSessions(
  payload: DashboardPayload,
  query: string,
  onlyRunning = false,
): SessionUsagePayload[] {
  const all = orderedSessions(payload);
  const needle = extractSessionNeedle(query).toLowerCase();
  const rawQ = query.trim().toLowerCase();
  return all.filter((s) => {
    if (onlyRunning && !s.isRunning) {
      return false;
    }
    if (!needle && !rawQ) {
      return true;
    }
    const sourceKeywords =
      s.source === 'cli'
        ? 'cli agy'
        : s.source === 'desktop'
          ? 'desktop 桌面'
          : s.source === 'external'
            ? ['external', '外部', s.sourceLabel ?? ''].filter(Boolean).join(' ')
            : '';
    const haystack = [
      s.title,
      s.displayModel,
      s.primaryModel,
      s.shortId,
      s.conversationId,
      sourceKeywords,
    ]
      .join(' ')
      .toLowerCase();
    return (needle.length > 0 && haystack.includes(needle)) || (rawQ.length > 0 && haystack.includes(rawQ));
  });
}

function parseUpdatedMs(raw: string | number | null | undefined): number {
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    return raw < 1e12 ? raw * 1000 : raw;
  }
  if (typeof raw === 'string' && raw.trim()) {
    const parsed = Date.parse(raw);
    return Number.isFinite(parsed) ? parsed : 0;
  }
  return 0;
}

export function sortSessions(
  sessions: SessionUsagePayload[],
  sortBy: SessionSortKey = 'updated',
  sortDir: SortDirection = 'desc',
  useSubtreeTotals = false,
): SessionUsagePayload[] {
  const dir = sortDir === 'desc' ? 1 : -1;
  const costOf = (s: SessionUsagePayload): number =>
    useSubtreeTotals && typeof s.subtreeEstimatedCostUSD === 'number'
      ? safeFinite(s.subtreeEstimatedCostUSD)
      : safeFinite(s.estimatedCostUSD);
  const tokensOf = (s: SessionUsagePayload): number =>
    useSubtreeTotals && typeof s.subtreeTotalTokens === 'number'
      ? safeFinite(s.subtreeTotalTokens)
      : safeFinite(s.totalTokens);
  const updatedOf = (s: SessionUsagePayload): number =>
    parseUpdatedMs(
      useSubtreeTotals && s.subtreeLastUpdatedAt ? s.subtreeLastUpdatedAt : s.lastUpdatedAt,
    );

  return sessions.slice().sort((a, b) => {
    let diff = 0;
    if (sortBy === 'cost') {
      diff = costOf(b) - costOf(a);
    } else if (sortBy === 'tokens') {
      diff = tokensOf(b) - tokensOf(a);
    } else if (sortBy === 'cache') {
      diff = safeFinite(b.cacheHitRate) - safeFinite(a.cacheHitRate);
    } else {
      diff = updatedOf(b) - updatedOf(a);
    }
    if (Math.abs(diff) > 1e-9) {
      return diff * dir;
    }
    return (costOf(b) - costOf(a)) * dir;
  });
}

function formatBucketReset(
  bucket: QuotaBucketPayload,
  lang: Language,
  compact: boolean,
): string {
  const zh = lang === 'zh';
  if (bucket.isResetElapsed) {
    return compact
      ? zh
        ? '已到重置'
        : 'Elapsed'
      : zh
        ? '等待重置刷新'
        : 'Reset elapsed';
  }
  const raw = (zh ? bucket.resetInZh : bucket.resetInEn)?.trim() ?? '';
  if (bucket.remainingSecondsUntilReset === null || raw === '-') {
    return zh ? '未激活' : 'Inactive';
  }
  const countdown =
    raw.length > 0
      ? raw
      : formatCountdown(bucket.remainingSecondsUntilReset, lang);
  if (compact) {
    return countdown;
  }
  return zh ? `重置倒计时 ${countdown}` : `Resets in ${countdown}`;
}

interface QuotaGroup {
  id: string;
  title: string;
  isPrimary: boolean;
  buckets: QuotaBucketPayload[];
  isAllUnused: boolean;
}

function quotaGroupKey(bucketId: string): string {
  const lower = bucketId.toLowerCase();
  if (lower.includes('gemini')) return 'gemini';
  if (lower.includes('3p') || lower.includes('third')) return '3p';
  if (lower.includes('claude')) return 'claude';
  if (lower.includes('gpt')) return 'gpt';
  return lower.replace(/-5h|-weekly/g, '').trim() || 'other';
}

function groupQuotaBuckets(buckets: QuotaBucketPayload[], zh: boolean): QuotaGroup[] {
  const map = new Map<string, QuotaBucketPayload[]>();
  for (const b of buckets) {
    const key = quotaGroupKey(b.bucketId);
    const list = map.get(key) ?? [];
    list.push(b);
    map.set(key, list);
  }
  const orderRank = (k: string): number => (k === 'gemini' ? 0 : k === '3p' ? 1 : 2);
  const winRank = (w: string): number => (w === 'fiveHour' ? 0 : w === 'weekly' ? 1 : 2);

  return Array.from(map.keys())
    .sort((a, b) => (orderRank(a) !== orderRank(b) ? orderRank(a) - orderRank(b) : a.localeCompare(b)))
    .map((key) => {
      const sorted = (map.get(key) ?? []).slice().sort((a, b) =>
        winRank(a.windowKind) !== winRank(b.windowKind)
          ? winRank(a.windowKind) - winRank(b.windowKind)
          : a.bucketId.localeCompare(b.bucketId),
      );
      const title =
        key === 'gemini'
          ? 'Gemini'
          : key === '3p'
            ? zh
              ? '第三方模型'
              : 'Third-Party'
            : key.charAt(0).toUpperCase() + key.slice(1);
      const isAllUnused = sorted.every(
        (b) =>
          Math.round(safeFinite(b.usedPercentageInt)) === 0 &&
          b.remainingSecondsUntilReset === null &&
          !b.isResetElapsed,
      );
      return {
        id: key,
        title,
        isPrimary: key === 'gemini',
        buckets: sorted,
        isAllUnused,
      };
    });
}

function quotaBucketShortRowLabel(bucket: QuotaBucketPayload, lang: Language): string {
  const zh = lang === 'zh';
  if (bucket.windowKind === 'fiveHour') return zh ? '5 小时' : '5-hour';
  if (bucket.windowKind === 'weekly') return zh ? '本周' : 'Weekly';
  return zh ? bucket.displayNameZh : bucket.displayNameEn;
}

function renderQuotaBucketRow(
  bucket: QuotaBucketPayload,
  lang: Language,
  useShortWindowLabel = false,
): string {
  const zh = lang === 'zh';
  const name = useShortWindowLabel
    ? quotaBucketShortRowLabel(bucket, lang)
    : zh
      ? bucket.displayNameZh
      : bucket.displayNameEn;
  const usedFrac = clamp01(bucket.usedFraction);
  const hasSafeLine =
    bucket.safeLineFraction !== null && Number.isFinite(bucket.safeLineFraction);
  const safeFrac = hasSafeLine ? clamp01(bucket.safeLineFraction as number) : null;
  const usedPct = Number.isFinite(bucket.usedPercentageInt)
    ? Math.max(0, Math.min(100, Math.round(bucket.usedPercentageInt)))
    : Math.round(usedFrac * 100);
  const safePct =
    safeFrac !== null
      ? bucket.safeLinePercentageInt !== null &&
        Number.isFinite(bucket.safeLinePercentageInt)
        ? Math.max(0, Math.min(100, Math.round(bucket.safeLinePercentageInt)))
        : Math.round(safeFrac * 100)
      : null;

  const pctLevel: LevelKey = bucket.isResetElapsed
    ? 'safe'
    : quotaLevelKey(usedFrac, bucket.isOverPace);
  const barFillHtml = renderQuotaBarFill(
    usedFrac,
    safeFrac,
    bucket.isOverPace,
    bucket.isResetElapsed,
  );

  const resetText = formatBucketReset(bucket, lang, false);
  const paceLabel =
    safePct !== null
      ? bucket.isOverPace
        ? zh
          ? `安全线 ${safePct}% · 已超速`
          : `Safe line ${safePct}% · Over pace`
        : zh
          ? `安全线 ${safePct}%`
          : `Safe line ${safePct}%`
      : bucket.isResetElapsed
        ? zh
          ? '已到重置时间'
          : 'Window elapsed'
        : zh
          ? '无配速基准'
          : 'No pace baseline';
  const safeMarkerHtml =
    safeFrac !== null
      ? `<div class="safe-marker" style="left:${(safeFrac * 100).toFixed(1)}%"></div>`
      : '';

  return `<div class="quota-row">
    <div class="quota-head">
      <span class="quota-name truncate">${escapeHtml(name)}</span>
      <span class="quota-nums mono">
        <span class="lvl-${pctLevel}" style="font-weight:620">${usedPct}%</span>
      </span>
    </div>
    <div class="bar-wrap" title="${escapeHtml(paceLabel)}">
      <div class="bar-track">
        ${barFillHtml}
      </div>
      ${safeMarkerHtml}
    </div>
    <div class="quota-sub">
      <span class="${bucket.isOverPace ? 'lvl-crit' : ''}">${escapeHtml(paceLabel)}</span>
      <span class="tabular">${escapeHtml(resetText)}</span>
    </div>
  </div>`;
}

function renderQuotaSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const quota = payload.officialQuota;
  const collapsed = isSectionCollapsed(state, 'quota');
  const syncedText = zh ? quota.syncedAgeZh : quota.syncedAgeEn;

  let rightMetaHtml = '';
  if (collapsed && quota.hasSnapshot && quota.buckets.length > 0) {
    const primaryBuckets = quota.buckets.slice(0, 2);
    const summaryParts = primaryBuckets.map((b) => {
      const pct = Math.max(0, Math.min(100, Math.round(safeFinite(b.usedPercentageInt))));
      const lvl = b.isResetElapsed
        ? 'safe'
        : quotaLevelKey(clamp01(b.usedFraction), b.isOverPace);
      const shortLbl =
        b.windowKind === 'fiveHour'
          ? '5h'
          : b.windowKind === 'weekly'
            ? zh
              ? '周'
              : 'Wk'
            : b.bucketId;
      return `<span class="lvl-${lvl}">${escapeHtml(shortLbl)} ${pct}%</span>`;
    });
    rightMetaHtml = `<span class="collapsed-summary mono">${summaryParts.join('<span class="subtle">·</span>')}</span>`;
  } else {
    rightMetaHtml = quota.hasSnapshot
      ? `<span class="section-meta ${quota.isStale ? 'lvl-warn' : ''}">${escapeHtml(
          syncedText
            ? zh
              ? `${syncedText}同步${quota.isStale ? ' · 建议刷新' : ''}`
              : `Synced ${syncedText}${quota.isStale ? ' · stale' : ''}`
            : '',
        )}</span>`
      : `<span class="section-meta">${escapeHtml(zh ? '未检测到快照' : 'No snapshot')}</span>`;
  }

  let bodyHtml = '';
  if (!collapsed) {
    if (quota.hasSnapshot && quota.buckets.length > 0) {
      const groups = groupQuotaBuckets(quota.buckets, zh);
      const showGroupHeaders = groups.length > 1 || (groups[0] && groups[0].buckets.length > 1);
      bodyHtml = groups
        .map((group) => {
          const groupColorCls = group.isPrimary
            ? ''
            : group.id === '3p'
              ? ' third-party'
              : ' other-group';
          const canAutoCollapse = !group.isPrimary && group.isAllUnused;
          const isGroupExpanded =
            !canAutoCollapse || state.expandedUnusedQuotaGroups.has(group.id);
          if (canAutoCollapse) {
            const groupRows = isGroupExpanded
              ? `<div class="quota-list" style="margin-top:4px">${group.buckets
                  .map((b) => renderQuotaBucketRow(b, lang, true))
                  .join('')}</div>`
              : '';
            return `<div class="quota-group">
              <button type="button" class="quota-group-toggle" data-action="toggle-quota-group" data-group-id="${escapeHtml(
                group.id,
              )}" aria-expanded="${isGroupExpanded}">
                <span class="section-title">
                  <span class="quota-group-label${groupColorCls}">${escapeHtml(group.title)}</span>
                  ${
                    !isGroupExpanded
                      ? `<span class="subtle" style="font-weight:400;font-size:11px">${escapeHtml(
                          zh ? '本周期未使用' : 'Not used yet',
                        )}</span>`
                      : ''
                  }
                </span>
                <span class="collapsed-summary mono subtle">
                  <span>${escapeHtml(isGroupExpanded ? (zh ? '收起' : 'Hide') : '0%')}</span>
                  ${renderGroupChevron(isGroupExpanded)}
                </span>
              </button>
              ${groupRows}
            </div>`;
          }
          const groupTitleHtml = showGroupHeaders
            ? `<div class="quota-group-label${groupColorCls}">${escapeHtml(
                group.title,
              )}</div>`
            : '';
          return `<div class="quota-group">
            ${groupTitleHtml}
            <div class="quota-list">${group.buckets
              .map((b) => renderQuotaBucketRow(b, lang, showGroupHeaders))
              .join('')}</div>
          </div>`;
        })
        .join('');
    } else {
      const cmd = quota.setupHintCommand || 'agy statusline';
      bodyHtml = `<div class="quiet-notice">
        <div class="quiet-icon-box" aria-hidden="true">${TERMINAL_SVG}</div>
        <div class="setup-hint">
          <div class="setup-title">${escapeHtml(
            zh ? '需要启用 agy CLI 快照同步' : 'agy CLI statusLine setup required',
          )}</div>
          <p class="setup-desc">${escapeHtml(
            zh
              ? '本插件严格纯只读，不会修改 agy CLI 配置。在终端执行一次以下命令即可自动同步官方 5h / 周额度与安全线：'
              : 'This plugin is strictly read-only and never modifies agy CLI settings. Run once in Terminal to sync official 5h/weekly limits and safe lines:',
          )}</p>
          <div class="cmd-row">
            <code class="cmd-code" title="${escapeHtml(cmd)}">${escapeHtml(cmd)}</code>
            <button type="button" class="mini-btn" data-action="copy-hint">
              ${state.copiedHint ? CHECK_SVG : COPY_SVG}
              <span>${escapeHtml(
                state.copiedHint ? (zh ? '已复制' : 'Copied') : zh ? '复制命令' : 'Copy',
              )}</span>
            </button>
          </div>
        </div>
      </div>`;
    }
  }

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="quota">
    <div class="section-head">
      <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="quota" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '用量限额' : 'Limits')}</span>
          ${renderChevron(collapsed)}
        </span>
        ${rightMetaHtml}
      </button>
    </div>
    ${bodyHtml}
  </section>`;
}

/** Exact match for `MiniBarsView` in `Theme.swift` (14 slim bars, rightmost bar = `#4F8CFF`) */
function renderMiniBars(
  points: DailyTrendPointPayload[],
  currency: Currency,
  cnyRate: number,
  lang: Language,
): string {
  const zh = lang === 'zh';
  const slice = points.slice(-14);
  if (slice.length === 0) {
    return '';
  }
  const maxTokens = slice.reduce(
    (acc, p) => Math.max(acc, Math.max(0, safeFinite(p.totalTokens))),
    0,
  );
  const maxCost = slice.reduce(
    (acc, p) => Math.max(acc, Math.max(0, safeFinite(p.costUSD))),
    0,
  );
  const lastIdx = slice.length - 1;
  const barsHtml = slice
    .map((p, idx) => {
      const tokens = Math.max(0, safeFinite(p.totalTokens));
      const cost = Math.max(0, safeFinite(p.costUSD));
      const ratio =
        maxTokens > 0
          ? tokens / maxTokens
          : maxCost > 0
            ? cost / maxCost
            : 0;
      const isToday = idx === lastIdx;
      const hasActivity = tokens > 0 || cost > 0;
      const pxHeight = hasActivity ? Math.max(3, Math.round(ratio * 28)) : 2;
      const cls = isToday
        ? 'mini-bar today'
        : hasActivity
          ? 'mini-bar'
          : 'mini-bar zero';
      return `<div class="mini-bar-col" data-tip-key="bar:${idx}" data-tip-align="trailing"><div class="${cls}" style="height:${pxHeight}px"></div></div>`;
    })
    .join('');

  return `<div class="mini-bars" role="img" aria-label="${escapeHtml(
    zh ? `近 ${slice.length} 天用量柱状图` : `${slice.length}-day usage bar chart`,
  )}">${barsHtml}</div>`;
}

function collaborationModeLabel(mode: CollaborationMode, zh: boolean): string {
  switch (mode) {
    case 'solo':
      return zh ? '单会话' : 'Solo';
    case 'swarm':
      return zh ? '蜂群' : 'Swarm';
    case 'teamwork':
      return 'Teamwork';
    case 'subagent':
      return zh ? '子代理' : 'Subagent';
  }
}

function renderCollaborationBreakdown(
  items: CollaborationModeSummaryPayload[] | undefined,
  currency: Currency,
  cnyRate: number,
  zh: boolean,
): string {
  if (!items || items.length === 0) return '';
  if (!items.some((i) => i.mode !== 'solo')) return '';

  const segsHtml = items
    .map((item) => {
      const pct = Math.max(0, Math.min(100, clamp01(item.share) * 100));
      if (pct <= 0.1) return '';
      const tip = `${collaborationModeLabel(item.mode, zh)} ${formatPercent(clamp01(item.share), 1)}`;
      return `<span class="collab-seg collab-${item.mode}" style="width:${pct.toFixed(2)}%" title="${escapeHtml(tip)}"></span>`;
    })
    .join('');

  const legendHtml = items
    .map((item) => {
      const label = collaborationModeLabel(item.mode, zh);
      const pct = formatPercent(clamp01(item.share), 1);
      const money = item.costUSD > 0 ? formatMoney(item.costUSD, currency, cnyRate) : formatCompactTokens(item.totalTokens);
      return `<span class="collab-legend-item">
        <span class="collab-dot collab-${item.mode}"></span>
        <span>${escapeHtml(label)}</span>
        <span class="mono collab-legend-val">${escapeHtml(pct)} · ${escapeHtml(money)}</span>
      </span>`;
    })
    .join('');

  return `<div class="collab-strip">
    <div class="collab-strip-head">
      <span class="collab-strip-title">${escapeHtml(zh ? '协作来源' : 'By Collaboration')}</span>
    </div>
    <div class="collab-bar">${segsHtml}</div>
    <div class="collab-legend">${legendHtml}</div>
  </div>`;
}

/** Pure 3-column text Model Breakdown (matches SpendSectionView.swift: Top 2 + Other when > 3) */
function renderModelBreakdownList(
  models: ModelBreakdownPayload[],
  currency: Currency,
  cnyRate: number,
  lang: Language,
  showAll: boolean,
): string {
  const zh = lang === 'zh';
  if (!models || models.length === 0) {
    return `<div class="empty-note">${escapeHtml(zh ? '当前周期暂无模型消耗记录' : 'No model usage in this period')}</div>`;
  }

  const renderSingleModelRow = (m: ModelBreakdownPayload, idx: number): string => {
    const share = clamp01(m.share);
    const costText = m.isUnpriced
      ? zh
        ? '未定价'
        : 'Unpriced'
      : formatMoney(m.costUSD, currency, cnyRate);
    return `<div class="model-row" data-tip-key="model:${idx}" data-tip-align="center">
      <span class="model-name truncate">${escapeHtml(
        m.displayName || m.modelId,
      )}</span>
      <span class="model-nums mono">
        <span class="model-pct">${escapeHtml(formatPercent(share, 1))}</span>
        <span class="model-cost">${escapeHtml(costText)}</span>
      </span>
    </div>`;
  };

  if (models.length <= 3 || showAll) {
    return `<div class="model-list">${models.map(renderSingleModelRow).join('')}</div>`;
  }

  const topTwo = models.slice(0, 2);
  const remainder = models.slice(2);
  const topShareSum = topTwo.reduce((acc, m) => acc + clamp01(m.share), 0);
  const otherShare = clamp01(Math.max(0, 1 - topShareSum));
  const allUnpriced = remainder.every((m) => m.isUnpriced);
  const otherCostUSD = remainder.reduce(
    (acc, m) => acc + (m.isUnpriced ? 0 : Math.max(0, safeFinite(m.costUSD))),
    0,
  );
  const otherCostText = allUnpriced
    ? zh
      ? '未定价'
      : 'Unpriced'
    : formatMoney(otherCostUSD, currency, cnyRate);
  const otherLabel = zh ? '其他' : 'Other';

  const otherRowHtml = `<button type="button" class="model-row model-row-other" data-action="toggle-all-models" data-tip-key="model:other" data-tip-align="center">
    <span class="model-name truncate">${escapeHtml(otherLabel)}</span>
    <span class="model-nums mono">
      <span class="model-pct">${escapeHtml(formatPercent(otherShare, 1))}</span>
      <span class="model-cost">${escapeHtml(otherCostText)}</span>
    </span>
  </button>`;

  return `<div class="model-list">${topTwo.map(renderSingleModelRow).join('')}${otherRowHtml}</div>`;
}

function renderSpendSection(
  payload: DashboardPayload,
  state: UIState,
  includeModels: boolean,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const activeKey: PeriodKey = PERIOD_ORDER.includes(state.period) ? state.period : 'month';
  const period = getPeriodSummary(payload, activeKey);
  const todaySummary = getPeriodSummary(payload, 'today');
  const models = payload.modelsByPeriod[activeKey] ?? [];

  const rangeText = zh ? period.periodRangeZh : period.periodRangeEn;
  const switcherHtml = `<div class="seg seg-full" role="tablist" aria-label="${escapeHtml(
    zh ? '统计周期' : 'Spend period',
  )}">${PERIOD_ORDER.map(
    (k) =>
      `<button type="button" class="seg-btn${k === activeKey ? ' active' : ''}" data-action="set-period" data-period="${k}" aria-pressed="${k === activeKey}">${escapeHtml(
        periodShortLabel(k, zh),
      )}</button>`,
  ).join('')}</div>`;

  const hasProjected =
    period.projectedCostUSD !== null &&
    Number.isFinite(period.projectedCostUSD) &&
    period.projectedCostUSD > 0;
  const projStr = hasProjected
    ? formatMoneyCompact(period.projectedCostUSD as number, currency, cnyRate)
    : '';
  const projectedHtml = hasProjected
    ? `<span class="hero-proj mono tip-interactive" data-tip-key="projected" data-tip-align="leading">${escapeHtml(
        zh ? `预计 ${projStr}` : `→ ${projStr}`,
      )}</span>`
    : '';

  const elapsedDays = Math.max(0, Math.round(safeFinite(period.elapsedDays)));
  const totalDays = Math.max(0, Math.round(safeFinite(period.totalDays)));
  let subLineText = '';
  if (activeKey === 'today') {
    subLineText = zh ? '当天' : 'Today';
  } else if (
    elapsedDays >= 1 &&
    totalDays >= elapsedDays &&
    (activeKey === 'week' || activeKey === 'month')
  ) {
    const dayStr = zh ? `第 ${elapsedDays} / ${totalDays} 天` : `Day ${elapsedDays} of ${totalDays}`;
    if (hasProjected) {
      const leftUSD =
        typeof period.projectedRemainingCostUSD === 'number' &&
        Number.isFinite(period.projectedRemainingCostUSD) &&
        period.projectedRemainingCostUSD >= 0
          ? period.projectedRemainingCostUSD
          : Math.max(0, (period.projectedCostUSD as number) - safeFinite(period.estimatedCostUSD));
      const leftStr = formatMoneyCompact(leftUSD, currency, cnyRate);
      subLineText = zh ? `${dayStr} · 预计还剩 ${leftStr}` : `${dayStr} · ${leftStr} left`;
    } else {
      subLineText = dayStr;
    }
  } else {
    subLineText = rangeText;
  }

  const unpricedHtml =
    period.hasUnpricedModels && period.unpricedModels.length > 0
      ? `<div class="lvl-warn" style="font-size:10.5px">${escapeHtml(
          zh
            ? `含未定价模型：${period.unpricedModels.join(', ')}`
            : `Includes unpriced: ${period.unpricedModels.join(', ')}`,
        )}</div>`
      : '';

  const spendCollapsed = isSectionCollapsed(state, 'spend');
  const modelsCollapsed = isSectionCollapsed(state, 'models');
  const periodLabel = periodShortLabel(activeKey, zh);
  const spendRightMetaHtml = spendCollapsed
    ? `<span class="collapsed-summary mono">
        <span class="subtle">${escapeHtml(periodLabel)}</span>
        <strong style="color:var(--color-text-primary)">${escapeHtml(
          formatMoney(period.estimatedCostUSD, currency, cnyRate),
        )}</strong>
        <span class="subtle">· ${escapeHtml(formatPercent(period.cacheHitRate, 1))}</span>
      </span>`
    : `<span class="section-meta mono">${escapeHtml(rangeText)}</span>`;

  const moreModelsBtn =
    !modelsCollapsed && models.length > 3 && state.showAllModels
      ? `<button type="button" class="inline-link" data-action="toggle-all-models">${escapeHtml(
          zh ? '收起' : 'Less',
        )}</button>`
      : `<span class="section-meta mono">${models.length}</span>`;

  const inlineModelsBlock = includeModels
    ? `<div class="sub-section-head${modelsCollapsed ? ' is-collapsed' : ''}" data-section="models">
        <div class="sub-section-bar">
          <button type="button" class="sub-section-toggle" data-action="toggle-section" data-section-id="models" aria-expanded="${!modelsCollapsed}">
            <span class="section-title" style="font-size:11.5px">
              <span>${escapeHtml(zh ? '按模型拆解' : 'Model Breakdown')}</span>
              ${renderChevron(modelsCollapsed)}
            </span>
          </button>
          ${moreModelsBtn}
        </div>
        ${!modelsCollapsed ? renderModelBreakdownList(models, currency, cnyRate, lang, state.showAllModels) : ''}
        ${!modelsCollapsed ? renderCollaborationBreakdown(payload.collaborationByPeriod?.[activeKey], currency, cnyRate, zh) : ''}
      </div>`
    : '';

  const totalInputTokens =
    Math.max(0, safeFinite(period.uncachedInputTokens)) +
    Math.max(0, safeFinite(period.cacheReadTokens));
  const cacheRateFrac = clamp01(period.cacheHitRate);
  const cacheRateStr = totalInputTokens > 0 ? formatPercent(cacheRateFrac, 1) : '--';
  const cacheSavedHtml =
    safeFinite(period.cacheSavingsUSD) > 0
      ? `<span class="cache-rate-saved mono">${escapeHtml(
          zh
            ? `省 ${formatMoney(period.cacheSavingsUSD, currency, cnyRate)}`
            : `Saved ${formatMoney(period.cacheSavingsUSD, currency, cnyRate)}`,
        )}</span>`
      : '';

  const spendBodyHtml = spendCollapsed
    ? ''
    : `${switcherHtml}
    <div class="spend-hero-row">
      <div class="hero-left">
        <div class="hero-amount-line">
          <span class="hero-amount mono">${escapeHtml(
            formatMoney(period.estimatedCostUSD, currency, cnyRate),
          )}</span>
          ${projectedHtml}
        </div>
        ${unpricedHtml || `<div class="hero-sub mono">${escapeHtml(subLineText)}</div>`}
      </div>
      ${renderMiniBars(payload.dailyTrend, currency, cnyRate, lang)}
    </div>
    <div class="metric-strip mono">
      <span class="metric-pair">
        <span style="font-family:var(--font-sans)">${escapeHtml(
          zh ? '总 Tokens' : 'Tokens',
        )}</span>
        <strong>${escapeHtml(formatCompactTokens(period.totalTokens))}</strong>
      </span>
      <span class="metric-pair">
        <span style="font-family:var(--font-sans)">${escapeHtml(
          zh ? '请求' : 'Requests',
        )}</span>
        <strong>${Math.max(0, Math.round(safeFinite(period.requestCount))).toLocaleString('en-US')}</strong>
      </span>
      <span class="metric-pair">
        <span style="font-family:var(--font-sans)">${escapeHtml(
          zh ? '今日' : 'Today',
        )}</span>
        <strong>${escapeHtml(
          formatMoney(todaySummary.estimatedCostUSD, currency, cnyRate),
        )}</strong>
      </span>
    </div>
    <div class="token-dots-grid">
      <div class="token-dot-col">
        <span class="token-dot-head"><span class="token-dot input"></span>${escapeHtml(
          zh ? '新增输入' : 'Input',
        )}</span>
        <span class="token-dot-val mono">${escapeHtml(
          formatCompactTokens(period.uncachedInputTokens),
        )}</span>
      </div>
      <div class="token-dot-col">
        <span class="token-dot-head"><span class="token-dot output"></span>${escapeHtml(
          zh ? '输出' : 'Output',
        )}</span>
        <span class="token-dot-val mono">${escapeHtml(
          formatCompactTokens(period.outputTokens),
        )}</span>
      </div>
      <div class="token-dot-col">
        <span class="token-dot-head"><span class="token-dot cache"></span>${escapeHtml(
          zh ? '缓存命中' : 'Cache read',
        )}</span>
        <span class="token-dot-val mono">${escapeHtml(
          formatCompactTokens(period.cacheReadTokens),
        )}</span>
      </div>
    </div>
    <div class="cache-rate-block">
      <div class="cache-rate-head">
        <span class="cache-rate-label">${escapeHtml(zh ? '缓存命中率' : 'Cache hit rate')}</span>
        <span class="cache-rate-right">
          ${cacheSavedHtml}
          <span class="cache-rate-pct mono">${escapeHtml(cacheRateStr)}</span>
        </span>
      </div>
      <div class="cache-bar-track">
        <div class="cache-bar-fill" style="width:${(cacheRateFrac * 100).toFixed(1)}%"></div>
      </div>
    </div>
    ${inlineModelsBlock}`;

  return `<section class="section${spendCollapsed ? ' is-collapsed' : ''}" data-section="spend">
    <div class="section-head">
      <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="spend" aria-expanded="${!spendCollapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '本期消耗' : 'Spend')}</span>
          ${renderChevron(spendCollapsed)}
        </span>
        ${spendRightMetaHtml}
      </button>
    </div>
    ${spendBodyHtml}
  </section>`;
}

export function renderAuxPickerList(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const { session: focused, defaultSessionId } = resolveFocusedSession(
    payload,
    state.selectedSessionId,
  );
  const filtered = filterSessions(payload, state.narrowSessionQuery, false).slice(0, 12);

  if (filtered.length === 0) {
    return `<div class="empty-note" style="padding:4px 6px">${escapeHtml(
      zh ? '没有匹配的会话' : 'No matching sessions',
    )}</div>`;
  }

  return filtered
    .map((item) => {
      const isSelected = focused !== null && item.conversationId === focused.conversationId;
      const isDefault = defaultSessionId !== null && item.conversationId === defaultSessionId;
      const title = item.title?.trim() || item.shortId || item.conversationId;
      const dot = item.isRunning
        ? `<span class="live-dot" style="width:5px;height:5px"></span>`
        : `<span class="live-dot idle" style="width:5px;height:5px"></span>`;
      const turns = Math.max(0, Math.round(safeFinite(item.turnCount)));
      return `<button type="button" class="aux-picker-row${isSelected ? ' active' : ''}" data-action="select-session" data-session-id="${escapeHtml(
        item.conversationId,
      )}">
        <div class="aux-picker-left">
          ${dot}
          <span class="aux-picker-name truncate" title="${escapeHtml(title)}">${escapeHtml(title)}</span>
          ${renderSessionSourceTag(item.source, zh, item.sourceLabel)}
          ${isDefault ? `<span class="current-text-mark">${escapeHtml(payload.activeSessionExplicit ? (zh ? '当前' : 'Current') : (zh ? '最新' : 'Latest'))}</span>` : ''}
        </div>
        <div class="aux-picker-right mono">
          <span class="subtle">${turns}${escapeHtml(zh ? '轮' : 't')}</span>
          <span style="font-weight:600;color:var(--color-text-primary)">${escapeHtml(
            formatMoney(item.estimatedCostUSD, currency, cnyRate),
          )}</span>
        </div>
      </button>`;
    })
    .join('');
}

/** Narrow Sidebar top section: Current Session hero + inline switcher drawer */
function renderNarrowCurrentSessionSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const all = orderedSessions(payload);
  const collapsed = isSectionCollapsed(state, 'sessions');
  const { session: s, isManualLock } = resolveFocusedSession(
    payload,
    state.selectedSessionId,
  );

  if (!s || all.length === 0) {
    return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="sessions">
      <div class="section-head">
        <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="sessions" aria-expanded="${!collapsed}">
          <span class="section-title">
            <span>${escapeHtml(payload.activeSessionExplicit ? (zh ? '当前会话' : 'Current session') : (zh ? '最近会话' : 'Recent session'))}</span>
            ${renderChevron(collapsed)}
          </span>
          <span class="section-meta tabular">0</span>
        </button>
      </div>
      ${collapsed ? '' : `<div class="empty-note">${escapeHtml(zh ? '暂无本地会话记录' : 'No local sessions found')}</div>`}
    </section>`;
  }

  const title = s.title?.trim() || s.shortId || s.conversationId;
  const turns = Math.max(0, Math.round(safeFinite(s.turnCount)));
  const subagents = Math.max(0, Math.round(safeFinite(s.subagentCount)));
  const subMetaText = zh
    ? `${turns} 轮${subagents > 0 ? ` · ${subagents} 子任务` : ''}`
    : `${turns} turns${subagents > 0 ? ` · ${subagents} sub` : ''}`;

  const totalInput =
    Math.max(0, safeFinite(s.uncachedInputTokens)) +
    Math.max(0, safeFinite(s.cacheReadTokens));
  const cacheRateFrac = clamp01(s.cacheHitRate);
  const cacheRateStr = totalInput > 0 ? formatPercent(cacheRateFrac, 1) : '--';
  const cacheSavedHtml =
    safeFinite(s.cacheSavingsUSD) > 0
      ? `<span class="cache-rate-saved mono">${escapeHtml(
          zh
            ? `省 ${formatMoney(s.cacheSavingsUSD, currency, cnyRate)}`
            : `Saved ${formatMoney(s.cacheSavingsUSD, currency, cnyRate)}`,
        )}</span>`
      : '';

  const inCostHtml =
    typeof s.uncachedInputCostUSD === 'number' && Number.isFinite(s.uncachedInputCostUSD)
      ? `<span class="token-dot-cost mono">${escapeHtml(
          formatMoney(s.uncachedInputCostUSD, currency, cnyRate),
        )}</span>`
      : '';
  const outCostHtml =
    typeof s.outputCostUSD === 'number' && Number.isFinite(s.outputCostUSD)
      ? `<span class="token-dot-cost mono">${escapeHtml(
          formatMoney(s.outputCostUSD, currency, cnyRate),
        )}</span>`
      : '';
  const cacheCostHtml =
    typeof s.cacheReadCostUSD === 'number' && Number.isFinite(s.cacheReadCostUSD)
      ? `<span class="token-dot-cost mono">${escapeHtml(
          formatMoney(s.cacheReadCostUSD, currency, cnyRate),
        )}</span>`
      : '';

  const pickerOpen = state.auxPickerOpen || state.sessionsExpanded;
  const pickerHtml = pickerOpen
    ? `<div class="aux-picker" data-aux-picker>
        <div class="picker-search-wrap">
          ${SEARCH_SVG}
          <input
            type="search"
            class="picker-search-input"
            data-narrow-session-search
            value="${escapeHtml(state.narrowSessionQuery)}"
            placeholder="${escapeHtml(zh ? '搜索标题或粘贴会话 ID…' : 'Search title or paste session ID…')}"
            aria-label="${escapeHtml(zh ? '搜索或粘贴会话 ID' : 'Search or paste session ID')}"
          />
        </div>
        <div class="aux-picker-list scroll-y" data-aux-picker-list>${renderAuxPickerList(payload, state)}</div>
      </div>`
    : '';

  const headRightHtml = collapsed
    ? `<span class="collapsed-summary mono">
        <strong style="color:var(--color-text-primary)">${escapeHtml(
          formatMoney(s.estimatedCostUSD, currency, cnyRate),
        )}</strong>
        <span class="subtle">· ${all.length}</span>
      </span>`
    : `<div class="section-head-right">
        ${
          isManualLock
            ? `<button type="button" class="inline-link" data-action="follow-latest">${escapeHtml(
                zh ? '跟随最新' : 'Follow latest',
              )}</button>`
            : ''
        }
        ${renderCopySessionIdButton(s, state.copiedSessionId, zh)}
        <span class="section-meta mono">· ${escapeHtml(formatRelativeTime(s.lastUpdatedAt, lang))}</span>
      </div>`;

  const bodyHtml = collapsed
    ? ''
    : `<button type="button" class="aux-sess-trigger" data-action="toggle-aux-picker" aria-expanded="${pickerOpen}" title="${escapeHtml(
        zh ? '点击切换会话或粘贴会话 ID 定位' : 'Switch session or paste session ID',
      )}">
        <div class="aux-sess-title-group">
          ${s.isRunning ? `<span class="live-dot"></span>` : ''}
          <span class="aux-sess-title truncate">${escapeHtml(title)}</span>
        </div>
        ${renderGroupChevron(pickerOpen)}
      </button>
      ${renderNarrowRoutingHealthBar(
        resolveVisibleRoutingHealth(
          s.routingHealth,
          s.conversationId,
          payload.preferences,
          state.localReadRoutingEventKeys,
        ),
        zh,
      )}
      ${pickerHtml}
      <div class="aux-sess-amount-row">
        <span class="aux-amount mono">${escapeHtml(
          formatMoney(s.estimatedCostUSD, currency, cnyRate),
        )}</span>
        <div class="aux-amount-meta">
          <span class="aux-model-text truncate" title="${escapeHtml(s.primaryModel)}">${escapeHtml(
            s.displayModel || s.primaryModel,
          )}</span>
          <span class="aux-sub-meta mono">${renderSessionSourceTag(s.source, zh, s.sourceLabel)}<span>${escapeHtml(subMetaText)}</span></span>
        </div>
      </div>
      <div class="token-dots-grid">
        <div class="token-dot-col">
          <span class="token-dot-head"><span class="token-dot input"></span>${escapeHtml(
            zh ? '新增输入' : 'Input',
          )}</span>
          <span class="token-dot-val mono">${escapeHtml(
            formatCompactTokens(s.uncachedInputTokens),
          )}</span>
          ${inCostHtml}
        </div>
        <div class="token-dot-col">
          <span class="token-dot-head"><span class="token-dot output"></span>${escapeHtml(
            zh ? '输出' : 'Output',
          )}</span>
          <span class="token-dot-val mono">${escapeHtml(
            formatCompactTokens(s.outputTokens),
          )}</span>
          ${outCostHtml}
        </div>
        <div class="token-dot-col">
          <span class="token-dot-head"><span class="token-dot cache"></span>${escapeHtml(
            zh ? '缓存命中' : 'Cache read',
          )}</span>
          <span class="token-dot-val mono">${escapeHtml(
            formatCompactTokens(s.cacheReadTokens),
          )}</span>
          ${cacheCostHtml}
        </div>
      </div>
      <div class="cache-rate-block">
        <div class="cache-rate-head">
          <span class="cache-rate-label">${escapeHtml(zh ? '缓存命中率' : 'Cache hit rate')}</span>
          <span class="cache-rate-right">
            ${cacheSavedHtml}
            <span class="cache-rate-pct mono">${escapeHtml(cacheRateStr)}</span>
          </span>
        </div>
        <div class="cache-bar-track">
          <div class="cache-bar-fill" style="width:${(cacheRateFrac * 100).toFixed(1)}%"></div>
        </div>
      </div>
      ${renderSessionContextBlock(s.contextSummary, lang, 'narrow')}
      ${renderNarrowSessionRequests(payload, state, s)}`;

  const narrowSectionTitle = isManualLock
    ? zh
      ? '已选会话'
      : 'Selected session'
    : payload.activeSessionExplicit
      ? zh
        ? '当前会话'
        : 'Current session'
      : zh
        ? '最近会话'
        : 'Recent session';

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="sessions">
    <div class="section-head">
      <button type="button" class="section-toggle" data-action="toggle-section" data-section-id="sessions" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(narrowSectionTitle)}</span>
          ${renderChevron(collapsed)}
        </span>
      </button>
      ${headRightHtml}
    </div>
    ${bodyHtml}
  </section>`;
}

/** Wide right-top Focused Session Inspector (zero inner boxes) */
export function renderWideFocusSession(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const { session: sel, isManualLock } = resolveFocusedSession(
    payload,
    state.selectedSessionId,
  );

  if (!sel) {
    return `<div class="empty-note">${escapeHtml(
      zh ? '暂无本地会话记录' : 'No local sessions found',
    )}</div>`;
  }

  const title = sel.title?.trim() || sel.shortId || sel.conversationId;
  const turns = Math.max(0, Math.round(safeFinite(sel.turnCount)));
  const subagents = Math.max(0, Math.round(safeFinite(sel.subagentCount)));
  const noCacheOriginal =
    safeFinite(sel.estimatedCostUSD) + Math.max(0, safeFinite(sel.cacheSavingsUSD));

  const uncached = Math.max(0, safeFinite(sel.uncachedInputTokens));
  const output = Math.max(0, safeFinite(sel.outputTokens));
  const cacheRead = Math.max(0, safeFinite(sel.cacheReadTokens));
  const totalTok = Math.max(1, uncached + output + cacheRead);
  const inputPct = (uncached / totalTok) * 100;
  const outputPct = output > 0 ? Math.max(1.2, (output / totalTok) * 100) : 0;
  const cachePct = (cacheRead / totalTok) * 100;

  const totalInput = uncached + cacheRead;
  const cacheRateStr = totalInput > 0 ? formatPercent(clamp01(sel.cacheHitRate), 1) : '--';

  const formatCostDim = (val: number | undefined): string =>
    typeof val === 'number' && Number.isFinite(val)
      ? `<span class="cost-dim mono">(${escapeHtml(formatMoney(val, currency, cnyRate))})</span>`
      : '';

  const savingsHtml =
    safeFinite(sel.cacheSavingsUSD) > 0
      ? `<span class="focus-savings">${escapeHtml(
          zh
            ? `省 ${formatMoney(sel.cacheSavingsUSD, currency, cnyRate)}（无缓存原价 ${formatMoney(noCacheOriginal, currency, cnyRate)}）`
            : `Saved ${formatMoney(sel.cacheSavingsUSD, currency, cnyRate)} (no-cache ${formatMoney(noCacheOriginal, currency, cnyRate)})`,
        )}</span>`
      : '';

  return `<div class="focus-head">
      <div class="focus-title-group">
        ${sel.isRunning ? `<span class="live-dot"></span>` : ''}
        <h2 class="focus-title truncate" title="${escapeHtml(title)}">${escapeHtml(title)}</h2>
        ${renderRoutingHealthBadge(
          resolveVisibleRoutingHealth(
            sel.routingHealth,
            sel.conversationId,
            payload.preferences,
            state.localReadRoutingEventKeys,
          ),
          zh,
          { action: 'wide-open-anomalies', tipKey: 'routing:focus' },
        )}
        ${
          isManualLock
            ? `<button type="button" class="inline-link" data-action="follow-latest">${escapeHtml(
                zh ? '跟随最新' : 'Follow latest',
              )}</button>`
            : ''
        }
      </div>
      <div class="focus-meta-right mono">
        ${renderSessionSourceTag(sel.source, zh, sel.sourceLabel)}
        ${renderCopySessionIdButton(sel, state.copiedSessionId, zh)}
        <span>·</span>
        <span>${escapeHtml(formatRelativeTime(sel.lastUpdatedAt, lang))}</span>
        ${
          subagents > 0
            ? `<span>·</span><span>${escapeHtml(
                zh ? `${subagents} 个子任务` : `${subagents} subagents`,
              )}</span>`
            : ''
        }
      </div>
    </div>
    <div class="focus-numbers-row">
      <div class="focus-cost-cluster">
        <span class="focus-amount mono">${escapeHtml(
          formatMoney(sel.estimatedCostUSD, currency, cnyRate),
        )}</span>
        ${savingsHtml}
      </div>
      <div class="focus-kpis">
        <div class="focus-kpi">
          <span class="focus-kpi-label">${escapeHtml(zh ? '总 Tokens' : 'Tokens')}</span>
          <span class="focus-kpi-val mono">${escapeHtml(formatCompactTokens(sel.totalTokens))}</span>
        </div>
        <div class="focus-kpi">
          <span class="focus-kpi-label">${escapeHtml(zh ? '轮次' : 'Turns')}</span>
          <span class="focus-kpi-val mono">${turns}</span>
        </div>
        <div class="focus-kpi">
          <span class="focus-kpi-label">${escapeHtml(zh ? '主模型' : 'Model')}</span>
          <span class="focus-kpi-val" title="${escapeHtml(sel.primaryModel)}">${escapeHtml(
            sel.displayModel || sel.primaryModel,
          )}</span>
        </div>
      </div>
    </div>
    <div class="focus-breakdown">
      <div class="stacked-thin" role="img" aria-label="${escapeHtml(
        zh ? '输入/输出/缓存 Token 分布' : 'Input / output / cache token distribution',
      )}">
        ${inputPct > 0 ? `<div class="seg-in" style="width:${inputPct.toFixed(1)}%" title="${escapeHtml(`${zh ? '新增输入' : 'Input'} ${inputPct.toFixed(1)}%`)}"></div>` : ''}
        ${outputPct > 0 ? `<div class="seg-out" style="width:${outputPct.toFixed(1)}%" title="${escapeHtml(`${zh ? '输出' : 'Output'} ${outputPct.toFixed(1)}%`)}"></div>` : ''}
        ${cachePct > 0 ? `<div class="seg-cache" style="width:${cachePct.toFixed(1)}%" title="${escapeHtml(`${zh ? '缓存命中' : 'Cache'} ${cachePct.toFixed(1)}%`)}"></div>` : ''}
      </div>
      <div class="focus-dot-strip">
        <div class="focus-dots-left">
          <span class="inline-tok">
            <span class="token-dot input"></span>
            <span>${escapeHtml(zh ? '新增输入' : 'Input')}</span>
            <strong class="mono">${escapeHtml(formatCompactTokens(uncached))}</strong>
            ${formatCostDim(sel.uncachedInputCostUSD)}
          </span>
          <span class="inline-tok">
            <span class="token-dot output"></span>
            <span>${escapeHtml(zh ? '输出' : 'Output')}</span>
            <strong class="mono">${escapeHtml(formatCompactTokens(output))}</strong>
            ${
              typeof sel.thinkingTokens === 'number' && sel.thinkingTokens > 0
                ? `<span class="cost-dim mono">${escapeHtml(
                    zh
                      ? `含思考 ${formatCompactTokens(sel.thinkingTokens)} (${Math.round(
                          clamp01(sel.thinkingShare ?? (output > 0 ? sel.thinkingTokens / output : 0)) * 100,
                        )}%)`
                      : `think ${formatCompactTokens(sel.thinkingTokens)} (${Math.round(
                          clamp01(sel.thinkingShare ?? (output > 0 ? sel.thinkingTokens / output : 0)) * 100,
                        )}%)`,
                  )}</span>`
                : ''
            }
            ${formatCostDim(sel.outputCostUSD)}
          </span>
          <span class="inline-tok">
            <span class="token-dot cache"></span>
            <span>${escapeHtml(zh ? '缓存命中' : 'Cache read')}</span>
            <strong class="mono">${escapeHtml(formatCompactTokens(cacheRead))}</strong>
            ${formatCostDim(sel.cacheReadCostUSD)}
          </span>
        </div>
        <span class="focus-hit-right">${escapeHtml(zh ? '缓存命中率' : 'Cache hit')}<strong class="mono">${escapeHtml(cacheRateStr)}</strong></span>
      </div>
    </div>
    ${renderSessionContextBlock(sel.contextSummary, lang, 'wide')}`;
}

export function computeSessionRequestsCacheKey(session: SessionUsagePayload): string {
  const turns = Math.max(0, Math.round(safeFinite(session.turnCount)));
  const costMicro = Math.round(safeFinite(session.estimatedCostUSD) * 1_000_000);
  const totalTok = Math.round(safeFinite(session.totalTokens));
  const thinkTok = Math.round(safeFinite(session.thinkingTokens ?? 0));
  const exactSamples = Math.round(safeFinite(session.outputSpeed?.exactSampleCount ?? 0));
  const avgTtft = Math.round(safeFinite(session.outputSpeed?.averageTtftMs ?? 0));
  const peakTurn = Math.round(safeFinite(session.peakRequest?.turnIndex ?? 0));
  const peakCostMicro = Math.round(safeFinite(session.peakRequest?.estimatedCostUSD ?? 0) * 1_000_000);
  const compCount = Math.round(safeFinite(session.contextSummary?.compactionCount ?? 0));
  const curCtx = Math.round(safeFinite(session.contextSummary?.currentTokens ?? 0));
  const peakCtx = Math.round(safeFinite(session.contextSummary?.peakContextTokens ?? 0));
  const rh = session.routingHealth;
  const routingStatus = rh?.status ?? 'ok';
  const routingCounts = `${rh?.hardCount ?? 0}/${rh?.suspectedCount ?? 0}/${rh?.switchCount ?? 0}`;
  const routingRev = rh?.evidenceRevision ?? '';
  return [
    session.conversationId,
    turns,
    String(session.lastUpdatedAt ?? ''),
    session.primaryModel,
    costMicro,
    totalTok,
    thinkTok,
    exactSamples,
    avgTtft,
    peakTurn,
    peakCostMicro,
    compCount,
    curCtx,
    peakCtx,
    routingStatus,
    routingCounts,
    routingRev,
  ].join(':');
}

function isRoutingEventRequest(item: SessionRequestItemPayload): boolean {
  return Boolean(item.routingEvent);
}

function isRoutingAnomalyRequest(item: SessionRequestItemPayload): boolean {
  const sev = item.routingEvent?.severity;
  return sev === 'hard' || sev === 'suspected';
}

function routingEventBadgeLabel(ev: RoutingEventPayload, zh: boolean): string {
  switch (ev.kind) {
    case 'model_field_mismatch':
      return zh ? '模型不符' : 'Mismatch';
    case 'thinking_dropped':
      return zh ? '未思考' : 'No thinking';
    case 'transient_downgrade_dip':
      return zh ? '临时降级' : 'Downgrade';
    case 'telemetry_drift':
      return zh ? '疑似降级' : 'Suspected';
    case 'model_switch':
      return zh ? '切换模型' : 'Switched';
  }
}

function renderRoutingEventBadge(ev: RoutingEventPayload, zh: boolean): string {
  const cls =
    ev.severity === 'hard'
      ? 'req-badge req-badge-routing-hard'
      : ev.severity === 'suspected'
        ? 'req-badge req-badge-routing-suspected'
        : 'req-badge req-badge-routing-switch';
  const summary = zh ? ev.summaryZh : ev.summaryEn;
  const detail = zh ? ev.detailZh : ev.detailEn;
  const tipTitle = detail ? `${summary} · ${detail}` : summary;
  return `<span class="${cls}" title="${escapeHtml(tipTitle)}">${escapeHtml(
    routingEventBadgeLabel(ev, zh),
  )}</span>`;
}

export function resolveVisibleRoutingHealth(
  health: SessionRoutingHealthPayload | undefined,
  conversationId: string | undefined,
  prefs: PreferencesPayload | undefined,
  localReadEventKeys?: ReadonlySet<string>,
): SessionRoutingHealthPayload | undefined {
  if (!health || health.status === 'ok') {
    return undefined;
  }
  const cid = conversationId ?? '';
  const hasServerProjection = health.unreadStatus !== undefined;
  const projected: SessionRoutingHealthPayload | undefined = hasServerProjection
    ? health.unreadStatus === 'ok'
      ? undefined
      : {
          ...health,
          status: health.unreadStatus!,
          hardCount: health.unreadHardCount ?? health.hardCount,
          suspectedCount: health.unreadSuspectedCount ?? health.suspectedCount,
          latestAnomaly: health.unreadLatestAnomaly ?? health.latestAnomaly,
        }
    : health;
  if (!projected) {
    return undefined;
  }

  const visibleKeys =
    projected.unreadEventKeys ??
    projected.anomalyEventKeys ??
    (projected.latestAnomaly && cid
      ? [
          `v1|${cid}|${projected.latestAnomaly.kind}|${projected.latestAnomaly.anchorTimestampMs}|${projected.latestAnomaly.modelKey}`,
        ]
      : []);

  if (visibleKeys.length > 0) {
    const prefReadSet =
      prefs?.routingReadEventKeys && prefs.routingReadEventKeys.length > 0
        ? new Set(prefs.routingReadEventKeys)
        : null;
    const remainingKeys = visibleKeys.filter(
      (k) => !(localReadEventKeys?.has(k) || prefReadSet?.has(k)),
    );
    if (remainingKeys.length === 0) {
      return undefined;
    }
    if (remainingKeys.length !== visibleKeys.length) {
      return { ...projected, unreadEventKeys: remainingKeys };
    }
  }
  return projected;
}

function renderRoutingHealthBadge(
  health: SessionRoutingHealthPayload | undefined,
  zh: boolean,
  opts?: { action?: 'wide-open-anomalies' | 'aux-open-anomalies'; tipKey?: string },
): string {
  if (!health || health.status === 'ok') {
    return '';
  }
  const isHard = health.status === 'hard';
  const count = isHard ? health.hardCount : health.suspectedCount;
  const baseLabel = zh ? (isHard ? '模型异常' : '疑似降级') : isHard ? 'Model issue' : 'Suspected';
  const label = count > 1 ? `${baseLabel} ${count}` : baseLabel;
  const cls = isHard ? 'routing-badge routing-hard' : 'routing-badge routing-suspected';
  const latest = health.latestAnomaly;
  const titleAttr = latest
    ? escapeHtml(
        `${zh ? latest.summaryZh : latest.summaryEn}${
          (zh ? latest.detailZh : latest.detailEn) ? ` · ${zh ? latest.detailZh : latest.detailEn}` : ''
        }`,
      )
    : escapeHtml(label);
  const inner = `<span class="routing-dot"></span><span>${escapeHtml(label)}</span>`;
  if (opts?.action) {
    const tipAttrs = opts.tipKey
      ? ` data-tip-key="${escapeHtml(opts.tipKey)}" data-tip-align="leading"`
      : '';
    return `<button type="button" class="${cls} is-interactive" data-action="${opts.action}"${tipAttrs} title="${titleAttr}">${inner}</button>`;
  }
  return `<span class="${cls}" title="${titleAttr}">${inner}</span>`;
}

function renderNarrowRoutingHealthBar(
  health: SessionRoutingHealthPayload | undefined,
  zh: boolean,
): string {
  if (!health || health.status === 'ok') {
    return '';
  }
  const latest = health.latestAnomaly;
  const summary = latest ? (zh ? latest.summaryZh : latest.summaryEn) : '';
  return `<div class="aux-routing-strip">
    ${renderRoutingHealthBadge(health, zh, { action: 'aux-open-anomalies', tipKey: 'routing:focus' })}
    ${summary ? `<span class="aux-routing-note truncate" title="${escapeHtml(summary)}">${escapeHtml(summary)}</span>` : ''}
  </div>`;
}

function isCompactionRequest(item: SessionRequestItemPayload): boolean {
  return (
    typeof item.compactionFromTokens === 'number' &&
    Number.isFinite(item.compactionFromTokens) &&
    typeof item.compactionToTokens === 'number' &&
    Number.isFinite(item.compactionToTokens)
  );
}

function formatContextWindowTokens(tokens: number): string {
  const safe = Math.max(0, Math.round(safeFinite(tokens, 0)));
  if (safe >= 1_000_000) {
    const m = safe / 1_000_000;
    return Number.isInteger(m) ? `${m}M` : `${Number(m.toFixed(2))}M`;
  }
  if (safe >= 1_000) {
    const k = safe / 1_000;
    return Number.isInteger(k) ? `${k}K` : `${Number(k.toFixed(1))}K`;
  }
  return `${safe}`;
}

function formatRequestTokens(tokens: number): string {
  const safe = Math.max(0, Math.trunc(safeFinite(tokens, 0)));
  if (safe >= 1_000_000) {
    return `${(safe / 1_000_000).toFixed(2)}M`;
  }
  if (safe >= 10_000) {
    return `${Math.round(safe / 1_000)}K`;
  }
  if (safe >= 1_000) {
    return `${(safe / 1_000).toFixed(1)}K`;
  }
  return `${safe}`;
}

function formatClockHHMMSS(timestampMs: number, includeDate = false): string {
  if (!Number.isFinite(timestampMs) || timestampMs <= 0) {
    return '--:--:--';
  }
  const d = new Date(timestampMs);
  if (Number.isNaN(d.getTime())) {
    return '--:--:--';
  }
  const hh = String(d.getHours()).padStart(2, '0');
  const mm = String(d.getMinutes()).padStart(2, '0');
  const ss = String(d.getSeconds()).padStart(2, '0');
  if (!includeDate) {
    return `${hh}:${mm}:${ss}`;
  }
  const mo = String(d.getMonth() + 1).padStart(2, '0');
  const da = String(d.getDate()).padStart(2, '0');
  return `${mo}/${da} ${hh}:${mm}`;
}

function requestsSpanMultipleDays(requests: SessionRequestItemPayload[]): boolean {
  if (requests.length < 2) {
    return false;
  }
  let firstDay: string | null = null;
  for (const r of requests) {
    if (!Number.isFinite(r.timestampMs) || r.timestampMs <= 0) {
      continue;
    }
    const day = new Date(r.timestampMs).toDateString();
    if (firstDay === null) {
      firstDay = day;
    } else if (day !== firstDay) {
      return true;
    }
  }
  return false;
}

function compareByCostDesc(a: SessionRequestItemPayload, b: SessionRequestItemPayload): number {
  const costDiff = safeFinite(b.estimatedCostUSD) - safeFinite(a.estimatedCostUSD);
  if (Math.abs(costDiff) > 1e-9) {
    return costDiff;
  }
  const ctxDiff = safeFinite(b.contextTokens) - safeFinite(a.contextTokens);
  if (Math.abs(ctxDiff) > 1e-9) {
    return ctxDiff;
  }
  return safeFinite(b.turnIndex) - safeFinite(a.turnIndex);
}

export function getVisibleWideRequests(
  requests: SessionRequestItemPayload[],
  filterMode: RequestFilterMode,
  sortBy: RequestSortKey,
  sortDir: SortDirection,
): SessionRequestItemPayload[] {
  if (requests.length === 0) {
    return [];
  }
  if (filterMode === 'top5') {
    return requests.slice().sort(compareByCostDesc).slice(0, 5);
  }
  const hasCompactions = requests.some(isCompactionRequest);
  const anomalies = requests.filter(isRoutingAnomalyRequest);
  const routingEvents = requests.filter(isRoutingEventRequest);
  const list =
    filterMode === 'anomalies' && routingEvents.length > 0
      ? anomalies.length > 0
        ? anomalies
        : routingEvents
      : filterMode === 'compactions' && hasCompactions
        ? requests.filter(isCompactionRequest)
        : requests.slice();
  const dir = sortDir === 'asc' ? 1 : -1;
  return list.sort((a, b) => {
    let diff = 0;
    switch (sortBy) {
      case 'input':
        diff = safeFinite(a.uncachedInputTokens) - safeFinite(b.uncachedInputTokens);
        break;
      case 'cache':
        diff = safeFinite(a.cacheReadTokens) - safeFinite(b.cacheReadTokens);
        break;
      case 'output':
        diff = safeFinite(a.outputTokens) - safeFinite(b.outputTokens);
        break;
      case 'cost':
        diff = safeFinite(a.estimatedCostUSD) - safeFinite(b.estimatedCostUSD);
        break;
      case 'turn':
      default:
        diff = safeFinite(a.turnIndex) - safeFinite(b.turnIndex);
        break;
    }
    if (Math.abs(diff) > 1e-9) {
      return diff * dir;
    }
    return (safeFinite(a.turnIndex) - safeFinite(b.turnIndex)) * dir;
  });
}

export function getVisibleAuxRequests(
  requests: SessionRequestItemPayload[],
  mode: AuxRequestListMode,
): SessionRequestItemPayload[] {
  if (requests.length === 0) {
    return [];
  }
  if (mode === 'anomalies') {
    const anomalies = requests.filter(isRoutingAnomalyRequest);
    if (anomalies.length > 0) {
      return anomalies;
    }
    const events = requests.filter(isRoutingEventRequest);
    if (events.length > 0) {
      return events;
    }
  }
  const compactions = requests.filter(isCompactionRequest);
  if (mode === 'compactions' && compactions.length > 0) {
    return compactions;
  }
  return requests.slice().sort(compareByCostDesc).slice(0, 5);
}

function renderSessionContextBlock(
  ctx: SessionContextSummaryPayload | null | undefined,
  lang: Language,
  variant: 'wide' | 'narrow',
): string {
  if (!ctx || safeFinite(ctx.currentTokens) <= 0) {
    return '';
  }
  const zh = lang === 'zh';
  const current = Math.max(0, safeFinite(ctx.currentTokens));
  const windowTok = Math.max(1, safeFinite(ctx.contextWindowTokens, 1_000_000));
  const peak = Math.max(0, safeFinite(ctx.peakContextTokens));
  const cache = Math.max(0, safeFinite(ctx.latestCacheReadTokens));
  const input = Math.max(0, safeFinite(ctx.latestUncachedInputTokens));
  const thinking = Math.max(0, safeFinite(ctx.latestThinkingTokens));
  const reply = Math.max(0, safeFinite(ctx.latestReplyTokens));
  const compCount = Math.max(0, Math.round(safeFinite(ctx.compactionCount)));

  const usedFrac = clamp01(current / windowTok);
  const usedPct = usedFrac * 100;
  const fillWidthPct = Math.min(100, Math.max(usedPct, 2));
  const peakPct = clamp01(peak / windowTok) * 100;
  const remaining = Math.max(0, windowTok - current);

  const partSum = cache + input + thinking + reply;
  const cacheShare = partSum > 0 ? (cache / partSum) * 100 : 0;
  const inputShare = partSum > 0 ? (input / partSum) * 100 : 0;
  const thinkingShare = partSum > 0 ? (thinking / partSum) * 100 : 0;
  const replyShare = partSum > 0 ? (reply / partSum) * 100 : 0;

  const currentStr = formatRequestTokens(current);
  const windowStr = formatContextWindowTokens(windowTok);
  const peakStr = formatRequestTokens(peak);
  const freeStr = formatRequestTokens(remaining);

  const titleLabel =
    variant === 'wide'
      ? zh
        ? '当前上下文'
        : 'Current context'
      : zh
        ? '上下文'
        : 'Context';
  const compAction = variant === 'wide' ? 'wide-open-compactions' : 'aux-open-compactions';
  const compHtml =
    compCount > 0
      ? `<button type="button" class="ctx-compact-btn" data-action="${compAction}">${escapeHtml(
          zh ? `已压缩 ${compCount} 次` : `Compacted ${compCount}×`,
        )}</button>`
      : `<span class="ctx-uncompacted">${escapeHtml(zh ? '未压缩' : 'No compactions')}</span>`;

  const peakSuffix =
    peak > 0 ? ` · ${zh ? '峰值' : 'Peak'} ${peakStr}` : '';
  const rightStatsText =
    variant === 'wide'
      ? ` / ${windowStr} (${usedPct.toFixed(1)}%)${peakSuffix}`
      : ` / ${windowStr}${peakSuffix}`;

  const barTitle = zh
    ? `当前占用 ${currentStr} / ${windowStr}（${usedPct.toFixed(1)}%）${peak > 0 ? `，本会话峰值 ${peakStr}` : ''}`
    : `Current ${currentStr} / ${windowStr} (${usedPct.toFixed(1)}%)${peak > 0 ? `, session peak ${peakStr}` : ''}`;

  const parts = [
    {
      cls: 'cache',
      label: zh ? '历史缓存' : 'Cache',
      tokens: cache,
      share: cacheShare,
      minWidth: '',
    },
    {
      cls: 'input',
      label: zh ? '新增输入' : 'New input',
      tokens: input,
      share: inputShare,
      minWidth: ';min-width:2px',
    },
    {
      cls: 'thinking',
      label: zh ? '思考过程' : 'Thinking',
      tokens: thinking,
      share: thinkingShare,
      minWidth: ';min-width:2px',
    },
    {
      cls: 'reply',
      label: zh ? '模型回复' : 'Reply',
      tokens: reply,
      share: replyShare,
      minWidth: ';min-width:2px',
    },
  ];

  const segmentsHtml = parts
    .filter((p) => p.tokens > 0)
    .map(
      (p) =>
        `<div class="ctx-seg-${p.cls}" style="width:${p.share.toFixed(1)}%${p.minWidth}" title="${escapeHtml(
          `${p.label} ${formatRequestTokens(p.tokens)} (${p.share.toFixed(1)}%)`,
        )}"></div>`,
    )
    .join('');

  const peakMarkerHtml =
    peak > 0
      ? `<div class="ctx-peak-marker" style="left:${peakPct.toFixed(1)}%" title="${escapeHtml(
          `${zh ? '本会话峰值' : 'Session peak'} ${peakStr}`,
        )}"></div>`
      : '';

  const legendHtml =
    variant === 'wide'
      ? `<div class="ctx-legend-wide">
          <div class="ctx-legend-items">
            ${parts
              .map(
                (p) => `<span class="ctx-legend-item">
                  <span class="ctx-swatch ${p.cls}" aria-hidden="true"></span>
                  <span>${escapeHtml(p.label)}</span>
                  <strong class="mono">${escapeHtml(formatRequestTokens(p.tokens))}</strong>
                  <span class="mono">${p.share.toFixed(1)}%</span>
                </span>`,
              )
              .join('')}
          </div>
          <span class="ctx-free mono">${escapeHtml(
            zh ? `剩余 ${freeStr}` : `Free ${freeStr}`,
          )}</span>
        </div>`
      : `<div class="ctx-legend-narrow">
          ${parts
            .map(
              (p) => `<div class="ctx-narrow-item">
                <span class="ctx-narrow-label">
                  <span class="ctx-swatch ${p.cls}" aria-hidden="true"></span>
                  <span class="truncate">${escapeHtml(p.label)}</span>
                </span>
                <span class="ctx-narrow-val mono">${escapeHtml(formatRequestTokens(p.tokens))}<span class="ctx-narrow-pct">${(
                p.share >= 10 ? p.share.toFixed(0) : p.share.toFixed(1)
              )}%</span></span>
              </div>`,
            )
            .join('')}
        </div>`;

  return `<div class="ctx-block ctx-block-${variant}" data-context-summary="${variant}">
    <div class="ctx-head">
      <div class="ctx-head-left">
        <span class="ctx-label">${escapeHtml(titleLabel)}</span>
        ${compHtml}
      </div>
      <span class="ctx-nums mono"><strong>${escapeHtml(currentStr)}</strong><span>${escapeHtml(rightStatsText)}</span></span>
    </div>
    <div class="ctx-bar-wrap" role="img" aria-label="${escapeHtml(barTitle)}" title="${escapeHtml(barTitle)}">
      <div class="ctx-bar-track">
        <div class="ctx-seg-group" style="width:${fillWidthPct.toFixed(1)}%">${segmentsHtml}</div>
      </div>
      ${peakMarkerHtml}
    </div>
    ${legendHtml}
  </div>`;
}

function renderRequestSortHeaderButton(
  col: RequestSortKey,
  label: string,
  activeCol: RequestSortKey,
  activeDir: SortDirection,
): string {
  const active = activeCol === col;
  const arrow = active
    ? `<span class="sort-arrow">${activeDir === 'desc' ? SORT_DESC_SVG : SORT_ASC_SVG}</span>`
    : '';
  return `<button type="button" class="sort-th-btn${active ? ' active' : ''}" data-action="sort-requests" data-sort-by="${col}" aria-sort="${
    active ? (activeDir === 'desc' ? 'descending' : 'ascending') : 'none'
  }">${escapeHtml(label)}${arrow}</button>`;
}

function findPeakRequestItem(
  requests: SessionRequestItemPayload[],
  peakTurnIndex: number | null,
): SessionRequestItemPayload | null {
  const flagged = requests.find((r) => r.isPeakCost);
  if (flagged) {
    return flagged;
  }
  if (peakTurnIndex !== null) {
    const byTurn = requests.find((r) => r.turnIndex === peakTurnIndex);
    if (byTurn) {
      return byTurn;
    }
  }
  return null;
}

export function renderWideSessionRequests(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const { session: sel } = resolveFocusedSession(payload, state.selectedSessionId);
  if (!sel) {
    return '';
  }

  const turns = Math.max(0, Math.round(safeFinite(sel.turnCount)));
  const entry = state.requestsByConversationId[sel.conversationId];
  const data = entry?.data ?? null;
  const displayCount = data ? Math.max(data.totalCount, data.requests.length) : turns;
  const expanded = state.wideRequestsExpanded;

  if (displayCount === 0 && !sel.peakRequest && !expanded) {
    return '';
  }

  const showCollapsedPeak =
    !expanded &&
    payload.preferences.showCollapsedPeakCost !== false &&
    sel.peakRequest !== null &&
    sel.peakRequest !== undefined &&
    safeFinite(sel.peakRequest.estimatedCostUSD) > 0;

  const collapsedPeakHtml = showCollapsedPeak
    ? `<span class="collapsed-summary mono"><button type="button" class="req-peak-link" data-action="wide-open-peak" data-turn="${Math.round(
        safeFinite(sel.peakRequest!.turnIndex),
      )}">${escapeHtml(
        zh
          ? `最贵 ${formatMoney(sel.peakRequest!.estimatedCostUSD, currency, cnyRate)} (#${Math.round(
              safeFinite(sel.peakRequest!.turnIndex),
            )})`
          : `Peak ${formatMoney(sel.peakRequest!.estimatedCostUSD, currency, cnyRate)} (#${Math.round(
              safeFinite(sel.peakRequest!.turnIndex),
            )})`,
      )}</button></span>`
    : '';

  let bodyHtml = '';
  if (expanded) {
    if (!data && entry?.error) {
      bodyHtml = `<div class="req-drawer-body" data-wide-requests-body>
        <div class="req-state-bar is-error">
          <span>${escapeHtml(
            zh ? `加载单次请求明细失败：${entry.error}` : `Failed to load request details: ${entry.error}`,
          )}</span>
          <button type="button" class="mini-btn" data-action="retry-session-requests">${escapeHtml(
            zh ? '重试' : 'Retry',
          )}</button>
        </div>
      </div>`;
    } else if (!data) {
      bodyHtml = `<div class="req-drawer-body" data-wide-requests-body>
        <div class="req-state-bar">
          <span class="req-loading-label"><span class="pulse-dot"></span><span>${escapeHtml(
            zh ? '正在加载单次请求明细…' : 'Loading request details…',
          )}</span></span>
        </div>
      </div>`;
    } else if (data.requests.length === 0) {
      bodyHtml = `<div class="req-drawer-body" data-wide-requests-body>
        <div class="req-state-bar">
          <span>${escapeHtml(
            zh ? '该会话暂无单次请求记录' : 'No individual requests recorded for this session',
          )}</span>
        </div>
      </div>`;
    } else {
      const reqs = data.requests;
      const compCount = reqs.filter(isCompactionRequest).length;
      const anomalyCount = reqs.filter(isRoutingAnomalyRequest).length;
      const routingEventCount = reqs.filter(isRoutingEventRequest).length;
      const peakItem = findPeakRequestItem(reqs, data.peakTurnIndex);
      const effectiveFilter: RequestFilterMode =
        (state.requestFilterMode === 'compactions' && compCount === 0) ||
        (state.requestFilterMode === 'anomalies' && routingEventCount === 0)
          ? 'all'
          : state.requestFilterMode;
      const rows = getVisibleWideRequests(
        reqs,
        effectiveFilter,
        state.requestSortBy,
        state.requestSortDir,
      );
      const multiDay = requestsSpanMultipleDays(reqs);

      const activeSortCol: RequestSortKey =
        effectiveFilter === 'top5' ? 'cost' : state.requestSortBy;
      const activeSortDir: SortDirection =
        effectiveFilter === 'top5' ? 'desc' : state.requestSortDir;

      const peakShare =
        peakItem && sel.peakRequest && sel.peakRequest.turnIndex === peakItem.turnIndex && Number.isFinite(sel.peakRequest.shareOfSessionCost)
          ? clamp01(sel.peakRequest.shareOfSessionCost)
          : peakItem && safeFinite(data.estimatedCostUSD) > 0
            ? clamp01(safeFinite(peakItem.estimatedCostUSD) / safeFinite(data.estimatedCostUSD))
            : 0;

      const toolbarLeftHtml =
        peakItem && !peakItem.isUnpriced && safeFinite(peakItem.estimatedCostUSD) > 0
          ? `<button type="button" class="req-peak-jump" data-action="wide-jump-peak" data-turn="${Math.max(
              0,
              Math.round(safeFinite(peakItem.turnIndex)),
            )}">
              <span class="req-badge req-badge-peak">${escapeHtml(zh ? '最贵单次' : 'Peak')}</span>
              <span class="mono req-peak-turn">#${Math.max(
                0,
                Math.round(safeFinite(peakItem.turnIndex)),
              )}</span>
              <span class="mono req-peak-cost">${escapeHtml(
                formatMoney(peakItem.estimatedCostUSD, currency, cnyRate),
              )}</span>
              <span class="req-peak-share">${escapeHtml(
                zh
                  ? `占 ${(peakShare * 100).toFixed(1)}%`
                  : `${(peakShare * 100).toFixed(1)}% of session`,
              )}</span>
            </button>`
          : `<span class="subtle mono">${escapeHtml(
              zh ? `共 ${reqs.length} 次请求` : `${reqs.length} requests`,
            )}</span>`;

      const filterDefs: Array<[RequestFilterMode, string]> = [
        ['all', zh ? `全部 (${reqs.length})` : `All (${reqs.length})`],
        ['top5', zh ? '最贵 Top 5' : 'Top 5 cost'],
      ];
      if (compCount > 0) {
        filterDefs.push([
          'compactions',
          zh ? `压缩 (${compCount})` : `Compacted (${compCount})`,
        ]);
      }
      if (routingEventCount > 0) {
        filterDefs.push([
          'anomalies',
          anomalyCount > 0
            ? zh
              ? `模型异常 (${anomalyCount})`
              : `Issues (${anomalyCount})`
            : zh
              ? `切换模型 (${routingEventCount})`
              : `Switches (${routingEventCount})`,
        ]);
      }

      const filtersHtml = `<div class="req-pills" role="group" aria-label="${escapeHtml(
        zh ? '请求筛选' : 'Filter requests',
      )}">${filterDefs
        .map(
          ([key, label]) =>
            `<button type="button" class="req-pill${effectiveFilter === key ? ' active' : ''}" data-action="set-request-filter" data-filter="${key}" aria-pressed="${effectiveFilter === key}">${escapeHtml(
              label,
            )}</button>`,
        )
        .join('')}</div>`;

      const staleErrorHtml = entry?.error
        ? `<div class="req-state-bar is-error">
            <span>${escapeHtml(
              zh ? `刷新失败（当前显示旧数据）：${entry.error}` : `Refresh failed (showing cached data): ${entry.error}`,
            )}</span>
            <button type="button" class="mini-btn" data-action="retry-session-requests">${escapeHtml(
              zh ? '重试' : 'Retry',
            )}</button>
          </div>`
        : '';

      const selReq =
        (state.selectedRequestTurn !== null
          ? rows.find((r) => r.turnIndex === state.selectedRequestTurn)
          : undefined) ??
        (peakItem && rows.some((r) => r.turnIndex === peakItem.turnIndex)
          ? peakItem
          : undefined) ??
        rows[0] ??
        null;

      const rowsHtml = rows
        .map((r) => {
          const turnIdx = Math.max(0, Math.round(safeFinite(r.turnIndex)));
          const isPeak = r.isPeakCost;
          const isComp = isCompactionRequest(r);
          const routingEv = r.routingEvent;
          const isSel = selReq !== null && r.turnIndex === selReq.turnIndex;
          const rowClasses = [
            isSel ? 'is-selected' : '',
            !isSel && routingEv?.severity === 'hard' ? 'is-routing-hard' : '',
            !isSel && routingEv?.severity === 'suspected' ? 'is-routing-suspected' : '',
            !isSel && !routingEv && isPeak ? 'is-peak' : '',
            !isSel && !routingEv && !isPeak && isComp ? 'is-compact' : '',
          ]
            .filter(Boolean)
            .join(' ');
          const modelLabel = r.displayModel || r.model;
          const cachePct = Math.round(clamp01(r.cacheHitRate) * 100);
          const costHtml = r.isUnpriced
            ? `<span class="subtle">${escapeHtml(zh ? '未定价' : 'Unpriced')}</span>`
            : `<span class="${isPeak ? 'req-cost-peak' : ''}">${escapeHtml(
                formatMoney(r.estimatedCostUSD, currency, cnyRate),
              )}</span>`;
          return `<tr class="${rowClasses}" data-action="select-request" data-turn="${turnIdx}" data-req-row="${turnIdx}">
            <td class="req-col-turn mono">
              <span class="req-turn-cell">
                <span class="req-turn-num">#${turnIdx}</span>
                <span class="req-turn-time">${escapeHtml(formatClockHHMMSS(r.timestampMs, multiDay))}</span>
                ${routingEv ? renderRoutingEventBadge(routingEv, zh) : ''}
                ${isPeak ? `<span class="req-badge req-badge-peak">${escapeHtml(zh ? '最贵' : 'Peak')}</span>` : ''}
                ${isComp ? `<span class="req-badge req-badge-compact">${escapeHtml(zh ? '压缩' : 'Compacted')}</span>` : ''}
              </span>
            </td>
            <td class="req-col-model"><span class="req-model-text truncate" title="${escapeHtml(r.model)}">${escapeHtml(modelLabel)}</span></td>
            <td class="num mono req-col-in">${escapeHtml(formatRequestTokens(r.uncachedInputTokens))}</td>
            <td class="num mono req-col-cache"><span class="req-cache-val">${escapeHtml(
              formatRequestTokens(r.cacheReadTokens),
            )}</span><span class="req-cache-pct">${cachePct}%</span></td>
            <td class="num mono req-col-out">${escapeHtml(formatRequestTokens(r.outputTokens))}</td>
            <td class="num mono req-col-cost">${costHtml}</td>
          </tr>`;
        })
        .join('');

      let detailFooterHtml = '';
      if (selReq) {
        const selTurnIdx = Math.max(0, Math.round(safeFinite(selReq.turnIndex)));
        const compNote = isCompactionRequest(selReq)
          ? `<span class="mono req-detail-comp">${escapeHtml(
              zh
                ? `（上下文 ${formatRequestTokens(selReq.compactionFromTokens!)} → ${formatRequestTokens(
                    selReq.compactionToTokens!,
                  )}）`
                : ` (Context ${formatRequestTokens(selReq.compactionFromTokens!)} → ${formatRequestTokens(
                    selReq.compactionToTokens!,
                  )})`,
            )}</span>`
          : '';
        const rightMetrics: string[] = [];
        if (
          typeof selReq.thinkingTokens === 'number' &&
          Number.isFinite(selReq.thinkingTokens) &&
          selReq.thinkingTokens > 0
        ) {
          const thinkPct =
            selReq.outputTokens > 0
              ? Math.round(clamp01(selReq.thinkingTokens / selReq.outputTokens) * 100)
              : 0;
          rightMetrics.push(
            zh
              ? `思考 ${formatRequestTokens(selReq.thinkingTokens)} (${thinkPct}%)`
              : `Thinking ${formatRequestTokens(selReq.thinkingTokens)} (${thinkPct}%)`,
          );
        }
        if (
          typeof selReq.tokensPerSec === 'number' &&
          Number.isFinite(selReq.tokensPerSec) &&
          selReq.tokensPerSec > 0
        ) {
          rightMetrics.push(`${Math.round(selReq.tokensPerSec)} tok/s`);
        }
        const ttftStr = formatTtftMs(selReq.ttftMs);
        if (ttftStr) {
          rightMetrics.push(zh ? `首字 ${ttftStr}` : `TTFT ${ttftStr}`);
        }
        if (Number.isFinite(selReq.cacheSavingsUSD) && selReq.cacheSavingsUSD > 0) {
          rightMetrics.push(
            zh
              ? `省 ${formatMoney(selReq.cacheSavingsUSD, currency, cnyRate)}`
              : `Saved ${formatMoney(selReq.cacheSavingsUSD, currency, cnyRate)}`,
          );
        }
        if (rightMetrics.length === 0) {
          rightMetrics.push(
            zh
              ? `上下文 ${formatRequestTokens(selReq.contextTokens)}`
              : `Context ${formatRequestTokens(selReq.contextTokens)}`,
          );
        }
        const selRoutingEv = selReq.routingEvent;
        const routingDetailHtml = selRoutingEv
          ? `<div class="req-routing-detail is-${escapeHtml(selRoutingEv.severity)}">
              ${renderRoutingEventBadge(selRoutingEv, zh)}
              <span class="req-routing-summary">${escapeHtml(zh ? selRoutingEv.summaryZh : selRoutingEv.summaryEn)}</span>
              ${
                (zh ? selRoutingEv.detailZh : selRoutingEv.detailEn)
                  ? `<span class="req-routing-meta mono">${escapeHtml(
                      (zh ? selRoutingEv.detailZh : selRoutingEv.detailEn)!,
                    )}</span>`
                  : ''
              }
            </div>`
          : '';
        detailFooterHtml = `${routingDetailHtml}<div class="req-detail-footer" data-wide-request-detail>
          <span class="req-detail-left truncate">
            <strong class="mono">#${selTurnIdx}</strong>
            <span>·</span>
            <span>${escapeHtml(selReq.displayModel || selReq.model)}</span>
            ${compNote}
          </span>
          <span class="req-detail-right mono">${escapeHtml(rightMetrics.join(' · '))}</span>
        </div>`;
      }

      bodyHtml = `<div class="req-drawer-body" data-wide-requests-body>
        ${staleErrorHtml}
        <div class="req-toolbar">
          ${toolbarLeftHtml}
          ${filtersHtml}
        </div>
        <div class="req-table-scroll scroll-y" data-req-table-scroll>
          <table class="req-table">
            <thead>
              <tr>
                <th class="req-col-turn">${renderRequestSortHeaderButton('turn', zh ? '# / 时间' : '# / Time', activeSortCol, activeSortDir)}</th>
                <th class="req-col-model">${escapeHtml(zh ? '模型' : 'Model')}</th>
                <th class="num req-col-in">${renderRequestSortHeaderButton('input', zh ? '新增输入' : 'New input', activeSortCol, activeSortDir)}</th>
                <th class="num req-col-cache">${renderRequestSortHeaderButton('cache', zh ? '缓存命中' : 'Cache', activeSortCol, activeSortDir)}</th>
                <th class="num req-col-out">${renderRequestSortHeaderButton('output', zh ? '输出' : 'Output', activeSortCol, activeSortDir)}</th>
                <th class="num req-col-cost">${renderRequestSortHeaderButton('cost', zh ? '估算费用' : 'Est. cost', activeSortCol, activeSortDir)}</th>
              </tr>
            </thead>
            <tbody>${rowsHtml}</tbody>
          </table>
        </div>
        ${detailFooterHtml}
      </div>`;
    }
  }

  return `<div class="req-toggle-bar${!expanded ? ' is-collapsed' : ''}">
    <div class="req-toggle-left">
      <button type="button" class="section-toggle" data-action="toggle-wide-requests" aria-expanded="${expanded}">
        <span class="table-title">${escapeHtml(zh ? '单次请求明细' : 'Request details')}</span>
        ${renderChevron(!expanded)}
      </button>
      <span class="table-count mono">${displayCount}</span>
    </div>
    ${collapsedPeakHtml}
  </div>
  ${bodyHtml}`;
}

function renderNarrowSessionRequests(
  payload: DashboardPayload,
  state: UIState,
  session: SessionUsagePayload,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const turns = Math.max(0, Math.round(safeFinite(session.turnCount)));
  const entry = state.requestsByConversationId[session.conversationId];
  const data = entry?.data ?? null;
  const displayCount = data ? Math.max(data.totalCount, data.requests.length) : turns;
  const expanded = state.auxRequestsExpanded;

  if (displayCount === 0 && !session.peakRequest && !expanded) {
    return '';
  }

  const showCollapsedPeak =
    !expanded &&
    payload.preferences.showCollapsedPeakCost !== false &&
    session.peakRequest !== null &&
    session.peakRequest !== undefined &&
    safeFinite(session.peakRequest.estimatedCostUSD) > 0;

  const rightToggleHtml = showCollapsedPeak
    ? `<span class="collapsed-summary mono"><span class="req-cost-peak">${escapeHtml(
        zh
          ? `最贵 ${formatMoney(session.peakRequest!.estimatedCostUSD, currency, cnyRate)}`
          : `Peak ${formatMoney(session.peakRequest!.estimatedCostUSD, currency, cnyRate)}`,
      )}</span><span class="subtle">· ${displayCount}</span></span>`
    : `<span class="section-meta mono">${displayCount}</span>`;

  let bodyHtml = '';
  if (expanded) {
    if (!data && entry?.error) {
      bodyHtml = `<div class="aux-req-state is-error" data-aux-requests-body>
        <span>${escapeHtml(zh ? `加载失败：${entry.error}` : `Load failed: ${entry.error}`)}</span>
        <button type="button" class="mini-btn" data-action="retry-session-requests">${escapeHtml(
          zh ? '重试' : 'Retry',
        )}</button>
      </div>`;
    } else if (!data) {
      bodyHtml = `<div class="aux-req-state" data-aux-requests-body>
        <span class="req-loading-label"><span class="pulse-dot"></span><span>${escapeHtml(
          zh ? '正在加载请求明细…' : 'Loading requests…',
        )}</span></span>
      </div>`;
    } else if (data.requests.length === 0) {
      bodyHtml = `<div class="aux-req-state" data-aux-requests-body>
        <span>${escapeHtml(zh ? '暂无单次请求记录' : 'No requests recorded')}</span>
      </div>`;
    } else {
      const reqs = data.requests;
      const compCount = reqs.filter(isCompactionRequest).length;
      const anomalyCount = reqs.filter(isRoutingAnomalyRequest).length;
      const routingEventCount = reqs.filter(isRoutingEventRequest).length;
      const peakItem = findPeakRequestItem(reqs, data.peakTurnIndex);
      const effectiveMode: AuxRequestListMode =
        state.auxRequestListMode === 'anomalies' && routingEventCount > 0
          ? 'anomalies'
          : state.auxRequestListMode === 'compactions' && compCount > 0
            ? 'compactions'
            : 'top5';
      const rows = getVisibleAuxRequests(reqs, effectiveMode);
      const multiDay = requestsSpanMultipleDays(reqs);

      const peakShare =
        peakItem && session.peakRequest && session.peakRequest.turnIndex === peakItem.turnIndex && Number.isFinite(session.peakRequest.shareOfSessionCost)
          ? clamp01(session.peakRequest.shareOfSessionCost)
          : peakItem && safeFinite(data.estimatedCostUSD) > 0
            ? clamp01(safeFinite(peakItem.estimatedCostUSD) / safeFinite(data.estimatedCostUSD))
            : 0;

      const peakCardHtml =
        peakItem && !peakItem.isUnpriced && safeFinite(peakItem.estimatedCostUSD) > 0
          ? `<div class="aux-peak-card">
              <div class="aux-peak-top">
                <span class="req-badge req-badge-peak">${escapeHtml(zh ? '最贵单次' : 'Peak')}</span>
                <span class="mono aux-peak-turn">#${Math.max(
                  0,
                  Math.round(safeFinite(peakItem.turnIndex)),
                )}</span>
                <span class="mono subtle">${escapeHtml(formatClockHHMMSS(peakItem.timestampMs, multiDay))}</span>
                <span class="mono req-cost-peak">${escapeHtml(
                  formatMoney(peakItem.estimatedCostUSD, currency, cnyRate),
                )}</span>
                <span class="subtle">${escapeHtml(
                  zh ? `占 ${(peakShare * 100).toFixed(1)}%` : `${(peakShare * 100).toFixed(1)}%`,
                )}</span>
              </div>
              <div class="aux-peak-sub mono truncate">${escapeHtml(
                zh
                  ? `输入 ${formatRequestTokens(peakItem.uncachedInputTokens)} · 缓存 ${formatRequestTokens(
                      peakItem.cacheReadTokens,
                    )} (${Math.round(clamp01(peakItem.cacheHitRate) * 100)}%) · 输出 ${formatRequestTokens(
                      peakItem.outputTokens,
                    )}`
                  : `Input ${formatRequestTokens(peakItem.uncachedInputTokens)} · Cache ${formatRequestTokens(
                      peakItem.cacheReadTokens,
                    )} (${Math.round(clamp01(peakItem.cacheHitRate) * 100)}%) · Output ${formatRequestTokens(
                      peakItem.outputTokens,
                    )}`,
              )}</div>
            </div>`
          : '';

      const modeBarHtml = `<div class="aux-req-bar">
        <div class="req-pills" role="group" aria-label="${escapeHtml(
          zh ? '请求视图切换' : 'Switch request list view',
        )}">
          <button type="button" class="req-pill${effectiveMode === 'top5' ? ' active' : ''}" data-action="set-aux-request-mode" data-mode="top5" aria-pressed="${effectiveMode === 'top5'}">${escapeHtml(
        zh ? '最贵 Top 5' : 'Top 5 cost',
      )}</button>
          ${
            compCount > 0
              ? `<button type="button" class="req-pill${effectiveMode === 'compactions' ? ' active' : ''}" data-action="set-aux-request-mode" data-mode="compactions" aria-pressed="${effectiveMode === 'compactions'}">${escapeHtml(
                  zh ? `压缩 (${compCount})` : `Compacted (${compCount})`,
                )}</button>`
              : ''
          }
          ${
            routingEventCount > 0
              ? `<button type="button" class="req-pill${effectiveMode === 'anomalies' ? ' active' : ''}" data-action="set-aux-request-mode" data-mode="anomalies" aria-pressed="${effectiveMode === 'anomalies'}">${escapeHtml(
                  anomalyCount > 0
                    ? zh
                      ? `异常 (${anomalyCount})`
                      : `Issues (${anomalyCount})`
                    : zh
                      ? `切换模型 (${routingEventCount})`
                      : `Switches (${routingEventCount})`,
                )}</button>`
              : ''
          }
        </div>
      </div>`;

      const listHtml = `<div class="aux-req-list scroll-y" data-aux-req-list>${rows
        .map((r) => {
          const turnIdx = Math.max(0, Math.round(safeFinite(r.turnIndex)));
          const isPeak = r.isPeakCost;
          const isComp = isCompactionRequest(r);
          const routingEv = r.routingEvent;
          const rowCls =
            routingEv?.severity === 'hard'
              ? ' is-routing-hard'
              : routingEv?.severity === 'suspected'
                ? ' is-routing-suspected'
                : isPeak
                  ? ' is-peak'
                  : isComp
                    ? ' is-compact'
                    : '';
          const costHtml = r.isUnpriced
            ? `<span class="subtle">${escapeHtml(zh ? '未定价' : 'Unpriced')}</span>`
            : `<span class="aux-req-cost mono${isPeak ? ' req-cost-peak' : ''}">${escapeHtml(
                formatMoney(r.estimatedCostUSD, currency, cnyRate),
              )}</span>`;
          const routingSubHtml = routingEv
            ? `<div class="aux-req-routing is-${escapeHtml(routingEv.severity)} truncate" title="${escapeHtml(
                `${zh ? routingEv.summaryZh : routingEv.summaryEn}${
                  (zh ? routingEv.detailZh : routingEv.detailEn)
                    ? ` · ${zh ? routingEv.detailZh : routingEv.detailEn}`
                    : ''
                }`,
              )}">${escapeHtml(zh ? routingEv.summaryZh : routingEv.summaryEn)}</div>`
            : '';
          return `<div class="aux-req-row${rowCls}">
            <div class="aux-req-left">
              <div class="aux-req-head mono">
                <strong>#${turnIdx}</strong>
                <span class="subtle">${escapeHtml(formatClockHHMMSS(r.timestampMs, multiDay))}</span>
                ${routingEv ? renderRoutingEventBadge(routingEv, zh) : ''}
                ${isPeak ? `<span class="req-badge req-badge-peak">${escapeHtml(zh ? '最贵' : 'Peak')}</span>` : ''}
                ${
                  isComp
                    ? `<span class="req-badge req-badge-compact">${escapeHtml(
                        `${formatRequestTokens(r.compactionFromTokens!)}→${formatRequestTokens(
                          r.compactionToTokens!,
                        )}`,
                      )}</span>`
                    : ''
                }
              </div>
              <div class="aux-req-sub mono truncate">${escapeHtml(
                zh
                  ? `上下文 ${formatRequestTokens(r.contextTokens)} · 输入 ${formatRequestTokens(
                      r.uncachedInputTokens,
                    )} · 输出 ${formatRequestTokens(r.outputTokens)}`
                  : `Context ${formatRequestTokens(r.contextTokens)} · Input ${formatRequestTokens(
                      r.uncachedInputTokens,
                    )} · Output ${formatRequestTokens(r.outputTokens)}`,
              )}</div>
              ${routingSubHtml}
            </div>
            ${costHtml}
          </div>`;
        })
        .join('')}</div>`;

      const staleErrorHtml = entry?.error
        ? `<div class="aux-req-state is-error">
            <span>${escapeHtml(
              zh ? `刷新失败：${entry.error}` : `Refresh failed: ${entry.error}`,
            )}</span>
            <button type="button" class="mini-btn" data-action="retry-session-requests">${escapeHtml(
              zh ? '重试' : 'Retry',
            )}</button>
          </div>`
        : '';

      bodyHtml = `<div class="aux-req-body" data-aux-requests-body>
        ${staleErrorHtml}
        ${peakCardHtml}
        ${modeBarHtml}
        ${listHtml}
      </div>`;
    }
  }

  return `<div class="aux-req-block${!expanded ? ' is-collapsed' : ''}" data-section="aux-session-requests">
    <button type="button" class="section-toggle section-toggle-full aux-req-toggle" data-action="toggle-aux-requests" aria-expanded="${expanded}">
      <span class="section-title" style="font-size:11.5px">
        <span>${escapeHtml(zh ? '单次请求明细' : 'Request details')}</span>
        ${renderChevron(!expanded)}
      </span>
      ${rightToggleHtml}
    </button>
    ${bodyHtml}
  </div>`;
}

export interface SessionsTableBodyOptions {
  onlyRunning?: boolean;
  sortBy?: SessionSortKey;
  sortDir?: SortDirection;
  selectedSessionId?: string | null;
  copiedSessionId?: string | null;
  groupingMode?: 'grouped' | 'flat';
  expandedTrees?: Set<string>;
  localReadRoutingEventKeys?: ReadonlySet<string>;
}

export function renderSessionsTableBody(
  payload: DashboardPayload,
  query: string,
  options: SessionsTableBodyOptions = {},
): { tbodyHtml: string; countText: string } {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const onlyRunning = options.onlyRunning ?? false;
  const sortBy = options.sortBy ?? 'updated';
  const sortDir = options.sortDir ?? 'desc';
  const copiedSessionId = options.copiedSessionId ?? null;
  const groupingMode = options.groupingMode ?? 'grouped';
  const expandedTrees = options.expandedTrees ?? new Set<string>();

  const baseOrdered = orderedSessions(payload);
  let pool: SessionUsagePayload[];
  if (groupingMode === 'flat') {
    const flatList: SessionUsagePayload[] = [];
    const seen = new Set<string>();
    for (const s of baseOrdered) {
      if (!seen.has(s.conversationId)) {
        seen.add(s.conversationId);
        flatList.push(s);
      }
      for (const ch of s.childSessions ?? []) {
        if (!seen.has(ch.conversationId)) {
          seen.add(ch.conversationId);
          flatList.push(childToFlatSession(s, ch));
        }
      }
    }
    pool = flatList;
  } else {
    pool = baseOrdered;
  }

  const allCount = pool.length;
  const needle = extractSessionNeedle(query).toLowerCase();
  const rawQ = query.trim().toLowerCase();
  const filteredRaw = pool.filter((s) => {
    if (onlyRunning && !s.isRunning) return false;
    if (!needle && !rawQ) return true;
    const sourceKeywords =
      s.source === 'cli'
        ? 'cli agy'
        : s.source === 'desktop'
          ? 'desktop 桌面'
          : s.source === 'external'
            ? ['external', '外部', s.sourceLabel ?? ''].filter(Boolean).join(' ')
            : '';
    const childHaystack =
      groupingMode === 'grouped'
        ? (s.childSessions ?? [])
            .map((c) => `${c.title} ${c.agentName} ${c.displayModel} ${c.shortId} ${c.mode}`)
            .join(' ')
        : '';
    const haystack = [
      s.title,
      s.displayModel,
      s.primaryModel,
      s.shortId,
      s.conversationId,
      s.agentName ?? '',
      s.collaborationMode ?? '',
      s.dominantChildMode ?? '',
      sourceKeywords,
      childHaystack,
    ]
      .join(' ')
      .toLowerCase();
    return (needle.length > 0 && haystack.includes(needle)) || (rawQ.length > 0 && haystack.includes(rawQ));
  });

  const filtered = sortSessions(filteredRaw, sortBy, sortDir, groupingMode === 'grouped');
  const { session: focused, defaultSessionId } = resolveFocusedSession(
    payload,
    options.selectedSessionId ?? null,
  );
  const focusedId = focused?.conversationId ?? null;

  const isFiltered = query.trim().length > 0 || onlyRunning;
  const countText = isFiltered ? `${filtered.length} / ${allCount}` : `${allCount}`;

  if (filtered.length === 0) {
    const emptyMsg =
      allCount === 0
        ? zh
          ? '暂无本地会话记录'
          : 'No local sessions found'
        : zh
          ? '没有匹配的会话'
          : 'No matching sessions';
    return {
      tbodyHtml: `<tr><td colspan="6" class="empty-note" style="text-align:center;padding:24px">${escapeHtml(emptyMsg)}</td></tr>`,
      countText,
    };
  }

  const rowsHtml = filtered
    .slice(0, 60)
    .map((s) => {
      const isSelected = focusedId !== null && s.conversationId === focusedId;
      const isDefault = defaultSessionId !== null && s.conversationId === defaultSessionId;
      const title = s.title?.trim() || s.shortId || s.conversationId;
      const children = groupingMode === 'grouped' ? (s.childSessions ?? []) : [];
      const hasChildren = children.length > 0;
      const isTreeExpanded = hasChildren && expandedTrees.has(s.conversationId);
      const displayCost =
        hasChildren && typeof s.subtreeEstimatedCostUSD === 'number'
          ? s.subtreeEstimatedCostUSD
          : s.estimatedCostUSD;
      const displayTokens =
        hasChildren && typeof s.subtreeTotalTokens === 'number'
          ? s.subtreeTotalTokens
          : s.totalTokens;
      const displayUpdatedAt =
        hasChildren && s.subtreeLastUpdatedAt ? s.subtreeLastUpdatedAt : s.lastUpdatedAt;
      const turns = Math.max(0, Math.round(safeFinite(s.turnCount)));
      const subagents = Math.max(0, Math.round(safeFinite(s.subagentCount)));
      const subSuffix = hasChildren
        ? zh
          ? `· 主 ${turns} 轮 + ${children.length} 子会话`
          : `· ${turns} turns + ${children.length} sub`
        : zh
          ? `· ${turns} 轮${subagents > 0 ? ` · ${subagents} 个子任务` : ''}`
          : `· ${turns} turns${subagents > 0 ? ` · ${subagents} sub` : ''}`;
      const modelLabel = s.displayModel || s.primaryModel;

      const treeToggleHtml = hasChildren
        ? `<button type="button" class="tree-toggle-btn" data-action="toggle-session-tree" data-session-id="${escapeHtml(
            s.conversationId,
          )}" aria-expanded="${isTreeExpanded}" title="${escapeHtml(
            isTreeExpanded ? (zh ? '收起子会话' : 'Collapse subagents') : (zh ? '展开子会话' : 'Expand subagents'),
          )}">${isTreeExpanded ? '▾' : '▸'}</button>`
        : '';

      const modeBadgeMode = hasChildren
        ? (s.dominantChildMode ?? 'subagent')
        : s.collaborationMode && s.collaborationMode !== 'solo'
          ? s.collaborationMode
          : null;
      const modeBadgeHtml = modeBadgeMode
        ? `<span class="collab-badge collab-${modeBadgeMode}">${escapeHtml(
            hasChildren
              ? `${collaborationModeLabel(modeBadgeMode, zh)} · ${children.length}`
              : collaborationModeLabel(modeBadgeMode, zh),
          )}</span>`
        : '';

      const driftBadgeHtml =
        hasChildren && s.hasModelDrift && s.childPrimaryDisplayModel
          ? `<span class="drift-badge" title="${escapeHtml(
              zh
                ? `主会话 ${modelLabel} → 子会话主导模型 ${s.childPrimaryDisplayModel}`
                : `Root ${modelLabel} → Child ${s.childPrimaryDisplayModel}`,
            )}">${escapeHtml(zh ? '模型不一致' : 'Drift')}</span>`
          : '';
      const routingBadgeHtml = renderRoutingHealthBadge(
        resolveVisibleRoutingHealth(
          s.routingHealth,
          s.conversationId,
          payload.preferences,
          options.localReadRoutingEventKeys,
        ),
        zh,
      );

      const rootRow = `<tr class="${isSelected ? 'selected' : ''}" data-action="select-session" data-session-id="${escapeHtml(
        s.conversationId,
      )}">
        <td class="col-sess">
          <div class="cell-sess">
            <div class="cell-sess-top">
              ${treeToggleHtml}
              ${s.isRunning ? '<span class="live-dot" style="width:5px;height:5px"></span>' : ''}
              <span class="cell-sess-title truncate" title="${escapeHtml(title)}">${escapeHtml(title)}</span>
              ${isDefault ? `<span class="current-text-mark">${escapeHtml(payload.activeSessionExplicit ? (zh ? '当前' : 'Current') : (zh ? '最新' : 'Latest'))}</span>` : ''}
              ${modeBadgeHtml}
              ${driftBadgeHtml}
              ${routingBadgeHtml}
            </div>
            <span class="cell-sess-sub mono">
              ${renderSessionSourceTag(s.source, zh, s.sourceLabel)}
              ${renderCopySessionIdButton(s, copiedSessionId, zh)}
              ${s.agentName ? `<span class="child-agent-tag">${escapeHtml(s.agentName)}</span>` : ''}
              <span class="cell-sess-suffix truncate">${escapeHtml(subSuffix)}</span>
            </span>
            <span class="cell-sess-model truncate" title="${escapeHtml(s.primaryModel)}">${escapeHtml(modelLabel)}</span>
          </div>
        </td>
        <td class="col-model"><div class="cell-model truncate" title="${escapeHtml(s.primaryModel)}">${escapeHtml(
          modelLabel,
        )}</div></td>
        <td class="num mono col-tokens">${escapeHtml(formatCompactTokens(displayTokens))}</td>
        <td class="num mono muted col-cache">${escapeHtml(formatPercent(s.cacheHitRate, 0))}</td>
        <td class="num mono cell-cost col-cost">${escapeHtml(
          formatMoney(displayCost, currency, cnyRate),
        )}</td>
        <td class="num cell-time col-updated">${escapeHtml(formatRelativeTime(displayUpdatedAt, lang))}</td>
      </tr>`;

      if (!isTreeExpanded) return rootRow;

      const childRows = children
        .map((ch) => {
          const chSelected = focusedId !== null && ch.conversationId === focusedId;
          const chTitle = ch.title?.trim() || ch.shortId;
          const chTurns = Math.max(0, Math.round(safeFinite(ch.turnCount)));
          const chModel = ch.displayModel || ch.primaryModel;
          const chCacheText =
            typeof ch.cacheHitRate === 'number' ? formatPercent(ch.cacheHitRate, 0) : '—';
          return `<tr class="session-child-row${chSelected ? ' selected' : ''}" data-action="select-session" data-session-id="${escapeHtml(
            ch.conversationId,
          )}">
            <td class="col-sess">
              <div class="cell-sess cell-sess-child">
                <div class="cell-sess-top">
                  ${ch.agentName ? `<span class="child-agent-tag mono">${escapeHtml(ch.agentName)}</span>` : ''}
                  <span class="cell-sess-title truncate" title="${escapeHtml(chTitle)}">${escapeHtml(chTitle)}</span>
                  ${renderRoutingHealthBadge(
                    resolveVisibleRoutingHealth(
                      ch.routingHealth,
                      ch.conversationId,
                      payload.preferences,
                      options.localReadRoutingEventKeys,
                    ),
                    zh,
                  )}
                </div>
                <span class="cell-sess-sub mono">
                  <span>${escapeHtml(ch.shortId)}</span>
                  <span class="cell-sess-suffix">· ${escapeHtml(zh ? `${chTurns} 轮` : `${chTurns} turns`)}</span>
                </span>
              </div>
            </td>
            <td class="col-model"><div class="cell-model truncate" title="${escapeHtml(ch.primaryModel)}">${escapeHtml(chModel)}</div></td>
            <td class="num mono col-tokens">${escapeHtml(formatCompactTokens(ch.totalTokens))}</td>
            <td class="num mono muted col-cache">${escapeHtml(chCacheText)}</td>
            <td class="num mono cell-cost col-cost">${escapeHtml(formatMoney(ch.estimatedCostUSD, currency, cnyRate))}</td>
            <td class="num cell-time col-updated">${escapeHtml(formatRelativeTime(ch.lastUpdatedAt, lang))}</td>
          </tr>`;
        })
        .join('');

      return rootRow + childRows;
    })
    .join('');

  return { tbodyHtml: rowsHtml, countText };
}

function renderSortHeaderButton(
  col: SessionSortKey,
  label: string,
  state: UIState,
): string {
  const active = state.sessionSortBy === col;
  const arrow = active
    ? `<span class="sort-arrow">${state.sessionSortDir === 'desc' ? SORT_DESC_SVG : SORT_ASC_SVG}</span>`
    : '';
  return `<button type="button" class="sort-th-btn${active ? ' active' : ''}" data-action="sort-sessions" data-sort-by="${col}" aria-sort="${
    active ? (state.sessionSortDir === 'desc' ? 'descending' : 'ascending') : 'none'
  }">${escapeHtml(label)}${arrow}</button>`;
}

function renderWideSessionsSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const collapsed = isSectionCollapsed(state, 'sessions');
  const { tbodyHtml, countText } = renderSessionsTableBody(
    payload,
    state.sessionQuery,
    {
      onlyRunning: state.onlyRunningSessions,
      sortBy: state.sessionSortBy,
      sortDir: state.sessionSortDir,
      selectedSessionId: state.selectedSessionId,
      copiedSessionId: state.copiedSessionId,
      groupingMode: state.sessionGroupingMode,
      expandedTrees: state.expandedSessionTrees,
      localReadRoutingEventKeys: state.localReadRoutingEventKeys,
    },
  );
  const isGrouped = state.sessionGroupingMode === 'grouped';
  const hasAnyChildren = orderedSessions(payload).some((s) => (s.childSessions?.length ?? 0) > 0);

  return `<div class="table-zone${collapsed ? ' is-collapsed' : ''}" data-section="sessions-table">
    <div class="table-bar">
      <div class="table-bar-left">
        <button type="button" class="section-toggle" data-action="toggle-section" data-section-id="sessions" aria-expanded="${!collapsed}">
          <span class="table-title">${escapeHtml(zh ? '会话明细' : 'Sessions')}</span>
          ${renderChevron(collapsed)}
        </button>
        <span class="table-count mono" data-sessions-count>${escapeHtml(countText)}</span>
      </div>
      ${
        collapsed
          ? ''
          : `<div class="table-bar-right">
        <div class="search-wrap">
          ${SEARCH_SVG}
          <input
            type="search"
            class="search-input"
            data-session-search
            value="${escapeHtml(state.sessionQuery)}"
            placeholder="${escapeHtml(zh ? '搜索标题、模型或粘贴会话 ID…' : 'Search title, model, or paste session ID…')}"
            aria-label="${escapeHtml(zh ? '搜索或粘贴会话 ID' : 'Search or paste session ID')}"
          />
        </div>
        ${
          hasAnyChildren
            ? `<button type="button" class="running-toggle${isGrouped ? ' active' : ''}" data-action="toggle-session-grouping" aria-pressed="${isGrouped}">
          <span>${escapeHtml(isGrouped ? (zh ? '按根归并' : 'Grouped') : (zh ? '平铺全部' : 'Flat'))}</span>
        </button>`
            : ''
        }
        <button type="button" class="running-toggle${state.onlyRunningSessions ? ' active' : ''}" data-action="toggle-only-running" aria-pressed="${state.onlyRunningSessions}">
          <span class="tiny-dot"></span>
          <span>${escapeHtml(zh ? '仅看运行中' : 'Running only')}</span>
        </button>
      </div>`
      }
    </div>
    ${
      collapsed
        ? ''
        : `<div class="table-scroll scroll-y">
      <table class="session-table">
        <thead>
          <tr>
            <th class="col-sess">${escapeHtml(zh ? '会话' : 'Session')}</th>
            <th class="col-model">${escapeHtml(zh ? '主模型' : 'Model')}</th>
            <th class="num col-tokens">${renderSortHeaderButton('tokens', 'Tokens', state)}</th>
            <th class="num col-cache">${renderSortHeaderButton('cache', zh ? '缓存' : 'Cache', state)}</th>
            <th class="num col-cost">${renderSortHeaderButton('cost', zh ? '估算费用' : 'Est. Cost', state)}</th>
            <th class="num col-updated">${renderSortHeaderButton('updated', zh ? '更新' : 'Updated', state)}</th>
          </tr>
        </thead>
        <tbody data-sessions-table-body>${tbodyHtml}</tbody>
      </table>
    </div>`
    }
  </div>`;
}

export interface SparklinePoint {
  x: number;
  y: number;
  sample: OutputSpeedSamplePayload;
}

export interface SpeedDotPoint {
  xNorm: number;
  yNorm: number;
  diameter: number;
  alpha: number;
  isLatest: boolean;
  sample: OutputSpeedSamplePayload;
}

function safeRoundedSpeed(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.round(value));
}

export function computeSparklinePoints(
  samples: OutputSpeedSamplePayload[],
  width = 104,
  height = 30,
): SparklinePoint[] {
  const recent = samples.slice(-18);
  if (recent.length < 2) {
    return [];
  }
  const values = recent.map((s) =>
    Number.isFinite(s.tokensPerSec) ? Math.max(0, s.tokensPerSec) : 0,
  );
  const minVal = Math.min(...values) * 0.85;
  const maxVal = Math.max(minVal + 1, Math.max(...values) * 1.05);
  const denom = maxVal - minVal;
  return recent.map((sample, idx) => {
    const val = values[idx] ?? 0;
    const x = (width * idx) / (recent.length - 1);
    const norm = (val - minVal) / denom;
    const y = height - norm * (height - 6) - 3;
    return { x, y, sample };
  });
}

function buildMonotoneCubicPath(points: SparklinePoint[]): string {
  const n = points.length;
  if (n === 0) return '';
  if (n === 1) return `M${points[0]!.x.toFixed(2)},${points[0]!.y.toFixed(2)}`;
  if (n === 2) {
    return `M${points[0]!.x.toFixed(2)},${points[0]!.y.toFixed(2)} L${points[1]!.x.toFixed(2)},${points[1]!.y.toFixed(2)}`;
  }

  const h = new Array<number>(n - 1);
  const slope = new Array<number>(n - 1);
  for (let i = 0; i < n - 1; i += 1) {
    h[i] = points[i + 1]!.x - points[i]!.x;
    slope[i] = h[i]! > 0 ? (points[i + 1]!.y - points[i]!.y) / h[i]! : 0;
  }

  const sgn = (x: number): number => (x > 0 ? 1 : x < 0 ? -1 : 0);
  const endTangent = (s: number, neighbor: number): number => {
    const t = (3 * s - neighbor) / 2;
    if (sgn(t) !== sgn(s)) return 0;
    if (Math.abs(t) > 3 * Math.abs(s)) return 3 * s;
    return t;
  };

  const tangent = new Array<number>(n).fill(0);
  for (let i = 1; i < n - 1; i += 1) {
    const s0 = slope[i - 1]!;
    const s1 = slope[i]!;
    const denom = h[i - 1]! + h[i]!;
    const mean = denom > 0 ? (s0 * h[i]! + s1 * h[i - 1]!) / denom : 0;
    const limit = Math.min(Math.abs(s0), Math.abs(s1), Math.abs(mean) / 2);
    tangent[i] = (sgn(s0) + sgn(s1)) * limit;
  }
  tangent[0] = endTangent(slope[0]!, tangent[1]!);
  tangent[n - 1] = endTangent(slope[n - 2]!, tangent[n - 2]!);

  const segs: string[] = [`M${points[0]!.x.toFixed(2)},${points[0]!.y.toFixed(2)}`];
  for (let i = 0; i < n - 1; i += 1) {
    const dx = h[i]! / 3;
    const p0 = points[i]!;
    const p1 = points[i + 1]!;
    const c1x = p0.x + dx;
    const c1y = p0.y + dx * tangent[i]!;
    const c2x = p1.x - dx;
    const c2y = p1.y - dx * tangent[i + 1]!;
    segs.push(
      `C${c1x.toFixed(2)},${c1y.toFixed(2)} ${c2x.toFixed(2)},${c2y.toFixed(2)} ${p1.x.toFixed(2)},${p1.y.toFixed(2)}`,
    );
  }
  return segs.join(' ');
}

export function computeSpeedDotPoints(
  samples: OutputSpeedSamplePayload[],
): SpeedDotPoint[] {
  if (samples.length === 0) {
    return [];
  }
  const speeds = samples.map((s) =>
    Number.isFinite(s.tokensPerSec) ? Math.max(0, s.tokensPerSec) : 0,
  );
  const minSpeed = Math.max(0, Math.min(...speeds) * 0.8);
  const maxSpeed = Math.max(minSpeed + 10, Math.max(...speeds) * 1.1);
  const maxOut = Math.max(1, ...samples.map((s) => Math.max(0, safeFinite(s.outputTokens))));
  const minTs = samples[0]!.timestampMs;
  const maxTs = samples[samples.length - 1]!.timestampMs;
  const spanMs = maxTs - minTs;
  const lastIdx = samples.length - 1;

  return samples.map((sample, idx) => {
    const xNorm =
      samples.length === 1
        ? 0.5
        : spanMs > 0
          ? clamp01((sample.timestampMs - minTs) / spanMs)
          : idx / lastIdx;
    const safeSpeed = speeds[idx] ?? 0;
    const yNorm = clamp01((safeSpeed - minSpeed) / (maxSpeed - minSpeed));
    const sizeRatio = Math.sqrt(Math.max(0, safeFinite(sample.outputTokens)) / maxOut);
    const diameter = 4.5 + sizeRatio * 5.0;
    const alpha = 0.25 + 0.45 * xNorm;
    return {
      xNorm,
      yNorm,
      diameter,
      alpha,
      isLatest: idx === lastIdx,
      sample,
    };
  });
}

export function formatSparkSampleCaption(sample: OutputSpeedSamplePayload): string {
  const pfx = sample.isExact ? '' : '~';
  const speedStr = safeRoundedSpeed(sample.tokensPerSec).toLocaleString('en-US');
  const ttft = formatTtftMs(sample.ttftMs);
  const ttftPart = ttft ? ` · TTFT ${ttft}` : '';
  return `${formatClockHHMM(sample.timestampMs)} · ${pfx}${speedStr} tok/s · ${formatCompactTokens(
    sample.outputTokens,
  )}${ttftPart}`;
}

export function formatDotSampleCaption(sample: OutputSpeedSamplePayload): string {
  const pfx = sample.isExact ? '' : '~';
  const speedStr = safeRoundedSpeed(sample.tokensPerSec).toLocaleString('en-US');
  const modelPart = sample.modelDisplayName ? ` · ${sample.modelDisplayName}` : '';
  return `${formatClockHHMM(sample.timestampMs)} · ${pfx}${speedStr} tok/s · ${formatCompactTokens(
    sample.outputTokens,
  )} tokens${modelPart}`;
}

function resolveFocusedOutputSpeed(
  payload: DashboardPayload,
  selectedSessionId: string | null,
): { session: SessionUsagePayload | null; speed: SessionOutputSpeedPayload | null } {
  const { session } = resolveFocusedSession(payload, selectedSessionId);
  const speed = session?.outputSpeed ?? null;
  return { session, speed };
}

/** Narrow Output Speed section focused on the currently selected session (shared by narrow sidebar and wide left rail). */
export function renderOutputSpeedSection(
  payload: DashboardPayload,
  state: UIState,
  isWide = false,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const collapsed = isSectionCollapsed(state, 'output-speed');
  const { session, speed } = resolveFocusedOutputSpeed(payload, state.selectedSessionId);

  const hasSpeed =
    speed !== null &&
    speed.displayTokPerSec !== null &&
    Number.isFinite(speed.displayTokPerSec) &&
    speed.samples.length > 0;

  const approxPrefix = hasSpeed && !speed.isExact ? '~' : '';
  const roundedDisplay = hasSpeed ? safeRoundedSpeed(speed.displayTokPerSec as number) : 0;
  const ttftStr =
    hasSpeed && speed.isExact ? formatTtftMs(speed.averageTtftMs) : null;

  let headRightHtml = '';
  if (collapsed) {
    if (hasSpeed) {
      headRightHtml = `<span class="collapsed-summary mono">
        <strong style="color:var(--color-text-primary)">${approxPrefix}${roundedDisplay.toLocaleString('en-US')}</strong>
        <span class="subtle">tok/s</span>
        ${ttftStr ? `<span class="subtle">· ${escapeHtml(ttftStr)}</span>` : ''}
      </span>`;
    } else {
      headRightHtml = `<span class="section-meta">--</span>`;
    }
  } else if (
    hasSpeed &&
    speed.isRecentlyActive &&
    speed.lastResponseAgeSeconds !== null &&
    Number.isFinite(speed.lastResponseAgeSeconds)
  ) {
    const ageSec = Math.max(0, Math.round(Math.min(speed.lastResponseAgeSeconds, 86_400)));
    headRightHtml = `<span class="speed-live-badge tabular">
      <span class="live-dot"></span>
      <span>${escapeHtml(zh ? `生成活跃 · ${ageSec}s 前` : `Active · ${ageSec}s ago`)}</span>
    </span>`;
  } else if (isWide && session) {
    const title = session.title?.trim() || session.shortId || session.conversationId;
    headRightHtml = `<span class="section-meta speed-session-hint truncate" title="${escapeHtml(title)}">${escapeHtml(
      title,
    )}</span>`;
  }

  let bodyHtml = '';
  if (!collapsed) {
    if (!hasSpeed) {
      bodyHtml = `<div class="quiet-notice">
        <div class="quiet-icon-box" aria-hidden="true">${WAVEFORM_SVG}</div>
        <div class="setup-hint">
          <div class="setup-title">${escapeHtml(
            zh ? '当前会话暂无输出速度样本' : 'No output speed samples yet',
          )}</div>
          <p class="setup-desc">${escapeHtml(
            zh
              ? '所选会话产生回复后，这里显示每秒输出 token 与回复散点图'
              : 'Tokens per second and reply dot plot appear here after a reply',
          )}</p>
        </div>
      </div>`;
    } else {
      const samples = speed.samples;
      const replyCount = Math.max(samples.length, Math.round(safeFinite(speed.replyCount)));
      const sessionAvg =
        speed.sessionTokPerSec !== null && Number.isFinite(speed.sessionTokPerSec)
          ? safeRoundedSpeed(speed.sessionTokPerSec)
          : roundedDisplay;
      const windowLabel =
        speed.recent5mTokPerSec !== null && Number.isFinite(speed.recent5mTokPerSec)
          ? zh
            ? '近 5 分钟'
            : 'Last 5 min'
          : zh
            ? '本会话'
            : 'This session';
      const modelSuffix = speed.latestModelName ? ` · ${speed.latestModelName}` : '';
      const defaultSubLine = `${windowLabel}${modelSuffix}`;

      let rightChartHtml = '';
      if (state.showSpeedDotChart || samples.length < 2) {
        const toggleTitle = state.showSpeedDotChart
          ? zh
            ? '点击切换回紧凑折线图'
            : 'Click to switch back to sparkline'
          : zh
            ? '点击展开回复散点热力图'
            : 'Click to expand reply dot plot';
        rightChartHtml = `<button type="button" class="speed-summary-btn" data-action="toggle-speed-chart" aria-expanded="${state.showSpeedDotChart}" title="${escapeHtml(
          toggleTitle,
        )}">
          <span class="speed-summary-val mono">${approxPrefix}${sessionAvg.toLocaleString('en-US')} tok/s</span>
          <span class="speed-summary-sub tabular">${escapeHtml(
            zh ? `本会话 · ${replyCount} 次` : `Session · ${replyCount}`,
          )}</span>
        </button>`;
      } else {
        const sparkPts = computeSparklinePoints(samples, 104, 30);
        const pathD = buildMonotoneCubicPath(sparkPts);
        const lastPt = sparkPts[sparkPts.length - 1]!;
        rightChartHtml = `<button type="button" class="speed-spark-btn" data-action="toggle-speed-chart" data-speed-sparkline aria-expanded="false" title="${escapeHtml(
          zh ? '点击展开回复散点热力图' : 'Click to expand reply dot plot',
        )}" aria-label="${escapeHtml(
          zh ? '输出速度折线图，点击切换散点图' : 'Output speed sparkline, click to toggle dot plot',
        )}">
          <svg class="speed-spark-svg" width="104" height="30" viewBox="0 0 104 30" fill="none" aria-hidden="true">
            <line class="speed-spark-guide" data-spark-guide x1="${lastPt.x.toFixed(2)}" y1="0" x2="${lastPt.x.toFixed(2)}" y2="30" />
            <path class="speed-spark-path" d="${pathD}" />
            <circle class="speed-spark-dot" data-spark-dot cx="${lastPt.x.toFixed(2)}" cy="${lastPt.y.toFixed(2)}" r="2.25" />
          </svg>
        </button>`;
      }

      let dotChartHtml = '';
      if (state.showSpeedDotChart && samples.length > 0) {
        const dotPts = computeSpeedDotPoints(samples);
        const minTs = samples[0]!.timestampMs;
        const maxTs = samples[samples.length - 1]!.timestampMs;
        const multiDay =
          new Date(minTs).toDateString() !== new Date(maxTs).toDateString();
        const startAxis = formatClockHHMM(minTs, multiDay);
        const endAxis = speed.isRecentlyActive
          ? zh
            ? '现在'
            : 'Now'
          : formatClockHHMM(maxTs, multiDay);
        const centerHint =
          samples.length >= 2
            ? zh
              ? '点击图表切换折线'
              : 'Click to toggle sparkline'
            : zh
              ? '点击收起'
              : 'Click to collapse';

        const dotsHtml = dotPts
          .map(
            (pt, idx) =>
              `<span class="speed-dot${pt.isLatest ? ' is-latest' : ''}" data-dot-idx="${idx}" style="left:calc(6px + (100% - 12px) * ${pt.xNorm.toFixed(
                4,
              )});top:calc(7px + (100% - 14px) * ${(1 - pt.yNorm).toFixed(
                4,
              )});--dot-size:${pt.diameter.toFixed(1)}px;--dot-alpha:${pt.alpha.toFixed(3)}"></span>`,
          )
          .join('');

        dotChartHtml = `<div class="speed-dot-block">
          <div class="speed-dot-chart" role="button" tabindex="0" data-action="toggle-speed-chart" data-speed-dot-chart aria-label="${escapeHtml(
            zh ? '当前会话回复速度散点热力图，点击切换折线图' : 'Session reply speed dot plot, click to toggle sparkline',
          )}">
            <div class="speed-grid-lines" aria-hidden="true">
              <span class="speed-grid-line"></span>
              <span class="speed-grid-line"></span>
              <span class="speed-grid-line"></span>
            </div>
            ${dotsHtml}
          </div>
          <div class="speed-dot-footer">
            <div class="speed-dot-axis" data-speed-dot-axis>
              <span class="mono">${escapeHtml(startAxis)}</span>
              <span class="speed-dot-hint">${escapeHtml(centerHint)}</span>
              <span class="mono">${escapeHtml(endAxis)}</span>
            </div>
            <div class="speed-dot-hover mono truncate is-hidden" data-speed-dot-hover></div>
          </div>
        </div>`;
      }

      bodyHtml = `<div class="speed-body">
        <div class="speed-main-row">
          <div class="speed-hero-left" data-tip-key="speed" data-tip-align="leading">
            <div class="speed-num-line">
              <span class="speed-amount mono">${approxPrefix}${roundedDisplay.toLocaleString('en-US')}</span>
              <span class="speed-unit">tok/s</span>
              ${ttftStr ? `<span class="speed-ttft mono">· TTFT ${escapeHtml(ttftStr)}</span>` : ''}
            </div>
            <div class="speed-sub-line truncate" data-speed-spark-caption data-default-caption="${escapeHtml(
              defaultSubLine,
            )}">${escapeHtml(defaultSubLine)}</div>
          </div>
          ${rightChartHtml}
        </div>
        ${dotChartHtml}
      </div>`;
    }
  }

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="output-speed" data-output-speed-zone>
    <div class="section-head">
      <button type="button" class="section-toggle${collapsed ? ' section-toggle-full' : ''}" data-action="toggle-section" data-section-id="output-speed" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '输出速度' : 'Output speed')}</span>
          ${renderChevron(collapsed)}
        </span>
        ${collapsed ? headRightHtml : ''}
      </button>
      ${collapsed ? '' : headRightHtml}
    </div>
    ${bodyHtml}
  </section>`;
}

function renderTopBar(payload: DashboardPayload, state: UIState, isWide: boolean): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const quota = payload.officialQuota;
  const agents = payload.runningAgents;

  const planHtml = renderPlanTag(quota.planTier);

  const externalCount = Math.max(0, Math.round(safeFinite(agents.externalCount ?? 0)));
  const externalLabels = Array.isArray(agents.externalLabels)
    ? agents.externalLabels.map((l) => l.trim()).filter(Boolean)
    : [];
  const extSegment =
    externalCount > 0
      ? externalLabels.length > 0
        ? ` · ${externalLabels.join('/')} ${externalCount}`
        : ` · ${zh ? '外部' : 'External'} ${externalCount}`
      : '';
  const agentTip = zh
    ? `桌面端 ${Math.max(0, Math.round(safeFinite(agents.desktopCount)))} · CLI ${Math.max(
        0,
        Math.round(safeFinite(agents.cliCount)),
      )}${extSegment}`
    : `Desktop ${Math.max(0, Math.round(safeFinite(agents.desktopCount)))} · CLI ${Math.max(
        0,
        Math.round(safeFinite(agents.cliCount)),
      )}${extSegment}`;
  const agentHtml =
    agents.available && safeFinite(agents.totalCount) > 0
      ? `<span class="agent-badge tabular" title="${escapeHtml(
          agentTip,
        )}"><span class="agent-halo" aria-hidden="true"></span>${Math.round(
          safeFinite(agents.totalCount),
        )} ${escapeHtml(zh ? '运行中' : 'running')}</span>`
      : '';

  const emailHtml =
    isWide && quota.email
      ? `<span class="subtle truncate" style="font-size:11px;max-width:180px;margin-left:4px" title="${escapeHtml(
          quota.email,
        )}">${escapeHtml(quota.email)}</span>`
      : '';

  const syncedAge = quota.hasSnapshot
    ? zh
      ? quota.syncedAgeZh
      : quota.syncedAgeEn
    : formatRelativeTime(payload.generatedAt, lang);

  return `<header class="topbar">
    <div class="brand-group">
      ${renderBrandMark('aumGradTop', state.isRefreshing)}
      <span class="brand-title">${escapeHtml(zh ? 'Antigravity 用量' : 'Antigravity usage')}</span>
      ${planHtml}
      ${agentHtml}
      ${emailHtml}
    </div>
    <div class="topbar-controls">
      <span class="sync-age tabular${quota.hasSnapshot && quota.isStale ? ' stale' : ''}">${escapeHtml(
        syncedAge,
      )}</span>
      <button type="button" class="tool-btn${state.isRefreshing ? ' spinning' : ''}" data-action="refresh" ${
        state.isRefreshing ? 'disabled' : ''
      } title="${escapeHtml(zh ? '立即刷新' : 'Refresh')}" aria-label="${escapeHtml(
        zh ? '立即刷新' : 'Refresh',
      )}">${REFRESH_SVG}</button>
    </div>
  </header>`;
}

export interface ResolvedSelectSpec {
  id: string;
  options: SelectOption[];
  value: string;
  ariaLabel: string;
  ariaLabelledBy?: string;
}

export function resolveBillingDaySelectSpec(
  payload: DashboardPayload,
): ResolvedSelectSpec {
  const zh = payload.preferences.language === 'zh';
  const prefs = payload.preferences;
  const billingDay = Math.max(
    0,
    Math.min(31, Math.round(safeFinite(prefs.billingDay, 0))),
  );
  const hasMacBillingDay =
    typeof prefs.macAppBillingDay === 'number' &&
    Number.isFinite(prefs.macAppBillingDay);
  const followsMac = hasMacBillingDay && prefs.billingDaySource === 'mac_app';

  const options: SelectOption[] = [];
  if (hasMacBillingDay) {
    const macDay = Math.max(
      0,
      Math.min(31, Math.round(prefs.macAppBillingDay as number)),
    );
    const macDayLabel =
      macDay > 0
        ? zh
          ? `每月 ${macDay} 日`
          : `Day ${macDay}`
        : zh
          ? '自然月'
          : 'Calendar month';
    options.push({
      value: '-1',
      label: zh ? `跟随客户端（${macDayLabel}）` : `Follow app (${macDayLabel})`,
    });
  }

  options.push({
    value: '0',
    label: zh ? '自然月' : 'Calendar month',
  });
  for (let d = 1; d <= 31; d += 1) {
    options.push({
      value: String(d),
      label: zh ? `每月 ${d} 日` : `Day ${d}`,
    });
  }

  return {
    id: 'billing-day',
    options,
    value: followsMac ? '-1' : String(billingDay),
    ariaLabel: zh ? '账单日' : 'Billing day',
    ariaLabelledBy: 'aum-billing-day-label',
  };
}

export function resolveSelectSpec(
  selectId: string,
  payload: DashboardPayload,
): ResolvedSelectSpec | null {
  if (selectId === 'billing-day') {
    return resolveBillingDaySelectSpec(payload);
  }
  return null;
}

function renderFooter(payload: DashboardPayload, state: UIState): string {
  const zh = payload.preferences.language === 'zh';
  const spec = resolveBillingDaySelectSpec(payload);

  return `<footer class="footer">
    <div class="billing-control" data-select-root="${escapeHtml(spec.id)}">
      ${SLIDERS_SVG}
      <span class="billing-label" id="${escapeHtml(spec.ariaLabelledBy ?? 'aum-billing-day-label')}">${escapeHtml(
        zh ? '账单日' : 'Billing day',
      )}</span>
      ${renderSelectTrigger({
        id: spec.id,
        options: spec.options,
        value: spec.value,
        open: state.openSelectId === spec.id,
        disabled: state.isSavingPref,
        ariaLabel: spec.ariaLabel,
        ariaLabelledBy: spec.ariaLabelledBy,
        className: 'billing-select',
      })}
    </div>
    <span class="mono">v${escapeHtml(payload.pluginVersion)}</span>
  </footer>`;
}

function renderInlineView(payload: DashboardPayload, state: UIState): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;

  const active = payload.activeSession ?? payload.sessions[0] ?? null;
  const today = getPeriodSummary(payload, 'today');
  const month = getPeriodSummary(payload, 'month');
  const quota = payload.officialQuota;

  const primaryBucket = quota.buckets[0] ?? null;
  const secondaryBucket = quota.buckets[1] ?? null;

  const col1Title = payload.activeSessionExplicit
    ? zh
      ? '当前会话估算'
      : 'Current Session'
    : zh
      ? '最近会话估算'
      : 'Recent Session';
  const col1Value = active
    ? formatMoney(active.estimatedCostUSD, currency, cnyRate)
    : formatMoney(0, currency, cnyRate);
  const col1Detail = active
    ? `${active.displayModel || active.primaryModel} · ${formatCompactTokens(active.totalTokens)}`
    : zh
      ? '暂无会话'
      : 'No sessions';

  const col2Title = zh ? '今日 / 本期估算' : 'Today / Cycle';
  const col2Value = formatMoney(today.estimatedCostUSD, currency, cnyRate);
  const col2Detail = `${zh ? '本期' : 'Cycle'} ${formatMoneyCompact(
    month.estimatedCostUSD,
    currency,
    cnyRate,
  )} · ${zh ? '省' : 'saved'} ${formatMoneyCompact(
    month.cacheSavingsUSD,
    currency,
    cnyRate,
  )}`;

  const col3Title = zh ? '官方配额 / 缓存命中' : 'Official Quota / Cache';
  let col3Value = zh ? '未配置快照' : 'No snapshot';
  let col3Class = 'inline-big muted';
  if (quota.hasSnapshot && primaryBucket) {
    const pct = Math.max(
      0,
      Math.min(100, Math.round(safeFinite(primaryBucket.usedPercentageInt))),
    );
    const lvl = primaryBucket.isResetElapsed
      ? 'safe'
      : quotaLevelKey(clamp01(primaryBucket.usedFraction), primaryBucket.isOverPace);
    col3Value = `${pct}%`;
    col3Class = `inline-big lvl-${lvl} mono`;
  }
  const col3Detail = `${zh ? '缓存命中' : 'Cache'} ${formatPercent(today.cacheHitRate, 0)}`;

  let middleStrip = '';
  if (payload.viewMode === 'inline_session') {
    const topSessions = orderedSessions(payload).slice(0, 3);
    middleStrip =
      topSessions.length > 0
        ? `<div class="inline-list">${topSessions
            .map((s) => {
              const title = s.title?.trim() || s.shortId || s.conversationId;
              return `<div class="inline-list-row">
                <span class="truncate" style="min-width:0;flex:1">${escapeHtml(title)}</span>
                <span class="subtle tabular" style="flex:none">${escapeHtml(
                  formatCompactTokens(s.totalTokens),
                )}</span>
                <span class="tabular" style="font-weight:600;flex:none">${escapeHtml(
                  formatMoney(s.estimatedCostUSD, currency, cnyRate),
                )}</span>
              </div>`;
            })
            .join('')}</div>`
        : '';
  } else {
    const paceBuckets = [primaryBucket, secondaryBucket].filter(
      (b): b is QuotaBucketPayload => b !== null,
    );
    if (quota.hasSnapshot && paceBuckets.length > 0) {
      middleStrip = `<div class="inline-pace">${paceBuckets
        .map((b) => {
          const usedFrac = clamp01(b.usedFraction);
          const hasSafeLine =
            b.safeLineFraction !== null && Number.isFinite(b.safeLineFraction);
          const safeFrac = hasSafeLine ? clamp01(b.safeLineFraction as number) : null;
          const barFillHtml = renderQuotaBarFill(
            usedFrac,
            safeFrac,
            b.isOverPace,
            b.isResetElapsed,
          );
          const label = zh ? b.displayNameZh : b.displayNameEn;
          const resetText = formatBucketReset(b, lang, true);
          const safeMarkerHtml =
            safeFrac !== null
              ? `<div class="safe-marker" style="left:${(safeFrac * 100).toFixed(1)}%"></div>`
              : '';
          return `<div class="inline-pace-row">
            <span class="truncate muted">${escapeHtml(label)}</span>
            <div class="bar-wrap">
              <div class="bar-track">${barFillHtml}</div>
              ${safeMarkerHtml}
            </div>
            <span class="mono ${b.isOverPace ? 'lvl-crit' : 'subtle'}">${Math.round(
              usedFrac * 100,
            )}% · ${escapeHtml(resetText)}</span>
          </div>`;
        })
        .join('')}</div>`;
    } else if (payload.viewMode === 'inline_quota') {
      middleStrip = `<div class="inline-pace">
        <span class="subtle" style="font-size:11px">${escapeHtml(
          zh
            ? `未检测到官方 statusLine 快照 · 可在终端配置：${quota.setupHintCommand || 'agy statusline'}`
            : `No official statusLine snapshot · Configure via: ${quota.setupHintCommand || 'agy statusline'}`,
        )}</span>
      </div>`;
    }
  }

  return `<div class="inline-shell" data-view="${escapeHtml(payload.viewMode)}">
    <div class="inline-head">
      <div class="brand-group">
        ${renderBrandMark('aumGradInline', state.isRefreshing)}
        <span class="brand-title">${escapeHtml(zh ? 'Antigravity 用量' : 'Antigravity usage')}</span>
        ${renderPlanTag(quota.planTier)}
      </div>
      <button type="button" class="tool-btn${state.isRefreshing ? ' spinning' : ''}" data-action="refresh" ${
        state.isRefreshing ? 'disabled' : ''
      } title="${escapeHtml(zh ? '立即刷新' : 'Refresh')}" aria-label="${escapeHtml(
        zh ? '立即刷新' : 'Refresh',
      )}">${REFRESH_SVG}</button>
    </div>
    ${renderPendingUpdateBanner(payload)}
    ${
      state.errorMessage
        ? `<div class="error-bar"><span>${escapeHtml(state.errorMessage)}</span></div>`
        : ''
    }
    <div class="inline-cols">
      <div class="inline-col">
        <span class="inline-kicker">${escapeHtml(col1Title)}</span>
        <span class="inline-big tabular">${escapeHtml(col1Value)}</span>
        <span class="inline-detail truncate">${escapeHtml(col1Detail)}</span>
      </div>
      <div class="inline-col">
        <span class="inline-kicker">${escapeHtml(col2Title)}</span>
        <span class="inline-big tabular">${escapeHtml(col2Value)}</span>
        <span class="inline-detail truncate">${escapeHtml(col2Detail)}</span>
      </div>
      <div class="inline-col">
        <span class="inline-kicker">${escapeHtml(col3Title)}</span>
        <span class="${col3Class}">${escapeHtml(col3Value)}</span>
        <span class="inline-detail truncate">${escapeHtml(col3Detail)}</span>
      </div>
    </div>
    ${middleStrip}
    <div class="inline-foot">
      <span class="mono">v${escapeHtml(payload.pluginVersion)}</span>
      <span class="tabular">${escapeHtml(
        formatRelativeTime(payload.generatedAt, lang),
      )}</span>
    </div>
  </div>`;
}

function renderPendingUpdateBanner(payload: DashboardPayload): string {
  const pending = payload.pendingPluginVersion?.trim();
  const running = payload.runningPluginVersion?.trim() || payload.pluginVersion;
  if (!pending || pending === running) {
    return '';
  }
  const zh = payload.preferences.language === 'zh';
  const text = zh
    ? `插件已更新至 v${pending}（当前运行 v${running}）· 请在 MCP Servers 点 ⋮ → Restart 或按 ⌘R 生效`
    : `Plugin updated to v${pending} (running v${running}) · Restart MCP server or press ⌘R to apply`;
  return `<div class="update-banner" role="status"><span>${escapeHtml(text)}</span></div>`;
}

export function renderDashboard(
  payload: DashboardPayload,
  state: UIState,
): string {
  if (payload.viewMode !== 'dashboard') {
    return renderInlineView(payload, state);
  }

  const isWide = state.viewportWidth >= WIDE_BREAKPOINT_PX;
  const updateBannerHtml = renderPendingUpdateBanner(payload);
  const errorHtml = state.errorMessage
    ? `<div class="error-bar"><span>${escapeHtml(state.errorMessage)}</span></div>`
    : '';

  if (isWide) {
    return `<div class="shell shell-wide" data-view="dashboard-wide">
      ${renderTopBar(payload, state, true)}
      ${updateBannerHtml}
      ${errorHtml}
      <main class="wide-grid">
        <aside class="wide-col-left">
          <div class="rail-scroll scroll-y">
            ${renderOutputSpeedSection(payload, state, true)}
            ${renderQuotaSection(payload, state)}
            ${renderSpendSection(payload, state, true)}
          </div>
          ${renderFooter(payload, state)}
        </aside>
        <section class="wide-col-right">
          <div class="focus-zone" data-section="focus-session" data-focus-zone>
            ${renderWideFocusSession(payload, state)}
          </div>
          <div class="req-drawer-zone" data-section="session-requests" data-wide-requests-zone>
            ${renderWideSessionRequests(payload, state)}
          </div>
          ${renderWideSessionsSection(payload, state)}
        </section>
      </main>
    </div>`;
  }

  return `<div class="shell shell-narrow" data-view="dashboard-narrow">
    ${renderTopBar(payload, state, false)}
    ${updateBannerHtml}
    ${errorHtml}
    <main class="aux-stream scroll-y">
      ${renderNarrowCurrentSessionSection(payload, state)}
      ${renderOutputSpeedSection(payload, state, false)}
      ${renderQuotaSection(payload, state)}
      ${renderSpendSection(payload, state, true)}
    </main>
    ${renderFooter(payload, state)}
  </div>`;
}

export interface HoverTipRow {
  label: string;
  value: string;
  dot?: 'input' | 'output' | 'cache';
  tone?: 'safe' | 'warn' | 'crit';
  separated?: boolean;
  subtitle?: string;
  subtitleTone?: 'warn' | 'muted';
}

export interface HoverTipSpec {
  title?: string;
  rows: HoverTipRow[];
  note?: string;
}

export function resolveHoverTip(
  payload: DashboardPayload,
  state: UIState,
  tipKey: string,
): HoverTipSpec | null {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const activePeriodKey: PeriodKey = PERIOD_ORDER.includes(state.period) ? state.period : 'month';

  // 1. 14-day mini bar detail
  if (tipKey.startsWith('bar:')) {
    const idx = Number.parseInt(tipKey.slice(4), 10);
    const slice = payload.dailyTrend.slice(-14);
    const pt = Number.isInteger(idx) && idx >= 0 && idx < slice.length ? slice[idx] : undefined;
    if (!pt) {
      return null;
    }
    return {
      title: pt.dayKey,
      rows: [
        { label: 'Tokens', value: formatCompactTokens(pt.totalTokens) },
        {
          label: zh ? '请求' : 'Requests',
          value: `${Math.max(0, Math.round(safeFinite(pt.requestCount)))}`,
        },
        {
          label: zh ? '估算花费' : 'Est. spend',
          value: formatMoney(pt.costUSD, currency, cnyRate),
        },
      ],
    };
  }

  // 2. Per-model breakdown & Other models group
  if (tipKey.startsWith('model:')) {
    const models = payload.modelsByPeriod[activePeriodKey] ?? [];
    const suffix = tipKey.slice(6);
    if (suffix === 'other') {
      const remainder = models.slice(2);
      if (remainder.length === 0) {
        return null;
      }
      return {
        title: zh ? `其他 ${remainder.length} 个模型` : `${remainder.length} other models`,
        rows: remainder.map((m) => {
          let subtitle: string | undefined;
          let subtitleTone: 'warn' | 'muted' | undefined;
          if (m.hasNonSoloSources && m.sourceBreakdown && m.sourceBreakdown.length > 0) {
            const parts = m.sourceBreakdown.slice(0, 2).map((src) => {
              const pct = formatPercent(clamp01(src.share), 1);
              const name = collaborationModeLabel(src.mode, zh);
              if (src.mode !== 'solo') {
                return zh
                  ? `${name} ${pct}（${src.conversationCount} 子会话）`
                  : `${name} ${pct} (${src.conversationCount} sub)`;
              }
              return `${name} ${pct}`;
            });
            subtitle = `${zh ? '来源：' : 'Source: '}${parts.join(' · ')}`;
            subtitleTone = m.sourceBreakdown[0]?.mode === 'teamwork' ? 'warn' : 'muted';
          }
          return {
            label: m.displayName || m.modelId,
            value: zh
              ? `${Math.max(0, Math.round(safeFinite(m.requestCount)))} 次 · ${formatCompactTokens(m.totalTokens)}`
              : `${Math.max(0, Math.round(safeFinite(m.requestCount)))} req · ${formatCompactTokens(m.totalTokens)}`,
            subtitle,
            subtitleTone,
          };
        }),
        note: zh ? '点击展开全部模型明细' : 'Click to expand all models',
      };
    }

    const idx = Number.parseInt(suffix, 10);
    const m = Number.isInteger(idx) && idx >= 0 && idx < models.length ? models[idx] : undefined;
    if (!m) {
      return null;
    }
    const rows: HoverTipRow[] = [];
    if (
      typeof m.uncachedInputTokens === 'number' ||
      typeof m.outputTokens === 'number' ||
      typeof m.cacheReadTokens === 'number'
    ) {
      rows.push(
        {
          label: zh ? '新增输入' : 'Input',
          value: formatCompactTokens(m.uncachedInputTokens ?? 0),
          dot: 'input',
        },
        {
          label: zh ? '输出' : 'Output',
          value: formatCompactTokens(m.outputTokens ?? 0),
          dot: 'output',
        },
        {
          label: zh ? '缓存命中' : 'Cache read',
          value: formatCompactTokens(m.cacheReadTokens ?? 0),
          dot: 'cache',
        },
      );
      if (typeof m.thinkingTokens === 'number' && m.thinkingTokens > 0) {
        const outTok = m.outputTokens ?? 0;
        const sharePct = Math.round(
          clamp01(m.thinkingShare ?? (outTok > 0 ? m.thinkingTokens / outTok : 0)) * 100,
        );
        rows.push({
          label: zh ? '思考 Token' : 'Thinking',
          value: `${formatCompactTokens(m.thinkingTokens)} (${sharePct}%)`,
        });
      }
    } else {
      rows.push({
        label: 'Tokens',
        value: formatCompactTokens(m.totalTokens),
      });
    }
    rows.push(
      {
        label: zh ? '缓存命中率' : 'Cache hit rate',
        value: formatPercent(clamp01(m.cacheHitRate), 1),
        separated: true,
      },
      {
        label: zh ? '请求' : 'Requests',
        value: `${Math.max(0, Math.round(safeFinite(m.requestCount)))}`,
      },
    );
    if (typeof m.cacheSavingsUSD === 'number' && m.cacheSavingsUSD > 0) {
      rows.push({
        label: zh ? '缓存节省' : 'Cache saved',
        value: formatMoney(m.cacheSavingsUSD, currency, cnyRate),
        tone: 'safe',
      });
    }
    if (m.hasNonSoloSources && m.sourceBreakdown && m.sourceBreakdown.length > 0) {
      m.sourceBreakdown.slice(0, 3).forEach((src, srcIdx) => {
        const modeName = collaborationModeLabel(src.mode, zh);
        rows.push({
          label: srcIdx === 0 ? (zh ? `来源 · ${modeName}` : `Source · ${modeName}`) : modeName,
          value: zh
            ? `${formatPercent(clamp01(src.share), 1)} · ${src.conversationCount} 会话`
            : `${formatPercent(clamp01(src.share), 1)} · ${src.conversationCount} sess`,
          tone: src.mode === 'teamwork' ? 'warn' : undefined,
          separated: srcIdx === 0,
        });
      });
    }
    return {
      title: m.displayName || m.modelId,
      rows,
    };
  }

  // 4. Projected spend basis & token projection
  if (tipKey === 'projected') {
    const period = getPeriodSummary(payload, activePeriodKey);
    if (
      period.projectedCostUSD === null ||
      !Number.isFinite(period.projectedCostUSD) ||
      period.projectedCostUSD <= 0
    ) {
      return null;
    }
    const isRunRate = period.projectionIsRunRate === true;
    const rows: HoverTipRow[] = [
      {
        label: zh ? '预计花费' : 'Projected spend',
        value: formatMoneyCompact(period.projectedCostUSD, currency, cnyRate),
      },
    ];
    if (
      typeof period.projectedTokens === 'number' &&
      Number.isFinite(period.projectedTokens) &&
      period.projectedTokens > 0
    ) {
      rows.push({
        label: zh ? '预计 Tokens' : 'Projected tokens',
        value: `~${formatCompactTokens(period.projectedTokens)}`,
      });
    }
    const tipNote = isRunRate
      ? activePeriodKey === 'month'
        ? zh
          ? '按本周期日均消耗推算。'
          : 'Extrapolated from current daily pace.'
        : zh
          ? '本周有效配额样本尚不足，暂按本周期日均消耗推算。'
          : 'Not enough weekly quota samples yet; extrapolated from current daily pace.'
      : zh
        ? '结合多点斜率与历史周期先验推算用满 100% 周额度时的大致总量，仅供体感参考。'
        : 'Calibrated from active-cycle slope and prior-cycle history assuming 100% weekly quota usage.';
    return {
      title: isRunRate
        ? zh
          ? '按当前节奏预计'
          : 'Projected at current pace'
        : zh
          ? '满额预计用量'
          : 'Projected full-limit usage',
      rows,
      note: tipNote,
    };
  }

  // 5. Focused session output speed breakdown
  if (tipKey === 'speed') {
    const { speed } = resolveFocusedOutputSpeed(payload, state.selectedSessionId);
    if (!speed || speed.displayTokPerSec === null || !Number.isFinite(speed.displayTokPerSec)) {
      return null;
    }
    const approxPrefix = speed.isExact ? '' : '~';
    const rows: HoverTipRow[] = [];
    if (speed.recent5mTokPerSec !== null && Number.isFinite(speed.recent5mTokPerSec)) {
      rows.push({
        label: zh ? '近 5 分钟均值' : 'Last 5 min avg',
        value: `${approxPrefix}${safeRoundedSpeed(speed.recent5mTokPerSec).toLocaleString('en-US')} tok/s`,
      });
    }
    if (speed.sessionTokPerSec !== null && Number.isFinite(speed.sessionTokPerSec)) {
      const replyCount = Math.max(speed.samples.length, Math.round(safeFinite(speed.replyCount)));
      rows.push({
        label: zh ? '本会话均值' : 'Session avg',
        value: `${approxPrefix}${safeRoundedSpeed(speed.sessionTokPerSec).toLocaleString('en-US')} tok/s · ${replyCount}`,
      });
    }
    const ttftStr = speed.isExact ? formatTtftMs(speed.averageTtftMs) : null;
    if (ttftStr) {
      rows.push({
        label: zh ? '平均首字延迟 (TTFT)' : 'Mean TTFT',
        value: ttftStr,
      });
    }
    return {
      title: speed.isExact
        ? zh
          ? '流式输出速度'
          : 'Streaming output speed'
        : zh
          ? '近似输出速度'
          : 'Approximate output speed',
      rows,
      note: speed.isExact
        ? zh
          ? '基于当前会话本地 DB 真实流式生成耗时加权计算（含思考 Token）。点击右侧图表可切换散点热力图。'
          : 'Weighted from this session’s local DB streaming durations (including thinking tokens). Click the chart to toggle dot plot.'
        : zh
          ? '按当前会话相邻回复时间间隔估算。点击右侧图表可在「折线图」与「回复散点热力图」间切换。'
          : 'Estimated from inter-reply intervals in this session. Click the chart to toggle between sparkline and dot plot.',
    };
  }

  // 6. Focused session routing anomaly hover summary
  if (tipKey === 'routing:focus') {
    const { session: sel } = resolveFocusedSession(payload, state.selectedSessionId);
    const health = resolveVisibleRoutingHealth(
      sel?.routingHealth,
      sel?.conversationId,
      payload.preferences,
      state.localReadRoutingEventKeys,
    );
    if (!sel || !health || health.status === 'ok') {
      return null;
    }
    const rows: HoverTipRow[] = [];
    if (health.hardCount > 0) {
      rows.push({
        label: zh ? '确认异常' : 'Confirmed',
        value: zh ? `${health.hardCount} 次` : `${health.hardCount}`,
        tone: 'crit',
      });
    }
    if (health.suspectedCount > 0) {
      rows.push({
        label: zh ? '疑似降级' : 'Suspected',
        value: zh ? `${health.suspectedCount} 次` : `${health.suspectedCount}`,
        tone: 'warn',
      });
    }
    if (health.switchCount > 0) {
      rows.push({
        label: zh ? '切换模型' : 'Model switches',
        value: zh ? `${health.switchCount} 次` : `${health.switchCount}`,
      });
    }
    if (health.latestAnomaly) {
      const ev = health.latestAnomaly;
      const summary = zh ? ev.summaryZh : ev.summaryEn;
      const detail = zh ? ev.detailZh : ev.detailEn;
      rows.push({
        label: zh ? `最近一次 (#${ev.turnIndex})` : `Latest (#${ev.turnIndex})`,
        value: routingEventBadgeLabel(ev, zh),
        tone: ev.severity === 'hard' ? 'crit' : 'warn',
        separated: true,
        subtitle: detail ? `${summary}\n${detail}` : summary,
        subtitleTone: ev.severity === 'suspected' ? 'warn' : 'muted',
      });
    }
    return {
      title: zh ? '模型状态' : 'Model status',
      rows,
      note: zh ? '点击展开异常请求并标为已读' : 'Click to view & mark as read',
    };
  }

  return null;
}

export function renderTipBubble(tip: HoverTipSpec): string {
  const titleHtml = tip.title
    ? `<div class="aum-tip-title">${escapeHtml(tip.title)}</div>`
    : '';
  const rowsHtml =
    tip.rows.length > 0
      ? `<div class="aum-tip-rows">${tip.rows
          .map((row, idx) => {
            const sepCls = idx > 0 && row.separated ? ' is-separated' : '';
            const dotHtml = row.dot
              ? `<span class="aum-tip-dot dot-${row.dot}"></span>`
              : '';
            const toneCls = row.tone ? ` tone-${row.tone}` : '';
            const subHtml = row.subtitle
              ? `<div class="aum-tip-sub${row.subtitleTone === 'warn' ? ' tone-warn' : ''}">${escapeHtml(row.subtitle)}</div>`
              : '';
            return `<div class="aum-tip-row-wrap${sepCls}">
              <div class="aum-tip-row">
                <span class="aum-tip-label">${dotHtml}<span>${escapeHtml(row.label)}</span></span>
                <span class="aum-tip-val mono${toneCls}">${escapeHtml(row.value)}</span>
              </div>
              ${subHtml}
            </div>`;
          })
          .join('')}</div>`
      : '';
  const noteHtml = tip.note
    ? `<div class="aum-tip-note">${escapeHtml(tip.note)}</div>`
    : '';
  return `<div class="aum-tip-bubble" role="tooltip">${titleHtml}${rowsHtml}${noteHtml}</div>`;
}
