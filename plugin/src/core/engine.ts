import type {
  AuditWindowKey,
  DashboardPayload,
  PeriodKey,
  Preferences,
  ViewMode,
} from '../shared/types.ts';
import { aggregateUsage } from './aggregator.ts';
import {
  ConversationTelemetryReader,
  loadNodeSqliteAsync,
  loadNodeSqliteSync,
} from './conversationTelemetry.ts';
import { compactTokens, formatMoney, formatPercentage } from './formatting.ts';
import { readRegularFileLimited } from './fsSafe.ts';
import { UsageLedger } from './ledger.ts';
import { resolvePaths, type PathResolverOptions, type ResolvedPaths } from './paths.ts';
import { PreferencesStore, type PreferencesPatch } from './preferences.ts';
import { isGemini4Model } from './pricing.ts';
import { QuotaEvaluator } from './quota.ts';
import { inspectRunningAgents } from './runningAgents.ts';
import { SafetyAuditMonitor } from './safetyAudit.ts';
import { TranscriptIndex } from './transcript.ts';

export const PLUGIN_VERSION = '0.3.1';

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
  auditWindow?: AuditWindowKey;
  forceRescan?: boolean;
  conversationId?: string;
  sessionLimit?: number;
  now?: Date;
}

export class UsageMonitorEngine {
  public readonly paths: ResolvedPaths;
  private readonly ledger: UsageLedger;
  private readonly transcriptIndex: TranscriptIndex;
  private readonly quotaEvaluator: QuotaEvaluator;
  private readonly safetyAuditMonitor: SafetyAuditMonitor;
  private readonly preferencesStore: PreferencesStore;
  private telemetryReaderInitialized = false;

  constructor(options?: PathResolverOptions) {
    this.paths = resolvePaths(options);
    this.ledger = new UsageLedger(
      this.paths.pluginLedgerPath,
      this.paths.legacyMacLedgerPath,
    );
    const hasAnyConversationsDir = this.paths.transcriptSources.some(
      (s) => s.conversationsDir !== null,
    );
    const syncSqlite = hasAnyConversationsDir ? loadNodeSqliteSync() : null;
    if (!hasAnyConversationsDir || syncSqlite) {
      this.telemetryReaderInitialized = true;
    }
    this.transcriptIndex = new TranscriptIndex(
      this.paths.transcriptSources.map((src) => ({
        source: src.source,
        brainDir: src.brainDir,
        telemetryReader:
          src.conversationsDir && syncSqlite
            ? new ConversationTelemetryReader(src.conversationsDir, syncSqlite)
            : null,
      })),
      this.ledger,
    );
    this.quotaEvaluator = new QuotaEvaluator({ platform: this.paths.platform });
    this.safetyAuditMonitor = new SafetyAuditMonitor({
      desktopLogCandidates: this.paths.desktopLogCandidates,
      cliLogDir: this.paths.cliLogDir,
      ledgerPath: this.paths.pluginSafetyAuditPath,
      legacyReadOnlyPath: this.paths.legacyMacSafetyAuditPath,
    });
    this.preferencesStore = new PreferencesStore(this.paths.preferencesPath, {
      macPlistPath: this.paths.legacyMacPlistPath,
      platform: this.paths.platform,
    });
  }

  public getPreferences(now?: Date): Preferences {
    return this.preferencesStore.load(now);
  }

  public updatePreferences(patch: PreferencesPatch, now?: Date): Preferences {
    return this.preferencesStore.update(patch, now);
  }

  public async buildPayload(options: BuildDashboardOptions): Promise<DashboardPayload> {
    const now = options.now ?? new Date();
    const prefs = this.preferencesStore.load(now);
    const macDefaults = this.preferencesStore.getMacAppDefaults();
    const defaultPeriod: PeriodKey =
      options.viewMode === 'dashboard' ? (macDefaults?.spendTab ?? 'month') : 'today';
    const selectedPeriod: PeriodKey = options.selectedPeriod ?? defaultPeriod;
    const auditWindow: AuditWindowKey =
      options.auditWindow ?? macDefaults?.safetyAuditTab ?? 'today';

    if (!this.telemetryReaderInitialized) {
      this.telemetryReaderInitialized = true;
      const sqliteCtor = await loadNodeSqliteAsync();
      if (sqliteCtor) {
        const readersByBrainDir = new Map<string, ConversationTelemetryReader | null>();
        for (const src of this.paths.transcriptSources) {
          if (src.conversationsDir) {
            readersByBrainDir.set(
              src.brainDir,
              new ConversationTelemetryReader(src.conversationsDir, sqliteCtor),
            );
          }
        }
        if (readersByBrainDir.size > 0) {
          this.transcriptIndex.setTelemetryReaders(readersByBrainDir);
        }
      }
    }

    const quotaCtx = this.quotaEvaluator.loadAndEvaluate(this.paths.snapshotPath, now);
    const scanResult = this.transcriptIndex.refresh({
      forceRescan: options.forceRescan,
      now,
    });
    const agentInfo = await inspectRunningAgents({
      desktopDbCandidates: this.paths.desktopDbCandidates,
      cliDbPath: this.paths.cliDbPath,
      now,
    });

    const savedFullWeekCostUSD =
      macDefaults?.savedFullWeekCostUSD ??
      readLegacyCalibrationPriorCostUSD(
        this.paths.legacyMacQuotaCalibrationPath,
        quotaCtx.payload.email,
      );

    const agg = aggregateUsage({
      records: scanResult.records,
      now,
      officialFiveHourResetMs: quotaCtx.primaryFiveHourResetMs,
      officialWeeklyResetMs: quotaCtx.primaryWeeklyResetMs,
      billingDay: prefs.billingDay,
      savedFullWeekCostUSD,
      savedFullWeekTokens: macDefaults?.savedFullWeekTokens ?? null,
      conversationsById: agentInfo.conversationsById,
      sourcesByConversationId: scanResult.sourcesByConversationId,
      snapshotConversationId: quotaCtx.snapshotConversationId,
      snapshotConversationTitle: quotaCtx.snapshotConversationTitle,
      sessionLimit: options.sessionLimit ?? 30,
      focusConversationId: options.conversationId ?? null,
    });

    const hasGemini4Usage =
      isGemini4Model(quotaCtx.activeModelName) ||
      agg.modelsByPeriod.today.some((m) => isGemini4Model(m.modelId)) ||
      agg.modelsByPeriod.week.some((m) => isGemini4Model(m.modelId));

    const safetyAudit = this.safetyAuditMonitor.refresh({
      now,
      selectedWindow: auditWindow,
      officialFiveHourResetMs: quotaCtx.primaryFiveHourResetMs,
      officialWeeklyResetMs: quotaCtx.primaryWeeklyResetMs,
      visiblePeriods: {
        '5h': agg.periods['5h'],
        today: agg.periods.today,
        week: agg.periods.week,
      },
      hasGemini4Usage,
      forceRescan: options.forceRescan,
    });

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
      dailyTrend: agg.dailyTrend,
      activeSession: agg.activeSession,
      sessions: agg.sessions,
      safetyAudit,
      runningAgents: agentInfo.runningAgents,
    };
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

  if (payload.safetyAudit.shouldDisplay) {
    const w = payload.safetyAudit.windows[payload.safetyAudit.selectedWindow];
    const extra = formatMoney(w.estimatedExtraCostUSD, cur, rate);
    const mult =
      w.burnMultiplier !== null
        ? `${w.burnMultiplier >= 10 ? w.burnMultiplier.toFixed(1) : w.burnMultiplier.toFixed(2)}×`
        : w.estimatedExtraCostUSD > 0
          ? `+${extra}`
          : '-';
    lines.push(
      zh
        ? `后台安全审查（${w.window}）：额外估算 ${extra}，燃烧倍率 ${mult}，S2 ${w.stage2Calls} 次 / S3 ${w.stage3Calls} 次，429 限流 ${w.rateLimit429Count} 次。`
        : `Background safety audit (${w.window}): est. extra ${extra}, burn multiplier ${mult}, S2 ${w.stage2Calls} / S3 ${w.stage3Calls}, 429s ${w.rateLimit429Count}.`,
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

export function formatQuotaAndAuditText(payload: DashboardPayload): string {
  const zh = payload.preferences.language === 'zh';
  const cur = payload.preferences.currency;
  const rate = payload.preferences.cnyRate;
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

  const w = payload.safetyAudit.windows[payload.safetyAudit.selectedWindow];
  if (payload.safetyAudit.shouldDisplay) {
    const extra = formatMoney(w.estimatedExtraCostUSD, cur, rate);
    const mult =
      w.burnMultiplier !== null
        ? `${w.burnMultiplier >= 10 ? w.burnMultiplier.toFixed(1) : w.burnMultiplier.toFixed(2)}×`
        : w.estimatedExtraCostUSD > 0
          ? `+${extra}`
          : '-';
    const s3FailPart =
      (w.stage3Failed ?? 0) > 0
        ? zh
          ? `，失败 ${w.stage3Failed}`
          : `, ${w.stage3Failed} failed`
        : '';
    lines.push(
      zh
        ? `后台安全审查（${w.window}）：S1 ${w.stage1Triggered}/${w.stage1Total} 触发，S2 ${w.stage2Calls} 次（失败 ${w.stage2Failed ?? 0}），S3 ${w.stage3Calls} 次（误报 ${w.stage3FalsePositives}${s3FailPart}，均长 ${w.stage3AvgChars} 字符），额外估算 ${extra}（燃烧倍率 ${mult}），429 限流 ${w.rateLimit429Count} 次，阻塞 ${w.totalBlockedSeconds.toFixed(1)}s。`
        : `Safety audit (${w.window}): S1 ${w.stage1Triggered}/${w.stage1Total} triggered, S2 ${w.stage2Calls} (${w.stage2Failed ?? 0} failed), S3 ${w.stage3Calls} (FP ${w.stage3FalsePositives}${s3FailPart}, avg ${w.stage3AvgChars} chars), est. extra ${extra} (${mult}), 429s ${w.rateLimit429Count}, blocked ${w.totalBlockedSeconds.toFixed(1)}s.`,
    );
  } else {
    lines.push(
      zh
        ? '后台安全审查：当前未检测到审查日志事件。'
        : 'Safety audit: no background safety audit events detected.',
    );
  }

  return lines.join('\n');
}
