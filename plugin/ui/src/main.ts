import {
  App,
  applyDocumentTheme,
  applyHostStyleVariables,
} from '@modelcontextprotocol/ext-apps';
import type { McpUiHostContext } from '@modelcontextprotocol/ext-apps';
import {
  computeDropdownPlacement,
  findSelectedOptionIndex,
  getSelectOptionId,
  renderSelectMenu,
  resolveNextSelectIndex,
} from './dropdown';
import {
  WIDE_BREAKPOINT_PX,
  computeSessionRequestsCacheKey,
  computeSparklinePoints,
  computeSpeedDotPoints,
  createInitialUIState,
  filterSessions,
  findUniqueSessionByIdNeedle,
  formatDotSampleCaption,
  formatSparkSampleCaption,
  orderedSessions,
  renderAuxPickerList,
  renderDashboard,
  renderErrorState,
  renderLoading,
  renderOutputSpeedSection,
  renderSessionsTableBody,
  renderTipBubble,
  renderWideFocusSession,
  renderWideSessionRequests,
  resolveFocusedSession,
  resolveHoverTip,
  resolveSelectSpec,
  resolveVisibleRoutingHealth,
} from './render';
import type {
  AuxRequestListMode,
  CollapsibleSectionId,
  DashboardPayload,
  Language,
  PeriodKey,
  RequestFilterMode,
  RequestSortKey,
  SessionRequestsPayload,
  SessionSortKey,
  SessionUsagePayload,
  UIState,
} from './types';

const FALLBACK_FETCH_DELAY_MS = 600;
const ACTIVE_REFRESH_INTERVAL_MS = 5_000;
const IDLE_REFRESH_INTERVAL_MS = 15_000;
const RESUME_REFRESH_MIN_AGE_MS = 3_000;
const TOOL_CALL_TIMEOUT_MS = 12_000;
const TIP_ENTER_DELAY_MS = 140;
const TIP_WARM_WINDOW_MS = 600;
const TIP_GAP_PX = 7;
const TIP_MARGIN_PX = 10;

const COLLAPSIBLE_IDS = new Set<CollapsibleSectionId>([
  'quota',
  'output-speed',
  'spend',
  'models',
  'sessions',
]);

const SESSION_SORT_KEYS = new Set<SessionSortKey>([
  'updated',
  'cost',
  'tokens',
  'cache',
]);

const REQUEST_FILTER_MODES = new Set<RequestFilterMode>([
  'all',
  'top5',
  'compactions',
  'anomalies',
]);

const AUX_REQUEST_LIST_MODES = new Set<AuxRequestListMode>([
  'top5',
  'compactions',
  'anomalies',
]);

const REQUEST_SORT_KEYS = new Set<RequestSortKey>([
  'turn',
  'input',
  'cache',
  'output',
  'cost',
]);

function isCollapsibleSectionId(v: unknown): v is CollapsibleSectionId {
  return typeof v === 'string' && COLLAPSIBLE_IDS.has(v as CollapsibleSectionId);
}

function isSessionSortKey(v: unknown): v is SessionSortKey {
  return typeof v === 'string' && SESSION_SORT_KEYS.has(v as SessionSortKey);
}

function isRequestFilterMode(v: unknown): v is RequestFilterMode {
  return typeof v === 'string' && REQUEST_FILTER_MODES.has(v as RequestFilterMode);
}

function isAuxRequestListMode(v: unknown): v is AuxRequestListMode {
  return typeof v === 'string' && AUX_REQUEST_LIST_MODES.has(v as AuxRequestListMode);
}

function isRequestSortKey(v: unknown): v is RequestSortKey {
  return typeof v === 'string' && REQUEST_SORT_KEYS.has(v as RequestSortKey);
}

function isSessionRequestsPayload(value: unknown): value is SessionRequestsPayload {
  if (!value || typeof value !== 'object') {
    return false;
  }
  const obj = value as Record<string, unknown>;
  return (
    obj.schemaVersion === 1 &&
    typeof obj.conversationId === 'string' &&
    typeof obj.totalCount === 'number' &&
    Array.isArray(obj.requests)
  );
}

function isDashboardPayload(value: unknown): value is DashboardPayload {
  if (!value || typeof value !== 'object') {
    return false;
  }
  const obj = value as Record<string, unknown>;
  return (
    obj.schemaVersion === 1 &&
    typeof obj.viewMode === 'string' &&
    typeof obj.preferences === 'object' &&
    obj.preferences !== null &&
    typeof obj.periods === 'object' &&
    obj.periods !== null &&
    typeof obj.officialQuota === 'object' &&
    obj.officialQuota !== null
  );
}

function extractTextFromResult(result: { content?: unknown }): string {
  if (!Array.isArray(result.content)) {
    return '';
  }
  for (const block of result.content) {
    if (
      block &&
      typeof block === 'object' &&
      'type' in block &&
      (block as { type?: unknown }).type === 'text' &&
      'text' in block &&
      typeof (block as { text?: unknown }).text === 'string'
    ) {
      return (block as { text: string }).text;
    }
  }
  return '';
}

function isDashboardPeriodKey(v: unknown): v is 'month' | 'week' | 'today' {
  return v === 'month' || v === 'week' || v === 'today';
}

function normalizeDashboardPeriod(v: unknown): PeriodKey {
  return isDashboardPeriodKey(v) ? v : 'month';
}

function inferLanguageFromLocale(locale: string | undefined): Language {
  if (typeof locale === 'string' && locale.toLowerCase().startsWith('en')) {
    return 'en';
  }
  return 'zh';
}

function applyHostContext(ctx: McpUiHostContext | undefined): void {
  if (!ctx) {
    return;
  }
  if (ctx.theme) {
    applyDocumentTheme(ctx.theme);
  }
  if (ctx.styles?.variables) {
    applyHostStyleVariables(ctx.styles.variables);
  }
}

async function copyText(text: string): Promise<boolean> {
  if (!text) {
    return false;
  }
  try {
    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // Fall back to execCommand inside isolated iframe when clipboard API is denied
  }
  try {
    const textarea = document.createElement('textarea');
    textarea.value = text;
    textarea.setAttribute('readonly', '');
    textarea.style.position = 'fixed';
    textarea.style.opacity = '0';
    textarea.style.pointerEvents = 'none';
    document.body.appendChild(textarea);
    textarea.select();
    const ok = document.execCommand('copy');
    document.body.removeChild(textarea);
    return ok;
  } catch {
    return false;
  }
}

function mount(): void {
  const rootEl = document.getElementById('app');
  if (!rootEl) {
    return;
  }
  const root: HTMLElement = rootEl;

  let payload: DashboardPayload | null = null;
  let explicitFocusConversationId: string | null = null;
  let fallbackLang: Language = inferLanguageFromLocale(navigator.language);
  let fallbackTimer: ReturnType<typeof setTimeout> | null = null;
  let autoRefreshTimer: ReturnType<typeof setTimeout> | null = null;
  let copyTimer: ReturnType<typeof setTimeout> | null = null;
  let copySessionTimer: ReturnType<typeof setTimeout> | null = null;
  let resizeRaf: number | null = null;
  let lastWindowWidth = window.innerWidth || 0;
  let connected = false;
  let hasServerTools = true;
  let inFlightToolCalls = 0;
  let isSilentRefreshing = false;
  let lastRefreshAtMs = 0;
  let nextRequestFetchSeq = 0;
  const requestFetchSeqById = new Map<string, number>();
  let pendingScrollToTurn: number | null = null;
  let pulseScrollTimer: ReturnType<typeof setTimeout> | null = null;

  // Floating TipCenter state (mirrors Tips.swift: 140ms enter delay + 600ms warm instant switch)
  let tipLayer = document.getElementById('aum-tip-layer');
  if (!tipLayer) {
    tipLayer = document.createElement('div');
    tipLayer.id = 'aum-tip-layer';
    tipLayer.className = 'aum-tip-layer';
    tipLayer.setAttribute('aria-hidden', 'true');
    document.body.appendChild(tipLayer);
  }
  const tipHost: HTMLElement = tipLayer;
  let hoveredTipKey: string | null = null;
  let shownTipKey: string | null = null;
  let tipEnterTimer: ReturnType<typeof setTimeout> | null = null;
  let tipHiddenAtMs = 0;
  let hoveredSparkIdx: number | null = null;
  let hoveredDotIdx: number | null = null;

  // Floating custom select portal (avoids Windows Chromium native <select> dark-mode popup bugs)
  let dropdownLayer = document.getElementById('aum-dropdown-layer');
  if (!dropdownLayer) {
    dropdownLayer = document.createElement('div');
    dropdownLayer.id = 'aum-dropdown-layer';
    dropdownLayer.className = 'aum-select-layer';
    document.body.appendChild(dropdownLayer);
  }
  const dropdownHost: HTMLElement = dropdownLayer;
  let selectActiveIndex = -1;
  let openSelectOptionsKey = '';
  let lastSelectPointerX = Number.NaN;
  let lastSelectPointerY = Number.NaN;

  const state: UIState = createInitialUIState(window.innerWidth || 400);

  function selectSpecSignature(
    spec: NonNullable<ReturnType<typeof resolveSelectSpec>>,
  ): string {
    return `${spec.value}\n${spec.options
      .map((opt) => `${opt.value}\t${opt.label}\t${opt.disabled ? 1 : 0}`)
      .join('\n')}`;
  }

  function getOpenSelectTrigger(selectId: string): HTMLButtonElement | null {
    return root.querySelector<HTMLButtonElement>(
      `[data-select-trigger="${CSS.escape(selectId)}"]`,
    );
  }

  function syncSelectTriggerExpanded(selectId: string, open: boolean): void {
    const trigger = getOpenSelectTrigger(selectId);
    if (!trigger) {
      return;
    }
    trigger.setAttribute('aria-expanded', open ? 'true' : 'false');
    trigger.classList.toggle('is-open', open);
  }

  function positionSelectMenu(selectId: string): boolean {
    const trigger = getOpenSelectTrigger(selectId);
    const menu = dropdownHost.querySelector<HTMLElement>('[data-select-menu]');
    const list = dropdownHost.querySelector<HTMLElement>('[data-select-list]');
    if (!trigger || !menu || !list || trigger.disabled) {
      return false;
    }
    const rect = trigger.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) {
      return false;
    }
    const vw = window.innerWidth || 400;
    const vh = window.innerHeight || 600;
    if (rect.bottom < 0 || rect.top > vh || rect.right < 0 || rect.left > vw) {
      return false;
    }

    menu.style.width = 'max-content';
    const naturalWidth = Math.ceil(menu.offsetWidth);
    const optionCount = list.querySelectorAll('[data-select-option-idx]').length;
    const estimatedContentHeightPx = optionCount * 26 + 10;

    const placement = computeDropdownPlacement(
      rect,
      { width: vw, height: vh },
      {
        preferredWidthPx: naturalWidth,
        estimatedContentHeightPx,
      },
    );

    menu.dataset.direction = placement.direction;
    menu.style.left = `${placement.left}px`;
    menu.style.width = `${placement.width}px`;
    if (placement.direction === 'up' && placement.bottom !== null) {
      menu.style.top = '';
      menu.style.bottom = `${placement.bottom}px`;
    } else if (placement.top !== null) {
      menu.style.bottom = '';
      menu.style.top = `${placement.top}px`;
    }
    list.style.maxHeight = `${Math.max(48, placement.maxHeight - 8)}px`;
    return true;
  }

  function scrollSelectOptionIntoView(
    index: number,
    align: 'center' | 'nearest',
  ): void {
    const list = dropdownHost.querySelector<HTMLElement>('[data-select-list]');
    if (!list || index < 0) {
      return;
    }
    const optEl = list.querySelector<HTMLElement>(
      `[data-select-option-idx="${index}"]`,
    );
    if (!optEl) {
      return;
    }
    const optTop = optEl.offsetTop;
    const optBottom = optTop + optEl.offsetHeight;
    if (align === 'center') {
      const target = optTop - (list.clientHeight - optEl.offsetHeight) / 2;
      const maxScroll = Math.max(0, list.scrollHeight - list.clientHeight);
      list.scrollTop = Math.max(0, Math.min(maxScroll, Math.round(target)));
      return;
    }
    if (optTop < list.scrollTop) {
      list.scrollTop = optTop;
    } else if (optBottom > list.scrollTop + list.clientHeight) {
      list.scrollTop = optBottom - list.clientHeight;
    }
  }

  function setSelectActiveIndex(
    nextIndex: number,
    scrollMode: 'nearest' | 'none',
  ): void {
    const selectId = state.openSelectId;
    if (selectId === null || nextIndex < 0) {
      return;
    }
    const menu = dropdownHost.querySelector<HTMLElement>('[data-select-menu]');
    if (!menu) {
      return;
    }
    if (selectActiveIndex !== nextIndex) {
      if (selectActiveIndex >= 0) {
        const prevEl = menu.querySelector<HTMLElement>(
          `[data-select-option-idx="${selectActiveIndex}"]`,
        );
        if (prevEl) {
          prevEl.classList.remove('is-active');
        }
      }
      selectActiveIndex = nextIndex;
      const nextEl = menu.querySelector<HTMLElement>(
        `[data-select-option-idx="${nextIndex}"]`,
      );
      if (nextEl) {
        nextEl.classList.add('is-active');
      }
      menu.setAttribute(
        'aria-activedescendant',
        getSelectOptionId(selectId, nextIndex),
      );
    }
    if (scrollMode === 'nearest') {
      scrollSelectOptionIntoView(nextIndex, 'nearest');
    }
  }

  function closeSelect(options: { restoreFocus?: boolean } = {}): void {
    const prevId = state.openSelectId;
    if (prevId === null) {
      return;
    }
    state.openSelectId = null;
    selectActiveIndex = -1;
    openSelectOptionsKey = '';
    dropdownHost.innerHTML = '';
    syncSelectTriggerExpanded(prevId, false);
    if (options.restoreFocus) {
      const trigger = getOpenSelectTrigger(prevId);
      if (trigger && !trigger.disabled) {
        trigger.focus({ preventScroll: true });
      }
    }
  }

  function openSelect(selectId: string): void {
    if (!payload || state.isSavingPref) {
      return;
    }
    const spec = resolveSelectSpec(selectId, payload);
    if (!spec || spec.options.length === 0) {
      return;
    }
    const trigger = getOpenSelectTrigger(selectId);
    if (!trigger || trigger.disabled) {
      return;
    }
    hideTip();
    if (state.openSelectId !== null && state.openSelectId !== selectId) {
      closeSelect({ restoreFocus: false });
    }
    state.openSelectId = selectId;
    selectActiveIndex = findSelectedOptionIndex(spec.options, spec.value);
    lastSelectPointerX = Number.NaN;
    lastSelectPointerY = Number.NaN;
    openSelectOptionsKey = selectSpecSignature(spec);
    syncSelectTriggerExpanded(selectId, true);
    dropdownHost.innerHTML = renderSelectMenu({
      id: spec.id,
      options: spec.options,
      value: spec.value,
      activeIndex: selectActiveIndex,
      ariaLabel: spec.ariaLabel,
      ariaLabelledBy: spec.ariaLabelledBy,
    });
    if (!positionSelectMenu(selectId)) {
      closeSelect({ restoreFocus: false });
      return;
    }
    scrollSelectOptionIntoView(selectActiveIndex, 'center');
    const menu = dropdownHost.querySelector<HTMLElement>('[data-select-menu]');
    menu?.focus({ preventScroll: true });
  }

  function syncOpenSelectPortal(): void {
    const selectId = state.openSelectId;
    if (selectId === null) {
      return;
    }
    if (!payload || state.isSavingPref) {
      closeSelect({ restoreFocus: false });
      return;
    }
    const spec = resolveSelectSpec(selectId, payload);
    const trigger = getOpenSelectTrigger(selectId);
    if (!spec || spec.options.length === 0 || !trigger || trigger.disabled) {
      closeSelect({ restoreFocus: false });
      return;
    }
    const nextKey = selectSpecSignature(spec);
    if (nextKey !== openSelectOptionsKey || !dropdownHost.firstElementChild) {
      const prevScrollTop =
        dropdownHost.querySelector<HTMLElement>('[data-select-list]')?.scrollTop ?? 0;
      const wasFocused = dropdownHost.contains(document.activeElement);
      selectActiveIndex =
        selectActiveIndex >= 0 &&
        selectActiveIndex < spec.options.length &&
        !spec.options[selectActiveIndex]?.disabled
          ? selectActiveIndex
          : findSelectedOptionIndex(spec.options, spec.value);
      openSelectOptionsKey = nextKey;
      dropdownHost.innerHTML = renderSelectMenu({
        id: spec.id,
        options: spec.options,
        value: spec.value,
        activeIndex: selectActiveIndex,
        ariaLabel: spec.ariaLabel,
        ariaLabelledBy: spec.ariaLabelledBy,
      });
      if (!positionSelectMenu(selectId)) {
        closeSelect({ restoreFocus: false });
        return;
      }
      const nextList = dropdownHost.querySelector<HTMLElement>('[data-select-list]');
      if (nextList && prevScrollTop > 0) {
        nextList.scrollTop = prevScrollTop;
      }
      if (wasFocused) {
        dropdownHost
          .querySelector<HTMLElement>('[data-select-menu]')
          ?.focus({ preventScroll: true });
      }
      return;
    }
    if (!positionSelectMenu(selectId)) {
      closeSelect({ restoreFocus: false });
    }
  }

  function commitSelectOption(selectId: string, optionIndex: number): void {
    if (!payload) {
      closeSelect({ restoreFocus: false });
      return;
    }
    const spec = resolveSelectSpec(selectId, payload);
    const opt = spec?.options[optionIndex];
    if (!spec || !opt || opt.disabled) {
      return;
    }
    const changed = opt.value !== spec.value;
    closeSelect({ restoreFocus: true });
    if (!changed) {
      return;
    }
    if (selectId === 'billing-day') {
      const parsed = Number.parseInt(opt.value, 10);
      if (Number.isInteger(parsed) && parsed >= -1 && parsed <= 31) {
        void savePreferences({ billingDay: parsed });
      }
    }
  }

  function clearTipTimer(): void {
    if (tipEnterTimer !== null) {
      clearTimeout(tipEnterTimer);
      tipEnterTimer = null;
    }
  }

  function hideTip(): void {
    clearTipTimer();
    hoveredTipKey = null;
    if (shownTipKey !== null) {
      shownTipKey = null;
      tipHiddenAtMs = Date.now();
      tipHost.innerHTML = '';
    }
  }

  function placeAndShowTip(key: string): void {
    if (!payload) {
      hideTip();
      return;
    }
    const anchor = root.querySelector<HTMLElement>(
      `[data-tip-key="${CSS.escape(key)}"]`,
    );
    if (!anchor) {
      hideTip();
      return;
    }
    const spec = resolveHoverTip(payload, state, key);
    if (!spec) {
      hideTip();
      return;
    }
    shownTipKey = key;
    tipHost.innerHTML = renderTipBubble(spec);
    const bubble = tipHost.firstElementChild as HTMLElement | null;
    if (!bubble) {
      return;
    }

    const rect = anchor.getBoundingClientRect();
    const bw = bubble.offsetWidth;
    const bh = bubble.offsetHeight;
    const vw = window.innerWidth || 400;
    const vh = window.innerHeight || 600;
    const align = anchor.dataset.tipAlign || 'center';

    const aboveY = rect.top - TIP_GAP_PX - bh;
    const rawY =
      aboveY >= TIP_MARGIN_PX
        ? aboveY
        : rect.bottom + TIP_GAP_PX;
    const y = Math.max(
      TIP_MARGIN_PX,
      Math.min(vh - TIP_MARGIN_PX - bh, Math.round(rawY)),
    );

    let idealX = rect.left + rect.width / 2 - bw / 2;
    if (align === 'leading') {
      idealX = rect.left;
    } else if (align === 'trailing') {
      idealX = rect.right - bw;
    }
    const x = Math.max(
      TIP_MARGIN_PX,
      Math.min(vw - TIP_MARGIN_PX - bw, Math.round(idealX)),
    );

    bubble.style.left = `${x}px`;
    bubble.style.top = `${y}px`;
  }

  function clearFallbackTimer(): void {
    if (fallbackTimer !== null) {
      clearTimeout(fallbackTimer);
      fallbackTimer = null;
    }
  }

  function currentLanguage(): Language {
    return payload?.preferences.language ?? fallbackLang;
  }

  function render(): void {
    hoveredSparkIdx = null;
    hoveredDotIdx = null;
    // Preserve scroll positions and active search input focus across re-renders (e.g. 30s auto-refresh)
    const auxScrollTop = root.querySelector<HTMLElement>('.aux-stream')?.scrollTop ?? 0;
    const railScrollTop = root.querySelector<HTMLElement>('.rail-scroll')?.scrollTop ?? 0;
    const tableScrollTop = root.querySelector<HTMLElement>('.table-scroll')?.scrollTop ?? 0;
    const reqTableScrollTop =
      root.querySelector<HTMLElement>('[data-req-table-scroll]')?.scrollTop ?? 0;
    const auxReqScrollTop =
      root.querySelector<HTMLElement>('[data-aux-req-list]')?.scrollTop ?? 0;
    const activeEl = document.activeElement as HTMLInputElement | null;
    let activeSearchSelector: string | null = null;
    let selStart: number | null = null;
    let selEnd: number | null = null;
    if (activeEl && activeEl.tagName === 'INPUT') {
      if (activeEl.hasAttribute('data-session-search')) {
        activeSearchSelector = '[data-session-search]';
      } else if (activeEl.hasAttribute('data-narrow-session-search')) {
        activeSearchSelector = '[data-narrow-session-search]';
      }
      if (activeSearchSelector) {
        selStart = activeEl.selectionStart;
        selEnd = activeEl.selectionEnd;
      }
    }

    if (payload) {
      root.innerHTML = renderDashboard(payload, state);
    } else if (state.errorMessage) {
      root.innerHTML = renderErrorState(state.errorMessage, currentLanguage());
    } else {
      root.innerHTML = renderLoading(currentLanguage());
    }

    const nextAux = root.querySelector<HTMLElement>('.aux-stream');
    if (nextAux && auxScrollTop > 0) {
      nextAux.scrollTop = auxScrollTop;
    }
    const nextRail = root.querySelector<HTMLElement>('.rail-scroll');
    if (nextRail && railScrollTop > 0) {
      nextRail.scrollTop = railScrollTop;
    }
    const nextTable = root.querySelector<HTMLElement>('.table-scroll');
    if (nextTable && tableScrollTop > 0) {
      nextTable.scrollTop = tableScrollTop;
    }
    const nextReqTable = root.querySelector<HTMLElement>('[data-req-table-scroll]');
    if (pendingScrollToTurn !== null) {
      const targetRow = root.querySelector<HTMLElement>(
        `[data-req-row="${pendingScrollToTurn}"]`,
      );
      if (targetRow) {
        pendingScrollToTurn = null;
        if (typeof targetRow.scrollIntoView === 'function') {
          targetRow.scrollIntoView({ block: 'nearest' });
        }
        targetRow.classList.add('is-jumped');
        if (pulseScrollTimer !== null) {
          clearTimeout(pulseScrollTimer);
        }
        pulseScrollTimer = setTimeout(() => {
          pulseScrollTimer = null;
          targetRow.classList.remove('is-jumped');
        }, 1300);
      } else if (nextReqTable && reqTableScrollTop > 0) {
        nextReqTable.scrollTop = reqTableScrollTop;
      }
    } else if (nextReqTable && reqTableScrollTop > 0) {
      nextReqTable.scrollTop = reqTableScrollTop;
    }
    const nextAuxReq = root.querySelector<HTMLElement>('[data-aux-req-list]');
    if (nextAuxReq && auxReqScrollTop > 0) {
      nextAuxReq.scrollTop = auxReqScrollTop;
    }
    if (activeSearchSelector) {
      const nextInput = root.querySelector<HTMLInputElement>(activeSearchSelector);
      if (nextInput) {
        nextInput.focus();
        if (selStart !== null && selEnd !== null) {
          try {
            nextInput.setSelectionRange(selStart, selEnd);
          } catch {
            // ignore on non-selectable input types
          }
        }
      }
    }
    if (shownTipKey !== null) {
      placeAndShowTip(shownTipKey);
    }
    syncOpenSelectPortal();
  }

  function isActiveDashboard(): boolean {
    if (!payload) return false;
    return (
      (payload.runningAgents?.totalCount ?? 0) > 0 ||
      Boolean(payload.activeSession?.outputSpeed?.isRecentlyActive)
    );
  }

  function scheduleNextAutoRefresh(): void {
    if (autoRefreshTimer !== null) {
      clearTimeout(autoRefreshTimer);
      autoRefreshTimer = null;
    }
    const delayMs = isActiveDashboard()
      ? ACTIVE_REFRESH_INTERVAL_MS
      : IDLE_REFRESH_INTERVAL_MS;
    autoRefreshTimer = setTimeout(() => {
      autoRefreshTimer = null;
      void silentRefresh().finally(() => {
        scheduleNextAutoRefresh();
      });
    }, delayMs);
  }

  function triggerResumeRefresh(): void {
    if (
      !document.hidden &&
      connected &&
      hasServerTools &&
      payload?.viewMode === 'dashboard' &&
      Date.now() - lastRefreshAtMs >= RESUME_REFRESH_MIN_AGE_MS
    ) {
      void silentRefresh();
    }
  }

  function applyPayload(next: DashboardPayload, preserveLocalTabs: boolean): void {
    clearFallbackTimer();
    lastRefreshAtMs = Date.now();
    payload =
      preserveLocalTabs && payload
        ? { ...next, viewMode: payload.viewMode }
        : next;
    state.isLoading = false;
    state.errorMessage = null;
    if (!preserveLocalTabs) {
      explicitFocusConversationId =
        next.activeSessionExplicit && next.activeSession?.conversationId
          ? next.activeSession.conversationId
          : null;
      state.period = normalizeDashboardPeriod(next.selectedPeriod);
      if (Array.isArray(next.preferences.collapsedSections)) {
        state.collapsedSections = new Set(
          next.preferences.collapsedSections.filter(isCollapsibleSectionId),
        );
      }
    }
    render();
    scheduleNextAutoRefresh();
    if (isActiveRequestsExpanded() && payload) {
      const { session } = resolveFocusedSession(payload, state.selectedSessionId);
      if (session) {
        const nextKey = computeSessionRequestsCacheKey(session);
        const cached = state.requestsByConversationId[session.conversationId];
        if (!cached || cached.cacheKey !== nextKey || (Boolean(cached.error) && !cached.loading)) {
          void loadSessionRequests(session, { silent: true });
        }
      }
    }
  }

  function handleToolResult(
    result: { structuredContent?: unknown; isError?: boolean; content?: unknown },
    preserveLocalTabs = false,
  ): void {
    clearFallbackTimer();
    if (result.isError) {
      const msg =
        extractTextFromResult(result) ||
        (currentLanguage() === 'zh'
          ? '读取本地用量数据失败'
          : 'Failed to load local usage data');
      state.isLoading = false;
      state.errorMessage = msg;
      render();
      return;
    }
    if (isDashboardPayload(result.structuredContent)) {
      applyPayload(result.structuredContent, preserveLocalTabs);
      return;
    }
    const text = extractTextFromResult(result);
    if (!payload) {
      state.isLoading = false;
      state.errorMessage =
        text ||
        (currentLanguage() === 'zh'
          ? '未收到结构化用量数据'
          : 'No structured usage payload received');
      render();
    }
  }

  const app = new App(
    { name: 'Antigravity Usage Monitor', version: '0.4.0' },
    {},
  );

  async function callServerToolWithTimeout(params: {
    name: 'app_refresh_data' | 'app_set_preferences' | 'app_get_session_requests';
    arguments: Record<string, unknown>;
  }): Promise<{ structuredContent?: unknown; isError?: boolean; content?: unknown }> {
    let timer: ReturnType<typeof setTimeout> | null = null;
    try {
      return await Promise.race([
        app.callServerTool(params),
        new Promise<never>((_, reject) => {
          timer = setTimeout(() => {
            reject(new Error('Request timed out'));
          }, TOOL_CALL_TIMEOUT_MS);
        }),
      ]);
    } finally {
      if (timer !== null) {
        clearTimeout(timer);
      }
    }
  }

  async function callAppTool(
    name: 'app_refresh_data' | 'app_set_preferences',
    args: Record<string, unknown>,
    preserveLocalTabs: boolean,
  ): Promise<void> {
    if (!connected || !hasServerTools || inFlightToolCalls >= 3) {
      return;
    }
    inFlightToolCalls += 1;
    try {
      const result = await callServerToolWithTimeout({ name, arguments: args });
      handleToolResult(result, preserveLocalTabs);
    } catch (err) {
      const detail = err instanceof Error ? err.message : String(err);
      state.isLoading = false;
      state.errorMessage =
        currentLanguage() === 'zh'
          ? `请求失败：${detail}`
          : `Request failed: ${detail}`;
      render();
    } finally {
      inFlightToolCalls = Math.max(0, inFlightToolCalls - 1);
    }
  }

  function isActiveRequestsExpanded(): boolean {
    if (!payload || payload.viewMode !== 'dashboard') {
      return false;
    }
    const isWide = state.viewportWidth >= WIDE_BREAKPOINT_PX;
    return isWide ? state.wideRequestsExpanded : state.auxRequestsExpanded;
  }

  function resetSessionRequestViewState(): void {
    state.selectedRequestTurn = null;
    state.requestFilterMode = 'all';
    state.auxRequestListMode = 'top5';
    pendingScrollToTurn = null;
  }

  function pruneRequestsCache(keepConversationId: string): void {
    const keys = Object.keys(state.requestsByConversationId);
    if (keys.length <= 20) {
      return;
    }
    for (const key of keys) {
      if (key === keepConversationId) {
        continue;
      }
      delete state.requestsByConversationId[key];
      if (Object.keys(state.requestsByConversationId).length <= 20) {
        break;
      }
    }
  }

  async function loadSessionRequests(
    session: SessionUsagePayload,
    options: { force?: boolean; forceRescan?: boolean; silent?: boolean } = {},
  ): Promise<void> {
    const convId = session.conversationId;
    if (!convId) {
      return;
    }
    const cacheKey = computeSessionRequestsCacheKey(session);
    const existing = state.requestsByConversationId[convId];
    const priorCacheKey = existing?.data ? existing.cacheKey : '';
    if (
      !options.force &&
      existing &&
      existing.cacheKey === cacheKey &&
      (existing.loading || (existing.data !== null && !existing.error))
    ) {
      return;
    }
    if (!hasServerTools) {
      state.requestsByConversationId[convId] = {
        cacheKey: priorCacheKey,
        loading: false,
        error:
          currentLanguage() === 'zh'
            ? '当前宿主不支持按需拉取单次请求明细'
            : 'Host does not support fetching request details',
        data: existing?.data ?? null,
      };
      render();
      return;
    }
    if (!connected) {
      return;
    }

    const seq = ++nextRequestFetchSeq;
    requestFetchSeqById.set(convId, seq);
    state.requestsByConversationId[convId] = {
      cacheKey,
      loading: true,
      error: null,
      data: existing?.data ?? null,
    };
    if (!options.silent && !existing?.data) {
      render();
    }

    try {
      const toolArgs: Record<string, unknown> = { conversationId: convId };
      if (options.forceRescan) {
        toolArgs.forceRescan = true;
      }
      const result = await callServerToolWithTimeout({
        name: 'app_get_session_requests',
        arguments: toolArgs,
      });
      if (requestFetchSeqById.get(convId) !== seq) {
        return;
      }
      const latest = state.requestsByConversationId[convId];
      if (result.isError) {
        const msg =
          extractTextFromResult(result) ||
          (currentLanguage() === 'zh'
            ? '读取单次请求明细失败'
            : 'Failed to load request details');
        state.requestsByConversationId[convId] = {
          cacheKey: priorCacheKey,
          loading: false,
          error: msg,
          data: latest?.data ?? null,
        };
      } else if (isSessionRequestsPayload(result.structuredContent)) {
        state.requestsByConversationId[convId] = {
          cacheKey,
          loading: false,
          error: null,
          data: result.structuredContent,
        };
        pruneRequestsCache(convId);
      } else {
        state.requestsByConversationId[convId] = {
          cacheKey: priorCacheKey,
          loading: false,
          error:
            currentLanguage() === 'zh'
              ? '未收到结构化单次请求数据'
              : 'No structured request details received',
          data: latest?.data ?? null,
        };
      }
    } catch (err) {
      if (requestFetchSeqById.get(convId) !== seq) {
        return;
      }
      const latest = state.requestsByConversationId[convId];
      const detail = err instanceof Error ? err.message : String(err);
      state.requestsByConversationId[convId] = {
        cacheKey: priorCacheKey,
        loading: false,
        error: detail,
        data: latest?.data ?? null,
      };
    }
    render();
  }

  function ensureFocusedSessionRequestsLoaded(
    options: { force?: boolean; forceRescan?: boolean; silent?: boolean } = {},
  ): void {
    if (!payload) {
      return;
    }
    const { session } = resolveFocusedSession(payload, state.selectedSessionId);
    if (!session) {
      return;
    }
    void loadSessionRequests(session, options);
  }

  async function refreshData(forceRescan: boolean): Promise<void> {
    if (state.isRefreshing) {
      return;
    }
    state.isRefreshing = true;
    render();
    try {
      const currentViewMode = payload?.viewMode ?? 'dashboard';
      const args: Record<string, unknown> = {
        period: state.period,
        forceRescan,
        viewMode: currentViewMode,
      };
      const pinnedConvId =
        explicitFocusConversationId ??
        (currentViewMode === 'inline_session'
          ? payload?.activeSession?.conversationId ?? null
          : null);
      if (pinnedConvId) {
        args.conversationId = pinnedConvId;
      }
      await callAppTool('app_refresh_data', args, true);
      if (forceRescan && isActiveRequestsExpanded()) {
        ensureFocusedSessionRequestsLoaded({
          force: true,
          forceRescan: true,
          silent: true,
        });
      }
    } finally {
      state.isRefreshing = false;
      render();
    }
  }

  async function silentRefresh(): Promise<void> {
    if (
      !connected ||
      !hasServerTools ||
      payload?.viewMode !== 'dashboard' ||
      document.hidden ||
      state.isRefreshing ||
      state.isSavingPref ||
      isSilentRefreshing ||
      inFlightToolCalls > 0
    ) {
      return;
    }
    isSilentRefreshing = true;
    inFlightToolCalls += 1;
    try {
      const silentArgs: Record<string, unknown> = {
        period: state.period,
        forceRescan: false,
        viewMode: 'dashboard',
      };
      if (explicitFocusConversationId) {
        silentArgs.conversationId = explicitFocusConversationId;
      }
      const result = await callServerToolWithTimeout({
        name: 'app_refresh_data',
        arguments: silentArgs,
      });
      if (!result.isError && isDashboardPayload(result.structuredContent)) {
        applyPayload(result.structuredContent, true);
      }
    } catch {
      // Ignore transient background refresh errors without disrupting the UI
    } finally {
      inFlightToolCalls = Math.max(0, inFlightToolCalls - 1);
      isSilentRefreshing = false;
    }
  }

  function markFocusedRoutingRead(): void {
    if (!payload) {
      return;
    }
    const { session: sel } = resolveFocusedSession(payload, state.selectedSessionId);
    const visible = resolveVisibleRoutingHealth(
      sel?.routingHealth,
      sel?.conversationId,
      payload.preferences,
      state.localReadRoutingEventKeys,
    );
    if (!sel || !visible || visible.status === 'ok') {
      return;
    }
    const keys =
      visible.unreadEventKeys ??
      visible.anomalyEventKeys ??
      (visible.latestAnomaly
        ? [
            `v1|${sel.conversationId}|${visible.latestAnomaly.kind}|${visible.latestAnomaly.anchorTimestampMs}|${visible.latestAnomaly.modelKey}`,
          ]
        : []);
    if (keys.length === 0) {
      return;
    }
    for (const key of keys) {
      state.localReadRoutingEventKeys.add(key);
    }
    hideTip();
    const currentViewMode = payload.viewMode ?? 'dashboard';
    const inlineConvId =
      explicitFocusConversationId ??
      (currentViewMode === 'inline_session'
        ? payload.activeSession?.conversationId
        : undefined);
    const BATCH_SIZE = 64;
    void (async () => {
      for (let i = 0; i < keys.length; i += BATCH_SIZE) {
        const chunk = keys.slice(i, i + BATCH_SIZE);
        const persistArgs: Record<string, unknown> = {
          markRoutingReadKeys: chunk,
          period: state.period,
          viewMode: currentViewMode,
        };
        if (inlineConvId) {
          persistArgs.conversationId = inlineConvId;
        }
        await callAppTool('app_set_preferences', persistArgs, true);
      }
    })();
  }

  async function savePreferences(patch: {
    billingDay?: number;
  }): Promise<void> {
    if (state.isSavingPref) {
      return;
    }
    state.isSavingPref = true;
    render();
    try {
      const currentViewMode = payload?.viewMode ?? 'dashboard';
      const args: Record<string, unknown> = {
        ...patch,
        viewMode: currentViewMode,
      };
      const pinnedConvId =
        explicitFocusConversationId ??
        (currentViewMode === 'inline_session'
          ? payload?.activeSession?.conversationId ?? null
          : null);
      if (pinnedConvId) {
        args.conversationId = pinnedConvId;
      }
      await callAppTool('app_set_preferences', args, true);
    } finally {
      state.isSavingPref = false;
      render();
    }
  }

  // Register ALL MCP App lifecycle handlers BEFORE await app.connect()
  app.ontoolinput = (params) => {
    const args = params?.arguments;
    if (args && typeof args === 'object') {
      const rec = args as Record<string, unknown>;
      if (isDashboardPeriodKey(rec.period)) {
        state.period = rec.period;
      }
    }
    if (!payload) {
      state.isLoading = true;
      state.errorMessage = null;
      render();
    }
  };

  app.ontoolresult = (result) => {
    handleToolResult(result, false);
  };

  app.ontoolcancelled = (params) => {
    clearFallbackTimer();
    if (!payload) {
      state.isLoading = false;
      const reason =
        params && typeof params.reason === 'string' && params.reason.trim()
          ? params.reason.trim()
          : currentLanguage() === 'zh'
            ? '工具调用已取消'
            : 'Tool call cancelled';
      state.errorMessage = reason;
      render();
    }
  };

  app.onhostcontextchanged = (ctx) => {
    applyHostContext(ctx);
    if (ctx.locale && !payload) {
      fallbackLang = inferLanguageFromLocale(ctx.locale);
      render();
    }
  };

  // Delegated UI event listeners (CSP-safe: zero inline handlers)
  root.addEventListener('pointerover', (event) => {
    if (state.openSelectId !== null) {
      return;
    }
    const target = event.target as HTMLElement | null;
    const tipEl = target?.closest<HTMLElement>('[data-tip-key]');
    const nextKey = tipEl?.dataset.tipKey ?? null;
    if (nextKey === hoveredTipKey) {
      return;
    }
    clearTipTimer();
    hoveredTipKey = nextKey;
    if (!nextKey) {
      if (shownTipKey !== null) {
        shownTipKey = null;
        tipHiddenAtMs = Date.now();
        tipHost.innerHTML = '';
      }
      return;
    }
    if (shownTipKey !== null || Date.now() - tipHiddenAtMs < TIP_WARM_WINDOW_MS) {
      placeAndShowTip(nextKey);
      return;
    }
    tipEnterTimer = setTimeout(() => {
      tipEnterTimer = null;
      if (hoveredTipKey === nextKey) {
        placeAndShowTip(nextKey);
      }
    }, TIP_ENTER_DELAY_MS);
  });

  function resetSparkHover(): void {
    if (hoveredSparkIdx === null) {
      return;
    }
    hoveredSparkIdx = null;
    const sparkBtn = root.querySelector<HTMLElement>('[data-speed-sparkline]');
    if (sparkBtn) {
      sparkBtn.classList.remove('is-hovering');
      if (payload) {
        const { session } = resolveFocusedSession(payload, state.selectedSessionId);
        const samples = session?.outputSpeed?.samples ?? [];
        const pts = computeSparklinePoints(samples, 104, 30);
        const last = pts[pts.length - 1];
        const dotEl = sparkBtn.querySelector<SVGCircleElement>('[data-spark-dot]');
        if (dotEl && last) {
          dotEl.setAttribute('cx', last.x.toFixed(2));
          dotEl.setAttribute('cy', last.y.toFixed(2));
          dotEl.setAttribute('r', '2.25');
        }
      }
    }
    const captionEl = root.querySelector<HTMLElement>('[data-speed-spark-caption]');
    if (captionEl) {
      captionEl.textContent = captionEl.dataset.defaultCaption ?? '';
      captionEl.classList.remove('is-preview');
    }
  }

  function resetDotHover(): void {
    if (hoveredDotIdx === null) {
      return;
    }
    const prev = root.querySelector<HTMLElement>(
      `[data-speed-dot-chart] [data-dot-idx="${hoveredDotIdx}"]`,
    );
    if (prev) {
      prev.classList.remove('is-hovered');
    }
    hoveredDotIdx = null;
    const axisEl = root.querySelector<HTMLElement>('[data-speed-dot-axis]');
    const hoverEl = root.querySelector<HTMLElement>('[data-speed-dot-hover]');
    if (axisEl) {
      axisEl.classList.remove('is-hidden');
    }
    if (hoverEl) {
      hoverEl.textContent = '';
      hoverEl.classList.add('is-hidden');
    }
  }

  root.addEventListener('pointermove', (event) => {
    if (!payload) {
      return;
    }
    const target = event.target as HTMLElement | null;
    const sparkBtn = target?.closest<HTMLElement>('[data-speed-sparkline]');
    if (sparkBtn) {
      const { session } = resolveFocusedSession(payload, state.selectedSessionId);
      const samples = session?.outputSpeed?.samples ?? [];
      const pts = computeSparklinePoints(samples, 104, 30);
      if (pts.length < 2) {
        resetSparkHover();
        return;
      }
      const rect = sparkBtn.getBoundingClientRect();
      const ratio = Math.max(0, Math.min(1, (event.clientX - rect.left) / Math.max(1, rect.width)));
      const idx = Math.round(ratio * (pts.length - 1));
      if (idx === hoveredSparkIdx) {
        return;
      }
      hoveredSparkIdx = idx;
      const pt = pts[idx]!;
      sparkBtn.classList.add('is-hovering');
      const guideEl = sparkBtn.querySelector<SVGLineElement>('[data-spark-guide]');
      if (guideEl) {
        const xStr = pt.x.toFixed(2);
        guideEl.setAttribute('x1', xStr);
        guideEl.setAttribute('x2', xStr);
      }
      const dotEl = sparkBtn.querySelector<SVGCircleElement>('[data-spark-dot]');
      if (dotEl) {
        dotEl.setAttribute('cx', pt.x.toFixed(2));
        dotEl.setAttribute('cy', pt.y.toFixed(2));
        dotEl.setAttribute('r', '3');
      }
      const captionEl = root.querySelector<HTMLElement>('[data-speed-spark-caption]');
      if (captionEl) {
        captionEl.textContent = formatSparkSampleCaption(pt.sample);
        captionEl.classList.add('is-preview');
      }
      return;
    }
    if (hoveredSparkIdx !== null) {
      resetSparkHover();
    }

    const dotChart = target?.closest<HTMLElement>('[data-speed-dot-chart]');
    if (dotChart) {
      const { session } = resolveFocusedSession(payload, state.selectedSessionId);
      const samples = session?.outputSpeed?.samples ?? [];
      const pts = computeSpeedDotPoints(samples);
      if (pts.length === 0) {
        resetDotHover();
        return;
      }
      const rect = dotChart.getBoundingClientRect();
      const px = event.clientX - rect.left;
      const py = event.clientY - rect.top;
      const w = Math.max(1, rect.width);
      const h = Math.max(1, rect.height);
      const innerW = Math.max(0, w - 12);
      const innerH = Math.max(0, h - 14);
      let bestIdx: number | null = null;
      let bestDist = 24;
      for (let i = 0; i < pts.length; i += 1) {
        const pt = pts[i]!;
        const x = 6 + innerW * pt.xNorm;
        const y = 7 + innerH * (1 - pt.yNorm);
        const d = Math.hypot(px - x, py - y);
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      if (bestIdx === hoveredDotIdx) {
        return;
      }
      if (hoveredDotIdx !== null) {
        const prev = dotChart.querySelector<HTMLElement>(`[data-dot-idx="${hoveredDotIdx}"]`);
        if (prev) {
          prev.classList.remove('is-hovered');
        }
      }
      hoveredDotIdx = bestIdx;
      const axisEl = root.querySelector<HTMLElement>('[data-speed-dot-axis]');
      const hoverEl = root.querySelector<HTMLElement>('[data-speed-dot-hover]');
      if (bestIdx === null) {
        if (axisEl) axisEl.classList.remove('is-hidden');
        if (hoverEl) {
          hoverEl.textContent = '';
          hoverEl.classList.add('is-hidden');
        }
        return;
      }
      const nextDot = dotChart.querySelector<HTMLElement>(`[data-dot-idx="${bestIdx}"]`);
      if (nextDot) {
        nextDot.classList.add('is-hovered');
      }
      if (axisEl) axisEl.classList.add('is-hidden');
      if (hoverEl) {
        hoverEl.textContent = formatDotSampleCaption(pts[bestIdx]!.sample);
        hoverEl.classList.remove('is-hidden');
      }
      return;
    }
    if (hoveredDotIdx !== null) {
      resetDotHover();
    }
  });

  root.addEventListener('pointerleave', () => {
    hideTip();
    resetSparkHover();
    resetDotHover();
  });

  document.addEventListener(
    'scroll',
    (event) => {
      if (shownTipKey !== null || hoveredTipKey !== null) {
        hideTip();
      }
      if (state.openSelectId !== null) {
        const target = event.target as Node | null;
        if (target && dropdownHost.contains(target)) {
          return;
        }
        if (!positionSelectMenu(state.openSelectId)) {
          closeSelect({ restoreFocus: false });
        }
      }
    },
    { capture: true, passive: true },
  );

  document.addEventListener(
    'pointerdown',
    (event) => {
      if (state.openSelectId === null) {
        return;
      }
      const target = event.target as Node | null;
      if (target && dropdownHost.contains(target)) {
        return;
      }
      const trigger = getOpenSelectTrigger(state.openSelectId);
      if (target && trigger && trigger.contains(target)) {
        return;
      }
      closeSelect({ restoreFocus: false });
    },
    { capture: true },
  );

  dropdownHost.addEventListener('click', (event) => {
    if (state.openSelectId === null) {
      return;
    }
    const target = event.target as HTMLElement | null;
    const optBtn = target?.closest<HTMLButtonElement>('[data-select-option-idx]');
    if (!optBtn || optBtn.disabled) {
      return;
    }
    const idx = Number.parseInt(optBtn.dataset.selectOptionIdx ?? '', 10);
    if (Number.isInteger(idx) && idx >= 0) {
      commitSelectOption(state.openSelectId, idx);
    }
  });

  dropdownHost.addEventListener('pointermove', (event) => {
    if (state.openSelectId === null) {
      return;
    }
    if (
      event.clientX === lastSelectPointerX &&
      event.clientY === lastSelectPointerY
    ) {
      return;
    }
    lastSelectPointerX = event.clientX;
    lastSelectPointerY = event.clientY;
    const target = event.target as HTMLElement | null;
    const optBtn = target?.closest<HTMLButtonElement>('[data-select-option-idx]');
    if (!optBtn || optBtn.disabled) {
      return;
    }
    const idx = Number.parseInt(optBtn.dataset.selectOptionIdx ?? '', 10);
    if (Number.isInteger(idx) && idx >= 0 && idx !== selectActiveIndex) {
      setSelectActiveIndex(idx, 'none');
    }
  });

  document.addEventListener('keydown', (event) => {
    if (state.openSelectId === null) {
      return;
    }
    if (!payload) {
      closeSelect({ restoreFocus: false });
      return;
    }
    const spec = resolveSelectSpec(state.openSelectId, payload);
    if (!spec) {
      closeSelect({ restoreFocus: false });
      return;
    }
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      closeSelect({ restoreFocus: true });
      return;
    }
    if (event.key === 'Tab') {
      closeSelect({ restoreFocus: true });
      return;
    }
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      if (selectActiveIndex >= 0) {
        commitSelectOption(state.openSelectId, selectActiveIndex);
      }
      return;
    }
    if (
      event.key === 'ArrowDown' ||
      event.key === 'ArrowUp' ||
      event.key === 'Home' ||
      event.key === 'End' ||
      event.key === 'PageDown' ||
      event.key === 'PageUp'
    ) {
      event.preventDefault();
      const nextIdx = resolveNextSelectIndex(
        spec.options,
        selectActiveIndex,
        event.key,
      );
      if (nextIdx >= 0) {
        setSelectActiveIndex(nextIdx, 'nearest');
      }
    }
  });

  window.addEventListener('blur', () => {
    closeSelect({ restoreFocus: false });
  });

  root.addEventListener('click', (event) => {
    hideTip();
    const target = event.target as HTMLElement | null;
    const actionEl = target?.closest<HTMLElement>('[data-action]');
    if (!actionEl) {
      return;
    }
    const action = actionEl.dataset.action;
    switch (action) {
      case 'refresh': {
        void refreshData(true);
        break;
      }
      case 'set-period': {
        const nextPeriod = actionEl.dataset.period;
        if (isDashboardPeriodKey(nextPeriod) && nextPeriod !== state.period) {
          state.period = nextPeriod;
          render();
        }
        break;
      }
      case 'toggle-sessions':
      case 'toggle-aux-picker': {
        const nextOpen = !(state.auxPickerOpen || state.sessionsExpanded);
        state.auxPickerOpen = nextOpen;
        state.sessionsExpanded = nextOpen;
        if (!nextOpen) {
          state.narrowSessionQuery = '';
        }
        render();
        if (nextOpen) {
          const input = root.querySelector<HTMLInputElement>('[data-narrow-session-search]');
          if (input) {
            input.focus();
          }
        }
        break;
      }
      case 'select-session': {
        const sessionId = actionEl.dataset.sessionId;
        if (sessionId) {
          const prevFocusedId = payload
            ? resolveFocusedSession(payload, state.selectedSessionId).session?.conversationId ?? null
            : null;
          state.selectedSessionId = sessionId;
          state.auxPickerOpen = false;
          state.sessionsExpanded = false;
          state.narrowSessionQuery = '';
          if (prevFocusedId !== sessionId) {
            resetSessionRequestViewState();
          }
          render();
          if (isActiveRequestsExpanded()) {
            ensureFocusedSessionRequestsLoaded();
          }
        }
        break;
      }
      case 'follow-latest': {
        const hadExplicitFocus = explicitFocusConversationId !== null;
        explicitFocusConversationId = null;
        const prevFocusedId = payload
          ? resolveFocusedSession(payload, state.selectedSessionId).session?.conversationId ?? null
          : null;
        state.selectedSessionId = null;
        state.auxPickerOpen = false;
        state.sessionsExpanded = false;
        state.narrowSessionQuery = '';
        const nextFocusedId = payload
          ? resolveFocusedSession(payload, null).session?.conversationId ?? null
          : null;
        if (prevFocusedId !== nextFocusedId) {
          resetSessionRequestViewState();
        }
        render();
        if (hadExplicitFocus && connected && hasServerTools) {
          void refreshData(false);
        } else if (isActiveRequestsExpanded()) {
          ensureFocusedSessionRequestsLoaded();
        }
        break;
      }
      case 'toggle-wide-requests': {
        state.wideRequestsExpanded = !state.wideRequestsExpanded;
        if (!state.wideRequestsExpanded) {
          pendingScrollToTurn = null;
        }
        render();
        if (state.wideRequestsExpanded) {
          ensureFocusedSessionRequestsLoaded();
        }
        break;
      }
      case 'toggle-aux-requests': {
        state.auxRequestsExpanded = !state.auxRequestsExpanded;
        render();
        if (state.auxRequestsExpanded) {
          ensureFocusedSessionRequestsLoaded();
        }
        break;
      }
      case 'wide-open-peak': {
        const turn = Number.parseInt(actionEl.dataset.turn ?? '', 10);
        state.wideRequestsExpanded = true;
        state.requestFilterMode = 'all';
        state.requestSortBy = 'cost';
        state.requestSortDir = 'desc';
        state.selectedRequestTurn = Number.isInteger(turn) && turn > 0 ? turn : null;
        pendingScrollToTurn = state.selectedRequestTurn;
        render();
        ensureFocusedSessionRequestsLoaded();
        break;
      }
      case 'wide-jump-peak': {
        const turn = Number.parseInt(actionEl.dataset.turn ?? '', 10);
        state.requestFilterMode = 'all';
        state.requestSortBy = 'cost';
        state.requestSortDir = 'desc';
        state.selectedRequestTurn = Number.isInteger(turn) && turn > 0 ? turn : null;
        pendingScrollToTurn = state.selectedRequestTurn;
        render();
        break;
      }
      case 'wide-open-compactions': {
        state.wideRequestsExpanded = true;
        state.requestFilterMode = 'compactions';
        state.selectedRequestTurn = null;
        pendingScrollToTurn = null;
        render();
        ensureFocusedSessionRequestsLoaded();
        break;
      }
      case 'aux-open-compactions': {
        state.auxRequestsExpanded = true;
        state.auxRequestListMode = 'compactions';
        render();
        ensureFocusedSessionRequestsLoaded();
        break;
      }
      case 'wide-open-anomalies': {
        markFocusedRoutingRead();
        state.wideRequestsExpanded = true;
        state.requestFilterMode = 'anomalies';
        state.selectedRequestTurn = null;
        pendingScrollToTurn = null;
        render();
        ensureFocusedSessionRequestsLoaded();
        break;
      }
      case 'aux-open-anomalies': {
        markFocusedRoutingRead();
        state.auxRequestsExpanded = true;
        state.auxRequestListMode = 'anomalies';
        render();
        ensureFocusedSessionRequestsLoaded();
        break;
      }
      case 'set-request-filter': {
        const filter = actionEl.dataset.filter;
        if (isRequestFilterMode(filter) && state.requestFilterMode !== filter) {
          state.requestFilterMode = filter;
          render();
        }
        break;
      }
      case 'set-aux-request-mode': {
        const mode = actionEl.dataset.mode;
        if (isAuxRequestListMode(mode) && state.auxRequestListMode !== mode) {
          state.auxRequestListMode = mode;
          render();
        }
        break;
      }
      case 'sort-requests': {
        const col = actionEl.dataset.sortBy;
        if (isRequestSortKey(col)) {
          if (state.requestFilterMode === 'top5') {
            state.requestFilterMode = 'all';
            state.requestSortBy = col;
            state.requestSortDir = 'desc';
          } else if (state.requestSortBy === col) {
            state.requestSortDir = state.requestSortDir === 'desc' ? 'asc' : 'desc';
          } else {
            state.requestSortBy = col;
            state.requestSortDir = 'desc';
          }
          render();
        }
        break;
      }
      case 'select-request': {
        const turn = Number.parseInt(actionEl.dataset.turn ?? '', 10);
        if (Number.isInteger(turn) && turn > 0 && state.selectedRequestTurn !== turn) {
          state.selectedRequestTurn = turn;
          render();
        }
        break;
      }
      case 'retry-session-requests': {
        ensureFocusedSessionRequestsLoaded({ force: true, forceRescan: true });
        break;
      }
      case 'copy-session-id': {
        event.stopPropagation();
        const sessionId = actionEl.dataset.sessionId ?? '';
        if (sessionId) {
          void copyText(sessionId).then((ok) => {
            if (!ok) {
              return;
            }
            state.copiedSessionId = sessionId;
            render();
            if (copySessionTimer !== null) {
              clearTimeout(copySessionTimer);
            }
            copySessionTimer = setTimeout(() => {
              state.copiedSessionId = null;
              render();
            }, 1800);
          });
        }
        break;
      }
      case 'toggle-only-running': {
        state.onlyRunningSessions = !state.onlyRunningSessions;
        render();
        break;
      }
      case 'toggle-session-grouping': {
        state.sessionGroupingMode = state.sessionGroupingMode === 'grouped' ? 'flat' : 'grouped';
        render();
        break;
      }
      case 'toggle-session-tree': {
        const sid = actionEl.dataset.sessionId;
        if (sid) {
          if (state.expandedSessionTrees.has(sid)) {
            state.expandedSessionTrees.delete(sid);
          } else {
            state.expandedSessionTrees.add(sid);
          }
          render();
        }
        break;
      }
      case 'sort-sessions': {
        const col = actionEl.dataset.sortBy;
        if (isSessionSortKey(col)) {
          if (state.sessionSortBy === col) {
            state.sessionSortDir = state.sessionSortDir === 'desc' ? 'asc' : 'desc';
          } else {
            state.sessionSortBy = col;
            state.sessionSortDir = 'desc';
          }
          render();
        }
        break;
      }
      case 'toggle-all-models': {
        state.showAllModels = !state.showAllModels;
        render();
        break;
      }
      case 'toggle-speed-chart': {
        hoveredSparkIdx = null;
        hoveredDotIdx = null;
        state.showSpeedDotChart = !state.showSpeedDotChart;
        render();
        break;
      }
      case 'toggle-section': {
        const secId = actionEl.dataset.sectionId;
        if (isCollapsibleSectionId(secId)) {
          if (state.collapsedSections.has(secId)) {
            state.collapsedSections.delete(secId);
          } else {
            state.collapsedSections.add(secId);
          }
          render();
          // Persist silently in background without locking controls
          const currentViewMode = payload?.viewMode ?? 'dashboard';
          const persistArgs: Record<string, unknown> = {
            collapsedSections: Array.from(state.collapsedSections),
            period: state.period,
            viewMode: currentViewMode,
          };
          const pinnedSecConvId =
            explicitFocusConversationId ??
            (currentViewMode === 'inline_session'
              ? payload?.activeSession?.conversationId ?? null
              : null);
          if (pinnedSecConvId) {
            persistArgs.conversationId = pinnedSecConvId;
          }
          void callAppTool('app_set_preferences', persistArgs, true);
        }
        break;
      }
      case 'toggle-quota-group': {
        const groupId = actionEl.dataset.groupId;
        if (groupId) {
          if (state.expandedUnusedQuotaGroups.has(groupId)) {
            state.expandedUnusedQuotaGroups.delete(groupId);
          } else {
            state.expandedUnusedQuotaGroups.add(groupId);
          }
          render();
        }
        break;
      }
      case 'toggle-select': {
        const selectId = actionEl.dataset.selectId;
        if (selectId) {
          if (state.openSelectId === selectId) {
            closeSelect({ restoreFocus: true });
          } else {
            openSelect(selectId);
          }
        }
        break;
      }
      case 'copy-hint': {
        const cmd = payload?.officialQuota.setupHintCommand || 'agy statusline';
        void copyText(cmd).then((ok) => {
          if (!ok) {
            return;
          }
          state.copiedHint = true;
          render();
          if (copyTimer !== null) {
            clearTimeout(copyTimer);
          }
          copyTimer = setTimeout(() => {
            state.copiedHint = false;
            render();
          }, 2000);
        });
        break;
      }
      default:
        break;
    }
  });

  root.addEventListener('input', (event) => {
    const target = event.target as HTMLInputElement | null;
    if (!target || !payload) {
      return;
    }
    if (target.hasAttribute('data-session-search')) {
      state.sessionQuery = target.value;
      const matched = findUniqueSessionByIdNeedle(
        orderedSessions(payload),
        target.value,
      );
      if (matched && state.selectedSessionId !== matched.conversationId) {
        state.selectedSessionId = matched.conversationId;
        resetSessionRequestViewState();
        hoveredSparkIdx = null;
        hoveredDotIdx = null;
        const focusEl = root.querySelector<HTMLElement>('[data-focus-zone]');
        if (focusEl) {
          focusEl.innerHTML = renderWideFocusSession(payload, state);
        }
        const reqZoneEl = root.querySelector<HTMLElement>('[data-wide-requests-zone]');
        if (reqZoneEl) {
          reqZoneEl.innerHTML = renderWideSessionRequests(payload, state);
        }
        const speedEl = root.querySelector<HTMLElement>('[data-output-speed-zone]');
        if (speedEl) {
          speedEl.outerHTML = renderOutputSpeedSection(payload, state, true);
        }
        if (state.wideRequestsExpanded) {
          ensureFocusedSessionRequestsLoaded();
        }
      }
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
      const tbody = root.querySelector<HTMLElement>('[data-sessions-table-body]');
      if (tbody) {
        tbody.innerHTML = tbodyHtml;
      }
      const countEl = root.querySelector<HTMLElement>('[data-sessions-count]');
      if (countEl) {
        countEl.textContent = countText;
      }
      return;
    }

    if (target.hasAttribute('data-narrow-session-search')) {
      state.narrowSessionQuery = target.value;
      const listEl = root.querySelector<HTMLElement>('[data-aux-picker-list]');
      if (listEl) {
        listEl.innerHTML = renderAuxPickerList(payload, state);
      }
    }
  });

  root.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') {
      hideTip();
      resetSparkHover();
      resetDotHover();
      return;
    }
    const keyTarget = event.target as HTMLElement | null;
    if (
      state.openSelectId === null &&
      (event.key === 'ArrowDown' || event.key === 'ArrowUp') &&
      keyTarget?.dataset.action === 'toggle-select'
    ) {
      event.preventDefault();
      event.stopPropagation();
      const selectId = keyTarget.dataset.selectId;
      if (selectId) {
        openSelect(selectId);
      }
      return;
    }
    if (
      (event.key === 'Enter' || event.key === ' ') &&
      keyTarget?.dataset.action === 'toggle-speed-chart' &&
      keyTarget.tagName !== 'BUTTON'
    ) {
      event.preventDefault();
      hoveredSparkIdx = null;
      hoveredDotIdx = null;
      state.showSpeedDotChart = !state.showSpeedDotChart;
      render();
      return;
    }
    if (event.key !== 'Enter' || !payload) {
      return;
    }
    const target = event.target as HTMLInputElement | null;
    if (!target || !target.hasAttribute('data-narrow-session-search')) {
      return;
    }
    event.preventDefault();
    const all = orderedSessions(payload);
    const exactMatch = findUniqueSessionByIdNeedle(all, target.value);
    const filtered = exactMatch ? [exactMatch] : filterSessions(payload, target.value, false);
    const chosen = exactMatch ?? (filtered.length === 1 ? filtered[0] : null);
    if (chosen) {
      const prevFocusedId = resolveFocusedSession(payload, state.selectedSessionId).session?.conversationId ?? null;
      state.selectedSessionId = chosen.conversationId;
      state.auxPickerOpen = false;
      state.sessionsExpanded = false;
      state.narrowSessionQuery = '';
      if (prevFocusedId !== chosen.conversationId) {
        resetSessionRequestViewState();
      }
      render();
      if (isActiveRequestsExpanded()) {
        ensureFocusedSessionRequestsLoaded();
      }
    }
  });

  window.addEventListener('resize', () => {
    if (resizeRaf !== null) {
      cancelAnimationFrame(resizeRaf);
    }
    resizeRaf = requestAnimationFrame(() => {
      resizeRaf = null;
      const rawWidth = window.innerWidth || 0;
      const expandedFromHidden = lastWindowWidth < 40 && rawWidth >= 40;
      lastWindowWidth = rawWidth;
      const nextWidth = rawWidth || 400;
      const wasWide = state.viewportWidth >= WIDE_BREAKPOINT_PX;
      const isWide = nextWidth >= WIDE_BREAKPOINT_PX;
      state.viewportWidth = nextWidth;
      if (payload && payload.viewMode === 'dashboard' && wasWide !== isWide) {
        closeSelect({ restoreFocus: false });
        render();
        if (isActiveRequestsExpanded()) {
          ensureFocusedSessionRequestsLoaded({ silent: true });
        }
      } else if (state.openSelectId !== null) {
        if (!positionSelectMenu(state.openSelectId)) {
          closeSelect({ restoreFocus: false });
        }
      }
      if (expandedFromHidden) {
        triggerResumeRefresh();
      }
    });
  });

  // Dynamic visible silent auto-refresh (5s active / 15s idle) & foreground resume refresh
  scheduleNextAutoRefresh();

  document.addEventListener('visibilitychange', triggerResumeRefresh);
  window.addEventListener('focus', triggerResumeRefresh);
  window.addEventListener('pageshow', triggerResumeRefresh);

  // Initial lightweight loading render before connect completes
  render();

  void app
    .connect()
    .then(() => {
      connected = true;
      const caps = app.getHostCapabilities();
      hasServerTools = caps?.serverTools !== undefined ? Boolean(caps.serverTools) : true;
      const ctx = app.getHostContext();
      applyHostContext(ctx);
      if (ctx?.locale && !payload) {
        fallbackLang = inferLanguageFromLocale(ctx.locale);
        render();
      }

      if (isActiveRequestsExpanded()) {
        ensureFocusedSessionRequestsLoaded({ silent: true });
      }

      if (!payload && hasServerTools) {
        clearFallbackTimer();
        fallbackTimer = setTimeout(() => {
          fallbackTimer = null;
          if (!payload) {
            void refreshData(false);
          }
        }, FALLBACK_FETCH_DELAY_MS);
      }
    })
    .catch((err) => {
      const detail = err instanceof Error ? err.message : String(err);
      state.isLoading = false;
      state.errorMessage =
        currentLanguage() === 'zh'
          ? `无法连接到宿主环境：${detail}`
          : `Failed to connect to host: ${detail}`;
      render();
    });
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', mount, { once: true });
} else {
  mount();
}
