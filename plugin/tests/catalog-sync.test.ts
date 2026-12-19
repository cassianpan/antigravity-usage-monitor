import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import catalogData from '../../shared/pricing-catalog.json' with { type: 'json' };
import {
  applyValidatedCatalogJson,
  getActiveCatalog,
  getEmbeddedCatalog,
  MAX_CATALOG_PAYLOAD_BYTES,
  resetCatalogToBundled,
  type PricingCatalogJSON,
} from '../src/core/catalogStore.ts';
import {
  CatalogSyncManager,
  DEFAULT_CATALOG_SOURCE_URL,
  fetchCatalogWithGuard,
  isTrustedCatalogUrl,
  type PricingCatalogCacheEnvelope,
} from '../src/core/catalogSync.ts';
import {
  KNOWN_MODEL_ENUMS,
  loadNodeSqliteSync,
  type SqliteDatabaseSyncCtor,
} from '../src/core/conversationTelemetry.ts';
import { UsageMonitorEngine } from '../src/core/engine.ts';
import { UsageLedger } from '../src/core/ledger.ts';

function cloneCatalog(): PricingCatalogJSON {
  return JSON.parse(JSON.stringify(catalogData)) as PricingCatalogJSON;
}

function makeCatalogJson(revision: number, enum1888Label: string, includeXenon = false): string {
  const doc = cloneCatalog();
  doc.revision = revision;
  doc.gemini4Keywords = [...(doc.gemini4Keywords ?? []), 'krypton', ...(includeXenon ? ['xenon'] : [])];
  doc.gemini4Codenames['krypton'] = 'gemini 4 krypton';
  doc.gemini4Codenames['gemini krypton'] = 'gemini 4 krypton';
  if (includeXenon) {
    doc.gemini4Codenames['xenon'] = 'gemini 4 xenon';
    doc.gemini4Codenames['gemini xenon'] = 'gemini 4 xenon';
  }
  doc.modelEnums['1888'] = enum1888Label;
  doc.routingFamilies = [
    ...(doc.routingFamilies ?? []),
    {
      family: 'gemini-4-krypton',
      label: 'Gemini Krypton',
      tierGroup: 'gemini',
      familyRank: 430,
      reasoningByDefault: true,
      matchKeys: ['gemini 4 krypton', 'gemini krypton'],
      orchestratorShortKeys: ['krypton'],
    },
    ...(includeXenon
      ? [
          {
            family: 'gemini-4-xenon',
            label: 'Gemini Xenon',
            tierGroup: 'gemini',
            familyRank: 440,
            reasoningByDefault: true,
            matchKeys: ['gemini 4 xenon', 'gemini xenon'],
            orchestratorShortKeys: ['xenon'],
          },
        ]
      : []),
  ];
  doc.rules = [
    ...(includeXenon
      ? [
          {
            id: 'gemini-4-xenon',
            match: { anyContains: ['gemini 4 xenon', 'gemini xenon'] },
            price: { inputPerMillion: 3.0, cacheReadPerMillion: 0.15, outputPerMillion: 15.0 },
          },
        ]
      : []),
    {
      id: 'gemini-4-krypton',
      match: { anyContains: ['gemini 4 krypton', 'gemini krypton'] },
      price: { inputPerMillion: 2.5, cacheReadPerMillion: 0.125, outputPerMillion: 12.5 },
    },
    ...doc.rules,
  ];
  return JSON.stringify(doc);
}

function encodeVarint(value: number | bigint): Buffer {
  let v = BigInt.asUintN(64, BigInt(value));
  const bytes: number[] = [];
  while (true) {
    const b = Number(v & 0x7fn);
    v >>= 7n;
    if (v !== 0n) bytes.push(b | 0x80);
    else {
      bytes.push(b);
      break;
    }
  }
  return Buffer.from(bytes);
}

function pbVarint(field: number, value: number | bigint): Buffer {
  return Buffer.concat([encodeVarint((BigInt(field) << 3n) | 0n), encodeVarint(value)]);
}

function pbBytes(field: number, payload: Buffer): Buffer {
  return Buffer.concat([
    encodeVarint((BigInt(field) << 3n) | 2n),
    encodeVarint(payload.length),
    payload,
  ]);
}

function syntheticGenBlob(enumId: number, input: number, cache: number, output: number): Buffer {
  const usageParts = [
    pbVarint(1, enumId),
    pbVarint(2, input),
    pbVarint(3, output),
    ...(cache > 0 ? [pbVarint(5, cache)] : []),
    pbVarint(9, 100),
  ];
  const chatParts = [pbVarint(3, enumId), pbBytes(4, Buffer.concat(usageParts))];
  return pbBytes(1, Buffer.concat(chatParts));
}

function writeConvDb(DatabaseSync: SqliteDatabaseSyncCtor, dbPath: string, blobs: Buffer[]): void {
  fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  try {
    db.exec('CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);');
    db.exec('DELETE FROM gen_metadata;');
    const stmt = db.prepare('INSERT INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);');
    blobs.forEach((blob, idx) => stmt.run(idx, blob, blob.length));
  } finally {
    db.close();
  }
}

test('T4 fetchCatalogWithGuard enforces HTTPS allowlist, redirect validation, hop limit, and streaming byte cap', async () => {
  assert.equal(isTrustedCatalogUrl(DEFAULT_CATALOG_SOURCE_URL), true);
  assert.equal(isTrustedCatalogUrl('http://raw.githubusercontent.com/a/b'), false);
  assert.equal(isTrustedCatalogUrl('https://evil.example.com/pricing.json'), false);
  assert.equal(isTrustedCatalogUrl('https://user@raw.githubusercontent.com/a/b'), false);
  assert.equal(isTrustedCatalogUrl('https://raw.githubusercontent.com:8443/a/b'), false);

  // Untrusted redirect target rejected before fetching attacker host
  const visited: string[] = [];
  const redirectUntrusted = await fetchCatalogWithGuard({
    sourceUrl: DEFAULT_CATALOG_SOURCE_URL,
    timeoutMs: 2000,
    fetchImpl: (async (url: string | URL | Request) => {
      visited.push(String(url));
      return new Response(null, {
        status: 302,
        headers: { location: 'https://attacker.example/evil.json' },
      });
    }) as typeof fetch,
  });
  assert.equal(redirectUntrusted, null);
  assert.deepEqual(visited, [DEFAULT_CATALOG_SOURCE_URL]);

  // Trusted redirect succeeds within 3 hops
  let hop = 0;
  const trustedRedirect = await fetchCatalogWithGuard({
    sourceUrl: DEFAULT_CATALOG_SOURCE_URL,
    timeoutMs: 2000,
    fetchImpl: (async () => {
      hop += 1;
      if (hop === 1) {
        return new Response(null, {
          status: 302,
          headers: {
            location: 'https://raw.githubusercontent.com/cassianpan/antigravity-usage-monitor/main/shared/pricing-catalog.json?v=1',
          },
        });
      }
      return new Response('{"ok":true}', { status: 200, headers: { etag: '"e1"' } });
    }) as typeof fetch,
  });
  assert.equal(trustedRedirect?.status, 200);
  assert.equal(trustedRedirect?.bodyText, '{"ok":true}');
  assert.equal(trustedRedirect?.etag, '"e1"');

  // Redirect loop exceeding MAX_CATALOG_REDIRECTS rejected
  let loopCalls = 0;
  const redirectLoop = await fetchCatalogWithGuard({
    sourceUrl: DEFAULT_CATALOG_SOURCE_URL,
    timeoutMs: 2000,
    fetchImpl: (async () => {
      loopCalls += 1;
      return new Response(null, { status: 302, headers: { location: DEFAULT_CATALOG_SOURCE_URL } });
    }) as typeof fetch,
  });
  assert.equal(redirectLoop, null);
  assert.equal(loopCalls, 4);

  // Streaming chunk overflow > 512KB aborted
  const streamOversize = await fetchCatalogWithGuard({
    sourceUrl: DEFAULT_CATALOG_SOURCE_URL,
    timeoutMs: 2000,
    fetchImpl: (async () => {
      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(new Uint8Array(MAX_CATALOG_PAYLOAD_BYTES));
          controller.enqueue(new Uint8Array(64));
          controller.close();
        },
      });
      return new Response(stream, { status: 200 });
    }) as typeof fetch,
  });
  assert.equal(streamOversize, null);
});

test('T4 CatalogSyncManager handles 200 hot-update, 0600 cache, ETag/304, backoff, symlink, futureVersion, single-flight, and macOS read-only mirror', async () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-t4-sync-'));
  const baseRev = getEmbeddedCatalog().revision;
  const revNextJson = makeCatalogJson(baseRev + 1, 'Gemini Krypton (XHigh)', false);
  const revFixJson = makeCatalogJson(baseRev + 2, 'Gemini Xenon (XHigh)', true);
  const t0 = new Date('2026-12-20T00:00:00Z');

  try {
    // 1. 200 hot-update -> 0600 cache -> TTL skip -> 304 ETag -> restart recovery
    const pluginCachePath = path.join(tmp, 'plugin-data', 'usage-monitor-pricing-catalog-v1.json');
    const receivedEtags: Array<string | null> = [];
    let mockMode: '200' | '304' = '200';
    const sync1 = new CatalogSyncManager({
      pluginCachePath,
      fetchImpl: (async (_url: string | URL | Request, init?: RequestInit) => {
        const hdrs = (init?.headers ?? {}) as Record<string, string>;
        receivedEtags.push(hdrs['If-None-Match'] ?? null);
        if (mockMode === '304') {
          return new Response(null, { status: 304, headers: { etag: '"etag-v3"' } });
        }
        return new Response(revNextJson, { status: 200, headers: { etag: '"etag-v3"' } });
      }) as typeof fetch,
    });

    const changed1 = await sync1.refreshIfStale({ now: t0 });
    assert.equal(changed1, true);
    assert.equal(getActiveCatalog().revision, baseRev + 1);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');

    if (process.platform !== 'win32') {
      const mode = fs.lstatSync(pluginCachePath).mode & 0o777;
      assert.equal(mode, 0o600, 'Plugin pricing cache must be 0600');
    }

    // Within 12h TTL -> skipped
    const skipped = await sync1.refreshIfStale({ now: new Date(t0.getTime() + 3600_000) });
    assert.equal(skipped, false);
    assert.equal(receivedEtags.length, 1);

    // After 12h TTL -> sends ETag & handles 304
    mockMode = '304';
    const after304 = await sync1.refreshIfStale({ now: new Date(t0.getTime() + 13 * 3600_000) });
    assert.equal(after304, false);
    assert.equal(receivedEtags.length, 2);
    assert.equal(receivedEtags[1], '"etag-v3"');

    // Reset memory and verify cold-start recovery from plugin cache
    resetCatalogToBundled();
    assert.equal(getActiveCatalog().revision, baseRev);
    const syncReload = new CatalogSyncManager({ pluginCachePath, remoteRefreshEnabled: false });
    assert.equal(syncReload.loadCachedCatalogs(t0), true);
    assert.equal(getActiveCatalog().revision, baseRev + 1);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');

    // 1b. Same-revision conflicting payload must NOT poison disk cache or adopt ETag
    const revConflictJson = makeCatalogJson(baseRev + 1, 'Gemini Conflict (XHigh)', false);
    let conflictFetchMode: 'conflict' | 'pretty-same' | '304' = 'conflict';
    const conflictEtags: Array<string | null> = [];
    const syncConflict = new CatalogSyncManager({
      pluginCachePath,
      fetchImpl: (async (_url: string | URL | Request, init?: RequestInit) => {
        const hdrs = (init?.headers ?? {}) as Record<string, string>;
        conflictEtags.push(hdrs['If-None-Match'] ?? null);
        if (conflictFetchMode === 'conflict') {
          return new Response(revConflictJson, { status: 200, headers: { etag: '"etag-conflict"' } });
        }
        if (conflictFetchMode === 'pretty-same') {
          const prettySame = JSON.stringify(JSON.parse(revNextJson), null, 2);
          return new Response(prettySame, { status: 200, headers: { etag: '"etag-v3-pretty"' } });
        }
        return new Response(null, { status: 304, headers: { etag: '"etag-v3-pretty"' } });
      }) as typeof fetch,
    });
    assert.equal(
      await syncConflict.refreshIfStale({ force: true, now: new Date(t0.getTime() + 26 * 3600_000) }),
      false,
    );
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');
    // Cold restart must still load original Krypton, never the rejected Conflict payload
    resetCatalogToBundled();
    const syncVerifyDisk = new CatalogSyncManager({ pluginCachePath, remoteRefreshEnabled: false });
    assert.equal(syncVerifyDisk.loadCachedCatalogs(t0), true);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');

    // Canonically identical same-revision payload (pretty-printed vs minified) is a safe no-op that refreshes ETag
    conflictFetchMode = 'pretty-same';
    assert.equal(
      await syncConflict.refreshIfStale({ force: true, now: new Date(t0.getTime() + 27 * 3600_000) }),
      false,
    );
    conflictFetchMode = '304';
    assert.equal(
      await syncConflict.refreshIfStale({ force: true, now: new Date(t0.getTime() + 40 * 3600_000) }),
      false,
    );
    assert.equal(conflictEtags.at(-1), '"etag-v3-pretty"');

    // 2. Newer embedded beats stale disk cache
    resetCatalogToBundled();
    const staleCachePath = path.join(tmp, 'stale-cache.json');
    const oldDoc = cloneCatalog();
    oldDoc.revision = Math.max(0, baseRev - 1);
    const staleEnv: PricingCatalogCacheEnvelope = {
      version: 1,
      revision: oldDoc.revision,
      fetchedAt: t0.toISOString(),
      etag: '"old"',
      sourceURL: DEFAULT_CATALOG_SOURCE_URL,
      catalogJSON: JSON.stringify(oldDoc),
    };
    fs.writeFileSync(staleCachePath, JSON.stringify(staleEnv), 'utf8');
    const syncStale = new CatalogSyncManager({ pluginCachePath: staleCachePath, remoteRefreshEnabled: false });
    assert.equal(syncStale.loadCachedCatalogs(t0), false);
    assert.equal(getActiveCatalog().revision, baseRev);

    // 3. Corrupt remote payload rejected + 15m failure backoff
    const failCachePath = path.join(tmp, 'fail-cache.json');
    let failCalls = 0;
    const syncFail = new CatalogSyncManager({
      pluginCachePath: failCachePath,
      fetchImpl: (async () => {
        failCalls += 1;
        return new Response('{corrupt', { status: 200 });
      }) as typeof fetch,
    });
    assert.equal(await syncFail.refreshIfStale({ now: t0 }), false);
    assert.equal(fs.existsSync(failCachePath), false);
    assert.equal(await syncFail.refreshIfStale({ now: new Date(t0.getTime() + 5 * 60_000) }), false);
    assert.equal(failCalls, 1, '15m backoff must suppress retry at +5m');
    assert.equal(await syncFail.refreshIfStale({ now: new Date(t0.getTime() + 16 * 60_000) }), false);
    assert.equal(failCalls, 2, 'Retry allowed after 15m backoff');

    // 4. Symlink cache refusal & futureVersion read-only preservation
    const victimPath = path.join(tmp, 'victim.txt');
    fs.writeFileSync(victimPath, 'KEEP-INTACT', 'utf8');
    const symPath = path.join(tmp, 'sym-cache.json');
    fs.symlinkSync(victimPath, symPath);
    const syncSym = new CatalogSyncManager({
      pluginCachePath: symPath,
      fetchImpl: (async () => new Response(revNextJson, { status: 200 })) as typeof fetch,
    });
    assert.equal(syncSym.loadCachedCatalogs(t0), false);
    assert.equal(await syncSym.refreshIfStale({ now: t0 }), true);
    assert.equal(fs.readFileSync(victimPath, 'utf8'), 'KEEP-INTACT');

    resetCatalogToBundled();
    const futurePath = path.join(tmp, 'future-cache.json');
    const futureRaw = JSON.stringify({
      version: 99,
      revision: 999,
      fetchedAt: t0.toISOString(),
      sourceURL: DEFAULT_CATALOG_SOURCE_URL,
      catalogJSON: '{}',
    });
    fs.writeFileSync(futurePath, futureRaw, 'utf8');
    const syncFuture = new CatalogSyncManager({
      pluginCachePath: futurePath,
      fetchImpl: (async () => new Response(revNextJson, { status: 200 })) as typeof fetch,
    });
    assert.equal(syncFuture.loadCachedCatalogs(t0), false);
    assert.equal(await syncFuture.refreshIfStale({ now: t0 }), true);
    assert.equal(fs.readFileSync(futurePath, 'utf8'), futureRaw, 'futureVersion disk cache preserved read-only');

    // 5. Single-flight concurrency
    resetCatalogToBundled();
    let sfCalls = 0;
    const syncSF = new CatalogSyncManager({
      pluginCachePath: path.join(tmp, 'sf-cache.json'),
      fetchImpl: (async () => {
        sfCalls += 1;
        await new Promise((r) => setTimeout(r, 40));
        return new Response(revNextJson, { status: 200 });
      }) as typeof fetch,
    });
    const [r1, r2] = await Promise.all([
      syncSF.refreshIfStale({ now: t0 }),
      syncSF.refreshIfStale({ now: t0 }),
    ]);
    assert.equal(sfCalls, 1);
    assert.equal(r1, true);
    assert.equal(r2, true);

    // 6. macOS App read-only cache mirror pickup (initial + 304 persist to plugin cache + live stat-triggered update)
    resetCatalogToBundled();
    const macMirrorPath = path.join(tmp, 'mac-app', 'usage-monitor-pricing-catalog-v1.json');
    const mirrorPluginCachePath = path.join(tmp, 'mirror-plugin-cache.json');
    fs.mkdirSync(path.dirname(macMirrorPath), { recursive: true });
    const mirrorEnv1: PricingCatalogCacheEnvelope = {
      version: 1,
      revision: baseRev + 1,
      fetchedAt: t0.toISOString(),
      etag: '"mac-1"',
      sourceURL: DEFAULT_CATALOG_SOURCE_URL,
      catalogJSON: revNextJson,
    };
    const mirrorEnv1Raw = JSON.stringify(mirrorEnv1);
    fs.writeFileSync(macMirrorPath, mirrorEnv1Raw, 'utf8');

    const mirrorEtags: Array<string | null> = [];
    const syncMirror = new CatalogSyncManager({
      pluginCachePath: mirrorPluginCachePath,
      legacyMacCachePath: macMirrorPath,
      remoteRefreshEnabled: true,
      fetchImpl: (async (_url: string | URL | Request, init?: RequestInit) => {
        const hdrs = (init?.headers ?? {}) as Record<string, string>;
        mirrorEtags.push(hdrs['If-None-Match'] ?? null);
        return new Response(null, { status: 304, headers: { etag: '"mac-1"' } });
      }) as typeof fetch,
    });
    assert.equal(syncMirror.loadCachedCatalogs(t0), true);
    assert.equal(getActiveCatalog().revision, baseRev + 1);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');
    assert.equal(fs.existsSync(mirrorPluginCachePath), false, 'Initial read-only mirror load does not write plugin cache');

    // After 12h TTL, 304 must persist mirror's confirmed body into pluginCachePath while keeping macMirrorPath untouched
    assert.equal(
      await syncMirror.refreshIfStale({ now: new Date(t0.getTime() + 13 * 3600_000) }),
      false,
    );
    assert.equal(mirrorEtags[0], '"mac-1"');
    assert.equal(fs.existsSync(mirrorPluginCachePath), true, '304 must persist mirror-seeded catalog to plugin own cache');
    assert.equal(fs.readFileSync(macMirrorPath, 'utf8'), mirrorEnv1Raw, 'macOS mirror file must stay strictly read-only');

    // Removing macMirrorPath and restarting still recovers rev+1 from plugin own cache
    fs.unlinkSync(macMirrorPath);
    resetCatalogToBundled();
    const syncAfterMirrorRemoved = new CatalogSyncManager({
      pluginCachePath: mirrorPluginCachePath,
      legacyMacCachePath: macMirrorPath,
      remoteRefreshEnabled: false,
    });
    assert.equal(syncAfterMirrorRemoved.loadCachedCatalogs(t0), true);
    assert.equal(getActiveCatalog().revision, baseRev + 1);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Krypton (XHigh)');

    // App later writes rev+2 to macMirrorPath -> Plugin picks it up read-only via syncFromDiskMirrorIfChanged
    const mirrorEnv2: PricingCatalogCacheEnvelope = {
      version: 1,
      revision: baseRev + 2,
      fetchedAt: new Date(t0.getTime() + 14 * 3600_000).toISOString(),
      etag: '"mac-2"',
      sourceURL: DEFAULT_CATALOG_SOURCE_URL,
      catalogJSON: revFixJson,
    };
    const tmpWrite = `${macMirrorPath}.tmp`;
    fs.writeFileSync(tmpWrite, JSON.stringify(mirrorEnv2), 'utf8');
    fs.renameSync(tmpWrite, macMirrorPath);

    assert.equal(
      syncAfterMirrorRemoved.syncFromDiskMirrorIfChanged(new Date(t0.getTime() + 14 * 3600_000)),
      true,
    );
    assert.equal(getActiveCatalog().revision, baseRev + 2);
    assert.equal(KNOWN_MODEL_ENUMS.get(1888), 'Gemini Xenon (XHigh)');
  } finally {
    resetCatalogToBundled();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('T4 UsageMonitorEngine re-enriches unchanged DB on catalog hot-update, corrects enum via nominalModels, and updates UsageLedger', async () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync);
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-t4-engine-'));
  const baseRev = getEmbeddedCatalog().revision;
  const revNextJson = makeCatalogJson(baseRev + 1, 'Gemini Krypton (XHigh)', false);
  const revFixJson = makeCatalogJson(baseRev + 2, 'Gemini Xenon (XHigh)', true);

  try {
    const brainDir = path.join(tmp, 'brain');
    const convDir = path.join(tmp, 'conversations');
    const dataDir = path.join(tmp, 'plugin-data');
    const cid = 'conv-t4-hotupdate';
    const logsDir = path.join(brainDir, cid, '.system_generated', 'logs');
    fs.mkdirSync(logsDir, { recursive: true });
    fs.writeFileSync(
      path.join(logsDir, 'transcript.jsonl'),
      [
        JSON.stringify({
          created_at: '2026-12-20T08:00:00.000Z',
          model: 'Orchestrator',
          input_tokens: 100_000,
          cache_read_tokens: 200_000,
          output_tokens: 5_000,
        }),
        JSON.stringify({
          created_at: '2026-12-20T08:01:00.000Z',
          model: 'gemini-krypton-xhigh',
          input_tokens: 1_000_000,
          cache_read_tokens: 0,
          output_tokens: 0,
        }),
      ].join('\n') + '\n',
      'utf8',
    );
    writeConvDb(DatabaseSync, path.join(convDir, `${cid}.db`), [
      syntheticGenBlob(1888, 100_000, 200_000, 5_000),
      syntheticGenBlob(1888, 1_000_000, 0, 0),
    ]);

    let servedJson: string | null = null;
    const engine = new UsageMonitorEngine({
      homeDir: tmp,
      dataDir,
      env: {
        AUM_BRAIN_DIR: brainDir,
        AUM_CONVERSATIONS_DIR: convDir,
        AUM_SNAPSHOT_PATH: path.join(tmp, 'no-snapshot.json'),
      },
      enableRemoteCatalogSync: true,
      catalogFetchImpl: (async () => {
        if (!servedJson) {
          return new Response(null, { status: 503 });
        }
        return new Response(servedJson, { status: 200, headers: { etag: `"rev-${servedJson.length}"` } });
      }) as typeof fetch,
    });

    const now1 = new Date('2026-12-20T08:05:00.000Z');
    // Pass 1 (embedded rev): enum 1888 unknown -> Orchestrator kept, Krypton unpriced
    const p1 = await engine.buildPayload({ viewMode: 'dashboard', now: now1 });
    assert.equal(p1.periods.today.hasUnpricedModels, true);
    const reqs1 = await engine.getSessionRequests({ conversationId: cid, now: now1 });
    assert.equal(reqs1.requests[0]?.model, 'Orchestrator');
    assert.equal(reqs1.requests[1]?.model, 'gemini-krypton-xhigh');
    assert.equal(reqs1.requests[1]?.isUnpriced, true);
    const rev1 = p1.sessions[0]?.routingHealth?.evidenceRevision;
    assert.ok(rev1 && rev1.includes(`|c${getActiveCatalog().generation}`));

    // Pass 2: remote serves rev+1 (WITHOUT touching transcript or DB files!)
    servedJson = revNextJson;
    const didUpdate2 = await engine.refreshPricingCatalogIfStale({
      force: true,
      now: new Date('2026-12-20T08:06:00.000Z'),
    });
    assert.equal(didUpdate2, true);

    const now2 = new Date('2026-12-20T08:06:05.000Z');
    const p2 = await engine.buildPayload({ viewMode: 'dashboard', now: now2 });
    assert.equal(p2.periods.today.hasUnpricedModels, false);
    assert.ok(p2.periods.today.estimatedCostUSD > 2.5);
    const rev2 = p2.sessions[0]?.routingHealth?.evidenceRevision;
    assert.notEqual(rev2, rev1);
    assert.ok(rev2 && rev2.includes(`|c${getActiveCatalog().generation}`));

    const reqs2 = await engine.getSessionRequests({ conversationId: cid, now: now2 });
    assert.equal(reqs2.requests[0]?.model, 'Gemini Krypton (XHigh)');
    assert.equal(reqs2.requests[1]?.model, 'gemini-krypton-xhigh');
    assert.equal(reqs2.requests[1]?.isUnpriced, false);

    // Pass 3: remote serves rev+2 correcting enum 1888 -> Gemini Xenon (XHigh) (still unchanged DB & transcript!)
    servedJson = revFixJson;
    const didUpdate3 = await engine.refreshPricingCatalogIfStale({
      force: true,
      now: new Date('2026-12-20T08:07:00.000Z'),
    });
    assert.equal(didUpdate3, true);

    const now3 = new Date('2026-12-20T08:07:05.000Z');
    const p3 = await engine.buildPayload({ viewMode: 'dashboard', now: now3 });
    const reqs3 = await engine.getSessionRequests({ conversationId: cid, now: now3 });
    assert.equal(reqs3.requests[0]?.model, 'Gemini Xenon (XHigh)');
    assert.equal(reqs3.requests[1]?.model, 'gemini-krypton-xhigh');
    assert.notEqual(p3.sessions[0]?.routingHealth?.evidenceRevision, rev2);

    // Verify persisted UsageLedger on disk holds corrected Gemini Xenon (XHigh)
    const reloadedLedger = new UsageLedger(engine.paths.pluginLedgerPath).mergeAndPersist({}, { now: now3 });
    assert.ok(
      reloadedLedger.records.some(
        (r) => r.inputTokens === 100_000 && r.model === 'Gemini Xenon (XHigh)',
      ),
      'Persisted ledger must hold corrected Orchestrator model',
    );
    engine.close();
  } finally {
    resetCatalogToBundled();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('T4 UsageMonitorEngine detects mid-await catalog generation change and recomputes buildPayload & getSessionRequests cleanly', async () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync);
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-t4-midawait-'));
  const baseRev = getEmbeddedCatalog().revision;
  const revNextJson = makeCatalogJson(baseRev + 1, 'Gemini Krypton (XHigh)', false);
  const revFixJson = makeCatalogJson(baseRev + 2, 'Gemini Xenon (XHigh)', true);

  try {
    const brainDir = path.join(tmp, 'brain');
    const convDir = path.join(tmp, 'conversations');
    const dataDir = path.join(tmp, 'plugin-data');
    const cid = 'conv-t4-midawait';
    const logsDir = path.join(brainDir, cid, '.system_generated', 'logs');
    fs.mkdirSync(logsDir, { recursive: true });
    fs.writeFileSync(
      path.join(logsDir, 'transcript.jsonl'),
      [
        JSON.stringify({
          created_at: '2026-12-20T09:00:00.000Z',
          model: 'Orchestrator',
          input_tokens: 100_000,
          cache_read_tokens: 200_000,
          output_tokens: 5_000,
        }),
        JSON.stringify({
          created_at: '2026-12-20T09:01:00.000Z',
          model: 'gemini-krypton-xhigh',
          input_tokens: 1_000_000,
          cache_read_tokens: 0,
          output_tokens: 0,
        }),
      ].join('\n') + '\n',
      'utf8',
    );
    writeConvDb(DatabaseSync, path.join(convDir, `${cid}.db`), [
      syntheticGenBlob(1888, 100_000, 200_000, 5_000),
      syntheticGenBlob(1888, 1_000_000, 0, 0),
    ]);

    const engine = new UsageMonitorEngine({
      homeDir: tmp,
      dataDir,
      env: {
        AUM_BRAIN_DIR: brainDir,
        AUM_CONVERSATIONS_DIR: convDir,
        AUM_SNAPSHOT_PATH: path.join(tmp, 'no-snapshot.json'),
      },
      enableRemoteCatalogSync: false,
    });

    const origInspect = (
      engine as unknown as {
        inspectAgentsWithTopology: (...args: unknown[]) => Promise<unknown>;
      }
    ).inspectAgentsWithTopology.bind(engine);

    // 1. Mid-await swap during buildPayload: must discard stale pre-swap scan and return priced rev+1 payload immediately
    let swapPayloadOnce = true;
    (
      engine as unknown as {
        inspectAgentsWithTopology: (...args: unknown[]) => Promise<unknown>;
      }
    ).inspectAgentsWithTopology = async (...args: unknown[]) => {
      const res = await origInspect(...args);
      if (swapPayloadOnce) {
        swapPayloadOnce = false;
        applyValidatedCatalogJson(revNextJson);
      }
      return res;
    };

    const now = new Date('2026-12-20T09:05:00.000Z');
    const payload = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(payload.periods.today.hasUnpricedModels, false);
    assert.ok(payload.periods.today.estimatedCostUSD > 2.5);
    assert.ok(
      payload.sessions[0]?.routingHealth?.evidenceRevision?.includes(
        `|c${getActiveCatalog().generation}`,
      ),
    );

    // 2. Mid-await swap during getSessionRequests: must recompute and return corrected rev+2 model immediately
    let swapReqsOnce = true;
    (
      engine as unknown as {
        inspectAgentsWithTopology: (...args: unknown[]) => Promise<unknown>;
      }
    ).inspectAgentsWithTopology = async (...args: unknown[]) => {
      const res = await origInspect(...args);
      if (swapReqsOnce) {
        swapReqsOnce = false;
        applyValidatedCatalogJson(revFixJson);
      }
      return res;
    };

    const reqs = await engine.getSessionRequests({ conversationId: cid, now });
    assert.equal(reqs.requests[0]?.model, 'Gemini Xenon (XHigh)');
    assert.equal(reqs.requests[1]?.model, 'gemini-krypton-xhigh');
    assert.equal(reqs.requests[1]?.isUnpriced, false);
    assert.ok(
      reqs.routingSummary?.evidenceRevision?.includes(`|c${getActiveCatalog().generation}`),
    );

    // 3. Exhausting all bounded retries with consecutive mid-await swaps must reject instead of returning a stale result
    let nextRev = baseRev + 3;
    (
      engine as unknown as {
        inspectAgentsWithTopology: (...args: unknown[]) => Promise<unknown>;
      }
    ).inspectAgentsWithTopology = async (...args: unknown[]) => {
      const res = await origInspect(...args);
      const bumpedJson = makeCatalogJson(nextRev, 'Gemini Xenon (XHigh)', true);
      nextRev += 1;
      applyValidatedCatalogJson(bumpedJson);
      return res;
    };

    await assert.rejects(
      () => engine.buildPayload({ viewMode: 'dashboard', now }),
      /Pricing catalog generation changed repeatedly during buildPayload/,
    );
    await assert.rejects(
      () => engine.getSessionRequests({ conversationId: cid, now }),
      /Pricing catalog generation changed repeatedly during getSessionRequests/,
    );
    engine.close();
  } finally {
    resetCatalogToBundled();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
