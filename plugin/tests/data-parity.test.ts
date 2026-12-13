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
  showCollapsedPeakCost?: boolean;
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
  if (opts.showCollapsedPeakCost !== undefined) {
    entries.push(
      `  <key>plugin.showCollapsedPeakCost</key>\n  <${opts.showCollapsedPeakCost ? 'true' : 'false'}/>`,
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
    assert.equal(unified.showCollapsedPeakCost, true);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('showCollapsedPeakCost parses boolean and 1/0 from macOS plist, live-follows macOS app, and falls back on non-macOS & legacy preferences', () => {
  // 1. parseMacAppDefaultsObject handles boolean, 1/0, invalid values, and preserves all-null -> null
  assert.equal(parseMacAppDefaultsObject({ 'plugin.showCollapsedPeakCost': 'true' }), null);
  assert.equal(parseMacAppDefaultsObject({ 'plugin.showCollapsedPeakCost': 2 }), null);
  assert.equal(parseMacAppDefaultsObject({}), null);

  const onlyFalse = parseMacAppDefaultsObject({ 'plugin.showCollapsedPeakCost': false });
  assert.ok(onlyFalse);
  assert.equal(onlyFalse.showCollapsedPeakCost, false);

  const onlyZero = parseMacAppDefaultsObject({ 'plugin.showCollapsedPeakCost': 0 });
  assert.ok(onlyZero);
  assert.equal(onlyZero.showCollapsedPeakCost, false);

  const onlyOne = parseMacAppDefaultsObject({ 'plugin.showCollapsedPeakCost': 1 });
  assert.ok(onlyOne);
  assert.equal(onlyOne.showCollapsedPeakCost, true);

  const root = makeTempDir('aum-peak-pref-');
  try {
    // 2. macOS plist XML <false/> / <true/> parsing
    if (process.platform === 'darwin') {
      clearMacAppDefaultsCache();
      const plistPath = path.join(root, 'peak-flag.plist');
      fs.writeFileSync(
        plistPath,
        buildSampleXmlPlist({ showCollapsedPeakCost: false }),
        'utf8',
      );
      const loadedFalse = readMacAppDefaults(plistPath);
      assert.ok(loadedFalse);
      assert.equal(loadedFalse.showCollapsedPeakCost, false);

      clearMacAppDefaultsCache();
      fs.writeFileSync(
        plistPath,
        buildSampleXmlPlist({ showCollapsedPeakCost: true }),
        'utf8',
      );
      const loadedTrue = readMacAppDefaults(plistPath);
      assert.ok(loadedTrue);
      assert.equal(loadedTrue.showCollapsedPeakCost, true);
    }

    // 3. macOS live-following wins immediately over plugin-stored value
    let macFlag: boolean | null = null;
    const macPrefsPath = path.join(root, 'mac-prefs.json');
    const macStore = new PreferencesStore(macPrefsPath, {
      platform: 'darwin',
      macDefaultsReader: () => ({
        billingDay: 15,
        currency: 'USD',
        language: 'zh',
        cnyRate: 7.2,
        savedFullWeekCostUSD: null,
        savedFullWeekTokens: null,
        showCollapsedPeakCost: macFlag,
      }),
    });
    assert.equal(macStore.load().showCollapsedPeakCost, true);
    macStore.update({ showCollapsedPeakCost: true });
    macFlag = false;
    assert.equal(macStore.load().showCollapsedPeakCost, false);
    macFlag = true;
    assert.equal(macStore.load().showCollapsedPeakCost, true);

    // 4. Non-macOS persists plugin preference across reloads
    const linuxPrefsPath = path.join(root, 'linux-prefs.json');
    const linuxStore = new PreferencesStore(linuxPrefsPath, {
      platform: 'linux',
      macDefaultsReader: () => null,
    });
    assert.equal(linuxStore.load().showCollapsedPeakCost, true);
    assert.equal(linuxStore.update({ showCollapsedPeakCost: false }).showCollapsedPeakCost, false);

    const linuxReloaded = new PreferencesStore(linuxPrefsPath, {
      platform: 'linux',
      macDefaultsReader: () => null,
    });
    assert.equal(linuxReloaded.load().showCollapsedPeakCost, false);
    assert.equal(linuxReloaded.update({ showCollapsedPeakCost: true }).showCollapsedPeakCost, true);

    // 5. Legacy preferences.json missing showCollapsedPeakCost defaults to true
    const legacyPath = path.join(root, 'legacy-no-peak.json');
    fs.writeFileSync(
      legacyPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-01T00:00:00Z',
        language: 'en',
        currency: 'USD',
        billingDay: 0,
        cnyRate: 7.2,
        collapsedSections: [],
      }),
      'utf8',
    );
    const legacyStore = new PreferencesStore(legacyPath, {
      platform: 'linux',
      macDefaultsReader: () => null,
    });
    assert.equal(legacyStore.load().showCollapsedPeakCost, true);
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
  assert.equal(aggRolling.periods.month.projectedCostUSD, null); // unset billingDay -> null
  assert.equal(aggRolling.periods.week.projectedCostUSD, 3.0 * 7); // elapsed < 1d -> denom = max(elapsed, 1) = 1
  assert.equal(aggRolling.periods.week.projectedRemainingCostUSD, 3.0 * 6);
  assert.equal(aggRolling.periods.week.projectionIsRunRate, true);
  assert.equal(aggRolling.periods.today.projectedCostUSD, null);
  assert.equal(aggRolling.periods.all.projectedCostUSD, null);

  // Case B: billingDay = 23 WITH savedFullWeekCostUSD -> week uses calibrated capacity, month stays run-rate (Scheme A)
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
  assert.equal(aggCalibrated.periods.week.projectionIsRunRate, false);
  // No officialWeeklyUsedFraction supplied -> falls back to fullWeekCostUSD - weekGeminiCostUSD ($3.00)
  assert.ok(
    Math.abs((aggCalibrated.periods.week.projectedRemainingCostUSD ?? 0) - (savedFullWeekCostUSD - 3.0)) < 1e-9,
  );
  assert.equal(aggCalibrated.periods.month.projectionIsRunRate, true);

  // Case C: billingDay = 23 WITHOUT savedFullWeekCostUSD -> month projection MUST be identical to Case B (exact elapsedDaysExact run-rate)
  const aggRunRate = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    billingDay: 23,
  });
  const clockDate = new Date(weeklyResetMs);
  const cycleStart = new Date(
    2026,
    10,
    23,
    clockDate.getHours(),
    clockDate.getMinutes(),
    clockDate.getSeconds(),
    0,
  );
  const exactMonthElapsed = (now.getTime() - cycleStart.getTime()) / 86_400_000;
  const expectedRunRate =
    (aggRunRate.periods.month.estimatedCostUSD / exactMonthElapsed) *
    aggRunRate.periods.month.totalDays;
  assert.ok(
    Math.abs((aggRunRate.periods.month.projectedCostUSD ?? 0) - expectedRunRate) < 1e-9,
  );
  assert.ok(
    Math.abs(
      (aggCalibrated.periods.month.projectedCostUSD ?? 0) -
        (aggRunRate.periods.month.projectedCostUSD ?? 0),
    ) < 1e-9,
  );
  assert.ok(
    Math.abs(
      (aggCalibrated.periods.month.projectedRemainingCostUSD ?? 0) -
        Math.max(0, expectedRunRate - aggCalibrated.periods.month.estimatedCostUSD),
    ) < 1e-9,
  );

  // Case D: billingDay = 0 WITH savedFullWeekCostUSD -> month still has no billing cycle projection
  const aggRollingWithCalib = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    billingDay: 0,
    savedFullWeekCostUSD,
  });
  assert.equal(aggRollingWithCalib.periods.month.projectedCostUSD, null);

  // Period range strings must contain HH:mm:ss matching Swift CachedFormatters
  const expectedStartZh = formatPeriodDateTime(cycleStart, true);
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

    // Calibration fallback projectedCostUSD: 1400 for week with fresh official usedFraction=0.01 -> remaining=1386.
    // Month always uses exact run-rate (Scheme A), never 1400 * (30/7) = 6000.
    assert.equal(payload.periods.week.projectedCostUSD, 1400);
    assert.equal(payload.periods.week.projectionIsRunRate, false);
    assert.ok(Math.abs((payload.periods.week.projectedRemainingCostUSD ?? 0) - 1386) < 1e-6);

    if (process.platform === 'darwin') {
      assert.equal(payload.periods.month.projectionIsRunRate, true);
      assert.ok(
        payload.periods.month.projectedCostUSD !== null &&
          payload.periods.month.projectedCostUSD > 10 &&
          payload.periods.month.projectedCostUSD < 15,
      );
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

test('aggregateUsage Scheme A: month ignores savedFullWeekCostUSD, uses exact elapsedDaysExact, and applies trailing 7d average when elapsed < 3 days', () => {
  // Local-time cycle anchor Nov 23 08:50:00 -> Dec 23 08:49:59 (30 days exact, DST-safe)
  const cycleStart = new Date(2026, 10, 23, 8, 50, 0, 0);
  const clockRefResetMs = cycleStart.getTime() + 7 * 86_400_000;

  // 1. Start of Day 17: elapsedDays === 17 for display, but exact elapsedDaysExact === 16.0
  const day17Start = new Date(cycleStart.getTime() + 16 * 86_400_000);
  const midCycleRecords = [
    {
      timestampMs: cycleStart.getTime() + 2 * 86_400_000,
      model: 'gemini-4-neon-high',
      inputTokens: 0,
      cacheReadTokens: 0,
      outputTokens: 16_000_000, // 16M * $15/M = $240.00
      conversationId: 'c-mid',
    },
  ];
  const aggNoCalib = aggregateUsage({
    records: midCycleRecords,
    now: day17Start,
    officialWeeklyResetMs: day17Start.getTime() + 3 * 86_400_000,
    billingDay: 23,
  });
  const aggWithCalib = aggregateUsage({
    records: midCycleRecords,
    now: day17Start,
    officialWeeklyResetMs: day17Start.getTime() + 3 * 86_400_000,
    billingDay: 23,
    savedFullWeekCostUSD: 2500,
    savedFullWeekTokens: 7_000_000_000,
  });
  // Display counter remains Day 17 / 30, while run-rate divides by exact 16.0 days (not 17)
  assert.equal(aggNoCalib.periods.month.elapsedDays, 17);
  assert.equal(aggNoCalib.periods.month.totalDays, 30);
  assert.equal(aggNoCalib.periods.month.projectionIsRunRate, true);
  assert.equal(aggWithCalib.periods.month.projectionIsRunRate, true);
  const expectedDay17Proj = (240 / 16.0) * 30; // $450.00 (whereas discrete 17d would give $423.53)
  assert.ok(Math.abs((aggNoCalib.periods.month.projectedCostUSD ?? 0) - expectedDay17Proj) < 1e-6);
  assert.ok(
    Math.abs(
      (aggWithCalib.periods.month.projectedCostUSD ?? 0) -
        (aggNoCalib.periods.month.projectedCostUSD ?? 0),
    ) < 1e-9,
  );
  assert.ok(
    Math.abs((aggNoCalib.periods.month.projectedRemainingCostUSD ?? 0) - (expectedDay17Proj - 240)) <
      1e-6,
  );
  assert.equal(aggNoCalib.periods.month.projectedTokens, Math.round((16_000_000 / 16.0) * 30));

  // 2. Day 1 (elapsed = 0.5 days < 3): uses trailing 7x24h daily average instead of blowing up Day 1 spend
  const day1Noon = new Date(cycleStart.getTime() + 12 * 3600 * 1000); // elapsedDaysExact = 0.5
  const earlyRecords = [
    // 3 days before cycleStart -> INSIDE trailing 7d, OUTSIDE current month
    {
      timestampMs: cycleStart.getTime() - 3 * 86_400_000,
      model: 'gemini-4-neon-high',
      inputTokens: 0,
      cacheReadTokens: 0,
      outputTokens: 42_000_000, // $630.00
      conversationId: 'c-prev-month',
    },
    // 2 hours into Day 1 -> INSIDE both current month and trailing 7d
    {
      timestampMs: cycleStart.getTime() + 2 * 3600 * 1000,
      model: 'gemini-4-neon-high',
      inputTokens: 0,
      cacheReadTokens: 0,
      outputTokens: 4_666_667, // ~$70.000005
      conversationId: 'c-new-month',
    },
    // 10 days before now -> OUTSIDE trailing 7d (must NOT affect 7d avg)
    {
      timestampMs: day1Noon.getTime() - 10 * 86_400_000,
      model: 'gemini-4-neon-high',
      inputTokens: 0,
      cacheReadTokens: 0,
      outputTokens: 100_000_000, // $1500.00
      conversationId: 'c-old',
    },
  ];
  const aggEarly = aggregateUsage({
    records: earlyRecords,
    now: day1Noon,
    officialWeeklyResetMs: clockRefResetMs,
    billingDay: 23,
    savedFullWeekCostUSD: 9999,
  });
  const monthSpent = (4_666_667 * 15) / 1_000_000;
  const trailing7dCost = 630 + monthSpent;
  const remDays = 30 - 0.5;
  const expectedEarlyProj = monthSpent + (trailing7dCost / 7) * remDays;
  const expectedEarlyTokens = Math.round(
    4_666_667 + ((42_000_000 + 4_666_667) / 7) * remDays,
  );
  assert.equal(aggEarly.periods.month.elapsedDays, 1);
  assert.equal(aggEarly.periods.month.projectionIsRunRate, true);
  assert.ok(
    Math.abs((aggEarly.periods.month.projectedCostUSD ?? 0) - expectedEarlyProj) < 1e-6,
  );
  assert.ok(
    Math.abs(
      (aggEarly.periods.month.projectedRemainingCostUSD ?? 0) - (expectedEarlyProj - monthSpent),
    ) < 1e-6,
  );
  assert.equal(aggEarly.periods.month.projectedTokens, expectedEarlyTokens);

  // 3. Day 1 with $0 spent in new month so far, but prior trailing 7d spend exists -> smooth projection
  const aggZeroNewMonth = aggregateUsage({
    records: [earlyRecords[0]], // only $630 from 3 days ago
    now: day1Noon,
    officialWeeklyResetMs: clockRefResetMs,
    billingDay: 23,
  });
  const expectedZeroNewProj = (630 / 7) * 29.5; // $90/day * 29.5d = $2655
  assert.equal(aggZeroNewMonth.periods.month.estimatedCostUSD, 0);
  assert.equal(aggZeroNewMonth.periods.month.projectionIsRunRate, true);
  assert.ok(
    Math.abs((aggZeroNewMonth.periods.month.projectedCostUSD ?? 0) - expectedZeroNewProj) < 1e-6,
  );
  assert.ok(
    Math.abs(
      (aggZeroNewMonth.periods.month.projectedRemainingCostUSD ?? 0) - expectedZeroNewProj,
    ) < 1e-6,
  );

  // 4. Uncalibrated week fallback uses exact elapsedDaysExact with denom = max(elapsed, 1)
  const weekMid = new Date(cycleStart.getTime() + 3.5 * 86_400_000); // 3.5 days elapsed in 7d week
  const aggWeekRunRate = aggregateUsage({
    records: [
      {
        timestampMs: cycleStart.getTime() + 86_400_000,
        model: 'gemini-4-neon-high',
        inputTokens: 0,
        cacheReadTokens: 0,
        outputTokens: 10_000_000, // $150
        conversationId: 'c-w',
      },
    ],
    now: weekMid,
    officialWeeklyResetMs: clockRefResetMs,
    billingDay: 23,
  });
  assert.equal(aggWeekRunRate.periods.week.elapsedDays, 4);
  assert.equal(aggWeekRunRate.periods.week.projectionIsRunRate, true);
  assert.ok(Math.abs((aggWeekRunRate.periods.week.projectedCostUSD ?? 0) - 300) < 1e-6); // 150 * (7 / 3.5)
  assert.ok(Math.abs((aggWeekRunRate.periods.week.projectedRemainingCostUSD ?? 0) - 150) < 1e-6);
});

test('aggregateUsage week remaining uses official (1 - u) * fullWeek when fresh and falls back to fullWeek - weekGeminiCostUSD when stale/elapsed', () => {
  const now = new Date('2026-12-04T12:00:00Z');
  const weeklyResetMs = Date.parse('2026-12-08T12:00:00Z'); // 3d elapsed
  const records = [
    {
      timestampMs: Date.parse('2026-12-03T10:00:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 0,
      cacheReadTokens: 0,
      outputTokens: 10_000_000, // $150 Gemini
      conversationId: 'c-gem',
    },
    {
      timestampMs: Date.parse('2026-12-03T11:00:00Z'),
      model: 'claude-opus-5.5-high',
      inputTokens: 0,
      cacheReadTokens: 0,
      outputTokens: 20_000_000, // $400 Claude (3P)
      conversationId: 'c-claude',
    },
  ];

  // Fresh official snapshot (u = 0.25): remaining = (1 - 0.25) * 2000 = $1500, unaffected by $400 Claude
  const aggFresh = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    officialWeeklyUsedFraction: 0.25,
    officialQuotaIsStale: false,
    officialWeeklyResetElapsed: false,
    billingDay: 23,
    savedFullWeekCostUSD: 2000,
    savedFullWeekTokens: 6_000_000_000,
  });
  assert.equal(aggFresh.periods.week.estimatedCostUSD, 550);
  assert.equal(aggFresh.periods.week.geminiCostUSD, 150);
  assert.equal(aggFresh.periods.week.projectedCostUSD, 2000);
  assert.equal(aggFresh.periods.week.projectionIsRunRate, false);
  assert.ok(Math.abs((aggFresh.periods.week.projectedRemainingCostUSD ?? 0) - 1500) < 1e-9);

  // Fresh official snapshot at 100% used (u = 1.0): remaining is 0 (not null)
  const aggFull = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    officialWeeklyUsedFraction: 1.0,
    officialQuotaIsStale: false,
    officialWeeklyResetElapsed: false,
    billingDay: 23,
    savedFullWeekCostUSD: 2000,
  });
  assert.equal(aggFull.periods.week.projectedRemainingCostUSD, 0);

  // Stale snapshot: falls back to fullWeek - weekGeminiCostUSD = 2000 - 150 = $1850 (Claude NOT deducted)
  const aggStale = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    officialWeeklyUsedFraction: 0.25,
    officialQuotaIsStale: true,
    officialWeeklyResetElapsed: false,
    billingDay: 23,
    savedFullWeekCostUSD: 2000,
  });
  assert.ok(Math.abs((aggStale.periods.week.projectedRemainingCostUSD ?? 0) - 1850) < 1e-9);

  // Elapsed weekly reset: falls back to fullWeek - weekGeminiCostUSD = $1850
  const aggElapsed = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    officialWeeklyUsedFraction: 0.0,
    officialQuotaIsStale: false,
    officialWeeklyResetElapsed: true,
    billingDay: 23,
    savedFullWeekCostUSD: 2000,
  });
  assert.ok(Math.abs((aggElapsed.periods.week.projectedRemainingCostUSD ?? 0) - 1850) < 1e-9);

  // Missing officialWeeklyUsedFraction: falls back to fullWeek - weekGeminiCostUSD = $1850
  const aggMissingU = aggregateUsage({
    records,
    now,
    officialWeeklyResetMs: weeklyResetMs,
    officialWeeklyUsedFraction: null,
    officialQuotaIsStale: false,
    officialWeeklyResetElapsed: false,
    billingDay: 23,
    savedFullWeekCostUSD: 2000,
  });
  assert.ok(Math.abs((aggMissingU.periods.week.projectedRemainingCostUSD ?? 0) - 1850) < 1e-9);
});

test('aggregateUsage advances elapsed officialWeeklyResetMs by integer multiples of 7 days instead of falling back to rolling 7d', () => {
  const WEEK_MS = 7 * 86_400 * 1000;
  const staleResetMs = Date.parse('2026-12-08T06:00:00Z');

  // 1. 1 hour past staleResetMs -> advances by 1 week so weekStartMs = staleResetMs
  const now1hPast = new Date(staleResetMs + 3600 * 1000);
  const recs1 = [
    {
      timestampMs: staleResetMs - 30 * 60 * 1000, // 30m BEFORE reset (within now - 7d, must be EXCLUDED)
      model: 'gemini-4-neon-high',
      inputTokens: 1_000_000, // $3.00
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-before-reset',
    },
    {
      timestampMs: staleResetMs + 30 * 60 * 1000, // 30m AFTER reset (must be INCLUDED)
      model: 'gemini-4-neon-high',
      inputTokens: 2_000_000, // $6.00
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-after-reset',
    },
  ];
  const agg1 = aggregateUsage({
    records: recs1,
    now: now1hPast,
    officialWeeklyResetMs: staleResetMs,
    billingDay: 0,
  });
  assert.equal(agg1.periods.week.requestCount, 1);
  assert.ok(Math.abs(agg1.periods.week.estimatedCostUSD - 6.0) < 1e-9);
  assert.equal(agg1.periods.week.elapsedDays, 1);
  assert.equal(agg1.periods.week.totalDays, 7);
  assert.equal(
    agg1.periods.week.periodRangeZh,
    `${formatPeriodDateTime(new Date(staleResetMs), true)} – ${formatPeriodDateTime(new Date(staleResetMs + WEEK_MS - 1000), true)}`,
  );

  // 2. Exact reset timestamp (officialWeeklyResetMs === nowMs) -> advances by 1 week
  const aggExact = aggregateUsage({
    records: recs1,
    now: new Date(staleResetMs),
    officialWeeklyResetMs: staleResetMs,
    billingDay: 0,
  });
  assert.equal(aggExact.periods.week.requestCount, 0);
  assert.equal(aggExact.periods.week.elapsedDays, 1);

  // 3. 10 days past staleResetMs -> advances by 2 weeks (weekStart = staleResetMs + 7d, 3 days before now)
  const now10dPast = new Date(staleResetMs + 10 * 86_400 * 1000);
  const expectedWeekStartMs = staleResetMs + WEEK_MS;
  const recs3 = [
    {
      timestampMs: expectedWeekStartMs - 86_400 * 1000, // 4 days before now (within rolling 7d, before stepped weekStart -> EXCLUDED)
      model: 'gemini-4-neon-high',
      inputTokens: 1_000_000, // $3.00
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-prev-week',
    },
    {
      timestampMs: expectedWeekStartMs + 86_400 * 1000, // 2 days before now (after stepped weekStart -> INCLUDED)
      model: 'gemini-4-neon-high',
      inputTokens: 3_000_000, // $9.00
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'c-curr-week',
    },
  ];
  const agg3 = aggregateUsage({
    records: recs3,
    now: now10dPast,
    officialWeeklyResetMs: staleResetMs,
    billingDay: 0,
  });
  assert.equal(agg3.periods.week.requestCount, 1);
  assert.ok(Math.abs(agg3.periods.week.estimatedCostUSD - 9.0) < 1e-9);
  assert.equal(agg3.periods.week.elapsedDays, 4);
  assert.equal(agg3.periods.week.totalDays, 7);
  assert.equal(
    agg3.periods.week.periodRangeZh,
    `${formatPeriodDateTime(new Date(expectedWeekStartMs), true)} – ${formatPeriodDateTime(new Date(expectedWeekStartMs + WEEK_MS - 1000), true)}`,
  );
});

test('Swift+Plugin parity: shared usage-monitor-sources-v1.json, attribution store, and calibration exclusion match Swift totals & weekly remaining', async () => {
  const root = makeTempDir('aum-parity-ext-');
  try {
    const homeDir = path.join(root, 'home');
    const dataDir = path.join(root, 'plugin-data');
    const appSupport = path.join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor');
    const desktopBrain = path.join(homeDir, '.gemini', 'antigravity', 'brain');
    const t3Root = path.join(homeDir, '.t3', 'userdata', 'providers', 'antigravity', 'h-parity', 'antigravity-acp');
    const t3Brain = path.join(t3Root, 'brain');
    const snapshotPath = path.join(homeDir, '.gemini', 'antigravity', 'statusline-snapshot.json');

    fs.mkdirSync(path.join(desktopBrain, 'desk-parity', '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(path.join(t3Brain, 't3-parity', '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(appSupport, { recursive: true });
    fs.mkdirSync(dataDir, { recursive: true });

    const now = new Date('2026-12-13T10:00:00Z');
    // Stale official snapshot so weekly fallback uses savedFullWeekCostUSD - calibrationWeekGeminiCostUSD
    fs.writeFileSync(
      snapshotPath,
      JSON.stringify({
        updatedAt: '2026-12-13T07:00:00Z',
        email: 'dev@example.com',
        planTier: 'Pro',
        buckets: [
          {
            bucketId: 'gemini-weekly',
            windowKind: 'weekly',
            usedFraction: 0.1,
            resetTime: '2026-12-18T10:00:00Z',
          },
        ],
      }),
      'utf8',
    );
    fs.writeFileSync(
      path.join(appSupport, 'usage-monitor-quota-calibration-v1.json'),
      JSON.stringify({
        version: 1,
        windows: {
          'dev@example.com|weekly': {
            priorCostUSD: 2000,
            updatedAt: '2026-12-13T07:00:00Z',
          },
        },
      }),
      'utf8',
    );

    // Desktop spend = $150 (50M input tokens on gemini-4-neon-high)
    fs.writeFileSync(
      path.join(desktopBrain, 'desk-parity', '.system_generated', 'logs', 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:00:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 50_000_000,
        cache_read_tokens: 0,
        output_tokens: 0,
      }) + '\n',
      'utf8',
    );
    // T3 Code spend = $90 (30M input tokens on gemini-4-neon-high)
    fs.writeFileSync(
      path.join(t3Brain, 't3-parity', '.system_generated', 'logs', 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:30:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 30_000_000,
        cache_read_tokens: 0,
        output_tokens: 0,
      }) + '\n',
      'utf8',
    );

    // Swift-written archived attribution for an already-deleted external conversation in Swift ledger
    const archivedTs = Math.floor(Date.parse('2026-12-13T08:00:00Z') / 1000);
    fs.writeFileSync(
      path.join(appSupport, 'usage-monitor-ledger-v1.json'),
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T08:05:00Z',
        conversations: {
          't3-archived-swift': [
            { t: archivedTs, m: 'gemini-4-neon-high', i: 10_000_000, c: 0, o: 0 }, // $30
          ],
        },
      }),
      'utf8',
    );
    fs.writeFileSync(
      path.join(appSupport, 'usage-monitor-attribution-v1.json'),
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T08:05:00Z',
        conversations: {
          't3-archived-swift': {
            sourceId: 'ext-t3-parity',
            kind: 'external',
            label: 'T3 Code',
            updatedAt: '2026-12-13T08:05:00Z',
          },
        },
      }),
      'utf8',
    );

    const sourcesPath = path.join(appSupport, 'usage-monitor-sources-v1.json');
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:35:00Z',
        sources: [
          {
            id: 'ext-t3-parity',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:35:00Z',
            updatedAt: '2026-12-13T09:35:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );

    const engine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_STATUSLINE_SNAPSHOT: snapshotPath },
    });

    // 1. Calibration excluded for external source: total week spend = $150 + $90 + $30 = $270,
    //    while calibration remaining = $2000 - $150 (desktop only) = $1850
    const p1 = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.ok(Math.abs(p1.periods.week.estimatedCostUSD - 270) < 1e-6);
    assert.ok(Math.abs((p1.periods.week.projectedRemainingCostUSD ?? 0) - 1850) < 1e-6);

    const liveT3 = p1.sessions.find((s) => s.conversationId === 't3-parity');
    assert.equal(liveT3?.source, 'external');
    assert.equal(liveT3?.sourceLabel, 'T3 Code');

    const archivedT3 = p1.sessions.find((s) => s.conversationId === 't3-archived-swift');
    assert.equal(archivedT3?.source, 'external');
    assert.equal(archivedT3?.sourceLabel, 'T3 Code');

    // 2. Enable quota calibration on ext-t3-parity -> live remaining drops by $90 + $30 = $120 -> $1730
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:40:00Z',
        sources: [
          {
            id: 'ext-t3-parity',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: true,
            createdAt: '2026-12-13T09:35:00Z',
            updatedAt: '2026-12-13T09:40:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );

    const p2 = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.ok(Math.abs(p2.periods.week.estimatedCostUSD - 270) < 1e-6);
    assert.ok(Math.abs((p2.periods.week.projectedRemainingCostUSD ?? 0) - 1730) < 1e-6);

    // 3. Disable ext-t3-parity -> immediately excludes external live + archived spend ($270 -> $150)
    //    while ledger preserves records so re-enabling recovers $270 cleanly
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:45:00Z',
        sources: [
          {
            id: 'ext-t3-parity',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'disabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:35:00Z',
            updatedAt: '2026-12-13T09:45:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const p3 = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.ok(Math.abs(p3.periods.week.estimatedCostUSD - 150) < 1e-6);
    assert.equal(p3.sessions.some((s) => s.conversationId === 't3-parity' || s.conversationId === 't3-archived-swift'), false);
    assert.ok(Math.abs((p3.periods.week.projectedRemainingCostUSD ?? 0) - 1850) < 1e-6);

    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:50:00Z',
        sources: [
          {
            id: 'ext-t3-parity',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:35:00Z',
            updatedAt: '2026-12-13T09:50:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const p4 = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.ok(Math.abs(p4.periods.week.estimatedCostUSD - 270) < 1e-6);
    assert.ok(Math.abs((p4.periods.week.projectedRemainingCostUSD ?? 0) - 1850) < 1e-6);

    // 4. Darwin prefix alias parity: AUM_EXTRA_DATA_DIRS with `/var/...` spelling -> Swift canonical `/private/var/...` config
    if (process.platform === 'darwin') {
      const rawVarRoot = path.join(root, 'darwin-alias-acp');
      const canonicalPrivateRoot = rawVarRoot.startsWith('/private/')
        ? rawVarRoot
        : `/private${rawVarRoot}`;
      const rawAliasRoot = canonicalPrivateRoot.slice('/private'.length);
      assert.ok(canonicalPrivateRoot.startsWith('/private/'), 'Canonical root must carry /private prefix');
      assert.ok(rawAliasRoot.startsWith('/var/') || rawAliasRoot.startsWith('/tmp/'), 'Raw alias must strip /private prefix');
      fs.mkdirSync(path.join(rawVarRoot, 'brain', 'alias-conv', '.system_generated', 'logs'), { recursive: true });
      fs.writeFileSync(
        path.join(rawVarRoot, 'brain', 'alias-conv', '.system_generated', 'logs', 'transcript.jsonl'),
        JSON.stringify({
          created_at: '2026-12-13T09:15:00Z',
          model: 'gemini-4-neon-high',
          input_tokens: 1000000,
          cache_read_tokens: 0,
          output_tokens: 1000000,
        }) + '\n',
        'utf8',
      );
      const aliasEnvEngine = new UsageMonitorEngine({
        platform: 'darwin',
        homeDir,
        dataDir: path.join(root, 'plugin-alias-data'),
        env: { AUM_STATUSLINE_SNAPSHOT: snapshotPath, AUM_EXTRA_DATA_DIRS: rawAliasRoot },
      });
      const aliasBefore = await aliasEnvEngine.buildPayload({ viewMode: 'dashboard', now });
      assert.ok(aliasBefore.sessions.some((s) => s.conversationId === 'alias-conv'));
      fs.rmSync(rawVarRoot, { recursive: true, force: true });

      fs.writeFileSync(
        sourcesPath,
        JSON.stringify({
          version: 1,
          updatedAt: '2026-12-13T09:55:00Z',
          sources: [
            {
              id: 'ext-darwin-canon',
              label: 'Darwin Canon ACP',
              rootPath: canonicalPrivateRoot,
              status: 'enabled',
              origin: 'discovered',
              discoveredBy: 't3code',
              includeInQuotaCalibration: false,
              createdAt: '2026-12-13T09:55:00Z',
              updatedAt: '2026-12-13T09:55:00Z',
            },
          ],
          ignoredPaths: [],
        }),
        'utf8',
      );
      const aliasAfterEngine = new UsageMonitorEngine({
        platform: 'darwin',
        homeDir,
        dataDir: path.join(root, 'plugin-alias-data'),
        env: { AUM_STATUSLINE_SNAPSHOT: snapshotPath },
      });
      const aliasAfter = await aliasAfterEngine.buildPayload({ viewMode: 'dashboard', now });
      const migratedAlias = aliasAfter.sessions.find((s) => s.conversationId === 'alias-conv');
      assert.equal(migratedAlias?.sourceLabel, 'Darwin Canon ACP');
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
