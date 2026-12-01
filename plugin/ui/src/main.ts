import {
  App,
  applyDocumentTheme,
  applyHostStyleVariables,
} from '@modelcontextprotocol/ext-apps';
import type { McpUiHostContext } from '@modelcontextprotocol/ext-apps';
import {
  WIDE_BREAKPOINT_PX,
  createInitialUIState,
  filterSessions,
  findUniqueSessionByIdNeedle,
  orderedSessions,
  renderAuxPickerList,
  renderDashboard,
  renderErrorState,
  renderLoading,
  renderSessionsTableBody,
  renderWideFocusSession,
} from './render';
import type {
  AuditWindowKey,
  CollapsibleSectionId,
  Currency,
  DashboardPayload,
  Language,
  PeriodKey,
  SessionSortKey,
  UIState,
} from './types';

const FALLBACK_FETCH_DELAY_MS = 600;
const AUTO_REFRESH_INTERVAL_MS = 30_000;
const VISIBILITY_REFRESH_MIN_AGE_MS = 15_000;

const COLLAPSIBLE_IDS = new Set<CollapsibleSectionId>([
  'quota',
  'safety-audit',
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

function isCollapsibleSectionId(v: unknown): v is CollapsibleSectionId {
  return typeof v === 'string' && COLLAPSIBLE_IDS.has(v as CollapsibleSectionId);
}

function isSessionSortKey(v: unknown): v is SessionSortKey {
  return typeof v === 'string' && SESSION_SORT_KEYS.has(v as SessionSortKey);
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

function isPeriodKey(v: unknown): v is PeriodKey {
  return (
    v === '5h' ||
    v === 'today' ||
    v === 'week' ||
    v === 'month' ||
    v === 'all'
  );
}

function isAuditWindowKey(v: unknown): v is AuditWindowKey {
  return v === '5h' || v === 'today' || v === 'week';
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
  let fallbackLang: Language = inferLanguageFromLocale(navigator.language);
  let fallbackTimer: ReturnType<typeof setTimeout> | null = null;
  let copyTimer: ReturnType<typeof setTimeout> | null = null;
  let copySessionTimer: ReturnType<typeof setTimeout> | null = null;
  let resizeRaf: number | null = null;
  let connected = false;
  let hasServerTools = true;
  let inFlightToolCalls = 0;
  let isSilentRefreshing = false;
  let lastRefreshAtMs = 0;

  const state: UIState = createInitialUIState(window.innerWidth || 400);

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
    // Preserve scroll positions and active search input focus across re-renders (e.g. 30s auto-refresh)
    const railScrollTop = root.querySelector<HTMLElement>('.rail-scroll')?.scrollTop ?? 0;
    const tableScrollTop = root.querySelector<HTMLElement>('.table-scroll')?.scrollTop ?? 0;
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

    const nextRail = root.querySelector<HTMLElement>('.rail-scroll');
    if (nextRail && railScrollTop > 0) {
      nextRail.scrollTop = railScrollTop;
    }
    const nextTable = root.querySelector<HTMLElement>('.table-scroll');
    if (nextTable && tableScrollTop > 0) {
      nextTable.scrollTop = tableScrollTop;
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
      if (isPeriodKey(next.selectedPeriod)) {
        state.period = next.selectedPeriod;
      }
      if (isAuditWindowKey(next.safetyAudit.selectedWindow)) {
        state.auditWindow = next.safetyAudit.selectedWindow;
      }
      if (Array.isArray(next.preferences.collapsedSections)) {
        state.collapsedSections = new Set(
          next.preferences.collapsedSections.filter(isCollapsibleSectionId),
        );
      }
    }
    render();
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
    { name: 'Antigravity Usage Monitor', version: '0.2.0' },
    {},
  );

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
      const result = await app.callServerTool({ name, arguments: args });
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
        auditWindow: state.auditWindow,
        forceRescan,
        viewMode: currentViewMode,
      };
      if (
        currentViewMode === 'inline_session' &&
        payload?.activeSession?.conversationId
      ) {
        args.conversationId = payload.activeSession.conversationId;
      }
      await callAppTool('app_refresh_data', args, true);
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
      const result = await app.callServerTool({
        name: 'app_refresh_data',
        arguments: {
          period: state.period,
          auditWindow: state.auditWindow,
          forceRescan: false,
          viewMode: 'dashboard',
        },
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

  async function savePreferences(patch: {
    language?: Language;
    currency?: Currency;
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
      if (
        currentViewMode === 'inline_session' &&
        payload?.activeSession?.conversationId
      ) {
        args.conversationId = payload.activeSession.conversationId;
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
      if (isPeriodKey(rec.period)) {
        state.period = rec.period;
      }
      if (isAuditWindowKey(rec.auditWindow)) {
        state.auditWindow = rec.auditWindow;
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
  root.addEventListener('click', (event) => {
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
        if (isPeriodKey(nextPeriod) && nextPeriod !== state.period) {
          state.period = nextPeriod;
          render();
        }
        break;
      }
      case 'set-audit-window': {
        const nextWin = actionEl.dataset.auditWindow;
        if (isAuditWindowKey(nextWin) && nextWin !== state.auditWindow) {
          state.auditWindow = nextWin;
          render();
        }
        break;
      }
      case 'toggle-language': {
        if (payload) {
          const nextLang: Language =
            payload.preferences.language === 'zh' ? 'en' : 'zh';
          void savePreferences({ language: nextLang });
        }
        break;
      }
      case 'toggle-currency': {
        if (payload) {
          const nextCurrency: Currency =
            payload.preferences.currency === 'USD' ? 'CNY' : 'USD';
          void savePreferences({ currency: nextCurrency });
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
          state.selectedSessionId = sessionId;
          state.auxPickerOpen = false;
          state.sessionsExpanded = false;
          state.narrowSessionQuery = '';
          render();
        }
        break;
      }
      case 'follow-latest': {
        state.selectedSessionId = null;
        state.auxPickerOpen = false;
        state.sessionsExpanded = false;
        state.narrowSessionQuery = '';
        render();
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
            auditWindow: state.auditWindow,
            viewMode: currentViewMode,
          };
          if (
            currentViewMode === 'inline_session' &&
            payload?.activeSession?.conversationId
          ) {
            persistArgs.conversationId = payload.activeSession.conversationId;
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

  root.addEventListener('change', (event) => {
    const target = event.target as HTMLSelectElement | null;
    if (target?.dataset.action === 'set-billing-day') {
      const parsed = Number.parseInt(target.value, 10);
      if (Number.isInteger(parsed) && parsed >= -1 && parsed <= 31) {
        void savePreferences({ billingDay: parsed });
      }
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
        const focusEl = root.querySelector<HTMLElement>('[data-focus-zone]');
        if (focusEl) {
          focusEl.innerHTML = renderWideFocusSession(payload, state);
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
      state.selectedSessionId = chosen.conversationId;
      state.auxPickerOpen = false;
      state.sessionsExpanded = false;
      state.narrowSessionQuery = '';
      render();
    }
  });

  window.addEventListener('resize', () => {
    if (resizeRaf !== null) {
      cancelAnimationFrame(resizeRaf);
    }
    resizeRaf = requestAnimationFrame(() => {
      resizeRaf = null;
      const nextWidth = window.innerWidth || 400;
      const wasWide = state.viewportWidth >= WIDE_BREAKPOINT_PX;
      const isWide = nextWidth >= WIDE_BREAKPOINT_PX;
      state.viewportWidth = nextWidth;
      if (payload && payload.viewMode === 'dashboard' && wasWide !== isWide) {
        render();
      }
    });
  });

  // Visible 30-second silent auto-refresh & foreground resume refresh
  setInterval(() => {
    void silentRefresh();
  }, AUTO_REFRESH_INTERVAL_MS);

  document.addEventListener('visibilitychange', () => {
    if (
      !document.hidden &&
      connected &&
      hasServerTools &&
      payload?.viewMode === 'dashboard' &&
      Date.now() - lastRefreshAtMs >= VISIBILITY_REFRESH_MIN_AGE_MS
    ) {
      void silentRefresh();
    }
  });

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
