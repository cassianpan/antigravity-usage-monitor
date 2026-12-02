import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js';
import { aggregateUsage } from '../src/core/aggregator.ts';
import { UsageMonitorEngine } from '../src/core/engine.ts';
import { formatPeriodDateTime } from '../src/core/formatting.ts';
import { UsageLedger } from '../src/core/ledger.ts';
import {
  clearMacAppDefaultsCache,
  parseMacAppDefaultsObject,
  PreferencesStore,
  readMacAppDefaults,
  type MacAppDefaults,
} from '../src/core/preferences.ts';
import { parseISO8601Ms } from '../src/core/transcript.ts';
import { createUsageMonitorServer } from '../src/server.ts';
import type { DashboardPayload } from '../src/shared/types.ts';

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

function buildSampleXmlPlist(opts: {
  billingDay?: number;
  currency?: string;
  language?: string;
  cnyRate?: number;
  savedFullWeekCostUSD?: number;
  savedFullWeekTokens?: number;
}): string {
  const entries: string[] = [];
  if (opts.billingDay !== undefined) {
    entries.push(`  <key>subscription.billingDay</key>\n  <integer>${opts.billingDay}</integer>`);
  }
  if (opts.currency !== undefined) {
    entries.push(`  <key>general.displayCurrency</key>\n  <string>${opts.currency}</string>`);
  }
  if (opts.language !== undefined) {
    entries.push(`  <key>general.language</key>\n  <string>${opts.language}</string>`);
  }
  if (opts.cnyRate !== undefined) {
    entries.push(
      `  <key>fxPerUSD</key>\n  <dict>\n    <key>CNY</key>\n    <real>${opts.cnyRate}</real>\n    <key>USD</key>\n    <real>1.0</real>\n  </dict>`,
    );
  }
  if (opts.savedFullWeekCostUSD !== undefined) {
    entries.push(
      `  <key>quota.savedFullWeekCostUSD</key>\n  <real>${opts.savedFullWeekCostUSD}</real>`,
    );
  }
  if (opts.savedFullWeekTokens !== undefined) {
    entries.push(
      `  <key>quota.savedFullWeekTokens</key>\n  <integer>${opts.savedFullWeekTokens}</integer>`,
    );
  }
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
${entries.join('\n')}
</dict>
</plist>
`;
}

test('parseMacAppDefaultsObject and readMacAppDefaults parse plist safely, refuse symlinks, and degrade silently', () => {
  const parsed = parseMacAppDefaultsObject(
    {
      'subscription.billingDay': 23,
      'general.displayCurrency': 'CNY',
      'general.language': 'system',
      'panel.spendTab': 'month',
      'panel.safetyAuditTab': 'fiveHour',
      fxPerUSD: { CNY: 6.6544123, USD: 1 },
      'quota.savedFullWeekCostUSD': 1588.474709,
      'quota.savedFullWeekTokens': 4465685775,
    },
    { systemLanguage: 'zh' },
  );
  assert.deepEqual(parsed, {
    billingDay: 23,
    currency: 'CNY',
    language: 'zh',
    cnyRate: 6.6544,
    savedFullWeekCostUSD: 1588.474709,
    savedFullWeekTokens: 4465685775,
    spendTab: 'month',
    safetyAuditTab: '5h',
  });

  // Non-darwin always returns null
  assert.equal(readMacAppDefaults('/tmp/anything.plist', { platform: 'linux' }), null);
  assert.equal(readMacAppDefaults('/tmp/anything.plist', { platform: 'win32' }), null);

  if (process.platform === 'darwin') {
    const root = makeTempDir('aum-plist-');
    try {
      clearMacAppDefaultsCache();
      const plistPath = path.join(root, 'com.cassian.antigravity-usage-monitor.plist');
      fs.writeFileSync(
        plistPath,
        buildSampleXmlPlist({
          billingDay: 23,
          currency: 'USD',
          language: 'en',
          cnyRate: 6.6544,
          savedFullWeekCostUSD: 1607.00317,
          savedFullWeekTokens: 4465685775,
        }),
        'utf8',
      );

      const loaded = readMacAppDefaults(plistPath);
      assert.deepEqual(loaded, {
        billingDay: 23,
        currency: 'USD',
        language: 'en',
        cnyRate: 6.6544,
        savedFullWeekCostUSD: 1607.00317,
        savedFullWeekTokens: 4465685775,
      });

      // Reject symlinked plist
      const symlinkPath = path.join(root, 'symlink.plist');
      fs.symlinkSync(plistPath, symlinkPath);
      assert.equal(readMacAppDefaults(symlinkPath), null);

      // Corrupt plist silently degrades to null
      const corruptPath = path.join(root, 'corrupt.plist');
      fs.writeFileSync(corruptPath, '<<<not-a-plist>>>', 'utf8');
      assert.equal(readMacAppDefaults(corruptPath), null);

      // Missing plist silently degrades to null
      assert.equal(readMacAppDefaults(path.join(root, 'missing.plist')), null);
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  }
});

test('PreferencesStore inherits macOS defaults, tracks explicit overrides, supports -1 reset, and migrates legacy preferences.json', () => {
  const root = makeTempDir('aum-prefs-sync-');
  try {
    let liveMac: MacAppDefaults = {
      billingDay: 23,
      currency: 'USD',
      language: null,
      cnyRate: 6.6544,
      savedFullWeekCostUSD: 1588.47,
      savedFullWeekTokens: 4_000_000_000,
    };

    const prefsPath = path.join(root, 'preferences.json');
    const store = new PreferencesStore(prefsPath, {
      platform: 'darwin',
      macDefaultsReader: () => ({ ...liveMac }),
    });

    // 1. Fresh install inherits macOS billingDay + cnyRate
    const initial = store.load();
    assert.equal(initial.billingDay, 23);
    assert.equal(initial.cnyRate, 6.6544);
    assert.equal(initial.currency, 'USD');
    assert.equal(initial.billingDaySource, 'mac_app');
    assert.equal(initial.macAppBillingDay, 23);

    // 2. Updating collapsedSections must NOT lock billingDay or cnyRate
    store.update({ collapsedSections: ['sessions'] });
    liveMac = { ...liveMac, billingDay: 18, cnyRate: 6.7123, currency: 'CNY' };
    const afterMacChange = store.load();
    assert.equal(afterMacChange.billingDay, 18);
    assert.equal(afterMacChange.cnyRate, 6.7123);
    assert.equal(afterMacChange.currency, 'CNY');
    assert.equal(afterMacChange.billingDaySource, 'mac_app');
    assert.equal(afterMacChange.macAppBillingDay, 18);
    assert.deepEqual(afterMacChange.collapsedSections, ['sessions']);

    // 3. Explicit billingDay override persists across reload (including explicit 0)
    const overridden = store.update({ billingDay: 0 });
    assert.equal(overridden.billingDay, 0);
    assert.equal(overridden.billingDaySource, 'plugin');
    assert.equal(overridden.macAppBillingDay, 18);

    const reloaded = new PreferencesStore(prefsPath, {
      platform: 'darwin',
      macDefaultsReader: () => ({ ...liveMac }),
    });
    assert.equal(reloaded.load().billingDay, 0);
    assert.equal(reloaded.load().billingDaySource, 'plugin');
    assert.equal(reloaded.load().cnyRate, 6.7123); // still follows macOS

    // 4. Passing billingDay: -1 restores live macOS client following
    const followedAgain = reloaded.update({ billingDay: -1 });
    assert.equal(followedAgain.billingDay, 18);
    assert.equal(followedAgain.billingDaySource, 'mac_app');
    assert.equal(followedAgain.macAppBillingDay, 18);

    // 5. Legacy preferences.json (no `overrides` field): default cnyRate (7.2) inherits macOS,
    // while explicit non-zero billingDay (25) stays preserved until reset with -1
    const legacyPath = path.join(root, 'legacy-prefs.json');
    fs.writeFileSync(
      legacyPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-01T06:30:14.910Z',
        language: 'zh',
        currency: 'USD',
        billingDay: 25,
        cnyRate: 7.2,
        collapsedSections: [],
      }),
      'utf8',
    );
    const legacyStore = new PreferencesStore(legacyPath, {
      platform: 'darwin',
      macDefaultsReader: () => ({ ...liveMac, language: 'en' }),
    });
    const legacyLoaded = legacyStore.load();
    assert.equal(legacyLoaded.billingDay, 25);
    assert.equal(legacyLoaded.billingDaySource, 'plugin');
    assert.equal(legacyLoaded.macAppBillingDay, 18);
    assert.equal(legacyLoaded.cnyRate, 6.7123);
    assert.equal(legacyLoaded.currency, 'CNY');
    assert.equal(legacyLoaded.language, 'en');

    // Even if legacy/plugin previously saved explicit currency/language overrides, macOS client wins
    const staleOverridePath = path.join(root, 'stale-override-prefs.json');
    fs.writeFileSync(
      staleOverridePath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-01T06:30:14.910Z',
        language: 'en',
        currency: 'USD',
        billingDay: 0,
        cnyRate: 7.2,
        collapsedSections: [],
        overrides: { language: true, currency: true, cnyRate: true },
      }),
      'utf8',
    );
    const unifiedStore = new PreferencesStore(staleOverridePath, {
      platform: 'darwin',
      macDefaultsReader: () => ({ ...liveMac, language: 'zh', currency: 'CNY', cnyRate: 6.65 }),
    });
    const unified = unifiedStore.load();
    assert.equal(unified.language, 'zh');
    assert.equal(unified.currency, 'CNY');
    assert.equal(unified.cnyRate, 6.65);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('aggregateUsage aligns billingDay=0 to rolling 30 days, formats HH:mm:ss bounds, and matches Swift projectedCostUSD', () => {
  // Dec 1st: calendar month would drop Nov 15, but Swift UsageAggregator uses rolling 30 days!
  const now = new Date('2026-12-01T06:40:00Z');
  const weeklyResetMs = Date.parse('2026-12-08T06:04:01Z');

  const records = [
    {
      timestampMs: Date.parse('2026-12-01T06:20:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 1_000_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-today',
    }, // $3.00
    {
      timestampMs: Date.parse('2026-11-15T12:00:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 2_000_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-16d-ago',
    }, // $6.00 (within 30 days, outside Dec 1 calendar month!)
    {
      timestampMs: Date.parse('2026-10-30T12:00:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 4_000_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-32d-ago',
    }, // $12.00 (outside 30 days)
  ];

  // Case A: billingDay = 0 without savedFullWeekCostUSD
  const aggRolling = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    billingDay: 0,
  });
  assert.equal(aggRolling.periods.month.requestCount, 2);
  assert.ok(Math.abs(aggRolling.periods.month.estimatedCostUSD - 9.0) < 1e-9);
  assert.equal(aggRolling.periods.month.totalDays, 30);
  assert.equal(aggRolling.periods.month.projectedCostUSD, null); // unset billingDay + no savedFullWeekCostUSD -> null
  assert.equal(aggRolling.periods.week.projectedCostUSD, 3.0 * 7); // Day 1/7 fallback: cost * (7 / 1)
  assert.equal(aggRolling.periods.today.projectedCostUSD, null);
  assert.equal(aggRolling.periods.all.projectedCostUSD, null);

  // Case B: billingDay = 23 WITH savedFullWeekCostUSD (matches SpendSectionView.swift:578-584)
  const savedFullWeekCostUSD = 1588.4747090670203;
  const aggCalibrated = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    billingDay: 23,
    savedFullWeekCostUSD,
  });
  assert.equal(aggCalibrated.periods.month.totalDays, 30);
  assert.ok(
    Math.abs((aggCalibrated.periods.week.projectedCostUSD ?? 0) - savedFullWeekCostUSD) < 1e-9,
  );
  const expectedMonthProjected = savedFullWeekCostUSD * (30 / 7);
  assert.ok(
    Math.abs((aggCalibrated.periods.month.projectedCostUSD ?? 0) - expectedMonthProjected) < 1e-6,
  );
  assert.equal(Math.round(aggCalibrated.periods.month.projectedCostUSD ?? 0), 6808);

  // Case C: billingDay = 23 WITHOUT savedFullWeekCostUSD -> cost * (totalDays / elapsedDays)
  const aggRunRate = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    billingDay: 23,
  });
  const expectedRunRate =
    aggRunRate.periods.month.estimatedCostUSD *
    (aggRunRate.periods.month.totalDays / aggRunRate.periods.month.elapsedDays);
  assert.ok(
    Math.abs((aggRunRate.periods.month.projectedCostUSD ?? 0) - expectedRunRate) < 1e-9,
  );

  // Period range strings must contain HH:mm:ss matching Swift CachedFormatters
  const clockDate = new Date(weeklyResetMs);
  const expectedStartZh = formatPeriodDateTime(
    new Date(2026, 10, 23, clockDate.getHours(), clockDate.getMinutes(), clockDate.getSeconds(), 0),
    true,
  );
  const expectedEndZh = formatPeriodDateTime(
    new Date(
      new Date(2026, 11, 23, clockDate.getHours(), clockDate.getMinutes(), clockDate.getSeconds(), 0).getTime() -
        1000,
    ),
    true,
  );
  assert.equal(
    aggCalibrated.periods.month.periodRangeZh,
    `${expectedStartZh} – ${expectedEndZh}`,
  );
  assert.match(aggCalibrated.periods.month.periodRangeEn, /\d{2}:\d{2}:\d{2} – .+\d{2}:\d{2}:\d{2}$/);
  assert.match(aggCalibrated.periods.week.periodRangeZh, /\d{2}:\d{2}:\d{2} – .+\d{2}:\d{2}:\d{2}$/);
});

test('parseISO8601Ms rounds sub-millisecond fractional seconds and UsageLedger preserves precision & live-syncs legacy updates', () => {
  // Sub-millisecond rounding matches Swift `(raw * 1000).rounded()`
  assert.equal(
    parseISO8601Ms('2026-11-30T10:00:00.1234Z'),
    Date.parse('2026-11-30T10:00:00.123Z'),
  );
  assert.equal(
    parseISO8601Ms('2026-11-30T10:00:00.1235Z'),
    Date.parse('2026-11-30T10:00:00.124Z'),
  );
  assert.equal(
    parseISO8601Ms('2026-11-28T07:34:08.838999+00:00'),
    Date.parse('2026-11-28T07:34:08.839Z'),
  );

  const root = makeTempDir('aum-ledger-precision-');
  try {
    const legacyPath = path.join(root, 'legacy.json');
    const pluginPath = path.join(root, 'plugin.json');

    const writeLegacy = (conversations: Record<string, unknown[]>, mtimeOffsetSec: number) => {
      fs.writeFileSync(
        legacyPath,
        JSON.stringify({
          version: 1,
          updatedAt: '2026-12-01T06:00:00Z',
          conversations,
        }),
        'utf8',
      );
      const ts = 1796100000 + mtimeOffsetSec;
      fs.utimesSync(legacyPath, ts, ts);
    };

    writeLegacy(
      {
        'conv-race': [
          { t: 1796100000.1230001, m: 'gemini-4-neon-high', i: 1000, c: 2000, o: 100 },
          { t: 1796100010, m: 'gemini-4-neon-high', i: 1500, c: 3000, o: 200 },
        ],
      },
      1,
    );

    const ledger = new UsageLedger(pluginPath, legacyPath);

    // Live scan is a strict prefix of legacy (e.g., mid-write flush race): must NOT truncate 2nd entry!
    const r1 = ledger.mergeAndPersist(
      {
        'conv-race': [
          {
            timestampMs: 1796100000123,
            model: 'gemini-4-neon-high',
            inputTokens: 1000,
            cacheReadTokens: 2000,
            outputTokens: 100,
            conversationId: 'conv-race',
          },
        ],
      },
      { now: new Date('2026-12-01T06:01:00Z'), forceFlush: true },
    );
    assert.equal(r1.records.length, 2);

    // Live scan with same metrics but downgraded model "unknown" must NOT overwrite resolved model
    const r2 = ledger.mergeAndPersist(
      {
        'conv-race': [
          {
            timestampMs: 1796100000123,
            model: 'unknown',
            inputTokens: 1000,
            cacheReadTokens: 2000,
            outputTokens: 100,
            conversationId: 'conv-race',
          },
          {
            timestampMs: 1796100010000,
            model: 'gemini-4-neon-high',
            inputTokens: 1500,
            cacheReadTokens: 3000,
            outputTokens: 200,
            conversationId: 'conv-race',
          },
        ],
      },
      { now: new Date('2026-12-01T06:02:00Z'), forceFlush: true },
    );
    assert.equal(r2.records.length, 2);
    assert.equal(r2.records[0].model, 'gemini-4-neon-high');

    // Legacy ledger receives a newly archived conversation while server is already running -> live-synced read-only!
    writeLegacy(
      {
        'conv-race': [
          { t: 1796100000.123, m: 'gemini-4-neon-high', i: 1000, c: 2000, o: 100 },
          { t: 1796100010, m: 'gemini-4-neon-high', i: 1500, c: 3000, o: 200 },
        ],
        'conv-archived-later': [
          { t: 1796100020, m: 'gemini-4-carbon-high', i: 5000, c: 10000, o: 500 },
        ],
      },
      10,
    );
    const r3 = ledger.mergeAndPersist({}, { now: new Date('2026-12-01T06:03:00Z'), forceFlush: true });
    assert.equal(r3.conversationCount, 2);
    assert.equal(r3.records.length, 3);

    // Genuine file rewrite with DIFFERENT content still replaces existing entries cleanly
    const r4 = ledger.mergeAndPersist(
      {
        'conv-race': [
          {
            timestampMs: 1796100099000,
            model: 'gemini-4-neon-medium',
            inputTokens: 7777,
            cacheReadTokens: 0,
            outputTokens: 333,
            conversationId: 'conv-race',
          },
        ],
      },
      { now: new Date('2026-12-01T06:04:00Z'), forceFlush: true },
    );
    const rewrittenRecs = r4.records.filter((r) => r.conversationId === 'conv-race');
    assert.equal(rewrittenRecs.length, 1);
    assert.equal(rewrittenRecs[0].inputTokens, 7777);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('UsageMonitorEngine and MCP server integrate macOS plist preferences, calibration fallback, and billingDay=-1', async () => {
  const root = makeTempDir('aum-engine-parity-');
  try {
    const brainDir = path.join(root, 'brain');
    const dataDir = path.join(root, 'data');
    const legacyDir = path.join(root, 'legacy');
    fs.mkdirSync(legacyDir, { recursive: true });

    const convLogs = path.join(brainDir, 'conv-1', '.system_generated', 'logs');
    fs.mkdirSync(convLogs, { recursive: true });
    fs.writeFileSync(
      path.join(convLogs, 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-01T06:15:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 1_000_000,
        cache_read_tokens: 0,
        output_tokens: 0,
      }) + '\n',
      'utf8',
    );

    const snapshotPath = path.join(root, 'snapshot.json');
    fs.writeFileSync(
      snapshotPath,
      JSON.stringify({
        email: 'user@example.com',
        _captured_at: '2026-12-01T06:20:00Z',
        quota: {
          'gemini-weekly': {
            remaining_fraction: 0.99,
            reset_time: '2026-12-08T06:04:01Z',
          },
        },
      }),
      'utf8',
    );

    // Calibration fallback when plist has no savedFullWeekCostUSD
    fs.writeFileSync(
      path.join(legacyDir, 'usage-monitor-quota-calibration-v1.json'),
      JSON.stringify({
        version: 1,
        windows: {
          'user@example.com|weekly': {
            priorCostUSD: 1400,
          },
        },
      }),
      'utf8',
    );

    const plistPath = path.join(root, 'com.cassian.antigravity-usage-monitor.plist');
    if (process.platform === 'darwin') {
      clearMacAppDefaultsCache();
      fs.writeFileSync(
        plistPath,
        buildSampleXmlPlist({
          billingDay: 23,
          currency: 'CNY',
          cnyRate: 6.6544,
        }),
        'utf8',
      );
    }

    const engine = new UsageMonitorEngine({
      dataDir,
      env: {
        AUM_BRAIN_DIR: brainDir,
        AUM_CONVERSATIONS_DIR: path.join(root, 'no-conversations'),
        AUM_SNAPSHOT_PATH: snapshotPath,
        AUM_DESKTOP_DB_PATH: path.join(root, 'no-desktop.db'),
        AUM_CLI_DB_PATH: path.join(root, 'no-cli.db'),
        AUM_DESKTOP_LOG_PATH: path.join(root, 'no-desktop.log'),
        AUM_CLI_LOG_DIR: path.join(root, 'no-cli-logs'),
        AUM_LEGACY_MAC_DIR: legacyDir,
        ...(process.platform === 'darwin' ? { AUM_LEGACY_MAC_PLIST_PATH: plistPath } : {}),
      },
    });

    const payload = await engine.buildPayload({
      viewMode: 'dashboard',
      selectedPeriod: 'month',
      now: new Date('2026-12-01T06:30:00Z'),
    });

    // Calibration fallback projectedCostUSD: 1400 for week, 1400 * (30/7) = 6000 for 30-day cycle
    assert.equal(payload.periods.week.projectedCostUSD, 1400);
    assert.ok(Math.abs((payload.periods.month.projectedCostUSD ?? 0) - 6000) < 1e-6);

    if (process.platform === 'darwin') {
      assert.equal(payload.preferences.billingDay, 23);
      assert.equal(payload.preferences.billingDaySource, 'mac_app');
      assert.equal(payload.preferences.macAppBillingDay, 23);
      assert.equal(payload.preferences.currency, 'CNY');
      assert.equal(payload.preferences.cnyRate, 6.6544);

      // Verify MCP server app_set_preferences accepts billingDay: -1
      const { server } = createUsageMonitorServer({ engine, serverDir: path.join(root, 'dist-empty') });
      const client = new Client({ name: 'parity-test', version: '1.0.0' });
      const [ct, st] = InMemoryTransport.createLinkedPair();
      await Promise.all([server.connect(st), client.connect(ct)]);

      const overrideCall = await client.callTool({
        name: 'app_set_preferences',
        arguments: { billingDay: 10 },
      });
      const overridden = overrideCall.structuredContent as unknown as DashboardPayload;
      assert.equal(overridden.preferences.billingDay, 10);
      assert.equal(overridden.preferences.billingDaySource, 'plugin');

      const resetCall = await client.callTool({
        name: 'app_set_preferences',
        arguments: { billingDay: -1 },
      });
      const reset = resetCall.structuredContent as unknown as DashboardPayload;
      assert.equal(reset.preferences.billingDay, 23);
      assert.equal(reset.preferences.billingDaySource, 'mac_app');

      await client.close();
      await server.close();
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
