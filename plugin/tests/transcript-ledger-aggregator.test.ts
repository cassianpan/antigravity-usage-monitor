import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { aggregateUsage, estimateSessionOutputSpeed } from '../src/core/aggregator.ts';
import { ensurePrivateDir, savePrivateFileAtomic } from '../src/core/fsSafe.ts';
import { UsageLedger } from '../src/core/ledger.ts';
import { resolvePaths } from '../src/core/paths.ts';
import { TranscriptIndex } from '../src/core/transcript.ts';

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('resolvePaths resolves darwin, win32, and linux candidates accurately', () => {
  const mac = resolvePaths({ platform: 'darwin', homeDir: '/Users/alice', env: {} });
  assert.equal(mac.brainDir, '/Users/alice/.gemini/antigravity/brain');
  assert.equal(mac.snapshotPath, '/Users/alice/.gemini/antigravity-cli/usage-monitor-snapshot.json');
  assert.ok(mac.desktopDbCandidates[0].includes('Library/Application Support/Antigravity/conversation_summaries.db'));
  assert.ok(mac.legacyMacLedgerPath?.includes('AntigravityUsageMonitor/usage-monitor-ledger-v1.json'));
  assert.ok(mac.legacyMacPlistPath?.includes('Library/Preferences/com.cassian.antigravity-usage-monitor.plist'));
  assert.ok(mac.legacyMacQuotaCalibrationPath?.includes('AntigravityUsageMonitor/usage-monitor-quota-calibration-v1.json'));

  const win = resolvePaths({
    platform: 'win32',
    homeDir: 'C:\\Users\\alice',
    env: { APPDATA: 'C:\\Users\\alice\\AppData\\Roaming', LOCALAPPDATA: 'C:\\Users\\alice\\AppData\\Local' },
  });
  assert.ok(win.brainDir.includes('.gemini'));
  assert.ok(win.desktopDbCandidates[0].includes('Antigravity'));
  assert.equal(win.legacyMacLedgerPath, null);
  assert.equal(win.legacyMacPlistPath, null);

  const linux = resolvePaths({
    platform: 'linux',
    homeDir: '/home/alice',
    env: { XDG_CONFIG_HOME: '/home/alice/.config' },
  });
  assert.ok(linux.desktopDbCandidates[0].includes('.config/Antigravity/conversation_summaries.db'));
  assert.equal(linux.legacyMacLedgerPath, null);
  assert.equal(linux.legacyMacPlistPath, null);
});

test('TranscriptIndex parses incrementally, backfills leading unknown model, refuses symlinks, and strips prompts', () => {
  const root = makeTempDir('aum-transcript-');
  try {
    const brainDir = path.join(root, 'brain');
    const dataDir = path.join(root, 'data');
    const convA = path.join(brainDir, 'conv-alpha-1234', '.system_generated', 'logs');
    fs.mkdirSync(convA, { recursive: true });
    const transcriptA = path.join(convA, 'transcript.jsonl');

    // Line 1 has unknown model + prompt secret; line 2 has real model; line 3 is incomplete (no newline)
    const line1 = JSON.stringify({
      created_at: '2026-11-30T10:00:00Z',
      model: 'unknown',
      input_tokens: 1000,
      cache_read_tokens: 500,
      output_tokens: 200,
      prompt: 'TOP_SECRET_PROMPT_DO_NOT_STORE',
    });
    const line2 = JSON.stringify({
      created_at: '2026-11-30T10:05:00Z',
      model: 'gemini-4-neon-high',
      input_tokens: 2000,
      cache_read_tokens: 8000,
      output_tokens: 500,
      text: 'ANOTHER_SECRET_REPLY',
    });
    fs.writeFileSync(transcriptA, `${line1}\n${line2}\n{"created_at":"2026-11-30T10:10:00Z","input_tokens":`, 'utf8');

    // Symlink conversation transcript must be ignored
    const convSym = path.join(brainDir, 'conv-symlink', '.system_generated', 'logs');
    fs.mkdirSync(convSym, { recursive: true });
    fs.symlinkSync(transcriptA, path.join(convSym, 'transcript.jsonl'));

    const ledgerPath = path.join(dataDir, 'usage-monitor-ledger-v1.json');
    const ledger = new UsageLedger(ledgerPath);
    const index = new TranscriptIndex(brainDir, ledger);

    const r1 = index.refresh({ now: new Date('2026-11-30T10:15:00Z') });
    assert.equal(r1.conversationCount, 1);
    assert.equal(r1.records.length, 2);
    // Leading unknown was backfilled to gemini-4-neon-high
    assert.equal(r1.records[0].model, 'gemini-4-neon-high');
    assert.equal(r1.records[1].model, 'gemini-4-neon-high');

    // Verify persisted ledger contains NO prompt/reply text and has 0o600 permissions on POSIX
    const persistedRaw = fs.readFileSync(ledgerPath, 'utf8');
    assert.equal(persistedRaw.includes('TOP_SECRET_PROMPT'), false);
    assert.equal(persistedRaw.includes('ANOTHER_SECRET_REPLY'), false);
    if (process.platform !== 'win32') {
      assert.equal(fs.statSync(ledgerPath).mode & 0o777, 0o600);
      assert.equal(fs.statSync(dataDir).mode & 0o777, 0o700);
    }

    // Complete line 3 and append newline -> incremental pick up
    fs.appendFileSync(
      transcriptA,
      `500,"cache_read_tokens":500,"output_tokens":100,"model":"gemini-4-neon-high"}\n`,
      'utf8',
    );
    const r2 = index.refresh({ now: new Date('2026-11-30T10:20:00Z') });
    assert.equal(r2.records.length, 3);
    assert.equal(r2.records[2].inputTokens, 500);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('UsageLedger merges macOS legacy ledger strictly read-only and backs up corrupt plugin ledger', () => {
  const root = makeTempDir('aum-ledger-');
  try {
    const legacyDir = path.join(root, 'legacy');
    const pluginDir = path.join(root, 'plugin-data');
    fs.mkdirSync(legacyDir, { recursive: true });
    fs.mkdirSync(pluginDir, { recursive: true });

    const legacyPath = path.join(legacyDir, 'usage-monitor-ledger-v1.json');
    const legacyPayload = JSON.stringify({
      version: 1,
      updatedAt: '2026-11-29T00:00:00Z',
      conversations: {
        'archived-conv-1': [
          { t: 1764374400, m: 'gemini-4-neon-high', i: 50000, c: 150000, o: 5000 },
        ],
      },
    });
    fs.writeFileSync(legacyPath, legacyPayload, 'utf8');
    const legacyBeforeStat = fs.statSync(legacyPath);

    // Put corrupt JSON in plugin ledger to test .corrupt-<ts>.bak backup
    const pluginLedgerPath = path.join(pluginDir, 'usage-monitor-ledger-v1.json');
    fs.writeFileSync(pluginLedgerPath, '{not-valid-json', 'utf8');

    const ledger = new UsageLedger(pluginLedgerPath, legacyPath);
    const res = ledger.mergeAndPersist(
      {
        'live-conv-2': [
          {
            timestampMs: Date.parse('2026-11-30T08:00:00Z'),
            model: 'claude-sonnet-4-5',
            inputTokens: 10000,
            cacheReadTokens: 40000,
            outputTokens: 2000,
            conversationId: 'live-conv-2',
          },
        ],
      },
      { now: new Date('2026-11-30T09:00:00Z'), forceFlush: true },
    );

    assert.equal(res.conversationCount, 2);
    assert.equal(res.records.length, 2);

    // Corrupt backup created in pluginDir
    const pluginFiles = fs.readdirSync(pluginDir);
    assert.ok(pluginFiles.some((f) => f.includes('.corrupt-') && f.endsWith('.bak')));

    // Legacy file was NEVER modified
    assert.equal(fs.readFileSync(legacyPath, 'utf8'), legacyPayload);
    assert.equal(fs.statSync(legacyPath).mtimeMs, legacyBeforeStat.mtimeMs);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('aggregateUsage computes 5h/today/week/month/all, 14-day trend, models, and sessions', () => {
  const now = new Date('2026-11-30T15:00:00Z');
  const records = [
    {
      timestampMs: Date.parse('2026-11-30T14:00:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 100_000,
      cacheReadTokens: 900_000,
      outputTokens: 20_000,
      conversationId: 'conv-recent-aaaa',
    },
    {
      timestampMs: Date.parse('2026-11-28T10:00:00Z'),
      model: 'claude-sonnet-4-5',
      inputTokens: 50_000,
      cacheReadTokens: 50_000,
      outputTokens: 10_000,
      conversationId: 'conv-older-bbbb',
    },
    {
      timestampMs: Date.parse('2026-11-01T10:00:00Z'),
      model: 'experimental-mystery-9b',
      inputTokens: 10_000,
      cacheReadTokens: 0,
      outputTokens: 2_000,
      conversationId: 'conv-oldest-cccc',
    },
  ];

  const agg = aggregateUsage({
    records,
    now,
    billingDay: 15,
    conversationsById: new Map([
      [
        'conv-recent-aaaa',
        {
          conversationId: 'conv-recent-aaaa',
          title: 'Build MCP Plugin',
          isRunning: true,
          subagentCount: 2,
          lastModifiedMs: Date.parse('2026-11-30T14:00:00Z'),
          nestingDepth: 0,
          parentConversationId: '',
        },
      ],
    ]),
  });

  assert.equal(agg.periods['5h'].requestCount, 1);
  assert.equal(agg.periods.today.requestCount, 1);
  assert.equal(agg.periods.week.requestCount, 2);
  assert.equal(agg.periods.month.requestCount, 2); // billingDay 15 -> Nov 15..Dec 14
  assert.equal(agg.periods.all.requestCount, 3);
  assert.equal(agg.periods.all.hasUnpricedModels, true);
  assert.deepEqual(agg.periods.all.unpricedModels, ['experimental-mystery-9b']);

  assert.equal(agg.dailyTrend.length, 14);
  assert.equal(agg.sessions.length, 3);
  assert.equal(agg.activeSession?.conversationId, 'conv-recent-aaaa');
  assert.equal(agg.activeSession?.title, 'Build MCP Plugin');
  assert.equal(agg.activeSession?.isRunning, true);
  assert.equal(agg.activeSession?.subagentCount, 2);
  assert.equal(agg.sessions[1].title, 'conv-old'); // fallback to shortId when not in DB
  assert.ok(agg.modelsByPeriod.week.length === 2);

  // Per-category session costs sum accurately to estimatedCostUSD
  const active = agg.activeSession!;
  assert.ok(typeof active.uncachedInputCostUSD === 'number' && active.uncachedInputCostUSD > 0);
  assert.ok(typeof active.outputCostUSD === 'number' && active.outputCostUSD > 0);
  assert.ok(typeof active.cacheReadCostUSD === 'number' && active.cacheReadCostUSD > 0);
  const sum = active.uncachedInputCostUSD + active.outputCostUSD + active.cacheReadCostUSD;
  assert.ok(Math.abs(sum - active.estimatedCostUSD) < 1e-9);
});

test('aggregateUsage prefers top-level (nestingDepth=0) session over newer background subagent and strips conversation:// focus URI', () => {
  const now = new Date('2026-11-30T15:00:00Z');
  const records = [
    {
      timestampMs: Date.parse('2026-11-30T14:55:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 10_000,
      cacheReadTokens: 40_000,
      outputTokens: 2_000,
      conversationId: 'subagent-9999-aaaa',
    },
    {
      timestampMs: Date.parse('2026-11-30T14:50:00Z'),
      model: 'gemini-4-neon-high',
      inputTokens: 50_000,
      cacheReadTokens: 200_000,
      outputTokens: 8_000,
      conversationId: 'top-level-1111-bbbb',
    },
  ];
  const conversationsById = new Map([
    [
      'subagent-9999-aaaa',
      {
        conversationId: 'subagent-9999-aaaa',
        title: 'subagent',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: Date.parse('2026-11-30T14:55:00Z'),
        nestingDepth: 1,
        parentConversationId: 'top-level-1111-bbbb',
      },
    ],
    [
      'top-level-1111-bbbb',
      {
        conversationId: 'top-level-1111-bbbb',
        title: 'Main User Session',
        isRunning: true,
        subagentCount: 1,
        lastModifiedMs: Date.parse('2026-11-30T14:50:00Z'),
        nestingDepth: 0,
        parentConversationId: '',
      },
    ],
  ]);

  const agg = aggregateUsage({ records, now, billingDay: 0, conversationsById });
  assert.equal(agg.activeSession?.conversationId, 'top-level-1111-bbbb');
  assert.equal(agg.activeSession?.title, 'Main User Session');

  // Explicit conversation:// URI focus resolves accurately even to subagent
  const focused = aggregateUsage({
    records,
    now,
    billingDay: 0,
    conversationsById,
    focusConversationId: 'conversation://subagent-9999-aaaa',
  });
  assert.equal(focused.activeSession?.conversationId, 'subagent-9999-aaaa');
});

test('ensurePrivateDir and savePrivateFileAtomic reject dangling symlinks in target and parent chain', () => {
  const root = makeTempDir('aum-dangling-');
  try {
    const missingTarget = path.join(root, 'does-not-exist');
    const danglingDir = path.join(root, 'dangling-dir');
    fs.symlinkSync(missingTarget, danglingDir);

    // Direct dangling symlink directory
    assert.equal(ensurePrivateDir(danglingDir), false);
    assert.equal(fs.existsSync(missingTarget), false);

    // Child directory under a dangling symlink parent
    assert.equal(ensurePrivateDir(path.join(danglingDir, 'nested')), false);
    assert.equal(fs.existsSync(missingTarget), false);

    // Atomic file write inside a dangling symlink directory
    assert.equal(savePrivateFileAtomic(path.join(danglingDir, 'prefs.json'), '{}'), false);

    // Atomic file write targeting a dangling symlink file
    const realDir = path.join(root, 'real-dir');
    fs.mkdirSync(realDir);
    const danglingFile = path.join(realDir, 'target.json');
    fs.symlinkSync(path.join(root, 'never-create.json'), danglingFile);
    assert.equal(savePrivateFileAtomic(danglingFile, '{"ok":true}'), false);
    assert.equal(fs.existsSync(path.join(root, 'never-create.json')), false);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('estimateSessionOutputSpeed computes exact streaming metrics, MAD approximate fallback, and per-session isolation', () => {
  const nowMs = Date.parse('2026-12-02T17:00:00Z');

  // 1. Exact streaming telemetry: weighted avg across session vs recent 5m, plus TTFT mean
  const exactRecords = [
    {
      timestampMs: nowMs - 20 * 60 * 1000,
      model: 'gemini-4-neon-high',
      inputTokens: 1000,
      cacheReadTokens: 0,
      outputTokens: 600,
      streamingMs: 6000, // 100 tok/s
      ttftMs: 1200,
      conversationId: 'conv-exact',
    },
    {
      timestampMs: nowMs - 2 * 60 * 1000,
      model: 'gemini-4-neon-high',
      inputTokens: 1000,
      cacheReadTokens: 0,
      outputTokens: 400,
      streamingMs: 2000, // 200 tok/s
      ttftMs: 800,
      conversationId: 'conv-exact',
    },
    {
      timestampMs: nowMs - 30 * 1000,
      model: 'gemini-4-neon-high',
      inputTokens: 1000,
      cacheReadTokens: 0,
      outputTokens: 600,
      streamingMs: 2000, // 300 tok/s
      ttftMs: 1000,
      conversationId: 'conv-exact',
    },
  ];
  const exactSpeed = estimateSessionOutputSpeed(exactRecords, nowMs);
  assert.ok(exactSpeed);
  assert.equal(exactSpeed.isExact, true);
  assert.equal(exactSpeed.replyCount, 3);
  assert.equal(exactSpeed.exactSampleCount, 3);
  assert.equal(exactSpeed.isRecentlyActive, true);
  assert.equal(exactSpeed.lastResponseAgeSeconds, 30);
  // Session weighted: (600 + 400 + 600) / (6 + 2 + 2)s = 160 tok/s
  assert.ok(Math.abs((exactSpeed.sessionTokPerSec ?? 0) - 160) < 1e-6);
  // Recent 5m weighted: (400 + 600) / (2 + 2)s = 250 tok/s
  assert.ok(Math.abs((exactSpeed.recent5mTokPerSec ?? 0) - 250) < 1e-6);
  assert.ok(Math.abs((exactSpeed.displayTokPerSec ?? 0) - 250) < 1e-6);
  assert.ok(Math.abs((exactSpeed.averageTtftMs ?? 0) - 1000) < 1e-6);
  assert.equal(exactSpeed.samples.length, 3);
  assert.equal(exactSpeed.samples[2].ttftMs, 1000);

  // 2. Approximate fallback with per-model MAD outlier quarantine on an older session (> 1h ago)
  const oldBase = nowMs - 3 * 3600 * 1000;
  const approxRecords = [
    { timestampMs: oldBase, model: 'claude-sonnet-4-5', inputTokens: 100, cacheReadTokens: 0, outputTokens: 120, conversationId: 'conv-old' },
    { timestampMs: oldBase + 10_000, model: 'claude-sonnet-4-5', inputTokens: 100, cacheReadTokens: 0, outputTokens: 200, conversationId: 'conv-old' }, // 20 tok/s
    { timestampMs: oldBase + 20_000, model: 'claude-sonnet-4-5', inputTokens: 100, cacheReadTokens: 0, outputTokens: 220, conversationId: 'conv-old' }, // 22 tok/s
    { timestampMs: oldBase + 30_000, model: 'claude-sonnet-4-5', inputTokens: 100, cacheReadTokens: 0, outputTokens: 190, conversationId: 'conv-old' }, // 19 tok/s
    { timestampMs: oldBase + 40_000, model: 'claude-sonnet-4-5', inputTokens: 100, cacheReadTokens: 0, outputTokens: 210, conversationId: 'conv-old' }, // 21 tok/s
    { timestampMs: oldBase + 42_000, model: 'claude-sonnet-4-5', inputTokens: 100, cacheReadTokens: 0, outputTokens: 780, conversationId: 'conv-old' }, // 390 tok/s outlier -> quarantined
  ];
  const approxSpeed = estimateSessionOutputSpeed(approxRecords, nowMs);
  assert.ok(approxSpeed);
  assert.equal(approxSpeed.isExact, false);
  assert.equal(approxSpeed.isRecentlyActive, false);
  assert.equal(approxSpeed.recent5mTokPerSec, null);
  assert.equal(approxSpeed.averageTtftMs, null);
  // 390 tok/s spike should be dropped by MAD bound
  assert.ok(approxSpeed.samples.every((s) => s.tokensPerSec < 100));
  assert.equal(approxSpeed.displayTokPerSec, approxSpeed.sessionTokPerSec);

  // 3. aggregateUsage attaches isolated outputSpeed per session without cross-session leakage
  const agg = aggregateUsage({
    records: [...exactRecords, ...approxRecords],
    now: new Date(nowMs),
    billingDay: 0,
  });
  const sExact = agg.sessions.find((s) => s.conversationId === 'conv-exact');
  const sOld = agg.sessions.find((s) => s.conversationId === 'conv-old');
  assert.ok(sExact?.outputSpeed);
  assert.ok(sOld?.outputSpeed);
  assert.equal(sExact.outputSpeed.isExact, true);
  assert.equal(sExact.outputSpeed.replyCount, 3);
  assert.equal(sOld.outputSpeed.isExact, false);
  assert.equal(sOld.outputSpeed.recent5mTokPerSec, null);
  assert.ok((sOld.outputSpeed.displayTokPerSec ?? 0) > 10 && (sOld.outputSpeed.displayTokPerSec ?? 0) < 50);

  // 4. Cap samples at 120 while preserving total replyCount
  const manyRecords = Array.from({ length: 150 }, (_, idx) => ({
    timestampMs: nowMs - (150 - idx) * 5000,
    model: 'gemini-4-neon-high',
    inputTokens: 100,
    cacheReadTokens: 0,
    outputTokens: 300,
    streamingMs: 2000,
    conversationId: 'conv-many',
  }));
  const cappedSpeed = estimateSessionOutputSpeed(manyRecords, nowMs);
  assert.ok(cappedSpeed);
  assert.equal(cappedSpeed.replyCount, 150);
  assert.equal(cappedSpeed.samples.length, 120);
  assert.equal(cappedSpeed.samples[0].id, 0);
  assert.equal(cappedSpeed.samples[119].id, 119);
});
