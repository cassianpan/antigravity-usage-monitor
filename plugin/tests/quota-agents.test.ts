import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { QuotaEvaluator } from '../src/core/quota.ts';
import { inspectRunningAgents, parseSqliteTimestampMs } from '../src/core/runningAgents.ts';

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
    assert.ok(Math.abs((evaluated.primaryWeeklyUsedFraction ?? -1) - 0.4) < 1e-9);
    assert.equal(evaluated.primaryWeeklyResetElapsed, false);
    assert.equal(missing.primaryWeeklyUsedFraction, null);
    assert.equal(missing.primaryWeeklyResetElapsed, false);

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
