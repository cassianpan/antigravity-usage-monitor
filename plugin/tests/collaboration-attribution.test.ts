import assert from 'node:assert/strict';
import test from 'node:test';
import { aggregateUsage } from '../src/core/aggregator.ts';
import {
  classifyConversationTopology,
  type ConversationMeta,
  type RawTopologyInput,
} from '../src/core/runningAgents.ts';
import type { TranscriptRecord } from '../src/shared/types.ts';

test('classifyConversationTopology matches Swift 4-class priority and cycle safety', () => {
  const rows: RawTopologyInput[] = [
    { conversationId: 'root-tw', parentConversationId: '', agentName: '', nestingDepth: 0 },
    { conversationId: 'tw-entry', parentConversationId: 'root-tw', agentName: 'teamwork', nestingDepth: 1 },
    { conversationId: 'tw-orch', parentConversationId: 'tw-entry', agentName: 'teamwork_orchestrator', nestingDepth: 2 },
    { conversationId: 'tw-impl', parentConversationId: 'tw-orch', agentName: 'teamwork_implementer', nestingDepth: 3 },
    { conversationId: 'root-sw', parentConversationId: '', agentName: '', nestingDepth: 0 },
    { conversationId: 'sw-worker', parentConversationId: 'root-sw', agentName: 'editor-canvas', nestingDepth: 1 },
    { conversationId: 'sw-browser', parentConversationId: 'root-sw', agentName: 'browser', nestingDepth: 1 },
    { conversationId: 'root-solo', parentConversationId: '', agentName: '', nestingDepth: 0 },
    { conversationId: 'plain-sub', parentConversationId: 'root-solo', agentName: 'custom-helper', nestingDepth: 1 },
    // Cycle guard negative case
    { conversationId: 'cyc-a', parentConversationId: 'cyc-b', agentName: 'loop', nestingDepth: 1 },
    { conversationId: 'cyc-b', parentConversationId: 'cyc-a', agentName: 'loop', nestingDepth: 1 },
  ];

  const topo = classifyConversationTopology(rows, new Set(['root-sw']));
  assert.equal(topo.get('root-tw')?.mode, 'solo');
  assert.equal(topo.get('root-tw')?.rootConversationId, 'root-tw');
  assert.equal(topo.get('tw-entry')?.mode, 'teamwork');
  assert.equal(topo.get('tw-entry')?.rootConversationId, 'root-tw');
  assert.equal(topo.get('tw-impl')?.mode, 'teamwork');
  assert.equal(topo.get('tw-impl')?.rootConversationId, 'root-tw');
  assert.equal(topo.get('sw-worker')?.mode, 'swarm');
  assert.equal(topo.get('sw-worker')?.rootConversationId, 'root-sw');
  assert.equal(topo.get('sw-browser')?.mode, 'subagent');
  assert.equal(topo.get('plain-sub')?.mode, 'subagent');
  assert.ok(topo.get('cyc-a'));
  assert.ok(topo.get('cyc-b'));
});

test('aggregateUsage computes model sourceBreakdown, collaborationByPeriod, root session trees, and model drift', () => {
  const now = new Date('2026-12-12T10:00:00Z');
  const nowMs = now.getTime();

  const conversationsById = new Map<string, ConversationMeta>([
    [
      'root-tw',
      {
        conversationId: 'root-tw',
        title: 'M30 Sync',
        isRunning: true,
        subagentCount: 1,
        lastModifiedMs: nowMs - 60_000,
        nestingDepth: 0,
        parentConversationId: '',
        agentName: '',
        rootConversationId: 'root-tw',
        collaborationMode: 'solo',
      },
    ],
    [
      'tw-impl',
      {
        conversationId: 'tw-impl',
        title: 'Workstation A',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 120_000,
        nestingDepth: 2,
        parentConversationId: 'root-tw',
        agentName: 'teamwork_implementer',
        rootConversationId: 'root-tw',
        collaborationMode: 'teamwork',
      },
    ],
    [
      'sw-browser',
      {
        conversationId: 'sw-browser',
        title: 'Browser Inspector',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 180_000,
        nestingDepth: 1,
        parentConversationId: 'root-sw',
        agentName: 'browser',
        rootConversationId: 'root-sw',
        collaborationMode: 'subagent',
      },
    ],
    [
      'root-sw',
      {
        conversationId: 'root-sw',
        title: 'UI Audit Swarm',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 240_000,
        nestingDepth: 0,
        parentConversationId: '',
        agentName: '',
        rootConversationId: 'root-sw',
        collaborationMode: 'solo',
      },
    ],
    [
      'sw-worker',
      {
        conversationId: 'sw-worker',
        title: 'Editor Worker',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 200_000,
        nestingDepth: 1,
        parentConversationId: 'root-sw',
        agentName: 'editor-canvas',
        rootConversationId: 'root-sw',
        collaborationMode: 'swarm',
      },
    ],
  ]);

  const records: TranscriptRecord[] = [
    {
      timestampMs: nowMs - 600_000,
      model: 'gemini-4-carbon-high',
      inputTokens: 100_000,
      cacheReadTokens: 900_000,
      outputTokens: 10_000,
      conversationId: 'root-tw',
    },
    {
      timestampMs: nowMs - 500_000,
      model: 'gemini-4-hydrogen-tiered-high',
      inputTokens: 900_000,
      cacheReadTokens: 9_000_000,
      outputTokens: 100_000,
      conversationId: 'tw-impl',
    },
    {
      timestampMs: nowMs - 400_000,
      model: 'gemini-4-hydrogen-tiered-high',
      inputTokens: 100_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'sw-browser',
    },
    {
      timestampMs: nowMs - 300_000,
      model: 'gemini-4-neon-xhigh',
      inputTokens: 200_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'root-sw',
    },
    {
      timestampMs: nowMs - 200_000,
      model: 'gemini-4-neon-xhigh',
      inputTokens: 400_000,
      cacheReadTokens: 0,
      outputTokens: 0,
      conversationId: 'sw-worker',
    },
  ];

  const agg = aggregateUsage({
    records,
    now,
    billingDay: 0,
    conversationsById,
  });

  // 1. Model source attribution
  const hyd = agg.modelsByPeriod.today.find((m) => m.modelId === 'gemini-4-hydrogen-tiered-high');
  assert.ok(hyd);
  assert.equal(hyd.hasNonSoloSources, true);
  assert.equal(hyd.sourceBreakdown?.[0]?.mode, 'teamwork');
  assert.ok((hyd.sourceBreakdown?.[0]?.share ?? 0) > 0.9);
  assert.equal(hyd.sourceBreakdown?.[1]?.mode, 'subagent');

  const carbon = agg.modelsByPeriod.today.find((m) => m.modelId === 'gemini-4-carbon-high');
  assert.ok(carbon);
  assert.equal(carbon.hasNonSoloSources, false);
  assert.equal(carbon.sourceBreakdown?.[0]?.mode, 'solo');

  // 2. Collaboration breakdown by period
  const collabToday = agg.collaborationByPeriod.today;
  assert.ok(collabToday.some((c) => c.mode === 'solo' && c.costUSD > 0));
  assert.ok(collabToday.some((c) => c.mode === 'teamwork' && c.conversationCount === 1));
  assert.ok(collabToday.some((c) => c.mode === 'swarm' && c.conversationCount === 1));
  assert.ok(collabToday.some((c) => c.mode === 'subagent' && c.conversationCount === 1));

  // 3. Root session tree grouping & model drift
  const twRoot = agg.sessions.find((s) => s.conversationId === 'root-tw');
  assert.ok(twRoot);
  assert.equal(twRoot.childSessions?.length, 1);
  assert.equal(twRoot.childSessions?.[0]?.conversationId, 'tw-impl');
  assert.equal(twRoot.dominantChildMode, 'teamwork');
  assert.equal(twRoot.hasModelDrift, true);
  assert.ok((twRoot.subtreeEstimatedCostUSD ?? 0) > twRoot.estimatedCostUSD);

  const swRoot = agg.sessions.find((s) => s.conversationId === 'root-sw');
  assert.ok(swRoot);
  assert.equal(swRoot.childSessions?.length, 2);
  assert.equal(swRoot.dominantChildMode, 'swarm');
  assert.equal(swRoot.hasModelDrift, false);

  // 4. Fallback without DB metadata: every session safely defaults to solo
  const fallback = aggregateUsage({ records, now, billingDay: 0 });
  const fallbackHyd = fallback.modelsByPeriod.today.find((m) => m.modelId === 'gemini-4-hydrogen-tiered-high');
  assert.equal(fallbackHyd?.hasNonSoloSources, false);
  assert.equal(fallbackHyd?.sourceBreakdown?.[0]?.mode, 'solo');

  // 5. Subtree recency ranking: an older root with a freshly active child must survive tight sessionLimit
  const staleRootMeta = new Map<string, ConversationMeta>([
    [
      'old-root',
      {
        conversationId: 'old-root',
        title: 'Old Root',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 48 * 3600_000,
        nestingDepth: 0,
        parentConversationId: '',
        agentName: '',
        rootConversationId: 'old-root',
        collaborationMode: 'solo',
      },
    ],
    [
      'fresh-child',
      {
        conversationId: 'fresh-child',
        title: 'Fresh Child',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 6 * 60_000,
        nestingDepth: 1,
        parentConversationId: 'old-root',
        agentName: 'browser',
        rootConversationId: 'old-root',
        collaborationMode: 'subagent',
      },
    ],
    [
      'mid-solo',
      {
        conversationId: 'mid-solo',
        title: 'Mid Solo',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: nowMs - 2 * 3600_000,
        nestingDepth: 0,
        parentConversationId: '',
        agentName: '',
        rootConversationId: 'mid-solo',
        collaborationMode: 'solo',
      },
    ],
  ]);
  const recencyAgg = aggregateUsage({
    now,
    billingDay: 0,
    sessionLimit: 1,
    conversationsById: staleRootMeta,
    records: [
      { timestampMs: nowMs - 48 * 3600_000, model: 'gemini-4-carbon-high', inputTokens: 100, cacheReadTokens: 0, outputTokens: 10, conversationId: 'old-root' },
      { timestampMs: nowMs - 2 * 3600_000, model: 'gemini-4-carbon-high', inputTokens: 100, cacheReadTokens: 0, outputTokens: 10, conversationId: 'mid-solo' },
      { timestampMs: nowMs - 6 * 60_000, model: 'gemini-4-hydrogen-tiered-high', inputTokens: 100, cacheReadTokens: 900, outputTokens: 10, conversationId: 'fresh-child' },
    ],
  });
  assert.equal(recencyAgg.sessions[0]?.conversationId, 'old-root');
  assert.equal(recencyAgg.sessions[0]?.childSessions?.[0]?.conversationId, 'fresh-child');
  assert.equal(recencyAgg.sessions[0]?.childSessions?.[0]?.cacheHitRate, 0.9);
  assert.ok(recencyAgg.sessions[0]?.childSessions?.[0]?.contextSummary);
  assert.ok(recencyAgg.sessions[0]?.childSessions?.[0]?.peakRequest);
  assert.equal(recencyAgg.sessions[0]?.subtreeLastUpdatedAt, new Date(nowMs - 6 * 60_000).toISOString());
});
