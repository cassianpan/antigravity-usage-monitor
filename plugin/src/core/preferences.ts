import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import type {
  CollapsibleSectionId,
  Currency,
  Language,
  Preferences,
} from '../shared/types.ts';
import { loadVersionedJson, savePrivateFileAtomic } from './fsSafe.ts';

const VALID_COLLAPSIBLE_SECTIONS = new Set<CollapsibleSectionId>([
  'quota',
  'output-speed',
  'spend',
  'models',
  'sessions',
]);

const MAX_PLIST_BYTES = 4 * 1024 * 1024;
const MAC_DEFAULTS_CACHE_CAP = 16;
const MAX_ROUTING_READ_EVENT_KEYS = 300;
const ROUTING_READ_TTL_MS = 30 * 86_400 * 1000;
const MAC_APP_DOMAIN = 'com.cassian.antigravity-usage-monitor';
const LIVE_DOMAIN_TTL_MS = 1500;
const SYSTEM_LANG_TTL_MS = 60_000;
const FORBIDDEN_RECORD_KEYS = new Set(['__proto__', 'constructor', 'prototype']);

export const DEFAULT_PREFERENCES: Preferences = {
  language: 'zh',
  currency: 'USD',
  billingDay: 0,
  cnyRate: 7.2,
  collapsedSections: [],
  showCollapsedPeakCost: true,
};

export interface PreferencesOverrides {
  language?: boolean;
  currency?: boolean;
  billingDay?: boolean;
  cnyRate?: boolean;
  showCollapsedPeakCost?: boolean;
}

export type MacSpendTab = 'month' | 'week' | 'today';

export interface MacAppDefaults {
  billingDay: number | null;
  currency: Currency | null;
  language: Language | null;
  cnyRate: number | null;
  savedFullWeekCostUSD: number | null;
  savedFullWeekTokens: number | null;
  spendTab?: MacSpendTab | null;
  showCollapsedPeakCost?: boolean | null;
  routingReadEventKeys?: Record<string, number> | null;
}

interface PreferencesFile {
  version: number;
  updatedAt: string;
  language: Language;
  currency: Currency;
  billingDay: number;
  cnyRate: number;
  collapsedSections?: CollapsibleSectionId[];
  showCollapsedPeakCost?: boolean;
  routingReadEventKeys?: Record<string, number>;
  overrides?: PreferencesOverrides;
}

export interface PreferencesPatch {
  language?: Language;
  currency?: Currency;
  /** 1..31 for billing day, 0 for rolling 30 days, or -1 to follow macOS app setting. */
  billingDay?: number;
  cnyRate?: number;
  collapsedSections?: string[];
  showCollapsedPeakCost?: boolean;
  /** Mark specific routing anomaly event keys as acknowledged by the user. */
  markRoutingReadKeys?: string[];
}

export interface PreferencesStoreOptions {
  macPlistPath?: string | null;
  platform?: NodeJS.Platform;
  macDefaultsReader?: () => MacAppDefaults | null;
}

interface CachedMacDefaults {
  signature: string;
  fetchedAtMs: number;
  value: MacAppDefaults | null;
}

const macDefaultsCache = new Map<string, CachedMacDefaults>();
let cachedSystemLanguage: { value: Language; expiresAtMs: number } | null = null;

export function clearMacAppDefaultsCache(): void {
  macDefaultsCache.clear();
  cachedSystemLanguage = null;
}

export function resolveMacSystemLanguage(
  options?: { platform?: NodeJS.Platform; defaultsBin?: string },
): Language {
  const platform = options?.platform ?? process.platform;
  if (platform !== 'darwin') {
    const envLang = (process.env.LC_ALL || process.env.LANG || '').toLowerCase();
    return envLang.startsWith('en') ? 'en' : 'zh';
  }
  const nowMs = Date.now();
  if (cachedSystemLanguage && nowMs < cachedSystemLanguage.expiresAtMs) {
    return cachedSystemLanguage.value;
  }

  let resolved: Language = 'zh';
  try {
    const defaultsBin = options?.defaultsBin ?? '/usr/bin/defaults';
    const out = execFileSync(defaultsBin, ['read', '-g', 'AppleLanguages'], {
      encoding: 'utf8',
      timeout: 1500,
      maxBuffer: 64 * 1024,
      stdio: ['ignore', 'pipe', 'ignore'],
    });
    const match = out.match(/"?([A-Za-z]{2,3}(?:-[A-Za-z0-9]+)*)"?/);
    if (match?.[1]) {
      resolved = match[1].toLowerCase().startsWith('zh') ? 'zh' : 'en';
    }
  } catch {
    const envLang = (process.env.LC_ALL || process.env.LANG || '').toLowerCase();
    resolved = envLang.startsWith('en') && envLang !== 'en_us.utf-8' ? 'en' : 'zh';
  }

  cachedSystemLanguage = { value: resolved, expiresAtMs: nowMs + SYSTEM_LANG_TTL_MS };
  return resolved;
}

export function parseMacAppDefaultsObject(
  raw: unknown,
  options?: { systemLanguage?: Language | null; applyClientFallbacks?: boolean },
): MacAppDefaults | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;

  let billingDay: number | null = null;
  const rawBilling = obj['subscription.billingDay'];
  if (typeof rawBilling === 'number' && Number.isFinite(rawBilling)) {
    billingDay = Math.max(0, Math.min(31, Math.trunc(rawBilling)));
  }

  let currency: Currency | null = null;
  const rawCurrency = obj['general.displayCurrency'];
  if (rawCurrency === 'USD' || rawCurrency === 'CNY') {
    currency = rawCurrency;
  } else if (options?.applyClientFallbacks) {
    currency = 'USD';
  }

  let language: Language | null = null;
  const rawLang = obj['general.language'];
  if (rawLang === 'zh' || rawLang === 'en') {
    language = rawLang;
  } else if (rawLang === 'system') {
    language = options?.systemLanguage ?? null;
  } else if (options?.applyClientFallbacks && options.systemLanguage) {
    language = options.systemLanguage;
  }

  let cnyRate: number | null = null;
  const fx = obj['fxPerUSD'];
  if (fx && typeof fx === 'object' && !Array.isArray(fx)) {
    const rawCny = (fx as Record<string, unknown>).CNY;
    if (typeof rawCny === 'number' && Number.isFinite(rawCny) && rawCny > 0 && rawCny <= 1000) {
      cnyRate = Math.round(rawCny * 10000) / 10000;
    }
  }

  let savedFullWeekCostUSD: number | null = null;
  const rawFullCost = obj['quota.savedFullWeekCostUSD'];
  if (typeof rawFullCost === 'number' && Number.isFinite(rawFullCost) && rawFullCost > 0) {
    savedFullWeekCostUSD = rawFullCost;
  }

  let savedFullWeekTokens: number | null = null;
  const rawFullTokens = obj['quota.savedFullWeekTokens'];
  if (typeof rawFullTokens === 'number' && Number.isFinite(rawFullTokens) && rawFullTokens > 0) {
    savedFullWeekTokens = Math.trunc(rawFullTokens);
  }

  let spendTab: MacSpendTab | null = null;
  const rawSpendTab = obj['panel.spendTab'];
  if (rawSpendTab === 'month' || rawSpendTab === 'week' || rawSpendTab === 'today') {
    spendTab = rawSpendTab;
  }

  let showCollapsedPeakCost: boolean | null = null;
  const rawShowCollapsedPeakCost = obj['plugin.showCollapsedPeakCost'];
  if (typeof rawShowCollapsedPeakCost === 'boolean') {
    showCollapsedPeakCost = rawShowCollapsedPeakCost;
  } else if (rawShowCollapsedPeakCost === 1) {
    showCollapsedPeakCost = true;
  } else if (rawShowCollapsedPeakCost === 0) {
    showCollapsedPeakCost = false;
  }

  let routingReadEventKeys: Record<string, number> | null = null;
  const rawReadMap = obj['routing.readEventKeys'];
  if (rawReadMap && typeof rawReadMap === 'object' && !Array.isArray(rawReadMap)) {
    const parsedMap: Record<string, number> = {};
    for (const [k, v] of Object.entries(rawReadMap as Record<string, unknown>)) {
      if (!isValidRoutingEventKey(k)) continue;
      if (typeof v !== 'number' || !Number.isFinite(v) || v <= 0) continue;
      // macOS UserDefaults stores epoch seconds; normalize to ms for unified pruning.
      parsedMap[k] = v > 1e12 ? Math.trunc(v) : Math.trunc(v * 1000);
    }
    if (Object.keys(parsedMap).length > 0) {
      routingReadEventKeys = sanitizeRoutingReadEventMap(parsedMap);
    }
  }

  if (
    billingDay === null &&
    currency === null &&
    language === null &&
    cnyRate === null &&
    savedFullWeekCostUSD === null &&
    savedFullWeekTokens === null &&
    spendTab === null &&
    showCollapsedPeakCost === null &&
    routingReadEventKeys === null
  ) {
    return null;
  }

  const out: MacAppDefaults = {
    billingDay,
    currency,
    language,
    cnyRate,
    savedFullWeekCostUSD,
    savedFullWeekTokens,
  };
  if (spendTab !== null) {
    out.spendTab = spendTab;
  }
  if (showCollapsedPeakCost !== null) {
    out.showCollapsedPeakCost = showCollapsedPeakCost;
  }
  if (routingReadEventKeys !== null) {
    out.routingReadEventKeys = routingReadEventKeys;
  }
  return out;
}

/**
 * Strictly read-only reader for the macOS menu-bar app's UserDefaults.
 * Rejects symlinks via `lstatSync` before invoking `/usr/bin/plutil`, reads live `cfprefsd`
 * when pointing at the real client preferences file so UI switches sync immediately,
 * and silently degrades to `null` on any error.
 */
export function readMacAppDefaults(
  plistPath: string | null | undefined,
  options?: { platform?: NodeJS.Platform; plutilPath?: string; defaultsBin?: string },
): MacAppDefaults | null {
  if (!plistPath) return null;
  const platform = options?.platform ?? process.platform;
  if (platform !== 'darwin') return null;

  let st: fs.Stats;
  try {
    st = fs.lstatSync(plistPath);
  } catch {
    macDefaultsCache.delete(plistPath);
    return null;
  }

  if (st.isSymbolicLink() || !st.isFile() || st.size <= 0 || st.size > MAX_PLIST_BYTES) {
    macDefaultsCache.delete(plistPath);
    return null;
  }

  const realDefaultPlist = path.join(
    os.homedir(),
    'Library',
    'Preferences',
    `${MAC_APP_DOMAIN}.plist`,
  );
  const isLiveClientDomain = path.resolve(plistPath) === path.resolve(realDefaultPlist);
  const nowMs = Date.now();
  const signature = `${st.ino}:${st.size}:${st.mtimeMs}`;
  const cached = macDefaultsCache.get(plistPath);
  if (cached && cached.signature === signature) {
    if (!isLiveClientDomain || nowMs - cached.fetchedAtMs < LIVE_DOMAIN_TTL_MS) {
      return cached.value ? { ...cached.value } : null;
    }
  }

  const plutilBin = options?.plutilPath ?? '/usr/bin/plutil';
  const defaultsBin = options?.defaultsBin ?? '/usr/bin/defaults';
  const systemLanguage = isLiveClientDomain
    ? resolveMacSystemLanguage({ platform, defaultsBin })
    : null;

  let parsedValue: MacAppDefaults | null = null;
  if (isLiveClientDomain) {
    try {
      const xmlBuf = execFileSync(defaultsBin, ['export', MAC_APP_DOMAIN, '-'], {
        timeout: 2000,
        maxBuffer: MAX_PLIST_BYTES,
        stdio: ['ignore', 'pipe', 'ignore'],
      });
      const jsonText = execFileSync(plutilBin, ['-convert', 'json', '-o', '-', '-'], {
        input: xmlBuf,
        encoding: 'utf8',
        timeout: 2000,
        maxBuffer: MAX_PLIST_BYTES,
        stdio: ['pipe', 'pipe', 'ignore'],
      });
      const raw: unknown = JSON.parse(jsonText);
      parsedValue = parseMacAppDefaultsObject(raw, {
        systemLanguage,
        applyClientFallbacks: true,
      });
    } catch {
      parsedValue = null;
    }
  }

  if (parsedValue === null) {
    try {
      const jsonText = execFileSync(plutilBin, ['-convert', 'json', '-o', '-', plistPath], {
        encoding: 'utf8',
        timeout: 3000,
        maxBuffer: MAX_PLIST_BYTES,
        stdio: ['ignore', 'pipe', 'ignore'],
      });
      const raw: unknown = JSON.parse(jsonText);
      parsedValue = parseMacAppDefaultsObject(raw, {
        systemLanguage,
        applyClientFallbacks: isLiveClientDomain,
      });
    } catch {
      parsedValue = null;
    }
  }

  if (macDefaultsCache.size >= MAC_DEFAULTS_CACHE_CAP) {
    macDefaultsCache.clear();
  }
  macDefaultsCache.set(plistPath, { signature, fetchedAtMs: nowMs, value: parsedValue });
  return parsedValue ? { ...parsedValue } : null;
}

function sanitizeCollapsedSections(raw: unknown): CollapsibleSectionId[] {
  if (!Array.isArray(raw)) return [];
  const out: CollapsibleSectionId[] = [];
  const seen = new Set<CollapsibleSectionId>();
  for (const item of raw) {
    if (
      typeof item === 'string' &&
      VALID_COLLAPSIBLE_SECTIONS.has(item as CollapsibleSectionId) &&
      !seen.has(item as CollapsibleSectionId)
    ) {
      const typed = item as CollapsibleSectionId;
      seen.add(typed);
      out.push(typed);
    }
  }
  return out;
}

function isValidRoutingEventKey(raw: string): boolean {
  const key = raw.trim();
  return (
    key.length > 0 &&
    key.length <= 256 &&
    key === raw &&
    !FORBIDDEN_RECORD_KEYS.has(key) &&
    !/[\u0000-\u001f\u007f]/.test(key)
  );
}

function sanitizeRoutingReadEventMap(
  raw: unknown,
  nowMs?: number,
): Record<string, number> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return {};
  const entries: Array<[string, number]> = [];
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    if (!isValidRoutingEventKey(k)) continue;
    if (typeof v !== 'number' || !Number.isFinite(v) || v <= 0) continue;
    const tsMs = Math.trunc(v);
    if (nowMs !== undefined && (nowMs - tsMs > ROUTING_READ_TTL_MS || tsMs - nowMs > 86_400_000)) {
      continue;
    }
    entries.push([k, tsMs]);
  }
  entries.sort((a, b) => (b[1] !== a[1] ? b[1] - a[1] : a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  const out: Record<string, number> = {};
  for (const [key, ts] of entries.slice(0, MAX_ROUTING_READ_EVENT_KEYS)) {
    out[key] = ts;
  }
  return out;
}

function sanitizePreferences(
  raw: Omit<Partial<Preferences>, 'collapsedSections' | 'routingReadEventKeys'> & {
    collapsedSections?: unknown;
  },
): Preferences {
  const language: Language = raw.language === 'en' ? 'en' : 'zh';
  const currency: Currency = raw.currency === 'CNY' ? 'CNY' : 'USD';
  const rawDay =
    typeof raw.billingDay === 'number' && Number.isFinite(raw.billingDay)
      ? Math.trunc(raw.billingDay)
      : DEFAULT_PREFERENCES.billingDay;
  const billingDay = Math.max(0, Math.min(31, rawDay));
  const cnyRate =
    typeof raw.cnyRate === 'number' &&
    Number.isFinite(raw.cnyRate) &&
    raw.cnyRate > 0 &&
    raw.cnyRate <= 1000
      ? Math.round(raw.cnyRate * 10000) / 10000
      : DEFAULT_PREFERENCES.cnyRate;
  const collapsedSections = sanitizeCollapsedSections(raw.collapsedSections);
  const showCollapsedPeakCost: boolean =
    typeof raw.showCollapsedPeakCost === 'boolean'
      ? raw.showCollapsedPeakCost
      : (DEFAULT_PREFERENCES.showCollapsedPeakCost ?? true);
  return {
    language,
    currency,
    billingDay,
    cnyRate,
    collapsedSections,
    showCollapsedPeakCost,
  };
}

function sanitizeOverrides(raw: unknown, fallbackPrefs: Preferences): PreferencesOverrides {
  if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
    const obj = raw as Record<string, unknown>;
    const out: PreferencesOverrides = {};
    if (obj.language === true) out.language = true;
    if (obj.currency === true) out.currency = true;
    if (obj.billingDay === true) out.billingDay = true;
    if (obj.cnyRate === true) out.cnyRate = true;
    if (obj.showCollapsedPeakCost === true) out.showCollapsedPeakCost = true;
    return out;
  }

  // Backward-compatible inference for legacy preferences.json without `overrides`:
  // any field still at its built-in default continues inheriting macOS client defaults.
  const inferred: PreferencesOverrides = {};
  if (fallbackPrefs.language !== DEFAULT_PREFERENCES.language) inferred.language = true;
  if (fallbackPrefs.currency !== DEFAULT_PREFERENCES.currency) inferred.currency = true;
  if (fallbackPrefs.billingDay !== DEFAULT_PREFERENCES.billingDay) inferred.billingDay = true;
  if (fallbackPrefs.cnyRate !== DEFAULT_PREFERENCES.cnyRate) inferred.cnyRate = true;
  if (fallbackPrefs.showCollapsedPeakCost !== DEFAULT_PREFERENCES.showCollapsedPeakCost) {
    inferred.showCollapsedPeakCost = true;
  }
  return inferred;
}

function validatePrefsFile(raw: unknown): PreferencesFile | null {
  if (!raw || typeof raw !== 'object') return null;
  const obj = raw as Record<string, unknown>;
  if (obj.version !== 1) return null;
  const sanitized = sanitizePreferences({
    language: obj.language as Language | undefined,
    currency: obj.currency as Currency | undefined,
    billingDay: obj.billingDay as number | undefined,
    cnyRate: obj.cnyRate as number | undefined,
    collapsedSections: obj.collapsedSections,
    showCollapsedPeakCost: obj.showCollapsedPeakCost as boolean | undefined,
  });
  const routingReadEventKeys = sanitizeRoutingReadEventMap(obj.routingReadEventKeys);
  const overrides = sanitizeOverrides(obj.overrides, sanitized);
  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    language: sanitized.language,
    currency: sanitized.currency,
    billingDay: sanitized.billingDay,
    cnyRate: sanitized.cnyRate,
    collapsedSections: sanitized.collapsedSections,
    showCollapsedPeakCost: sanitized.showCollapsedPeakCost,
    ...(Object.keys(routingReadEventKeys).length > 0 ? { routingReadEventKeys } : {}),
    overrides,
  };
}

export class PreferencesStore {
  public readonly filePath: string;
  private readonly macPlistPath: string | null;
  private readonly platform: NodeJS.Platform;
  private readonly macDefaultsReader: (() => MacAppDefaults | null) | null;
  private stored: Preferences | null = null;
  private storedRoutingReadEventKeys: Record<string, number> = {};
  private overrides: PreferencesOverrides = {};
  private readOnlyFutureVersion = false;

  constructor(filePath: string, options?: PreferencesStoreOptions) {
    this.filePath = filePath;
    this.macPlistPath = options?.macPlistPath ?? null;
    this.platform = options?.platform ?? process.platform;
    this.macDefaultsReader = options?.macDefaultsReader ?? null;
  }

  public getMacAppDefaults(): MacAppDefaults | null {
    if (this.macDefaultsReader) {
      return this.macDefaultsReader();
    }
    return readMacAppDefaults(this.macPlistPath, { platform: this.platform });
  }

  public load(now: Date = new Date()): Preferences {
    this.ensureDiskLoaded(now);
    return this.resolveEffective(now);
  }

  public update(patch: PreferencesPatch, now: Date = new Date()): Preferences {
    this.ensureDiskLoaded(now);
    const current = this.stored ?? { ...DEFAULT_PREFERENCES, collapsedSections: [] };
    const nextOverrides: PreferencesOverrides = { ...this.overrides };

    let nextBillingDay = current.billingDay;
    if (patch.billingDay !== undefined) {
      const truncated = Number.isFinite(patch.billingDay) ? Math.trunc(patch.billingDay) : 0;
      if (truncated < 0) {
        // -1 resets billingDay to live-follow the macOS desktop app.
        delete nextOverrides.billingDay;
        nextBillingDay = 0;
      } else {
        nextOverrides.billingDay = true;
        nextBillingDay = Math.max(0, Math.min(31, truncated));
      }
    }

    if (patch.language !== undefined) {
      nextOverrides.language = true;
    }
    if (patch.currency !== undefined) {
      nextOverrides.currency = true;
    }
    if (patch.cnyRate !== undefined) {
      nextOverrides.cnyRate = true;
    }
    if (patch.showCollapsedPeakCost !== undefined) {
      nextOverrides.showCollapsedPeakCost = true;
    }

    let nextReadEventKeys: Record<string, number> = sanitizeRoutingReadEventMap(
      this.storedRoutingReadEventKeys,
      now.getTime(),
    );
    if (Array.isArray(patch.markRoutingReadKeys) && patch.markRoutingReadKeys.length > 0) {
      const nowMs = now.getTime();
      for (const rawKey of patch.markRoutingReadKeys) {
        if (typeof rawKey === 'string' && isValidRoutingEventKey(rawKey)) {
          nextReadEventKeys[rawKey] = nowMs;
        }
      }
      nextReadEventKeys = sanitizeRoutingReadEventMap(nextReadEventKeys, nowMs);
    }

    const next = sanitizePreferences({
      language: patch.language ?? current.language,
      currency: patch.currency ?? current.currency,
      billingDay: nextBillingDay,
      cnyRate: patch.cnyRate ?? current.cnyRate,
      collapsedSections: patch.collapsedSections ?? current.collapsedSections,
      showCollapsedPeakCost: patch.showCollapsedPeakCost ?? current.showCollapsedPeakCost,
    });

    this.stored = next;
    this.storedRoutingReadEventKeys = nextReadEventKeys;
    this.overrides = nextOverrides;

    if (!this.readOnlyFutureVersion) {
      const payload: PreferencesFile = {
        version: 1,
        updatedAt: now.toISOString(),
        language: next.language,
        currency: next.currency,
        billingDay: next.billingDay,
        cnyRate: next.cnyRate,
        collapsedSections: next.collapsedSections,
        showCollapsedPeakCost: next.showCollapsedPeakCost,
        ...(Object.keys(nextReadEventKeys).length > 0
          ? { routingReadEventKeys: nextReadEventKeys }
          : {}),
        overrides: nextOverrides,
      };
      savePrivateFileAtomic(this.filePath, JSON.stringify(payload, null, 2));
    }

    return this.resolveEffective(now);
  }

  private ensureDiskLoaded(now: Date): void {
    if (this.stored) return;
    const res = loadVersionedJson<PreferencesFile>(this.filePath, 1, validatePrefsFile, { now });
    if (res.kind === 'loaded') {
      this.stored = sanitizePreferences(res.data);
      this.storedRoutingReadEventKeys = sanitizeRoutingReadEventMap(
        res.data.routingReadEventKeys,
        now.getTime(),
      );
      this.overrides = { ...(res.data.overrides ?? {}) };
      return;
    }
    if (res.kind === 'futureVersion') {
      this.readOnlyFutureVersion = true;
    }
    this.stored = { ...DEFAULT_PREFERENCES, collapsedSections: [] };
    this.storedRoutingReadEventKeys = {};
    this.overrides = {};
  }

  private resolveEffective(now: Date = new Date()): Preferences {
    const base = this.stored ?? { ...DEFAULT_PREFERENCES, collapsedSections: [] };
    const mac = this.getMacAppDefaults();

    // Language, display currency, and live FX rate unify directly from the macOS client when present.
    const language: Language = mac?.language ? mac.language : base.language;
    const currency: Currency = mac?.currency ? mac.currency : base.currency;
    const cnyRate: number =
      mac?.cnyRate !== null && mac?.cnyRate !== undefined ? mac.cnyRate : base.cnyRate;
    const followsMacBillingDay =
      !this.overrides.billingDay && mac !== null && mac.billingDay !== null;
    const billingDay: number = followsMacBillingDay ? (mac.billingDay as number) : base.billingDay;
    const showCollapsedPeakCost: boolean =
      mac?.showCollapsedPeakCost !== null && mac?.showCollapsedPeakCost !== undefined
        ? mac.showCollapsedPeakCost
        : (base.showCollapsedPeakCost ?? true);

    const resolved: Preferences = {
      language,
      currency,
      billingDay,
      cnyRate,
      collapsedSections: [...(base.collapsedSections ?? [])],
      showCollapsedPeakCost,
    };

    const mergedReadMap: Record<string, number> = {
      ...sanitizeRoutingReadEventMap(this.storedRoutingReadEventKeys, now.getTime()),
    };
    if (mac?.routingReadEventKeys) {
      for (const [k, ts] of Object.entries(
        sanitizeRoutingReadEventMap(mac.routingReadEventKeys, now.getTime()),
      )) {
        mergedReadMap[k] = Math.max(mergedReadMap[k] ?? 0, ts);
      }
    }
    const mergedKeys = Object.keys(sanitizeRoutingReadEventMap(mergedReadMap, now.getTime()));
    if (mergedKeys.length > 0) {
      resolved.routingReadEventKeys = mergedKeys;
    }

    if (mac !== null && mac.billingDay !== null) {
      resolved.billingDaySource = followsMacBillingDay ? 'mac_app' : 'plugin';
      resolved.macAppBillingDay = mac.billingDay;
    }

    return resolved;
  }
}
