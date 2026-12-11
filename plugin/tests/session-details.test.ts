import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { aggregateUsage } from '../src/core/aggregator.ts';
import { UsageMonitorEngine } from '../src/core/engine.ts';
import {
  buildSessionRequestItems,
  contextWindowForModel,
  detectContextCompactions,
  sortSessionRecordsChronologically,
} from '../src/core/sessionDetails.ts';
import type { TranscriptRecord } from '../src/shared/types.ts';

test('contextWindowForModel maps model families accurately and auto-scales up when observed tokens exceed base window', () => {
  // 1M default families: Gemini 2.5/3/4, Claude 5.5 Opus/Sonnet, GPT-4.1, unknown
  assert.equal(contextWindowForModel('gemini-4-neon-high'), 1_000_000);
  assert.equal(contextWindowForModel('Gemini 4 Hydrogen (High)'), 1_000_000);
  assert.equal(contextWindowForModel('gemini-4-carbon-high'), 1_000_000);
  assert.equal(contextWindowForModel('gemini-4-argon-trial'), 1_000_000);
  assert.equal(contextWindowForModel('Orchestrator (Neon)'), 1_000_000);
  assert.equal(contextWindowForModel('gemini-3.6-flash'), 1_000_000);
  assert.equal(contextWindowForModel('gemini-3.1-pro-high'), 1_000_000);
  assert.equal(contextWindowForModel('gemini-2.5-pro'), 1_000_000);
  assert.equal(contextWindowForModel('gemini-2.5-flash'), 1_000_000);
  assert.equal(contextWindowForModel('claude-opus-5-5-high'), 1_000_000);
  assert.equal(contextWindowForModel('Claude Opus 5.5 (High)'), 1_000_000);
  assert.equal(contextWindowForModel('claude-sonnet-5-5-medium'), 1_000_000);
  assert.equal(contextWindowForModel('gpt-4.1'), 1_000_000);
  assert.equal(contextWindowForModel('gpt-4.1-mini'), 1_000_000);
  assert.equal(contextWindowForModel('experimental-mystery-9b'), 1_000_000);
  assert.equal(contextWindowForModel('unknown'), 1_000_000);

  // 400K family: GPT-5 / GPT-5.4 series
  assert.equal(contextWindowForModel('gpt-5'), 400_000);
  assert.equal(contextWindowForModel('gpt-5-mini'), 400_000);
  assert.equal(contextWindowForModel('gpt-5.4'), 400_000);
  assert.equal(contextWindowForModel('gpt-5.4-nano'), 400_000);

  // 200K family: Claude 3.x/4.x/Haiku, GPT-4o, o3, o4-mini
  assert.equal(contextWindowForModel('claude-3-5-sonnet'), 200_000);
  assert.equal(contextWindowForModel('claude-sonnet-4-5'), 200_000);
  assert.equal(contextWindowForModel('claude-opus-4-6'), 200_000);
  assert.equal(contextWindowForModel('claude-3-5-haiku'), 200_000);
  assert.equal(contextWindowForModel('claude-4-5-haiku'), 200_000);
  assert.equal(contextWindowForModel('claude-haiku-5-5'), 200_000);
  assert.equal(contextWindowForModel('gpt-4o'), 200_000);
  assert.equal(contextWindowForModel('gpt-4o-mini'), 200_000);
  assert.equal(contextWindowForModel('o3'), 200_000);
  assert.equal(contextWindowForModel('o3-mini'), 200_000);
  assert.equal(contextWindowForModel('o4-mini'), 200_000);

  // Auto-scaling when observedMaxTokens exceeds base window
  assert.equal(contextWindowForModel('claude-sonnet-4-5', 200_000), 200_000);
  assert.equal(contextWindowForModel('claude-sonnet-4-5', 200_001), 1_000_000);
  assert.equal(contextWindowForModel('claude-sonnet-4-5', 1_150_000), 2_000_000);
  assert.equal(contextWindowForModel('gpt-5.4', 399_999), 400_000);
  assert.equal(contextWindowForModel('gpt-5.4', 450_000), 1_000_000);
  assert.equal(contextWindowForModel('gemini-4-neon-high', 1_000_000), 1_000_000);
  assert.equal(contextWindowForModel('gemini-4-neon-high', 1_050_000), 2_000_000);
  assert.equal(contextWindowForModel('gemini-4-neon-high', 2_500_000), 4_000_000);
  assert.equal(contextWindowForModel('gemini-4-neon-high', 9_200_000), 10_000_000);
});

test('sortSessionRecordsChronologically stably sorts without mutating input', () => {
  const input: TranscriptRecord[] = [
    { timestampMs: 3000, model: 'gemini-4-neon-high', inputTokens: 30, cacheReadTokens: 0, outputTokens: 1, conversationId: 'c' },
    { timestampMs: 2000, model: 'gemini-4-neon-high', inputTokens: 20, cacheReadTokens: 0, outputTokens: 1, conversationId: 'c' },
    { timestampMs: 2000, model: 'gemini-4-neon-high', inputTokens: 21, cacheReadTokens: 0, outputTokens: 1, conversationId: 'c' },
    { timestampMs: 1000, model: 'gemini-4-neon-high', inputTokens: 10, cacheReadTokens: 0, outputTokens: 1, conversationId: 'c' },
  ];
  const sorted = sortSessionRecordsChronologically(input);
  assert.deepEqual(
    sorted.map((r) => r.inputTokens),
    [10, 20, 21, 30],
  );
  // Original array was not mutated
  assert.deepEqual(
    input.map((r) => r.inputTokens),
    [30, 20, 21, 10],
  );
});

test('detectContextCompactions detects real compactions and suppresses single-turn telemetry glitches and small drops', () => {
  const mk = (ts: number, inputTokens: number, cacheReadTokens: number): TranscriptRecord => ({
    timestampMs: ts,
    model: 'gemini-4-neon-high',
    inputTokens,
    cacheReadTokens,
    outputTokens: 500,
    conversationId: 'conv-compact',
  });

  // 1. Mid-session compaction + single-turn glitch + final-turn compaction
  const records: TranscriptRecord[] = [
    mk(1000, 10_000, 50_000),   // turn 1: 60K
    mk(2000, 20_000, 180_000),  // turn 2: 200K
    mk(3000, 10_000, 50_000),   // turn 3: 60K (compaction! prev=200K, drop=140K, cur=30%, next=35%)
    mk(4000, 10_000, 60_000),   // turn 4: 70K
    mk(5000, 20_000, 180_000),  // turn 5: 200K
    mk(6000, 5_000, 15_000),    // turn 6: 20K (single-turn glitch! next=195K > 200K*0.85=170K)
    mk(7000, 15_000, 180_000),  // turn 7: 195K
    mk(8000, 10_000, 40_000),   // turn 8: 50K (final-turn compaction! prev=195K, next=cur=50K)
  ];

  const events = detectContextCompactions(records);
  assert.equal(events.size, 2);
  assert.deepEqual(events.get(3), { fromTokens: 200_000, toTokens: 60_000 });
  assert.equal(events.has(6), false, 'Single-turn drop followed by immediate recovery must not trigger compaction');
  assert.deepEqual(events.get(8), { fromTokens: 195_000, toTokens: 50_000 });

  // 2. Threshold guard rails: prev < 60K, drop < 35K, cur > 70%
  assert.equal(
    detectContextCompactions([mk(1, 59_999, 0), mk(2, 10_000, 0), mk(3, 10_000, 0)]).size,
    0,
  );
  assert.equal(
    detectContextCompactions([mk(1, 60_000, 0), mk(2, 26_000, 0), mk(3, 26_000, 0)]).size,
    0,
  );
  assert.equal(
    detectContextCompactions([mk(1, 200_000, 0), mk(2, 141_000, 0), mk(3, 141_000, 0)]).size,
    0,
  );

  // 3. Exact 70% / 85% boundaries (including 290_000 * 0.7 IEEE-754 edge case)
  const exactBoundary = detectContextCompactions([
    mk(1, 290_000, 0),
    mk(2, 203_000, 0), // exact 70% of 290K, drop 87K
    mk(3, 246_500, 0), // exact 85% of 290K
  ]);
  assert.equal(exactBoundary.size, 1);
  assert.deepEqual(exactBoundary.get(2), { fromTokens: 290_000, toTokens: 203_000 });
});

test('buildSessionRequestItems computes contextSummary, peakRequest, speed, tie-breakers, unpriced fallback, and aggregator parity', () => {
  // Empty input
  const empty = buildSessionRequestItems([]);
  assert.deepEqual(empty, {
    items: [],
    contextSummary: undefined,
    peakRequest: undefined,
    totalCostUSD: 0,
    compactionCount: 0,
    peakTurnIndex: null,
  });

  // Multi-turn session given out of chronological order, including compaction & Claude 4.5 auto-scaling above 200K
  const baseTs = Date.parse('2026-12-05T10:00:00Z');
  const records: TranscriptRecord[] = [
    {
      timestampMs: baseTs + 20_000, // turn 3 (compacted)
      model: 'claude-sonnet-4-5',
      inputTokens: 10_000,
      cacheReadTokens: 40_000,
      outputTokens: 2_000,
      thinkingTokens: 800,
      ttftMs: 920.4,
      streamingMs: 4_000, // 500 tok/s
      conversationId: 'conv-detail-1',
    },
    {
      timestampMs: baseTs, // turn 1
      model: 'claude-sonnet-4-5',
      inputTokens: 30_000,
      cacheReadTokens: 20_000,
      outputTokens: 1_000,
      conversationId: 'conv-detail-1',
    },
    {
      timestampMs: baseTs + 10_000, // turn 2 (peak context 250K & peak cost!)
      model: 'claude-sonnet-4-5',
      inputTokens: 100_000,
      cacheReadTokens: 150_000,
      outputTokens: 8_000,
      thinkingTokens: 3_000,
      ttftMs: 1_500,
      streamingMs: 25_000, // 320 tok/s
      conversationId: 'conv-detail-1',
    },
  ];

  // Inject an extra unexpected property at runtime to verify strict privacy stripping
  (records[0] as unknown as Record<string, unknown>).prompt = 'SECRET_PROMPT_LEAK_CHECK';

  const result = buildSessionRequestItems(records);
  assert.equal(result.items.length, 3);
  assert.equal(result.compactionCount, 1);
  assert.equal(result.peakTurnIndex, 2);

  // Verify chronological ordering & turnIndex 1..3
  assert.deepEqual(result.items.map((i) => i.turnIndex), [1, 2, 3]);
  assert.equal(result.items[0].isPeakCost, false);
  assert.equal(result.items[1].isPeakCost, true);
  assert.equal(result.items[2].isPeakCost, false);

  // Turn 2 telemetry & derived fields
  assert.equal(result.items[1].contextTokens, 250_000);
  assert.equal(result.items[1].replyTokens, 5_000);
  assert.equal(result.items[1].thinkingTokens, 3_000);
  assert.equal(result.items[1].tokensPerSec, 320);
  assert.ok(Math.abs(result.items[1].cacheHitRate - 0.6) < 1e-9);

  // Turn 3 compaction marker & telemetry
  assert.equal(result.items[2].compactionFromTokens, 250_000);
  assert.equal(result.items[2].compactionToTokens, 50_000);
  assert.equal(result.items[2].ttftMs, 920);
  assert.equal(result.items[2].tokensPerSec, 500);
  assert.equal(result.items[2].replyTokens, 1_200);

  // Context summary reflects latest turn (turn 3) while peakContextTokens=250K triggers 200K -> 1M upscale
  assert.ok(result.contextSummary);
  assert.equal(result.contextSummary.currentTokens, 52_000);
  assert.equal(result.contextSummary.peakContextTokens, 250_000);
  assert.equal(result.contextSummary.contextWindowTokens, 1_000_000);
  assert.equal(result.contextSummary.latestCacheReadTokens, 40_000);
  assert.equal(result.contextSummary.latestUncachedInputTokens, 10_000);
  assert.equal(result.contextSummary.latestThinkingTokens, 800);
  assert.equal(result.contextSummary.latestReplyTokens, 1_200);
  assert.equal(result.contextSummary.compactionCount, 1);
  assert.equal(
    result.contextSummary.latestCacheReadTokens +
      result.contextSummary.latestUncachedInputTokens +
      result.contextSummary.latestThinkingTokens +
      result.contextSummary.latestReplyTokens,
    result.contextSummary.currentTokens,
  );

  // Peak request summary
  assert.ok(result.peakRequest);
  assert.equal(result.peakRequest.turnIndex, 2);
  assert.equal(result.peakRequest.thinkingTokens, 3_000);
  assert.ok(
    Math.abs(
      result.peakRequest.shareOfSessionCost -
        result.items[1].estimatedCostUSD / result.totalCostUSD,
    ) < 1e-9,
  );

  // No secret field leaked
  assert.equal(JSON.stringify(result).includes('SECRET_PROMPT_LEAK_CHECK'), false);

  // Parity with aggregateUsage
  const agg = aggregateUsage({
    records,
    now: new Date(baseTs + 30_000),
    billingDay: 0,
  });
  const sess = agg.activeSession;
  assert.ok(sess);
  assert.ok(Math.abs(sess.estimatedCostUSD - result.totalCostUSD) < 1e-12);
  assert.deepEqual(sess.contextSummary, result.contextSummary);
  assert.deepEqual(sess.peakRequest, result.peakRequest);

  // Equal-cost tie-breaker guarantees at most 1 peak item (picks larger total tokens / later turn)
  const tied = buildSessionRequestItems([
    {
      timestampMs: baseTs,
      model: 'gemini-4-neon-high',
      inputTokens: 100_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'conv-tie',
    },
    {
      timestampMs: baseTs + 5000,
      model: 'gemini-4-neon-high',
      inputTokens: 100_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'conv-tie',
    },
  ]);
  assert.equal(tied.items.filter((i) => i.isPeakCost).length, 1);
  assert.equal(tied.peakTurnIndex, 2);
  assert.equal(tied.peakRequest?.turnIndex, 2);

  // All-unpriced session has peakTurnIndex=null and peakRequest=undefined, while contextSummary still works
  const unpriced = buildSessionRequestItems([
    {
      timestampMs: baseTs,
      model: 'experimental-mystery-9b',
      inputTokens: 20_000,
      cacheReadTokens: 30_000,
      outputTokens: 1_000,
      conversationId: 'conv-unpriced',
    },
  ]);
  assert.equal(unpriced.peakTurnIndex, null);
  assert.equal(unpriced.peakRequest, undefined);
  assert.equal(unpriced.items[0].isUnpriced, true);
  assert.equal(unpriced.items[0].isPeakCost, false);
  assert.ok(unpriced.contextSummary);
  assert.equal(unpriced.contextSummary.currentTokens, 51_000);
});

test('UsageMonitorEngine.getSessionRequests resolves snapshot title, forceRescan updates, and strips sensitive transcript fields', async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-session-req-'));
  try {
    const brainDir = path.join(root, 'brain');
    const dataDir = path.join(root, 'data');
    const snapshotPath = path.join(root, 'snapshot.json');
    const convLogs = path.join(brainDir, 'conv-alpha-987654', '.system_generated', 'logs');
    fs.mkdirSync(convLogs, { recursive: true });

    const transcriptPath = path.join(convLogs, 'transcript.jsonl');
    fs.writeFileSync(
      transcriptPath,
      [
        JSON.stringify({
          created_at: '2026-12-05T10:00:00Z',
          model: 'gemini-4-neon-high',
          input_tokens: 40_000,
          cache_read_tokens: 160_000,
          output_tokens: 4_000,
          prompt: 'NEVER_EXPOSE_USER_PROMPT',
        }),
        JSON.stringify({
          created_at: '2026-12-05T10:01:00Z',
          model: 'gemini-4-neon-high',
          input_tokens: 10_000,
          cache_read_tokens: 40_000,
          output_tokens: 2_000,
          text: 'NEVER_EXPOSE_ASSISTANT_TEXT',
        }),
      ].join('\n') + '\n',
      'utf8',
    );

    fs.writeFileSync(
      snapshotPath,
      JSON.stringify({
        _captured_at: '2026-12-05T10:02:00Z',
        conversation_id: 'conv-alpha-987654',
        conversation_title: 'Refactor Session Details',
        quota: {},
      }),
      'utf8',
    );

    const engine = new UsageMonitorEngine({
      dataDir,
      env: {
        AUM_BRAIN_DIR: brainDir,
        AUM_CONVERSATIONS_DIR: path.join(root, 'no-convs'),
        AUM_SNAPSHOT_PATH: snapshotPath,
        AUM_DESKTOP_DB_PATH: path.join(root, 'no-desktop.db'),
        AUM_CLI_DB_PATH: path.join(root, 'no-cli.db'),
        AUM_DESKTOP_LOG_PATH: path.join(root, 'no-desktop.log'),
        AUM_CLI_LOG_DIR: path.join(root, 'no-cli-logs'),
        AUM_LEGACY_MAC_DIR: path.join(root, 'no-legacy'),
      },
    });

    const first = await engine.getSessionRequests({
      conversationId: 'conv-alpha',
      now: new Date('2026-12-05T10:03:00Z'),
    });
    assert.equal(first.conversationId, 'conv-alpha-987654');
    assert.equal(first.shortId, 'conv-alp');
    assert.equal(first.title, 'Refactor Session Details');
    assert.equal(first.totalCount, 2);
    assert.equal(first.compactionCount, 1);
    assert.equal(first.peakTurnIndex, 1);
    assert.equal(first.requests[1].compactionFromTokens, 200_000);
    assert.equal(first.requests[1].compactionToTokens, 50_000);
    assert.equal(JSON.stringify(first).includes('NEVER_EXPOSE'), false);

    // Append a 3rd turn and verify forceRescan picks it up
    fs.appendFileSync(
      transcriptPath,
      JSON.stringify({
        created_at: '2026-12-05T10:02:30Z',
        model: 'gemini-4-neon-high',
        input_tokens: 15_000,
        cache_read_tokens: 45_000,
        output_tokens: 1_500,
      }) + '\n',
      'utf8',
    );
    const second = await engine.getSessionRequests({
      conversationId: 'conv-alpha-987654',
      forceRescan: true,
      now: new Date('2026-12-05T10:03:30Z'),
    });
    assert.equal(second.totalCount, 3);
    assert.equal(second.compactionCount, 1);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
