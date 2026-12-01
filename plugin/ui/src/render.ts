import {
  clamp01,
  escapeHtml,
  formatCompactTokens,
  formatCountdown,
  formatDuration,
  formatMoney,
  formatMoneyCompact,
  formatMultiplier,
  formatPercent,
  formatRelativeTime,
  normalizeStage1Reason,
  safeFinite,
} from './format';
import type {
  AuditWindowKey,
  CollapsibleSectionId,
  Currency,
  DailyTrendPointPayload,
  DashboardPayload,
  Language,
  ModelBreakdownPayload,
  PeriodKey,
  PeriodSummaryPayload,
  QuotaBucketPayload,
  SafetyAuditWindowPayload,
  SessionUsagePayload,
  UIState,
} from './types';

export const WIDE_BREAKPOINT_PX = 680;

/**
 * Exact match for `BrandMarkView` + `FourPointStarShape` in `Theme.swift`:
 * Pre-baked +30° clockwise rotated `r * 0.14` quadratic Bezier 4-point star,
 * filled with `#7AB8FF → #4F8CFF → #7361FA` linear gradient.
 */
function renderBrandMark(gradId: string): string {
  return `<svg class="brand-icon" viewBox="0 0 24 24" fill="none" aria-hidden="true"><defs><linearGradient id="${gradId}" x1="3.5" y1="3.3" x2="20.5" y2="20.7" gradientUnits="userSpaceOnUse"><stop offset="0%" stop-color="#7AB8FF"/><stop offset="52%" stop-color="#4F8CFF"/><stop offset="100%" stop-color="#7361FA"/></linearGradient></defs><path d="M17 3.34Q13.91 11.49 20.66 17Q12.51 13.91 7 20.66Q10.09 12.51 3.34 7Q11.49 10.09 17 3.34Z" fill="url(#${gradId})"/></svg>`;
}

/** SF Symbol `arrow.clockwise` */
const REFRESH_SVG = `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M13.5 8a5.5 5.5 0 1 1-1.4-3.65"/><path d="M13.5 2.5v2.6h-2.6"/></svg>`;

/** SF Symbol `chevron.forward.square` (used in `QuietNoticeRow` terminal prompt) */
const TERMINAL_SVG = `<svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="2.5" width="12" height="11" rx="2.5"/><path d="M5.5 6l2.2 2-2.2 2"/><path d="M8.8 10h2"/></svg>`;

/** SF Symbol `doc.on.doc` / `checkmark` */
const COPY_SVG = `<svg width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="5.5" y="5.5" width="8" height="8.5" rx="1.6"/><path d="M3.5 10.5H3a1.5 1.5 0 0 1-1.5-1.5V3.5A1.5 1.5 0 0 1 3 2h5.5A1.5 1.5 0 0 1 10 3.5v.5"/></svg>`;
const CHECK_SVG = `<svg width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 8.5l3.2 3.2L13 4.8"/></svg>`;

/** SF Symbol `slider.horizontal.3` (matches macOS Footer settings icon) */
const SLIDERS_SVG = `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" aria-hidden="true"><path d="M2 4h7M11.5 4H14"/><circle cx="10" cy="4" r="1.4"/><path d="M2 8h2.5M7.5 8H14"/><circle cx="6" cy="8" r="1.4"/><path d="M2 12h8M12.5 12H14"/><circle cx="11" cy="12" r="1.4"/></svg>`;

/** SF Symbol `magnifyingglass` */
const SEARCH_SVG = `<svg class="search-icon" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true"><circle cx="7" cy="7" r="4.5"/><path d="M10.5 10.5L14 14"/></svg>`;

function renderChevron(collapsed: boolean): string {
  return `<svg class="chevron${collapsed ? ' is-collapsed' : ''}" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 4.5L6 8l3.5-3.5"/></svg>`;
}

/** Matches `LimitsSectionView.swift` unused group chevron (`0deg` down collapsed -> `180deg` up expanded) */
function renderGroupChevron(expanded: boolean): string {
  return `<svg class="chevron${expanded ? ' is-flipped' : ''}" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 4.5L6 8l3.5-3.5"/></svg>`;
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

const PERIOD_ORDER: PeriodKey[] = ['5h', 'today', 'week', 'month', 'all'];
const AUDIT_WINDOW_ORDER: AuditWindowKey[] = ['5h', 'today', 'week'];

export function createInitialUIState(viewportWidth = 400): UIState {
  return {
    period: 'today',
    auditWindow: 'today',
    sessionQuery: '',
    sessionsExpanded: false,
    collapsedSections: new Set<CollapsibleSectionId>(),
    expandedUnusedQuotaGroups: new Set<string>(),
    isLoading: true,
    isRefreshing: false,
    isSavingPref: false,
    copiedHint: false,
    errorMessage: null,
    viewportWidth,
  };
}

export function renderLoading(language: Language = 'zh'): string {
  const zh = language === 'zh';
  return `<div class="shell state-shell" data-view="loading">
    <div class="state-title">
      ${renderBrandMark('aumGradLoad')}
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

function periodShortLabel(key: PeriodKey, zh: boolean, billingDay: number): string {
  switch (key) {
    case '5h':
      return '5h';
    case 'today':
      return zh ? '今日' : 'Today';
    case 'week':
      return zh ? '本周' : 'Week';
    case 'month':
      return zh ? (billingDay > 0 ? '本月周期' : '本月') : billingDay > 0 ? 'Cycle' : 'Month';
    case 'all':
      return zh ? '全部' : 'All';
  }
}

function auditWindowLabel(key: AuditWindowKey, zh: boolean): string {
  switch (key) {
    case '5h':
      return '5h';
    case 'today':
      return zh ? '今日' : 'Today';
    case 'week':
      return zh ? '本周' : 'Week';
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

function getAuditWindow(
  payload: DashboardPayload,
  key: AuditWindowKey,
): SafetyAuditWindowPayload {
  return (
    payload.safetyAudit.windows[key] ??
    payload.safetyAudit.windows[payload.safetyAudit.selectedWindow] ??
    payload.safetyAudit.windows.today
  );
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
        <span class="lvl-${pctLevel}" style="font-weight:600">${usedPct}%</span>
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
              ? `<div class="quota-list" style="margin-top:6px">${group.buckets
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
                      ? `<span class="subtle" style="font-weight:400;font-size:10.5px">${escapeHtml(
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

function renderSafetyAuditSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  if (!payload.safetyAudit.shouldDisplay) {
    return '';
  }
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const win = getAuditWindow(payload, state.auditWindow);

  const switcherHtml = `<div class="seg" role="tablist" aria-label="${escapeHtml(
    zh ? '审查时间窗口' : 'Safety audit window',
  )}">${AUDIT_WINDOW_ORDER.map(
    (k) =>
      `<button type="button" class="seg-btn${k === state.auditWindow ? ' active' : ''}" data-action="set-audit-window" data-audit-window="${k}" aria-pressed="${k === state.auditWindow}">${escapeHtml(
        auditWindowLabel(k, zh),
      )}</button>`,
  ).join('')}</div>`;

  const rate429Count = Math.max(0, Math.round(safeFinite(win.rateLimit429Count)));
  const fallbackCount = Math.max(0, Math.round(safeFinite(win.stage3ParentFallbackCalls)));
  const s3Calls = Math.max(0, Math.round(safeFinite(win.stage3Calls)));
  const s2Calls = Math.max(0, Math.round(safeFinite(win.stage2Calls)));
  const s3FP = Math.max(0, Math.round(safeFinite(win.stage3FalsePositives)));
  const fpRate = s3Calls > 0 ? s3FP / s3Calls : 0;
  const s3AvgChars = Math.max(0, Math.round(safeFinite(win.stage3AvgChars)));
  const blockedSeconds = Math.max(0, safeFinite(win.totalBlockedSeconds));
  const blocked = formatDuration(blockedSeconds, lang);

  const hiddenShare = clamp01(win.hiddenShare);
  const sharePctInt = Math.round(hiddenShare * 100);
  const hasMultiplier =
    win.burnMultiplier !== null && Number.isFinite(win.burnMultiplier);
  const multiplierNum = hasMultiplier ? (win.burnMultiplier as number) : 1;

  const sevLevel: LevelKey =
    rate429Count > 0 ||
    fallbackCount > 0 ||
    hiddenShare >= 0.35 ||
    (hasMultiplier && multiplierNum >= 1.5)
      ? 'crit'
      : hiddenShare >= 0.15 || s3Calls > 0 || (hasMultiplier && multiplierNum >= 1.2)
        ? 'warn'
        : 'safe';

  const multClass = !hasMultiplier ? 'muted' : `lvl-${sevLevel}`;
  const dotClass =
    sevLevel === 'crit'
      ? 'live-dot live-dot-danger'
      : sevLevel === 'warn'
        ? 'live-dot live-dot-warn'
        : 'live-dot';

  const alert429 =
    rate429Count > 0
      ? `<span class="pill pill-danger mono"><span class="live-dot live-dot-danger"></span>429×${rate429Count}</span>`
      : '';

  const reasons = (win.topStage1Reasons ?? [])
    .map(normalizeStage1Reason)
    .filter((r) => r.reason.length > 0)
    .slice(0, 4);

  const reasonsHtml =
    reasons.length > 0
      ? `<div class="reason-list">${reasons
          .map(
            (r) =>
              `<span class="pill tabular">${escapeHtml(r.reason)}${
                r.count !== null ? ` ×${Math.round(r.count)}` : ''
              }</span>`,
          )
          .join('')}</div>`
      : '';

  const collapsed = isSectionCollapsed(state, 'safety-audit');
  const collapsedInlineSummary = collapsed
    ? `<span class="collapsed-summary mono">
        <span class="${dotClass}"></span>
        <span class="${multClass}" style="font-weight:600">${escapeHtml(
          formatMultiplier(win.burnMultiplier),
        )}</span>
        <span class="subtle">·</span>
        <span class="${rate429Count > 0 ? 'lvl-crit' : 'subtle'}">${escapeHtml(
          rate429Count > 0
            ? `429×${rate429Count}`
            : s3Calls > 0
              ? zh
                ? `${s3Calls}次`
                : `${s3Calls}x`
              : zh
                ? `S2 ${s2Calls}次`
                : `S2 ${s2Calls}`,
        )}</span>
      </span>`
    : '';

  const leftFoot =
    s3Calls > 0
      ? zh
        ? `S3 ${s3Calls}次 · 误报 ${escapeHtml(formatPercent(fpRate, 0))} · 均 ${escapeHtml(
            formatCompactTokens(s3AvgChars),
          )}`
        : `S3 ${s3Calls} · ${escapeHtml(formatPercent(fpRate, 0))} FP · avg ${escapeHtml(
            formatCompactTokens(s3AvgChars),
          )}`
      : zh
        ? `S2 预检 ${s2Calls}次`
        : `S2 ${s2Calls} checks`;

  const hasEscalationAlert = rate429Count > 0 || fallbackCount > 0;
  const rightFoot = `~${escapeHtml(formatCompactTokens(win.estimatedInputTokens))} tok${
    !hasEscalationAlert && blockedSeconds >= 1 ? ` · ${escapeHtml(blocked)}` : ''
  }`;

  const alertLineText =
    rate429Count > 0
      ? zh
        ? `触发 ${rate429Count} 次 429 强制升级 S3`
        : `${rate429Count} HTTP 429 fallback escalations`
      : zh
        ? `S2 异常触发 ${fallbackCount} 次强制升级 S3`
        : `${fallbackCount} S2 failure fallback escalations`;

  const alertRowHtml = hasEscalationAlert
    ? `<div class="audit-alert-row">
        <span class="audit-alert-left">
          <span class="live-dot live-dot-danger"></span>
          <span class="truncate">${escapeHtml(alertLineText)}</span>
        </span>
        ${blockedSeconds >= 1 ? `<span class="mono">${escapeHtml(blocked)}</span>` : ''}
      </div>`
    : '';

  const visiblePct = ((1 - hiddenShare) * 100).toFixed(1);
  const hiddenPct = (hiddenShare * 100).toFixed(1);
  const costStr = `+${formatMoney(win.estimatedExtraCostUSD, currency, cnyRate)}`;

  const expandedBody = collapsed
    ? ''
    : `<div class="audit-hero">
      <div class="audit-left">
        <span class="audit-label">${escapeHtml(zh ? '额外消耗' : 'Extra burn')}</span>
        <button type="button" class="audit-cost-btn mono" data-action="toggle-currency" title="${escapeHtml(
          zh ? '点击切换货币单位' : 'Click to toggle currency',
        )}">${escapeHtml(
          zh ? `${costStr} · 占 ${sharePctInt}%` : `${costStr} · ${sharePctInt}%`,
        )}</button>
      </div>
      <span class="${multClass} mono" style="font-size:12.5px;font-weight:600">${escapeHtml(
        formatMultiplier(win.burnMultiplier),
      )}</span>
    </div>
    <div class="dual-bar-track" role="img" aria-label="${escapeHtml(
      zh ? `后台审查消耗占比 ${sharePctInt}%` : `Safety audit share ${sharePctInt}%`,
    )}">
      ${hiddenShare < 0.995 ? `<div class="dual-bar-visible" style="width:${visiblePct}%"></div>` : ''}
      ${hiddenShare > 0.002 ? `<div class="dual-bar-hidden bar-lvl-${sevLevel}" style="width:${hiddenPct}%"></div>` : ''}
    </div>
    <div class="audit-foot mono">
      <span class="truncate">${leftFoot}</span>
      <span style="flex:none">${rightFoot}</span>
    </div>
    ${alertRowHtml}
    ${reasonsHtml}`;

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="safety-audit">
    <div class="section-head">
      <button type="button" class="section-toggle" data-action="toggle-section" data-section-id="safety-audit" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '后台审查损耗' : 'Safety audit')}</span>
          ${renderChevron(collapsed)}
          ${!collapsed ? alert429 : ''}
        </span>
      </button>
      <div class="section-head-right">
        ${collapsedInlineSummary}
        ${switcherHtml}
      </div>
    </div>
    ${expandedBody}
  </section>`;
}

/** Exact match for `MiniBarsView` in `Theme.swift` (14 slim bars, rightmost bar = accent blue) */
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
      const pxHeight = hasActivity ? Math.max(3, Math.round(ratio * 30)) : 2;
      const cls = isToday
        ? 'mini-bar today'
        : hasActivity
          ? 'mini-bar'
          : 'mini-bar zero';
      const tip = `${p.dayKey} · ${formatCompactTokens(tokens)} tok · ${formatMoney(
        cost,
        currency,
        cnyRate,
      )}`;
      return `<div class="mini-bar-col" title="${escapeHtml(
        tip,
      )}"><div class="${cls}" style="height:${pxHeight}px"></div></div>`;
    })
    .join('');

  return `<div class="mini-bars" role="img" aria-label="${escapeHtml(
    zh ? `近 ${slice.length} 天用量柱状图` : `${slice.length}-day usage bar chart`,
  )}">${barsHtml}</div>`;
}

function renderModelBreakdownList(
  models: ModelBreakdownPayload[],
  currency: Currency,
  cnyRate: number,
  lang: Language,
): string {
  const zh = lang === 'zh';
  if (!models || models.length === 0) {
    return `<div class="empty-note">${escapeHtml(zh ? '当前周期暂无模型消耗记录' : 'No model usage in this period')}</div>`;
  }
  return `<div class="model-list">${models
    .map((m) => {
      const share = clamp01(m.share);
      const costText = m.isUnpriced
        ? zh
          ? '未定价'
          : 'Unpriced'
        : formatMoney(m.costUSD, currency, cnyRate);
      return `<div class="model-row">
        <div class="model-top">
          <span class="model-name truncate" title="${escapeHtml(m.modelId)}">${escapeHtml(
            m.displayName || m.modelId,
          )}</span>
          <span class="model-meta tabular">
            <span class="subtle">${escapeHtml(formatCompactTokens(m.totalTokens))}</span>
            <span class="subtle">${escapeHtml(formatPercent(share, 0))}</span>
            <span class="model-cost">${escapeHtml(costText)}</span>
          </span>
        </div>
        <div class="model-bar-track">
          <div class="model-bar-fill" style="width:${(share * 100).toFixed(1)}%"></div>
        </div>
      </div>`;
    })
    .join('')}</div>`;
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
  const billingDay = payload.preferences.billingDay;
  const period = getPeriodSummary(payload, state.period);
  const todaySummary = getPeriodSummary(payload, 'today');
  const models = payload.modelsByPeriod[state.period] ?? [];

  const rangeText = zh ? period.periodRangeZh : period.periodRangeEn;
  const switcherHtml = `<div class="seg seg-full" role="tablist" aria-label="${escapeHtml(
    zh ? '统计周期' : 'Spend period',
  )}">${PERIOD_ORDER.map(
    (k) =>
      `<button type="button" class="seg-btn${k === state.period ? ' active' : ''}" data-action="set-period" data-period="${k}" aria-pressed="${k === state.period}">${escapeHtml(
        periodShortLabel(k, zh, billingDay),
      )}</button>`,
  ).join('')}</div>`;

  const hasProjected =
    period.projectedCostUSD !== null &&
    Number.isFinite(period.projectedCostUSD) &&
    period.projectedCostUSD > 0;
  const projectedHtml = hasProjected
    ? `<button type="button" class="hero-proj-btn mono" data-action="toggle-currency">${escapeHtml(
        zh
          ? `预计 ${formatMoneyCompact(period.projectedCostUSD as number, currency, cnyRate)}`
          : `→ ${formatMoneyCompact(period.projectedCostUSD as number, currency, cnyRate)}`,
      )}</button>`
    : '';

  const elapsedDays = Math.max(0, Math.round(safeFinite(period.elapsedDays)));
  const totalDays = Math.max(0, Math.round(safeFinite(period.totalDays)));
  let subLineText = '';
  if (state.period === 'today') {
    subLineText = zh ? '当天' : 'Today';
  } else if (state.period === '5h') {
    subLineText = zh ? '近 5 小时窗口' : 'Rolling 5-hour window';
  } else if (elapsedDays >= 1 && totalDays >= elapsedDays && (state.period === 'week' || state.period === 'month')) {
    const dayStr = zh ? `第 ${elapsedDays} / ${totalDays} 天` : `Day ${elapsedDays} of ${totalDays}`;
    if (hasProjected) {
      const leftUSD = Math.max(0, (period.projectedCostUSD as number) - safeFinite(period.estimatedCostUSD));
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
      ? `<div class="lvl-warn" style="font-size:10.5px;margin-top:3px">${escapeHtml(
          zh
            ? `含未定价模型：${period.unpricedModels.join(', ')}`
            : `Includes unpriced: ${period.unpricedModels.join(', ')}`,
        )}</div>`
      : '';

  const spendCollapsed = isSectionCollapsed(state, 'spend');
  const modelsCollapsed = isSectionCollapsed(state, 'models');
  const periodLabel = periodShortLabel(state.period, zh, billingDay);
  const spendRightMetaHtml = spendCollapsed
    ? `<span class="collapsed-summary mono">
        <span class="subtle">${escapeHtml(periodLabel)}</span>
        <strong style="color:var(--color-text-primary)">${escapeHtml(
          formatMoney(period.estimatedCostUSD, currency, cnyRate),
        )}</strong>
        <span class="subtle">· ${escapeHtml(formatPercent(period.cacheHitRate, 1))}</span>
      </span>`
    : `<span class="section-meta mono">${escapeHtml(rangeText)}</span>`;

  const inlineModelsBlock = includeModels
    ? `<div class="sub-section-head">
        <button type="button" class="sub-section-toggle" data-action="toggle-section" data-section-id="models" aria-expanded="${!modelsCollapsed}">
          <span class="section-title">
            <span>${escapeHtml(zh ? '按模型拆解' : 'Model Breakdown')}</span>
            ${renderChevron(modelsCollapsed)}
          </span>
          <span class="section-meta mono">${models.length}</span>
        </button>
        ${!modelsCollapsed ? `<div style="margin-top:6px">${renderModelBreakdownList(models, currency, cnyRate, lang)}</div>` : ''}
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
          <button type="button" class="hero-amount-btn mono" data-action="toggle-currency" title="${escapeHtml(
            zh ? '点击切换货币单位' : 'Click to toggle currency',
          )}">${escapeHtml(
            formatMoney(period.estimatedCostUSD, currency, cnyRate),
          )}</button>
          ${projectedHtml}
        </div>
        ${unpricedHtml || `<div class="hero-sub mono">${escapeHtml(subLineText)}</div>`}
      </div>
      ${renderMiniBars(payload.dailyTrend, currency, cnyRate, lang)}
    </div>
    <div class="metric-strip mono">
      <span class="metric-pair">
        <span class="subtle" style="font-family:var(--font-sans)">${escapeHtml(
          zh ? '总 Tokens' : 'Tokens',
        )}</span>
        <strong style="font-weight:500">${escapeHtml(formatCompactTokens(period.totalTokens))}</strong>
      </span>
      <span class="metric-pair">
        <span class="subtle" style="font-family:var(--font-sans)">${escapeHtml(
          zh ? '请求' : 'Requests',
        )}</span>
        <strong style="font-weight:500">${Math.max(0, Math.round(safeFinite(period.requestCount)))}</strong>
      </span>
      <span class="metric-pair">
        <span class="subtle" style="font-family:var(--font-sans)">${escapeHtml(
          zh ? '今日' : 'Today',
        )}</span>
        <strong style="font-weight:500">${escapeHtml(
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

function renderStandaloneModelsSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const collapsed = isSectionCollapsed(state, 'models');
  const models = payload.modelsByPeriod[state.period] ?? [];
  const periodLabel = periodShortLabel(
    state.period,
    zh,
    payload.preferences.billingDay,
  );
  const topModel = models[0];
  const metaHtml =
    collapsed && topModel
      ? `<span class="collapsed-summary tabular truncate" style="max-width:180px">${escapeHtml(
          topModel.displayName || topModel.modelId,
        )} · ${models.length}</span>`
      : `<span class="section-meta tabular">${escapeHtml(periodLabel)} · ${models.length}</span>`;

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="models">
    <div class="section-head">
      <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="models" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '按模型拆解' : 'Model Breakdown')}</span>
          ${renderChevron(collapsed)}
        </span>
        ${metaHtml}
      </button>
    </div>
    ${
      collapsed
        ? ''
        : renderModelBreakdownList(
            models,
            payload.preferences.currency,
            payload.preferences.cnyRate,
            lang,
          )
    }
  </section>`;
}

function orderedSessions(payload: DashboardPayload): SessionUsagePayload[] {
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

export function filterSessions(
  payload: DashboardPayload,
  query: string,
): SessionUsagePayload[] {
  const all = orderedSessions(payload);
  const q = query.trim().toLowerCase();
  if (!q) {
    return all;
  }
  return all.filter((s) => {
    const haystack = [
      s.title,
      s.displayModel,
      s.primaryModel,
      s.shortId,
      s.conversationId,
    ]
      .join(' ')
      .toLowerCase();
    return haystack.includes(q);
  });
}

function renderNarrowSessionsSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const all = orderedSessions(payload);
  const activeId = payload.activeSession?.conversationId ?? null;

  const collapsed = isSectionCollapsed(state, 'sessions');
  const firstSession = all[0] ?? null;

  if (all.length === 0) {
    return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="sessions">
      <div class="section-head">
        <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="sessions" aria-expanded="${!collapsed}">
          <span class="section-title">
            <span>${escapeHtml(zh ? '近期会话' : 'Recent sessions')}</span>
            ${renderChevron(collapsed)}
          </span>
          <span class="section-meta tabular">0</span>
        </button>
      </div>
      ${collapsed ? '' : `<div class="empty-note">${escapeHtml(zh ? '暂无本地会话记录' : 'No local sessions found')}</div>`}
    </section>`;
  }

  const recentLimit = 8;
  const visible = state.sessionsExpanded ? all.slice(0, recentLimit) : all.slice(0, 1);
  const totalRecent = Math.min(all.length, recentLimit);

  const itemsHtml = visible
    .map((s) => {
      const isActive = activeId !== null && s.conversationId === activeId;
      const badge = isActive
        ? `<span class="pill pill-info">${escapeHtml(zh ? '当前' : 'Active')}</span>`
        : '';
      const dot = s.isRunning ? '<span class="live-dot"></span>' : '';
      const title = s.title?.trim() || s.shortId || s.conversationId;
      return `<div class="session-item">
        <div class="session-top">
          <div class="session-title-wrap">
            ${dot}
            ${badge}
            <span class="session-title truncate" title="${escapeHtml(title)}">${escapeHtml(title)}</span>
          </div>
          <span class="tabular" style="font-weight:600;flex:none">${escapeHtml(
            formatMoney(s.estimatedCostUSD, currency, cnyRate),
          )}</span>
        </div>
        <div class="session-sub tabular">
          <span class="truncate">${escapeHtml(s.displayModel || s.primaryModel)} · ${escapeHtml(
            formatCompactTokens(s.totalTokens),
          )} · ${escapeHtml(zh ? '命中' : 'hit')} ${escapeHtml(
            formatPercent(s.cacheHitRate, 0),
          )}</span>
          <span style="flex:none">${escapeHtml(formatRelativeTime(s.lastUpdatedAt, lang))}</span>
        </div>
      </div>`;
    })
    .join('');

  const toggleBtn =
    totalRecent > 1
      ? `<button type="button" class="expand-btn" data-action="toggle-sessions">${escapeHtml(
          state.sessionsExpanded
            ? zh
              ? '收起近期会话'
              : 'Collapse recent sessions'
            : zh
              ? `展开最近 ${totalRecent} 条会话明细`
              : `Show ${totalRecent} recent sessions`,
        )}</button>`
      : '';

  const collapsedMeta =
    collapsed && firstSession
      ? `<span class="collapsed-summary tabular">
          <strong style="color:var(--color-text-primary)">${escapeHtml(
            formatMoney(firstSession.estimatedCostUSD, currency, cnyRate),
          )}</strong>
          <span class="subtle">· ${all.length}</span>
        </span>`
      : `<span class="section-meta tabular">${all.length}</span>`;

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="sessions">
    <div class="section-head">
      <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="sessions" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '近期会话' : 'Recent sessions')}</span>
          ${renderChevron(collapsed)}
        </span>
        ${collapsedMeta}
      </button>
    </div>
    ${collapsed ? '' : `${itemsHtml}${toggleBtn}`}
  </section>`;
}

export function renderSessionsTableBody(
  payload: DashboardPayload,
  query: string,
): { tbodyHtml: string; countText: string } {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const allCount = orderedSessions(payload).length;
  const filtered = filterSessions(payload, query);
  const activeId = payload.activeSession?.conversationId ?? null;

  const countText =
    query.trim().length > 0
      ? `${filtered.length} / ${allCount}`
      : `${allCount}`;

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
      tbodyHtml: `<tr><td colspan="6" class="empty-note">${escapeHtml(emptyMsg)}</td></tr>`,
      countText,
    };
  }

  const rowsHtml = filtered
    .slice(0, 40)
    .map((s) => {
      const isActive = activeId !== null && s.conversationId === activeId;
      const title = s.title?.trim() || s.shortId || s.conversationId;
      const subagentBadge =
        safeFinite(s.subagentCount) > 0
          ? `<span class="pill tabular">+${Math.round(safeFinite(s.subagentCount))}</span>`
          : '';
      return `<tr>
        <td>
          <div class="session-title-wrap">
            ${s.isRunning ? '<span class="live-dot"></span>' : ''}
            ${isActive ? `<span class="pill pill-info">${escapeHtml(zh ? '当前' : 'Active')}</span>` : ''}
            <span class="session-title truncate" title="${escapeHtml(title)}">${escapeHtml(title)}</span>
            ${subagentBadge}
          </div>
          <div class="subtle mono" style="font-size:10px">${escapeHtml(s.shortId)} · ${Math.max(
            0,
            Math.round(safeFinite(s.turnCount)),
          )} ${escapeHtml(zh ? '轮' : 'turns')}</div>
        </td>
        <td class="truncate muted" title="${escapeHtml(s.primaryModel)}">${escapeHtml(
          s.displayModel || s.primaryModel,
        )}</td>
        <td class="num tabular">${escapeHtml(formatCompactTokens(s.totalTokens))}</td>
        <td class="num tabular muted">${escapeHtml(formatPercent(s.cacheHitRate, 0))}</td>
        <td class="num tabular" style="font-weight:600">${escapeHtml(
          formatMoney(s.estimatedCostUSD, currency, cnyRate),
        )}</td>
        <td class="num tabular subtle">${escapeHtml(
          formatRelativeTime(s.lastUpdatedAt, lang),
        )}</td>
      </tr>`;
    })
    .join('');

  return { tbodyHtml: rowsHtml, countText };
}

function renderWideSessionsSection(
  payload: DashboardPayload,
  state: UIState,
): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const collapsed = isSectionCollapsed(state, 'sessions');
  const currency = payload.preferences.currency;
  const cnyRate = payload.preferences.cnyRate;
  const { tbodyHtml, countText } = renderSessionsTableBody(
    payload,
    state.sessionQuery,
  );
  const topSession = orderedSessions(payload)[0] ?? null;
  const metaHtml =
    collapsed && topSession
      ? `<span class="collapsed-summary tabular">
          <strong style="color:var(--color-text-primary)">${escapeHtml(
            formatMoney(topSession.estimatedCostUSD, currency, cnyRate),
          )}</strong>
          <span class="subtle">· ${escapeHtml(countText)}</span>
        </span>`
      : `<span class="section-meta tabular" data-sessions-count>${escapeHtml(countText)}</span>`;

  return `<section class="section${collapsed ? ' is-collapsed' : ''}" data-section="sessions-table">
    <div class="section-head">
      <button type="button" class="section-toggle section-toggle-full" data-action="toggle-section" data-section-id="sessions" aria-expanded="${!collapsed}">
        <span class="section-title">
          <span>${escapeHtml(zh ? '单会话估算明细' : 'Session Usage Breakdown')}</span>
          ${renderChevron(collapsed)}
        </span>
        ${metaHtml}
      </button>
    </div>
    ${
      collapsed
        ? ''
        : `<div class="search-row">
      <div class="search-wrap">
        ${SEARCH_SVG}
        <input
          type="search"
          class="search-input"
          data-session-search
          value="${escapeHtml(state.sessionQuery)}"
          placeholder="${escapeHtml(zh ? '按标题、模型或会话 ID 筛选…' : 'Filter by title, model, or ID…')}"
          aria-label="${escapeHtml(zh ? '筛选会话' : 'Filter sessions')}"
        />
      </div>
    </div>
    <table class="session-table">
      <colgroup>
        <col style="width:36%" />
        <col style="width:20%" />
        <col style="width:11%" />
        <col style="width:10%" />
        <col style="width:12%" />
        <col style="width:11%" />
      </colgroup>
      <thead>
        <tr>
          <th>${escapeHtml(zh ? '会话' : 'Session')}</th>
          <th>${escapeHtml(zh ? '主模型' : 'Model')}</th>
          <th class="num">Tokens</th>
          <th class="num">${escapeHtml(zh ? '缓存' : 'Cache')}</th>
          <th class="num">${escapeHtml(zh ? '估算费用' : 'Est. Cost')}</th>
          <th class="num">${escapeHtml(zh ? '更新' : 'Updated')}</th>
        </tr>
      </thead>
      <tbody data-sessions-table-body>${tbodyHtml}</tbody>
    </table>`
    }
  </section>`;
}

function renderTopBar(payload: DashboardPayload, state: UIState, isWide: boolean): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const currency = payload.preferences.currency;
  const quota = payload.officialQuota;
  const agents = payload.runningAgents;

  const planHtml = renderPlanTag(quota.planTier);

  const agentTip = zh
    ? `桌面端 ${Math.max(0, Math.round(safeFinite(agents.desktopCount)))} · CLI ${Math.max(
        0,
        Math.round(safeFinite(agents.cliCount)),
      )}`
    : `Desktop ${Math.max(0, Math.round(safeFinite(agents.desktopCount)))} · CLI ${Math.max(
        0,
        Math.round(safeFinite(agents.cliCount)),
      )}`;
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
      ? `<span class="subtle truncate" style="font-size:11px;max-width:180px" title="${escapeHtml(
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
      ${renderBrandMark('aumGradTop')}
      <span class="brand-title">${escapeHtml(zh ? 'Antigravity 用量' : 'Antigravity usage')}</span>
      ${planHtml}
      ${agentHtml}
      ${emailHtml}
    </div>
    <div class="topbar-controls">
      <span class="sync-age tabular${quota.hasSnapshot && quota.isStale ? ' stale' : ''}">${escapeHtml(
        syncedAge,
      )}</span>
      <button type="button" class="mini-btn${state.isRefreshing ? ' spinning' : ''}" data-action="refresh" ${
        state.isRefreshing ? 'disabled' : ''
      } title="${escapeHtml(zh ? '立即刷新' : 'Refresh')}">
        ${REFRESH_SVG}
        <span>${escapeHtml(zh ? '刷新' : 'Refresh')}</span>
      </button>
      <button type="button" class="mini-btn" data-action="toggle-language" ${
        state.isSavingPref ? 'disabled' : ''
      }>${lang === 'zh' ? 'EN' : '中'}</button>
      <button type="button" class="mini-btn mono" data-action="toggle-currency" ${
        state.isSavingPref ? 'disabled' : ''
      }>${currency === 'USD' ? '$ → ¥' : '¥ → $'}</button>
    </div>
  </header>`;
}

function renderFooter(payload: DashboardPayload, state: UIState): string {
  const lang = payload.preferences.language;
  const zh = lang === 'zh';
  const billingDay = Math.max(
    0,
    Math.min(28, Math.round(safeFinite(payload.preferences.billingDay, 0))),
  );

  const options: string[] = [
    `<option value="0"${billingDay === 0 ? ' selected' : ''}>${escapeHtml(
      zh ? '自然月' : 'Calendar month',
    )}</option>`,
  ];
  for (let d = 1; d <= 28; d += 1) {
    options.push(
      `<option value="${d}"${billingDay === d ? ' selected' : ''}>${escapeHtml(
        zh ? `每月 ${d} 日` : `Day ${d}`,
      )}</option>`,
    );
  }

  return `<footer class="footer">
    <label class="billing-control">
      ${SLIDERS_SVG}
      <span>${escapeHtml(zh ? '账单日' : 'Billing day')}</span>
      <select class="billing-select" data-action="set-billing-day" ${
        state.isSavingPref ? 'disabled' : ''
      }>${options.join('')}</select>
    </label>
    <span>${escapeHtml(
      zh
        ? '估算等值 API 费用 · 纯本地只读'
        : 'Estimated API-equivalent cost · Local read-only',
    )}</span>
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
  const auditWin = payload.safetyAudit.shouldDisplay
    ? getAuditWindow(payload, payload.safetyAudit.selectedWindow)
    : null;

  const primaryBucket = quota.buckets[0] ?? null;
  const secondaryBucket = quota.buckets[1] ?? null;

  const col1Title = zh ? '当前会话估算' : 'Active Session';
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

  const col3Title = zh ? '官方配额 / 审查倍率' : 'Quota / Audit Burn';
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
  const col3Detail =
    payload.safetyAudit.shouldDisplay && auditWin
      ? `${zh ? '审查倍率' : 'Audit'} ${formatMultiplier(auditWin.burnMultiplier)}${
          safeFinite(auditWin.rateLimit429Count) > 0
            ? ` · 429×${Math.round(safeFinite(auditWin.rateLimit429Count))}`
            : ''
        }`
      : `${zh ? '缓存命中' : 'Cache'} ${formatPercent(today.cacheHitRate, 0)}`;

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
        ${renderBrandMark('aumGradInline')}
        <span class="brand-title">${escapeHtml(zh ? 'Antigravity 用量' : 'Antigravity usage')}</span>
        ${renderPlanTag(quota.planTier)}
      </div>
      <button type="button" class="mini-btn${state.isRefreshing ? ' spinning' : ''}" data-action="refresh" ${
        state.isRefreshing ? 'disabled' : ''
      }>
        ${REFRESH_SVG}
        <span>${escapeHtml(zh ? '刷新' : 'Refresh')}</span>
      </button>
    </div>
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
      <span>${escapeHtml(
        zh ? '估算等值 API 费用 · 纯本地只读' : 'Estimated API-equivalent cost · Local read-only',
      )}</span>
      <span class="tabular">${escapeHtml(
        formatRelativeTime(payload.generatedAt, lang),
      )}</span>
    </div>
  </div>`;
}

export function renderDashboard(
  payload: DashboardPayload,
  state: UIState,
): string {
  if (payload.viewMode !== 'dashboard') {
    return renderInlineView(payload, state);
  }

  const isWide = state.viewportWidth >= WIDE_BREAKPOINT_PX;
  const errorHtml = state.errorMessage
    ? `<div class="error-bar"><span>${escapeHtml(state.errorMessage)}</span></div>`
    : '';

  if (isWide) {
    return `<div class="shell" data-view="dashboard-wide">
      ${renderTopBar(payload, state, true)}
      ${errorHtml}
      <main class="wide-grid">
        <div class="wide-col-left">
          ${renderQuotaSection(payload, state)}
          ${renderSafetyAuditSection(payload, state)}
          ${renderStandaloneModelsSection(payload, state)}
        </div>
        <div class="wide-col-right">
          ${renderSpendSection(payload, state, false)}
          ${renderWideSessionsSection(payload, state)}
        </div>
      </main>
      ${renderFooter(payload, state)}
    </div>`;
  }

  return `<div class="shell" data-view="dashboard-narrow">
    ${renderTopBar(payload, state, false)}
    ${errorHtml}
    <main>
      ${renderQuotaSection(payload, state)}
      ${renderSafetyAuditSection(payload, state)}
      ${renderSpendSection(payload, state, true)}
      ${renderNarrowSessionsSection(payload, state)}
    </main>
    ${renderFooter(payload, state)}
  </div>`;
}
