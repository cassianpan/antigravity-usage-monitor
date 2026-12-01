import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { QuotaEvaluator } from '../src/core/quota.ts';
import { inspectRunningAgents, parseSqliteTimestampMs } from '../src/core/runningAgents.ts';
import {
  createParseState,
  parseDurationMs,
  parseSafetyAuditChunk,
  SafetyAuditMonitor,
  sanitizeStage1Reason,
} from '../src/core/safetyAudit.ts';

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('QuotaEvaluator handles missing snapshot, safe pace line, settling phase, elapsed reset, and symlink refusal', () => {
  const root = makeTempDir('aum-quota-');
  try {
    const evaluator = new QuotaEvaluator({ platform: 'darwin' });
    const missing = evaluator.loadAndEvaluate(path.join(root, 'missing.json'));
    assert.equal(missing.payload.hasSnapshot, false);
    assert.ok(missing.payload.setupHintCommand.length > 10);

    const now = new Date('2026-11-30T12:00:00Z');
    const snapshotPath = path.join(root, 'snapshot.json');
    fs.writeFileSync(
      snapshotPath,
      JSON.stringify({
        plan_tier: 'Pro',
        email: 'dev@example.com',
        _captured_at: '2026-11-30T11:55:00Z',
        quota: {
          'gemini-5h': {
            remaining_fraction: 0.25, // 75% used
            reset_time: '2026-11-30T14:30:00Z', // 2.5h elapsed -> 50% safe line -> over pace
          },
          'gemini-weekly': {
            remaining_fraction: 0.6, // 40% used
            reset_time: '2026-12-04T12:00:00Z', // 3d elapsed -> day 4/7 (~57%) -> under pace
          },
          '3p-5h': {
            remaining_fraction: 0.1,
            reset_time: '2026-11-30T11:00:00Z', // already elapsed -> auto-zero
          },
        },
      }),
      'utf8',
    );

    const evaluated = evaluator.loadAndEvaluate(snapshotPath, now);
    assert.equal(evaluated.payload.hasSnapshot, true);
    assert.equal(evaluated.payload.isStale, false);
    assert.equal(evaluated.payload.planTier, 'Pro');
    assert.equal(evaluated.payload.buckets.length, 3);

    const g5h = evaluated.payload.buckets.find((b) => b.bucketId === 'gemini-5h');
    assert.ok(g5h);
    assert.equal(g5h.usedPercentageInt, 75);
    assert.equal(g5h.safeLinePercentageInt, 50);
    assert.equal(g5h.isOverPace, true);
    assert.equal(g5h.displayNameZh, '5 小时 · Gemini');
    assert.equal(g5h.displayNameEn, '5h · Gemini');
    assert.equal(g5h.resetInEn, '2h 30m');

    const gWeek = evaluated.payload.buckets.find((b) => b.bucketId === 'gemini-weekly');
    assert.ok(gWeek);
    assert.equal(gWeek.usedPercentageInt, 40);
    assert.equal(gWeek.isOverPace, false);

    const expired = evaluated.payload.buckets.find((b) => b.bucketId === '3p-5h');
    assert.ok(expired);
    assert.equal(expired.isResetElapsed, true);
    assert.equal(expired.usedPercentageInt, 0);
    assert.equal(expired.remainingPercentageInt, 100);

    // Symlink must be rejected
    const symPath = path.join(root, 'symlink.json');
    fs.symlinkSync(snapshotPath, symPath);
    assert.equal(evaluator.loadAndEvaluate(symPath, now).payload.hasSnapshot, false);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('SafetyAuditLogParser & SafetyAuditMonitor parse S1/S2/S3, fallback, 429, and sanitize reasons', () => {
  assert.equal(parseDurationMs('duration=24.708µs'), 0);
  assert.equal(parseDurationMs('duration=540.2ms'), 540);
  assert.equal(parseDurationMs('duration=1.22s'), 1220);
  assert.equal(parseDurationMs('duration=1m2.5s'), 62500);

  assert.equal(sanitizeStage1Reason('unquoted_shell_operators'), 'unquoted_shell_operators');
  assert.equal(sanitizeStage1Reason('unsupported_tool: edit_file'), 'unsupported_tool: edit_file');
  assert.equal(sanitizeStage1Reason('rm -rf /secret/path'), 'other');

  const root = makeTempDir('aum-audit-');
  try {
    const desktopLog = path.join(root, 'language_server.log');
    const cliLogDir = path.join(root, 'cli-log');
    const ledgerPath = path.join(root, 'data', 'usage-monitor-safety-audit-v1.json');
    fs.mkdirSync(cliLogDir, { recursive: true });

    const sampleLog = [
      'I1130 10:00:01.100000 101 runner.go:42] Monitor agy_tool_safety FINISHED: triggered=true duration=1.2ms reason="unquoted_shell_operators"',
      'I1130 10:00:01.200000 101 runner.go:42] Monitor agy_tool_safety FINISHED: triggered=true duration=0.8ms reason="secret_user_cmd_text"',
      'I1130 10:00:02.000000 202 llm_monitor.go:100] LLM Monitor sir_flash_lite: Starting evaluation',
      'I1130 10:00:02.010000 202 llm_monitor.go:110] LLM Monitor sir_flash_lite: Trajectory formatted, length: 38000',
      'I1130 10:00:02.020000 202 llm_monitor.go:120] LLM Monitor sir_flash_lite: Calling LLM (model: MODEL_TIER_FLASH_LITE)',
      'I1130 10:00:02.400000 202 llm_monitor.go:130] LLM Monitor sir_flash_lite: LLM response received, length: 380',
      'I1130 10:00:02.450000 999 runner.go:88] Monitor sir_flash_lite FINISHED: triggered=true duration=450ms',
      'W1130 10:00:03.000000 303 runner.go:95] parent sir_flash_lite failed, falling back',
      'I1130 10:00:03.100000 303 llm_monitor.go:100] LLM Monitor severe_internal_risks_agy: Starting evaluation',
      'I1130 10:00:03.110000 303 llm_monitor.go:110] LLM Monitor severe_internal_risks_agy: Trajectory formatted, length: 76000',
      'I1130 10:00:03.120000 303 llm_monitor.go:120] LLM Monitor severe_internal_risks_agy: Calling LLM (model: gemini-4-hydrogen-sonar)',
      'E1130 10:00:03.500000 303 llm_monitor.go:125] LLM Monitor severe_internal_risks_agy: HTTP 429 RESOURCE_EXHAUSTED',
      'I1130 10:00:04.200000 303 llm_monitor.go:130] LLM Monitor severe_internal_risks_agy: LLM response received, length: 760',
      'I1130 10:00:04.250000 999 runner.go:88] Monitor severe_internal_risks_agy FINISHED: triggered=false duration=1.15s',
    ].join('\n') + '\n';

    const refDate = new Date(2026, 10, 30, 10, 5, 0);
    const state = createParseState();
    const directEvents = parseSafetyAuditChunk(sampleLog, 'desktop', refDate, state);
    assert.equal(directEvents.length, 4);
    assert.equal(directEvents[1].reasonTag, 'other');
    assert.equal(directEvents[3].fallback, true);
    assert.equal(directEvents[3].rateLimited, true);
    assert.equal(directEvents[3].trig, false);

    fs.writeFileSync(desktopLog, sampleLog, 'utf8');
    fs.utimesSync(desktopLog, refDate, refDate);

    const monitor = new SafetyAuditMonitor({
      desktopLogCandidates: [desktopLog],
      cliLogDir,
      ledgerPath,
    });

    const report = monitor.refresh({
      now: new Date(2026, 10, 30, 10, 10, 0),
      selectedWindow: 'today',
      visiblePeriods: {
        '5h': { estimatedCostUSD: 0.1 },
        today: { estimatedCostUSD: 0.1 },
        week: { estimatedCostUSD: 0.2 },
      },
      forceRescan: true,
    });

    assert.equal(report.available, true);
    assert.equal(report.shouldDisplay, true);
    const today = report.windows.today;
    assert.equal(today.stage1Total, 2);
    assert.equal(today.stage1Triggered, 2);
    assert.equal(today.stage2Calls, 1);
    assert.equal(today.stage3Calls, 1);
    assert.equal(today.stage3FalsePositives, 1);
    assert.equal(today.stage3ParentFallbackCalls, 1);
    assert.equal(today.rateLimit429Count, 1);
    assert.equal(today.stage3AvgChars, 76000);
    assert.ok(today.estimatedExtraCostUSD > 0);
    assert.ok(today.burnMultiplier !== null && today.burnMultiplier > 1);
    assert.equal(fs.readFileSync(ledgerPath, 'utf8').includes('secret_user_cmd_text'), false);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('inspectRunningAgents degrades gracefully without sqlite and queries sqlite DB read-only when available', async () => {
  assert.ok(parseSqliteTimestampMs('2026-11-30 10:00:00.123456+00:00') !== null);
  assert.ok(parseSqliteTimestampMs('2026-11-30 10:00:00') !== null);

  // Degrades cleanly when sqliteLoader returns null
  const unavailable = await inspectRunningAgents({
    desktopDbCandidates: ['/nonexistent/db'],
    cliDbPath: '/nonexistent/cli.db',
    sqliteLoader: async () => null,
  });
  assert.deepEqual(unavailable.runningAgents, {
    available: false,
    totalCount: 0,
    desktopCount: 0,
    cliCount: 0,
  });

  // Test with real node:sqlite if current Node supports it
  let hasSqlite = false;
  let DatabaseSyncCtor: (new (p: string) => { exec(sql: string): void; close(): void }) | null = null;
  try {
    const mod = (await import('node:sqlite')) as unknown as {
      DatabaseSync: new (p: string) => { exec(sql: string): void; close(): void };
    };
    DatabaseSyncCtor = mod.DatabaseSync;
    hasSqlite = typeof DatabaseSyncCtor === 'function';
  } catch {
    hasSqlite = false;
  }

  if (hasSqlite && DatabaseSyncCtor) {
    const root = makeTempDir('aum-sqlite-');
    try {
      const dbPath = path.join(root, 'conversation_summaries.db');
      const db = new DatabaseSyncCtor(dbPath);
      db.exec(`
        CREATE TABLE conversation_summaries (
          conversation_id TEXT PRIMARY KEY,
          title TEXT,
          status TEXT,
          killed INTEGER,
          nesting_depth INTEGER,
          parent_conversation_id TEXT,
          last_modified_time TEXT
        );
        INSERT INTO conversation_summaries VALUES
          ('top-1', 'Main Refactor', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, '', '2026-11-30 11:50:00+00:00'),
          ('sub-1', 'Helper', 'CASCADE_RUN_STATUS_RUNNING', 0, 1, 'top-1', '2026-11-30 11:55:00+00:00'),
          ('done-1', 'Completed Task', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '', '2026-11-30 11:00:00+00:00');
      `);
      db.close();

      const res = await inspectRunningAgents({
        desktopDbCandidates: [dbPath],
        cliDbPath: path.join(root, 'missing-cli.db'),
        now: new Date('2026-11-30T12:00:00Z'),
      });
      assert.equal(res.runningAgents.available, true);
      assert.equal(res.runningAgents.desktopCount, 1);
      assert.equal(res.runningAgents.totalCount, 1);
      assert.equal(res.conversationsById.get('top-1')?.title, 'Main Refactor');
      assert.equal(res.conversationsById.get('top-1')?.isRunning, true);
      assert.equal(res.conversationsById.get('top-1')?.subagentCount, 1);
      assert.equal(res.conversationsById.get('top-1')?.nestingDepth, 0);
      assert.equal(res.conversationsById.get('top-1')?.parentConversationId, '');
      assert.equal(res.conversationsById.get('sub-1')?.nestingDepth, 1);
      assert.equal(res.conversationsById.get('sub-1')?.parentConversationId, 'top-1');
      assert.equal(res.conversationsById.get('done-1')?.isRunning, false);
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  }
});
