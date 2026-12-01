import type {
  CollapsibleSectionId,
  Currency,
  Language,
  Preferences,
} from '../shared/types.ts';
import { loadVersionedJson, savePrivateFileAtomic } from './fsSafe.ts';

const VALID_COLLAPSIBLE_SECTIONS = new Set<CollapsibleSectionId>([
  'quota',
  'safety-audit',
  'spend',
  'models',
  'sessions',
]);

export const DEFAULT_PREFERENCES: Preferences = {
  language: 'zh',
  currency: 'USD',
  billingDay: 0,
  cnyRate: 7.2,
  collapsedSections: [],
};

interface PreferencesFile {
  version: number;
  updatedAt: string;
  language: Language;
  currency: Currency;
  billingDay: number;
  cnyRate: number;
  collapsedSections?: CollapsibleSectionId[];
}

export interface PreferencesPatch {
  language?: Language;
  currency?: Currency;
  billingDay?: number;
  cnyRate?: number;
  collapsedSections?: string[];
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

function sanitizePreferences(
  raw: Omit<Partial<Preferences>, 'collapsedSections'> & { collapsedSections?: unknown },
): Preferences {
  const language: Language = raw.language === 'en' ? 'en' : 'zh';
  const currency: Currency = raw.currency === 'CNY' ? 'CNY' : 'USD';
  const rawDay = typeof raw.billingDay === 'number' && Number.isFinite(raw.billingDay)
    ? Math.trunc(raw.billingDay)
    : DEFAULT_PREFERENCES.billingDay;
  const billingDay = Math.max(0, Math.min(31, rawDay));
  const cnyRate =
    typeof raw.cnyRate === 'number' && Number.isFinite(raw.cnyRate) && raw.cnyRate > 0 && raw.cnyRate <= 1000
      ? Math.round(raw.cnyRate * 10000) / 10000
      : DEFAULT_PREFERENCES.cnyRate;
  const collapsedSections = sanitizeCollapsedSections(raw.collapsedSections);
  return { language, currency, billingDay, cnyRate, collapsedSections };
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
  });
  return {
    version: 1,
    updatedAt: typeof obj.updatedAt === 'string' ? obj.updatedAt : new Date().toISOString(),
    ...sanitized,
  };
}

export class PreferencesStore {
  public readonly filePath: string;
  private cached: Preferences | null = null;
  private readOnlyFutureVersion = false;

  constructor(filePath: string) {
    this.filePath = filePath;
  }

  public load(now: Date = new Date()): Preferences {
    if (this.cached) {
      return {
        ...this.cached,
        collapsedSections: [...(this.cached.collapsedSections ?? [])],
      };
    }
    const res = loadVersionedJson<PreferencesFile>(this.filePath, 1, validatePrefsFile, { now });
    if (res.kind === 'loaded') {
      this.cached = sanitizePreferences(res.data);
      return {
        ...this.cached,
        collapsedSections: [...(this.cached.collapsedSections ?? [])],
      };
    }
    if (res.kind === 'futureVersion') {
      this.readOnlyFutureVersion = true;
    }
    this.cached = { ...DEFAULT_PREFERENCES, collapsedSections: [] };
    return { ...this.cached, collapsedSections: [] };
  }

  public update(patch: PreferencesPatch, now: Date = new Date()): Preferences {
    const current = this.load(now);
    const next = sanitizePreferences({
      language: patch.language ?? current.language,
      currency: patch.currency ?? current.currency,
      billingDay: patch.billingDay ?? current.billingDay,
      cnyRate: patch.cnyRate ?? current.cnyRate,
      collapsedSections: patch.collapsedSections ?? current.collapsedSections,
    });
    this.cached = next;
    if (!this.readOnlyFutureVersion) {
      const payload: PreferencesFile = {
        version: 1,
        updatedAt: now.toISOString(),
        ...next,
      };
      savePrivateFileAtomic(this.filePath, JSON.stringify(payload, null, 2));
    }
    return {
      ...next,
      collapsedSections: [...(next.collapsedSections ?? [])],
    };
  }
}
