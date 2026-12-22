import type {
  DashboardPayload,
  PeriodKey,
  Preferences,
  SessionRequestsPayload,
  SessionSource,
  TranscriptRecord,
  ViewMode,
} from '../shared/types.ts';
import { aggregateUsage } from './aggregator.ts';
import { getActiveCatalog, getActiveCatalogGeneration } from './catalogStore.ts';
import { CatalogSyncManager } from './catalogSync.ts';
import {
  ConversationTelemetryReader,
  loadNodeSqliteAsync,
  loadNodeSqliteSync,
  type SqliteDatabaseSyncCtor,
} from './conversationTelemetry.ts';
import { compactTokens, formatMoney, formatPercentage } from './formatting.ts';
import { readRegularFileLimited } from './fsSafe.ts';
import { UsageLedger } from './ledger.ts';
import {
  computeSourcesWatchSignature,
  resolveExtraSources,
  resolvePaths,
  type PathResolverOptions,
  type ResolvedExternalSource,
  type ResolvedPaths,
} from './paths.ts';
import { PreferencesStore, type PreferencesPatch } from './preferences.ts';
import { QuotaEvaluator } from './quota.ts';
import { analyzeSessionRouting, buildModelBaselineIndex } from './routingAnomaly.ts';
import {
  AgentInspectionCache,
  inspectRunningAgents,
  type AgentInspectionResult,
} from './runningAgents.ts';
import { buildSessionRequestItems } from './sessionDetails.ts';
import {
  SourceAttributionStore,
  type ConversationAttributionEntry,
} from './sourceAttribution.ts';
import { ConversationTopologyStore } from './topologyStore.ts';
import { TranscriptIndex, type TranscriptSourceConfig } from './transcript.ts';

export const PLUGIN_VERSION = '0.7.0';

function readLegacyCalibrationPriorCostUSD(
  calibrationPath: string | null,
  email: string | null,
): number | null {
  if (!calibrationPath) return null;
  const read = readRegularFileLimited(calibrationPath, 2 * 1024 * 1024);
  if (!read) return null;
  try {
    const parsed: unknown = JSON.parse(read.data.toString('utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null;
    const obj = parsed as Record<string, unknown>;
    if (obj.version !== 1 || !obj.windows || typeof obj.windows !== 'object' || Array.isArray(obj.windows)) {
      return null;
    }
    const windows = obj.windows as Record<string, unknown>;
    const normalized = (email ?? '').trim().toLowerCase() || 'default';
    const preferredKey = `${normalized}|weekly`;
    const candidate =
      windows[preferredKey] ??
      windows['default|weekly'] ??
      (Object.keys(windows).length === 1 ? Object.values(windows)[0] : null);
    if (!candidate || typeof candidate !== 'object') return null;
    const prior = (candidate as Record<string, unknown>).priorCostUSD;
    return typeof prior === 'number' && Number.isFinite(prior) && prior > 0 ? prior : null;
  } catch {
    return null;
  }
}

export interface BuildDashboardOptions {
  viewMode: ViewMode;
  selectedPeriod?: PeriodKey;
  forceRescan?: boolean;
  conversationId?: string;
  sessionLimit?: number;
  now?: Date;
}

export interface UsageMonitorEngineOptions extends PathResolverOptions {
  catalogSourceUrl?: string;
  catalogFetchImpl?: typeof fetch;
  enableRemoteCatalogSync?: boolean;
  catalogRefreshIntervalMs?: number;
  catalogFailureBackoffMs?: number;
}

export class UsageMonitorEngine {
  public readonly paths: ResolvedPaths;
  private readonly ledger: UsageLedger;
  private readonly attributionStore: SourceAttributionStore;
  private readonly topologyStore: ConversationTopologyStore;
  private readonly catalogSync: CatalogSyncManager;
  private readonly agentInspectionCache = new AgentInspectionCache();
  private readonly transcriptIndex: TranscriptIndex;
  private readonly quotaEvaluator: QuotaEvaluator;
  private readonly preferencesStore: PreferencesStore;
  private sqliteCtor: SqliteDatabaseSyncCtor | null = null;
  private telemetryReaderInitialized = false;
  private lastSourcesSignature: string | null = null;
  private activeExtraSources: ResolvedExternalSource[] = [];

  constructor(options?: UsageMonitorEngineOptions) {
    this.paths = resolvePaths(options);
    const isIsolatedTestConfig = Boolean(
      this.paths.isCustomBrainDir ||
        options?.homeDir ||
        options?.dataDir ||
        options?.env,
    );
    this.catalogSync = new CatalogSyncManager({
      pluginCachePath: this.paths.pluginPricingCatalogPath,
      legacyMacCachePath: this.paths.legacyMacPricingCatalogPath,
      sourceUrl: options?.catalogSourceUrl,
      fetchImpl: options?.catalogFetchImpl,
      remoteRefreshEnabled: options?.enableRemoteCatalogSync ?? !isIsolatedTestConfig,
      refreshIntervalMs: options?.catalogRefreshIntervalMs,
      failureBackoffMs: options?.catalogFailureBackoffMs,
    });
    this.catalogSync.loadCachedCatalogs();
    this.ledger = new UsageLedger(
      this.paths.pluginLedgerPath,
      this.paths.legacyMacLedgerPath,
    );
    this.attributionStore = new SourceAttributionStore(
      this.paths.pluginAttributionPath,
      this.paths.legacyMacAttributionPath,
    );
    this.topologyStore = new ConversationTopologyStore(
      this.paths.pluginTopologyPath,
      this.paths.legacyMacTopologyPath,
    );
    this.sqliteCtor = loadNodeSqliteSync();
    if (this.sqliteCtor) {
      this.telemetryReaderInitialized = true;
    }
    this.transcriptIndex = new TranscriptIndex(
      this.buildTranscriptSourceConfigs([]),
      this.ledger,
    );
    this.quotaEvaluator = new QuotaEvaluator({ platform: this.paths.platform });
    this.preferencesStore = new PreferencesStore(this.paths.preferencesPath, {
      macPlistPath: this.paths.legacyMacPlistPath,
      platform: this.paths.platform,
    });
  }

  public close(options?: { flush?: boolean; now?: Date }): void {
    this.topologyStore.close(options);
  }

  public getPreferences(now?: Date): Preferences {
    return this.preferencesStore.load(now);
  }

  public updatePreferences(patch: PreferencesPatch, now?: Date): Preferences {
    return this.preferencesStore.update(patch, now);
  }

  public refreshPricingCatalogIfStale(options?: { force?: boolean; now?: Date }): Promise<boolean> {
    return this.catalogSync.refreshIfStale(options);
  }

  private buildTranscriptSourceConfigs(
    extraSources: ResolvedExternalSource[],
  ): TranscriptSourceConfig[] {
    const configs: TranscriptSourceConfig[] = this.paths.transcriptSources.map((src) => ({
      source: src.source,
      sourceId: src.sourceId,
      ...(src.sourceLabel ? { sourceLabel: src.sourceLabel } : {}),
      brainDir: src.brainDir,
      telemetryReader:
        src.conversationsDir && this.sqliteCtor
          ? new ConversationTelemetryReader(src.conversationsDir, this.sqliteCtor)
          : null,
    }));
    for (const ext of extraSources) {
      if (ext.canScanFilesystem === false) continue;
      configs.push({
        source: 'external',
        sourceId: ext.id,
        sourceLabel: ext.label,
        brainDir: ext.brainDir,
        telemetryReader:
          ext.conversationsDir && this.sqliteCtor
            ? new ConversationTelemetryReader(ext.conversationsDir, this.sqliteCtor)
            : null,
      });
    }
    return configs;
  }

  private async syncExternalSourcesAndTelemetryReaders(
    force = false,
  ): Promise<ResolvedExternalSource[]> {
    let readerNewlyLoaded = false;
    if (!this.telemetryReaderInitialized) {
      this.telemetryReaderInitialized = true;
      const loaded = await loadNodeSqliteAsync();
      if (loaded) {
        this.sqliteCtor = loaded;
        readerNewlyLoaded = true;
      }
    }

    const sig = computeSourcesWatchSignature(this.paths);
    if (force || sig !== this.lastSourcesSignature || readerNewlyLoaded) {
      this.lastSourcesSignature = sig;
      this.activeExtraSources = resolveExtraSources({ paths: this.paths });
      this.transcriptIndex.updateSources(this.buildTranscriptSourceConfigs(this.activeExtraSources));
    }
    return this.activeExtraSources;
  }

  private buildActiveExternalLookup(
    extraSources: ResolvedExternalSource[],
  ): Map<string, ResolvedExternalSource> {
    const lookup = new Map<string, ResolvedExternalSource>();
    for (const src of extraSources) {
      lookup.set(src.id, src);
    }
    for (const src of extraSources) {
      for (const aliasId of src.aliasIds ?? []) {
        if (!lookup.has(aliasId)) {
          lookup.set(aliasId, src);
        }
      }
    }
    return lookup;
  }

  private reconcileAttributionAndVisibility(
    scanResult: ReturnType<TranscriptIndex['refresh']>,
    extraSources: ResolvedExternalSource[],
    now: Date,
  ) {
    const liveUpdates: Record<string, ConversationAttributionEntry> = {};
    if (scanResult.sourcesByConversationId) {
      for (const [cid, kind] of scanResult.sourcesByConversationId.entries()) {
        const sourceId = scanResult.sourceIdsByConversationId?.get(cid) ?? kind;
        const label = scanResult.sourceLabelsByConversationId?.get(cid);
        liveUpdates[cid] = {
          sourceId,
          kind,
          ...(label ? { label } : {}),
        };
      }
    }
    let persistedAttribution = this.attributionStore.mergeAndPersist(liveUpdates, now);

    const activeSourceById = this.buildActiveExternalLookup(extraSources);
    const aliasMigrations: Record<string, ConversationAttributionEntry> = {};
    for (const [cid, attr] of persistedAttribution.entries()) {
      if (attr.kind !== 'external') continue;
      const matched = activeSourceById.get(attr.sourceId);
      if (matched && matched.id !== attr.sourceId && !liveUpdates[cid]) {
        aliasMigrations[cid] = {
          sourceId: matched.id,
          kind: 'external',
          label: matched.label,
        };
      }
    }
    if (Object.keys(aliasMigrations).length > 0) {
      persistedAttribution = this.attributionStore.mergeAndPersist(aliasMigrations, now);
    }

    const mergedSourcesById = new Map<string, SessionSource>();
    const mergedLabelsById = new Map<string, string>();
    const excludedExternalConversationIds = new Set<string>();
    const calibrationExcludedConversationIds = new Set<string>();

    for (const [cid, attr] of persistedAttribution.entries()) {
      if (attr.kind === 'external') {
        const matched = activeSourceById.get(attr.sourceId);
        if (!matched) {
          excludedExternalConversationIds.add(cid);
          continue;
        }
        mergedSourcesById.set(cid, 'external');
        mergedLabelsById.set(cid, matched.label || attr.label || 'External');
        if (!matched.includeInQuotaCalibration) {
          calibrationExcludedConversationIds.add(cid);
        }
      } else {
        mergedSourcesById.set(cid, attr.kind);
        if (attr.label) {
          mergedLabelsById.set(cid, attr.label);
        }
      }
    }

    if (scanResult.sourcesByConversationId) {
      for (const [cid, kind] of scanResult.sourcesByConversationId.entries()) {
        if (excludedExternalConversationIds.has(cid)) continue;
        mergedSourcesById.set(cid, kind);
        if (kind === 'external') {
          const sourceId = scanResult.sourceIdsByConversationId?.get(cid) ?? kind;
          const matched = activeSourceById.get(sourceId);
          if (!matched || !matched.includeInQuotaCalibration) {
            calibrationExcludedConversationIds.add(cid);
          }
        }
      }
    }
    if (scanResult.sourceLabelsByConversationId) {
      for (const [cid, label] of scanResult.sourceLabelsByConversationId.entries()) {
        if (!excludedExternalConversationIds.has(cid)) {
          mergedLabelsById.set(cid, label);
        }
      }
    }

    const visibleRecords =
      excludedExternalConversationIds.size > 0
        ? scanResult.records.filter((r) => !excludedExternalConversationIds.has(r.conversationId))
        : scanResult.records;

    return {
      visibleRecords,
      mergedSourcesById,
      mergedLabelsById,
      calibrationExcludedConversationIds,
    };
  }

  private async inspectAgentsWithTopology(
    extraSources: ResolvedExternalSource[],
    now: Date,
    derivedParentByConversationId?: ReadonlyMap<string, string>,
  ): Promise<AgentInspectionResult> {
    const persisted = this.topologyStore.snapshot(now);
    const agentInfo = await inspectRunningAgents({
      desktopDbCandidates: this.paths.desktopDbCandidates,
      cliDbPath: this.paths.cliDbPath,
      externalSources: extraSources
        .filter((s) => s.canScanFilesystem !== false)
        .map((s) => ({
          sourceId: s.id,
          label: s.label,
          dbPath: s.summaryDbPath,
          brainDir: s.brainDir,
        })),
      brainDirs: this.transcriptIndex.getBrainDirs(),
      now,
      cache: this.agentInspectionCache,
      persistedTopology: persisted,
      derivedParentByConversationId,
    });

    const mergedNodes = this.topologyStore.mergeAndPersist(
      agentInfo.liveTopologyRows,
      agentInfo.swarmCoordinatorIds,
      now,
    );

    for (const [cid, node] of mergedNodes.entries()) {
      const existing = agentInfo.conversationsById.get(cid);
      if (existing) {
        existing.parentConversationId = node.parentConversationId;
        existing.rootConversationId = node.rootConversationId;
        existing.nestingDepth = node.nestingDepth;
        existing.collaborationMode = node.mode;
        existing.isBuiltinSubagent = node.isBuiltinSubagent;
        if (node.agentName) {
          existing.agentName = node.agentName;
        }
      } else {
        agentInfo.conversationsById.set(cid, {
          conversationId: cid,
          title: '',
          isRunning: false,
          subagentCount: 0,
          lastModifiedMs: null,
          nestingDepth: node.nestingDepth,
          parentConversationId: node.parentConversationId,
          agentName: '',
          rootConversationId: node.rootConversationId,
          collaborationMode: node.mode,
          isBuiltinSubagent: node.isBuiltinSubagent,
        });
      }
    }

    return agentInfo;
  }

  public async buildPayload(options: BuildDashboardOptions): Promise<DashboardPayload> {
    const now = options.now ?? new Date();
    const prefs = this.preferencesStore.load(now);
    const macDefaults = this.preferencesStore.getMacAppDefaults();
    const defaultPeriod: PeriodKey =
      options.viewMode === 'dashboard' ? (macDefaults?.spendTab ?? 'month') : 'today';
    const selectedPeriod: PeriodKey = options.selectedPeriod ?? defaultPeriod;

    this.catalogSync.syncFromDiskMirrorIfChanged(now);
    void this.catalogSync.refreshIfStale({ now }).catch(() => {});

    const extraSources = await this.syncExternalSourcesAndTelemetryReaders(Boolean(options.forceRescan));
    const maxAttempts = 3;

    for (let attempt = 0; attempt < maxAttempts; attempt += 1) {
      const activeCatalog = getActiveCatalog();

      const quotaCtx = this.quotaEvaluator.loadAndEvaluate(this.paths.snapshotPath, now);
      const scanResult = this.transcriptIndex.refresh({
        forceRescan: attempt === 0 ? options.forceRescan : false,
        now,
        catalog: activeCatalog,
      });

      const {
        visibleRecords,
        mergedSourcesById,
        mergedLabelsById,
        calibrationExcludedConversationIds,
      } = this.reconcileAttributionAndVisibility(scanResult, extraSources, now);

      const agentInfo = await this.inspectAgentsWithTopology(
        extraSources,
        now,
        scanResult.derivedParentByConversationId,
      );

      if (getActiveCatalogGeneration() !== activeCatalog.generation) {
        continue;
      }

      const savedFullWeekCostUSD =
        macDefaults?.savedFullWeekCostUSD ??
        readLegacyCalibrationPriorCostUSD(
          this.paths.legacyMacQuotaCalibrationPath,
          quotaCtx.payload.email,
        );

      const agg = aggregateUsage({
        records: visibleRecords,
        now,
        officialFiveHourResetMs: quotaCtx.primaryFiveHourResetMs,
        officialWeeklyResetMs: quotaCtx.primaryWeeklyResetMs,
        officialWeeklyUsedFraction: quotaCtx.primaryWeeklyUsedFraction,
        officialQuotaIsStale: quotaCtx.payload.isStale,
        officialWeeklyResetElapsed: quotaCtx.primaryWeeklyResetElapsed,
        billingDay: prefs.billingDay,
        savedFullWeekCostUSD,
        savedFullWeekTokens: macDefaults?.savedFullWeekTokens ?? null,
        conversationsById: agentInfo.conversationsById,
        sourcesByConversationId: mergedSourcesById,
        sourceLabelsByConversationId: mergedLabelsById,
        snapshotConversationId: quotaCtx.snapshotConversationId,
        snapshotConversationTitle: quotaCtx.snapshotConversationTitle,
        sessionLimit: options.sessionLimit ?? 30,
        focusConversationId: options.conversationId ?? null,
        evidenceByConversationId: scanResult.evidenceByConversationId,
        switchSignalsByConversationId: scanResult.switchSignalsByConversationId,
        evidenceRevision: scanResult.evidenceRevision,
        calibrationExcludedConversationIds,
        ...(prefs.routingReadEventKeys && prefs.routingReadEventKeys.length > 0
          ? { routingReadEventKeys: new Set(prefs.routingReadEventKeys) }
          : {}),
        catalog: activeCatalog,
      });

      if (getActiveCatalogGeneration() !== activeCatalog.generation) {
        continue;
      }

      return {
        schemaVersion: 1,
        pluginVersion: PLUGIN_VERSION,
        platform: this.paths.platform,
        generatedAt: now.toISOString(),
        viewMode: options.viewMode,
        selectedPeriod,
        preferences: prefs,
        officialQuota: quotaCtx.payload,
        periods: agg.periods,
        modelsByPeriod: agg.modelsByPeriod,
        collaborationByPeriod: agg.collaborationByPeriod,
        dailyTrend: agg.dailyTrend,
        activeSession: agg.activeSession,
        ...(agg.activeSessionExplicit ? { activeSessionExplicit: true } : {}),
        sessions: agg.sessions,
        runningAgents: agentInfo.runningAgents,
        routingSummary: agg.routingSummary,
        baselineRevision: agg.baselineRevision,
      };
    }

    throw new Error('Pricing catalog generation changed repeatedly during buildPayload; aborted stale result');
  }

  public async getSessionRequests(options: {
    conversationId: string;
    forceRescan?: boolean;
    now?: Date;
  }): Promise<SessionRequestsPayload> {
    const now = options.now ?? new Date();
    this.catalogSync.syncFromDiskMirrorIfChanged(now);
    void this.catalogSync.refreshIfStale({ now }).catch(() => {});

    const extraSources = await this.syncExternalSourcesAndTelemetryReaders(Boolean(options.forceRescan));
    const rawId = options.conversationId.trim().replace(/^conversation:\/\//i, '');
    const needle = rawId.toLowerCase();
    const maxAttempts = 3;

    for (let attempt = 0; attempt < maxAttempts; attempt += 1) {
      const activeCatalog = getActiveCatalog();

      const quotaCtx = this.quotaEvaluator.loadAndEvaluate(this.paths.snapshotPath, now);
      const scanResult = this.transcriptIndex.refresh({
        forceRescan: attempt === 0 ? options.forceRescan : false,
        now,
        catalog: activeCatalog,
      });
      const { visibleRecords } = this.reconcileAttributionAndVisibility(scanResult, extraSources, now);
      const agentInfo = await this.inspectAgentsWithTopology(
        extraSources,
        now,
        scanResult.derivedParentByConversationId,
      );

      if (getActiveCatalogGeneration() !== activeCatalog.generation) {
        continue;
      }

      const recordsByConv = new Map<string, TranscriptRecord[]>();
      for (const rec of visibleRecords) {
        let list = recordsByConv.get(rec.conversationId);
        if (!list) {
          list = [];
          recordsByConv.set(rec.conversationId, list);
        }
        list.push(rec);
      }

      let resolvedId: string | null = null;
      if (needle) {
        if (recordsByConv.has(rawId)) {
          resolvedId = rawId;
        } else {
          for (const cid of recordsByConv.keys()) {
            if (cid.toLowerCase() === needle) {
              resolvedId = cid;
              break;
            }
          }
          if (!resolvedId) {
            const prefixMatches: string[] = [];
            for (const cid of recordsByConv.keys()) {
              if (cid.toLowerCase().startsWith(needle)) {
                prefixMatches.push(cid);
              }
            }
            if (prefixMatches.length === 1) {
              resolvedId = prefixMatches[0];
            }
          }
        }
      }

      const resolveTitle = (cid: string): string => {
        const meta = cid ? agentInfo.conversationsById.get(cid) : undefined;
        const shortId = cid.slice(0, 8);
        return (
          meta?.title ||
          (quotaCtx.snapshotConversationId === cid && quotaCtx.snapshotConversationTitle
            ? quotaCtx.snapshotConversationTitle
            : shortId)
        );
      };

      if (!resolvedId) {
        const shortId = rawId.slice(0, 8);
        return {
          schemaVersion: 1,
          conversationId: rawId,
          shortId,
          title: resolveTitle(rawId),
          totalCount: 0,
          estimatedCostUSD: 0,
          compactionCount: 0,
          peakTurnIndex: null,
          requests: [],
        };
      }

      const convRecords = recordsByConv.get(resolvedId) ?? [];
      const baselineIndex = buildModelBaselineIndex(
        scanResult.records,
        now.getTime(),
        scanResult.evidenceByConversationId,
        activeCatalog.modelEnums,
        activeCatalog,
      );
      const routingAnalysis = analyzeSessionRouting({
        conversationId: resolvedId,
        records: convRecords,
        evidenceByKey: scanResult.evidenceByConversationId?.get(resolvedId),
        switchSignalsByKey: scanResult.switchSignalsByConversationId?.get(resolvedId),
        baselineIndex,
        knownEnums: activeCatalog.modelEnums,
        evidenceRevision: scanResult.evidenceRevision,
        catalog: activeCatalog,
      });
      const details = buildSessionRequestItems(convRecords, routingAnalysis, activeCatalog);

      if (getActiveCatalogGeneration() !== activeCatalog.generation) {
        continue;
      }

      return {
        schemaVersion: 1,
        conversationId: resolvedId,
        shortId: resolvedId.slice(0, 8),
        title: resolveTitle(resolvedId),
        totalCount: details.items.length,
        estimatedCostUSD: details.totalCostUSD,
        compactionCount: details.compactionCount,
        peakTurnIndex: details.peakTurnIndex,
        requests: details.items,
        ...(details.routingSummary ? { routingSummary: details.routingSummary } : {}),
      };
    }

    throw new Error('Pricing catalog generation changed repeatedly during getSessionRequests; aborted stale result');
  }
}

export function formatSummaryText(payload: DashboardPayload): string {
  const zh = payload.preferences.language === 'zh';
  const cur = payload.preferences.currency;
  const rate = payload.preferences.cnyRate;
  const p = payload.periods[payload.selectedPeriod];
  const cost = formatMoney(p.estimatedCostUSD, cur, rate);
  const savings = formatMoney(p.cacheSavingsUSD, cur, rate);
  const hit = formatPercentage(p.cacheHitRate);
  const tokens = compactTokens(p.totalTokens);

  const lines: string[] = [];
  if (zh) {
    lines.push(
      `Antigravity 本地用量（${p.labelZh} · ${p.periodRangeZh}）：估算等值 API 费用 ${cost}（缓存节省 ${savings}，命中率 ${hit}，总 Token ${tokens}，请求 ${p.requestCount} 次）。`,
    );
  } else {
    lines.push(
      `Antigravity local usage (${p.labelEn} · ${p.periodRangeEn}): estimated API-equivalent cost ${cost} (cache savings ${savings}, hit rate ${hit}, total tokens ${tokens}, ${p.requestCount} requests).`,
    );
  }

  if (payload.officialQuota.hasSnapshot && payload.officialQuota.buckets.length > 0) {
    const bucketSummary = payload.officialQuota.buckets
      .slice(0, 2)
      .map((b) =>
        zh
          ? `${b.displayNameZh} 已用 ${b.usedPercentageInt}%${b.isOverPace ? '（超速）' : ''}（${b.resetInZh}后重置）`
          : `${b.displayNameEn} ${b.usedPercentageInt}% used${b.isOverPace ? ' (over pace)' : ''} (resets in ${b.resetInEn})`,
      )
      .join(zh ? '；' : '; ');
    lines.push(zh ? `官方配额：${bucketSummary}。` : `Official quota: ${bucketSummary}.`);
  } else {
    lines.push(
      zh
        ? '官方配额：未检测到本地 statusLine 快照（仅读取本地文件，未修改任何配置）。'
        : 'Official quota: no local statusLine snapshot detected (strictly read-only).',
    );
  }

  if (payload.activeSession) {
    const s = payload.activeSession;
    const sCost = formatMoney(s.estimatedCostUSD, cur, rate);
    lines.push(
      zh
        ? `当前/最近会话「${s.title}」（${s.displayModel}）：估算 ${sCost}，${compactTokens(s.totalTokens)} tokens，${s.turnCount} 步。`
        : `Active/latest session "${s.title}" (${s.displayModel}): est. ${sCost}, ${compactTokens(s.totalTokens)} tokens, ${s.turnCount} turns.`,
    );
  }

  return lines.join('\n');
}

export function formatSessionText(payload: DashboardPayload): string {
  const zh = payload.preferences.language === 'zh';
  const cur = payload.preferences.currency;
  const rate = payload.preferences.cnyRate;

  if (!payload.activeSession && payload.sessions.length === 0) {
    return zh
      ? '暂未扫描到本地对话日志记录（纯本地只读统计）。'
      : 'No local transcript records found yet (strictly local read-only analytics).';
  }

  const lines: string[] = [];
  if (payload.activeSession) {
    const s = payload.activeSession;
    lines.push(
      zh
        ? `焦点会话「${s.title}」(${s.shortId})：主模型 ${s.displayModel}，估算等值 API 费用 ${formatMoney(s.estimatedCostUSD, cur, rate)}（缓存节省 ${formatMoney(s.cacheSavingsUSD, cur, rate)}，命中率 ${formatPercentage(s.cacheHitRate)}），共 ${compactTokens(s.totalTokens)} tokens（${s.turnCount} 步）。`
        : `Session "${s.title}" (${s.shortId}): ${s.displayModel}, est. API-equivalent cost ${formatMoney(s.estimatedCostUSD, cur, rate)} (saved ${formatMoney(s.cacheSavingsUSD, cur, rate)}, hit ${formatPercentage(s.cacheHitRate)}), ${compactTokens(s.totalTokens)} tokens (${s.turnCount} turns).`,
    );
  }
  const top = payload.sessions.slice(0, 5);
  if (top.length > 0) {
    lines.push(zh ? '近期会话估算（按最近活跃）：' : 'Recent sessions (by activity):');
    for (const s of top) {
      lines.push(
        `- ${s.title} (${s.shortId}) · ${s.displayModel} · ${formatMoney(s.estimatedCostUSD, cur, rate)} · ${compactTokens(s.totalTokens)} tokens`,
      );
    }
  }
  return lines.join('\n');
}

export function formatQuotaText(payload: DashboardPayload): string {
  const zh = payload.preferences.language === 'zh';
  const lines: string[] = [];

  if (payload.officialQuota.hasSnapshot) {
    lines.push(
      zh
        ? `官方配额快照（同步于 ${payload.officialQuota.syncedAgeZh}${payload.officialQuota.planTier ? ` · ${payload.officialQuota.planTier}` : ''}）：`
        : `Official quota snapshot (synced ${payload.officialQuota.syncedAgeEn}${payload.officialQuota.planTier ? ` · ${payload.officialQuota.planTier}` : ''}):`,
    );
    for (const b of payload.officialQuota.buckets) {
      const safeStr =
        b.safeLinePercentageInt !== null
          ? zh
            ? `，安全线 ${b.safeLinePercentageInt}%`
            : `, safe line ${b.safeLinePercentageInt}%`
          : '';
      lines.push(
        zh
          ? `- ${b.displayNameZh}：已用 ${b.usedPercentageInt}%（剩余 ${b.remainingPercentageInt}%${safeStr}${b.isOverPace ? '，已超速' : ''}），${b.resetInZh}后重置`
          : `- ${b.displayNameEn}: ${b.usedPercentageInt}% used (${b.remainingPercentageInt}% left${safeStr}${b.isOverPace ? ', over pace' : ''}), resets in ${b.resetInEn}`,
      );
    }
  } else {
    lines.push(
      zh
        ? `未检测到本地 statusLine 快照。可手动配置只读桥接：${payload.officialQuota.setupHintCommand}`
        : `No local statusLine snapshot found. Configure a read-only bridge: ${payload.officialQuota.setupHintCommand}`,
    );
  }

  return lines.join('\n');
}

export function formatSessionRequestsText(
  payload: SessionRequestsPayload,
  preferences: Preferences,
): string {
  const zh = preferences.language === 'zh';
  const cost = formatMoney(payload.estimatedCostUSD, preferences.currency, preferences.cnyRate);
  if (payload.totalCount === 0) {
    return zh
      ? `未找到会话「${payload.title || payload.conversationId}」的单次请求记录。`
      : `No per-turn request records found for session "${payload.title || payload.conversationId}".`;
  }
  const peakPart =
    payload.peakTurnIndex !== null
      ? zh
        ? `，最贵单次 #${payload.peakTurnIndex}`
        : `, peak turn #${payload.peakTurnIndex}`
      : '';
  const compactPart =
    payload.compactionCount > 0
      ? zh
        ? `，已压缩 ${payload.compactionCount} 次`
        : `, compacted ${payload.compactionCount}x`
      : '';
  return zh
    ? `会话「${payload.title}」(${payload.shortId})：共 ${payload.totalCount} 次请求，估算费用 ${cost}${peakPart}${compactPart}。`
    : `Session "${payload.title}" (${payload.shortId}): ${payload.totalCount} requests, est. cost ${cost}${peakPart}${compactPart}.`;
}
