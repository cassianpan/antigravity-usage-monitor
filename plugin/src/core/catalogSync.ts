import fs from 'node:fs';
import {
  applyValidatedCatalogJson,
  compileModelCatalogFromJson,
  getActiveCatalog,
  getEmbeddedCatalog,
  MAX_CATALOG_PAYLOAD_BYTES,
  type CompiledModelCatalog,
} from './catalogStore.ts';
import { isPathSymlinkFree, loadVersionedJson, savePrivateFileAtomic } from './fsSafe.ts';

export const DEFAULT_CATALOG_SOURCE_URL =
  'https://raw.githubusercontent.com/cassianpan/antigravity-usage-monitor/main/shared/pricing-catalog.json';

export const TRUSTED_CATALOG_HOSTS = new Set<string>(['raw.githubusercontent.com']);

export const DEFAULT_CATALOG_REFRESH_INTERVAL_MS = 12 * 3600 * 1000;
export const DEFAULT_CATALOG_FAILURE_BACKOFF_MS = 15 * 60 * 1000;
export const DEFAULT_CATALOG_REQUEST_TIMEOUT_MS = 10_000;
export const MAX_CATALOG_REDIRECTS = 3;
const MAX_ENVELOPE_BYTES = 1024 * 1024;

export interface PricingCatalogCacheEnvelope {
  version: number;
  revision: number;
  fetchedAt: string;
  etag?: string;
  sourceURL: string;
  catalogJSON: string;
}

export interface CatalogSyncOptions {
  pluginCachePath: string;
  legacyMacCachePath?: string | null;
  sourceUrl?: string;
  refreshIntervalMs?: number;
  failureBackoffMs?: number;
  requestTimeoutMs?: number;
  remoteRefreshEnabled?: boolean;
  fetchImpl?: typeof fetch;
}

export function isTrustedCatalogUrl(rawUrl: string): boolean {
  try {
    const parsed = new URL(rawUrl);
    if (parsed.protocol !== 'https:') return false;
    if (parsed.username || parsed.password) return false;
    if (parsed.port !== '' && parsed.port !== '443') return false;
    return TRUSTED_CATALOG_HOSTS.has(parsed.hostname.toLowerCase());
  } catch {
    return false;
  }
}

function sanitizeEtag(raw: unknown): string | undefined {
  if (typeof raw !== 'string') return undefined;
  const trimmed = raw.trim();
  if (!trimmed || Buffer.byteLength(trimmed, 'utf8') > 256) return undefined;
  for (let i = 0; i < trimmed.length; i += 1) {
    const code = trimmed.charCodeAt(i);
    if (code < 0x20 || code > 0x7e) return undefined;
  }
  return trimmed;
}

function validateEnvelope(raw: unknown): PricingCatalogCacheEnvelope | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  if (obj.version !== 1) return null;
  if (typeof obj.revision !== 'number' || !Number.isInteger(obj.revision) || obj.revision < 0) {
    return null;
  }
  if (typeof obj.fetchedAt !== 'string' || !Number.isFinite(Date.parse(obj.fetchedAt))) {
    return null;
  }
  if (typeof obj.sourceURL !== 'string' || !obj.sourceURL.trim()) {
    return null;
  }
  if (typeof obj.catalogJSON !== 'string' || !obj.catalogJSON.trim()) {
    return null;
  }
  if (Buffer.byteLength(obj.catalogJSON, 'utf8') > MAX_CATALOG_PAYLOAD_BYTES) {
    return null;
  }
  const etag = sanitizeEtag(obj.etag);
  return {
    version: 1,
    revision: obj.revision,
    fetchedAt: obj.fetchedAt,
    ...(etag ? { etag } : {}),
    sourceURL: obj.sourceURL,
    catalogJSON: obj.catalogJSON,
  };
}

function statRegularFileSig(filePath: string | null): string | null {
  if (!filePath) return null;
  if (!isPathSymlinkFree(filePath, { allowMissing: false })) return null;
  try {
    const st = fs.lstatSync(filePath);
    if (st.isSymbolicLink() || !st.isFile()) return null;
    return `${st.ino}:${st.size}:${Math.trunc(st.mtimeMs)}`;
  } catch {
    return null;
  }
}

async function readResponseUtf8Limited(response: Response, maxBytes: number): Promise<string | null> {
  const contentLengthHeader = response.headers?.get('content-length');
  if (contentLengthHeader) {
    const expected = Number.parseInt(contentLengthHeader, 10);
    if (Number.isFinite(expected) && expected > maxBytes) {
      try {
        await response.body?.cancel();
      } catch {
        // ignore cancel errors
      }
      return null;
    }
  }

  if (response.body && typeof response.body.getReader === 'function') {
    const reader = response.body.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        if (!value || value.byteLength === 0) continue;
        total += value.byteLength;
        if (total > maxBytes) {
          try {
            await reader.cancel();
          } catch {
            // ignore cancel errors
          }
          return null;
        }
        chunks.push(value);
      }
    } finally {
      try {
        reader.releaseLock();
      } catch {
        // ignore
      }
    }
    return Buffer.concat(chunks, total).toString('utf8');
  }

  const buf = Buffer.from(await response.arrayBuffer());
  if (buf.byteLength > maxBytes) return null;
  return buf.toString('utf8');
}

interface SafeCatalogFetchResult {
  status: number;
  bodyText: string | null;
  etag?: string;
}

export async function fetchCatalogWithGuard(options: {
  sourceUrl: string;
  etag?: string | null;
  timeoutMs: number;
  fetchImpl?: typeof fetch;
}): Promise<SafeCatalogFetchResult | null> {
  const fetchFn = options.fetchImpl ?? globalThis.fetch;
  if (typeof fetchFn !== 'function') return null;

  let currentUrl = options.sourceUrl;
  if (!isTrustedCatalogUrl(currentUrl)) {
    return null;
  }

  const controller = new AbortController();
  const timer = setTimeout(() => {
    controller.abort();
  }, Math.max(100, options.timeoutMs));
  // Ensure background timer never keeps a CLI/MCP process alive on exit.
  if (typeof (timer as unknown as { unref?: () => void }).unref === 'function') {
    (timer as unknown as { unref: () => void }).unref();
  }

  try {
    const cleanEtag = sanitizeEtag(options.etag);
    for (let hop = 0; hop <= MAX_CATALOG_REDIRECTS; hop += 1) {
      if (!isTrustedCatalogUrl(currentUrl)) {
        return null;
      }
      const headers: Record<string, string> = {
        Accept: 'application/json',
        'User-Agent': 'AntigravityUsageMonitorPlugin',
      };
      if (cleanEtag) {
        headers['If-None-Match'] = cleanEtag;
      }

      const response = await fetchFn(currentUrl, {
        method: 'GET',
        headers,
        redirect: 'manual',
        signal: controller.signal,
      });

      const status = response.status;
      if (status === 301 || status === 302 || status === 303 || status === 307 || status === 308) {
        try {
          await response.body?.cancel();
        } catch {
          // ignore
        }
        if (hop >= MAX_CATALOG_REDIRECTS) {
          return null;
        }
        const location = response.headers?.get('location');
        if (!location) return null;
        let nextUrl: string;
        try {
          nextUrl = new URL(location, currentUrl).toString();
        } catch {
          return null;
        }
        if (!isTrustedCatalogUrl(nextUrl)) {
          return null;
        }
        currentUrl = nextUrl;
        continue;
      }

      const respEtag = sanitizeEtag(response.headers?.get('etag'));
      if (status === 304) {
        try {
          await response.body?.cancel();
        } catch {
          // ignore
        }
        return { status: 304, bodyText: null, ...(respEtag ? { etag: respEtag } : {}) };
      }

      if (status !== 200) {
        try {
          await response.body?.cancel();
        } catch {
          // ignore
        }
        return { status, bodyText: null };
      }

      const bodyText = await readResponseUtf8Limited(response, MAX_CATALOG_PAYLOAD_BYTES);
      if (bodyText === null || !bodyText.trim()) {
        return null;
      }
      return {
        status: 200,
        bodyText,
        ...(respEtag ? { etag: respEtag } : {}),
      };
    }
    return null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Manages silent remote hot-updating, local `0600` caching, and read-only macOS App cache
 * sharing for `shared/pricing-catalog.json` inside the Antigravity Plugin.
 */
export class CatalogSyncManager {
  public readonly pluginCachePath: string;
  public readonly legacyMacCachePath: string | null;
  public readonly sourceUrl: string;
  public readonly refreshIntervalMs: number;
  public readonly failureBackoffMs: number;
  public readonly requestTimeoutMs: number;
  public readonly remoteRefreshEnabled: boolean;
  private readonly fetchImpl?: typeof fetch;

  private hasLoadedInitialCache = false;
  private isReadOnlyFutureVersion = false;
  private inFlight: Promise<boolean> | null = null;
  private lastSuccessfulFetchMs: number | null = null;
  private lastFailedAttemptMs: number | null = null;
  private etag: string | null = null;
  private cachedRevision: number | null = null;
  private cachedCatalogJson: string | null = null;
  private lastLegacyMirrorSig: string | null = null;

  constructor(options: CatalogSyncOptions) {
    this.pluginCachePath = options.pluginCachePath;
    this.legacyMacCachePath = options.legacyMacCachePath ?? null;
    this.sourceUrl = options.sourceUrl ?? DEFAULT_CATALOG_SOURCE_URL;
    this.refreshIntervalMs = Math.max(1000, options.refreshIntervalMs ?? DEFAULT_CATALOG_REFRESH_INTERVAL_MS);
    this.failureBackoffMs = Math.max(1000, options.failureBackoffMs ?? DEFAULT_CATALOG_FAILURE_BACKOFF_MS);
    this.requestTimeoutMs = Math.max(100, options.requestTimeoutMs ?? DEFAULT_CATALOG_REQUEST_TIMEOUT_MS);
    this.remoteRefreshEnabled = options.remoteRefreshEnabled ?? true;
    this.fetchImpl = options.fetchImpl;
  }

  public loadCachedCatalogs(now: Date = new Date()): boolean {
    this.hasLoadedInitialCache = true;
    const embedded = getEmbeddedCatalog();
    const candidates: Array<{
      envelope: PricingCatalogCacheEnvelope;
      compiled: CompiledModelCatalog;
      fetchedMs: number;
      fromPluginCache: boolean;
    }> = [];

    const pluginRes = loadVersionedJson<PricingCatalogCacheEnvelope>(
      this.pluginCachePath,
      1,
      validateEnvelope,
      { now, maxBytes: MAX_ENVELOPE_BYTES, readOnly: false },
    );
    if (pluginRes.kind === 'futureVersion') {
      this.isReadOnlyFutureVersion = true;
    } else if (pluginRes.kind === 'loaded') {
      const parsed = this.tryCompileCandidate(pluginRes.data, embedded.revision);
      if (parsed) {
        candidates.push({
          envelope: pluginRes.data,
          compiled: parsed,
          fetchedMs: Date.parse(pluginRes.data.fetchedAt),
          fromPluginCache: true,
        });
      }
    }

    if (this.legacyMacCachePath) {
      this.lastLegacyMirrorSig = statRegularFileSig(this.legacyMacCachePath);
      const legacyRes = loadVersionedJson<PricingCatalogCacheEnvelope>(
        this.legacyMacCachePath,
        1,
        validateEnvelope,
        { now, maxBytes: MAX_ENVELOPE_BYTES, readOnly: true },
      );
      if (legacyRes.kind === 'loaded') {
        const parsed = this.tryCompileCandidate(legacyRes.data, embedded.revision);
        if (parsed) {
          candidates.push({
            envelope: legacyRes.data,
            compiled: parsed,
            fetchedMs: Date.parse(legacyRes.data.fetchedAt),
            fromPluginCache: false,
          });
        }
      }
    }

    if (candidates.length === 0) {
      return false;
    }

    candidates.sort((a, b) => {
      if (a.compiled.revision !== b.compiled.revision) {
        return b.compiled.revision - a.compiled.revision;
      }
      return b.fetchedMs - a.fetchedMs;
    });

    const winner = candidates[0];
    let activated: CompiledModelCatalog | null = null;
    try {
      activated = applyValidatedCatalogJson(winner.envelope.catalogJSON);
    } catch {
      return false;
    }

    this.lastSuccessfulFetchMs = Number.isFinite(winner.fetchedMs) ? winner.fetchedMs : null;
    this.etag = winner.envelope.etag ?? null;
    const activeSnapshot = activated ?? getActiveCatalog();
    this.cachedRevision = activeSnapshot.revision;
    this.cachedCatalogJson = activated ? winner.envelope.catalogJSON : activeSnapshot.rawJson;
    return activated !== null;
  }

  /**
   * Cheap O(1) stat check on the macOS App cache file so updates fetched by the native App
   * become active immediately in the Plugin even when the Plugin has no network access.
   */
  public syncFromDiskMirrorIfChanged(now: Date = new Date()): boolean {
    if (!this.hasLoadedInitialCache) {
      return this.loadCachedCatalogs(now);
    }
    if (!this.legacyMacCachePath) return false;
    const currentSig = statRegularFileSig(this.legacyMacCachePath);
    if (currentSig === this.lastLegacyMirrorSig) {
      return false;
    }
    this.lastLegacyMirrorSig = currentSig;
    if (!currentSig) return false;

    const legacyRes = loadVersionedJson<PricingCatalogCacheEnvelope>(
      this.legacyMacCachePath,
      1,
      validateEnvelope,
      { now, maxBytes: MAX_ENVELOPE_BYTES, readOnly: true },
    );
    if (legacyRes.kind !== 'loaded') return false;

    try {
      const activated = applyValidatedCatalogJson(legacyRes.data.catalogJSON);
      if (activated) {
        const fetchedMs = Date.parse(legacyRes.data.fetchedAt);
        if (Number.isFinite(fetchedMs)) {
          this.lastSuccessfulFetchMs = Math.max(this.lastSuccessfulFetchMs ?? 0, fetchedMs);
        }
        this.etag = legacyRes.data.etag ?? null;
        this.cachedRevision = activated.revision;
        this.cachedCatalogJson = legacyRes.data.catalogJSON;
        return true;
      }
    } catch {
      // Ignore lower-revision or invalid mirror payload; keep current active catalog.
    }
    return false;
  }

  /**
   * Fetches the remote catalog when stale (12h TTL / 15m failure backoff / single-flight),
   * validates fail-closed, activates in memory, and atomically writes the `0600` plugin cache.
   */
  public refreshIfStale(options?: { force?: boolean; now?: Date }): Promise<boolean> {
    if (!this.remoteRefreshEnabled) {
      return Promise.resolve(false);
    }
    const now = options?.now ?? new Date();
    const force = Boolean(options?.force);

    if (!this.hasLoadedInitialCache) {
      this.loadCachedCatalogs(now);
    }
    if (this.inFlight) {
      return this.inFlight;
    }

    const nowMs = now.getTime();
    if (!force) {
      if (
        this.lastFailedAttemptMs !== null &&
        nowMs - this.lastFailedAttemptMs < this.failureBackoffMs
      ) {
        return Promise.resolve(false);
      }
      if (
        this.lastSuccessfulFetchMs !== null &&
        nowMs - this.lastSuccessfulFetchMs < this.refreshIntervalMs
      ) {
        return Promise.resolve(false);
      }
    }

    const requestEtag = this.etag;
    const run = (async (): Promise<boolean> => {
      try {
        const result = await fetchCatalogWithGuard({
          sourceUrl: this.sourceUrl,
          etag: requestEtag,
          timeoutMs: this.requestTimeoutMs,
          fetchImpl: this.fetchImpl,
        });
        if (!result) {
          this.lastFailedAttemptMs = nowMs;
          return false;
        }

        if (result.status === 304) {
          this.lastSuccessfulFetchMs = nowMs;
          this.lastFailedAttemptMs = null;
          if (result.etag) {
            this.etag = result.etag;
          }
          if (!this.isReadOnlyFutureVersion && this.cachedCatalogJson && this.cachedRevision !== null) {
            this.persistPluginCache({
              version: 1,
              revision: this.cachedRevision,
              fetchedAt: now.toISOString(),
              ...(this.etag ? { etag: this.etag } : {}),
              sourceURL: this.sourceUrl,
              catalogJSON: this.cachedCatalogJson,
            });
          }
          return false;
        }

        if (result.status !== 200 || !result.bodyText) {
          this.lastFailedAttemptMs = nowMs;
          return false;
        }

        let activated: CompiledModelCatalog | null;
        try {
          activated = applyValidatedCatalogJson(result.bodyText);
        } catch {
          this.lastFailedAttemptMs = nowMs;
          return false;
        }

        const activeSnapshot = activated ?? getActiveCatalog();
        const activeRev = activeSnapshot.revision;
        const activeRawJson = activated ? result.bodyText : activeSnapshot.rawJson;
        this.lastSuccessfulFetchMs = nowMs;
        this.lastFailedAttemptMs = null;
        this.etag = result.etag ?? null;
        this.cachedRevision = activeRev;
        this.cachedCatalogJson = activeRawJson;

        if (!this.isReadOnlyFutureVersion) {
          this.persistPluginCache({
            version: 1,
            revision: activeRev,
            fetchedAt: now.toISOString(),
            ...(this.etag ? { etag: this.etag } : {}),
            sourceURL: this.sourceUrl,
            catalogJSON: activeRawJson,
          });
        }
        return activated !== null;
      } catch {
        this.lastFailedAttemptMs = nowMs;
        return false;
      } finally {
        this.inFlight = null;
      }
    })();

    this.inFlight = run;
    return run;
  }

  private tryCompileCandidate(
    envelope: PricingCatalogCacheEnvelope,
    minimumRevision: number,
  ): CompiledModelCatalog | null {
    try {
      return compileModelCatalogFromJson(envelope.catalogJSON, {
        minimumRevision,
        generation: 0,
        requireCompleteProductionCatalog: true,
        fallbackRoutingFamilies: Array.from(getEmbeddedCatalog().routingFamiliesById.values()),
      });
    } catch {
      return null;
    }
  }

  private persistPluginCache(envelope: PricingCatalogCacheEnvelope): void {
    savePrivateFileAtomic(this.pluginCachePath, JSON.stringify(envelope));
  }
}
