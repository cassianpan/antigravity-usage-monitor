import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { aggregateUsage } from '../src/core/aggregator.ts';
import { decodeDerivedParentCascadeId } from '../src/core/conversationTelemetry.ts';
import { UsageMonitorEngine } from '../src/core/engine.ts';
import { databaseFileSignature, isDatabasePathSymlinkFree } from '../src/core/fsSafe.ts';
import { resolvePaths } from '../src/core/paths.ts';
import {
  AgentInspectionCache,
  classifyConversationTopology,
  inspectRunningAgents,
  mergeRawTopologyRows,
  parseCLICallerLabelFromPsOutput,
  parseCLICallerLabelFromScriptPath,
  resolveMergedTopology,
  type ConversationMeta,
  type RawTopologyInput,
} from '../src/core/runningAgents.ts';
import { createUsageMonitorServer } from '../src/server.ts';
import {
  ConversationTopologyStore,
  mergeMirrorTopology,
  type PersistedTopologyEntry,
} from '../src/core/topologyStore.ts';
import type { TranscriptRecord } from '../src/shared/types.ts';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const sharedTopologyFixturesPath = path.resolve(__dirname, '../../shared/topology-merge-fixtures.json');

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

test('Topology T2 (S1): shared topology-merge-fixtures parity (dedupe, graph root, evidence mode, mirror)', () => {
  interface SharedFixtures {
    version: number;
    dedupeCases: Array<{
      name: string;
      dbs: RawTopologyInput[][];
      expected: Record<string, { parentConversationId: string; agentName: string; nestingDepth: number }>;
    }>;
    resolveCases: Array<{
      name: string;
      liveRows: RawTopologyInput[];
      swarmCoordinatorIds: string[];
      persisted: Record<string, PersistedTopologyEntry>;
      expected: Record<
        string,
        {
          parentConversationId?: string;
          rootConversationId: string;
          nestingDepth: number;
          mode: string;
          isBuiltinSubagent: boolean;
        }
      >;
      expectedLiveOnly?: Record<
        string,
        {
          rootConversationId: string;
          mode: string;
          isBuiltinSubagent: boolean;
        }
      >;
    }>;
    mirrorCases: Array<{
      name: string;
      local: Record<string, PersistedTopologyEntry>;
      mirror: Record<string, PersistedTopologyEntry>;
      expected: Record<
        string,
        {
          parentConversationId?: string;
          rootConversationId: string;
          nestingDepth: number;
          mode: string;
          isBuiltinSubagent: boolean;
        }
      >;
    }>;
  }

  const fixtures = JSON.parse(fs.readFileSync(sharedTopologyFixturesPath, 'utf8')) as SharedFixtures;
  assert.equal(fixtures.version, 1);

  for (const dc of fixtures.dedupeCases) {
    const merged = mergeRawTopologyRows(dc.dbs);
    const byId = new Map(merged.map((r) => [r.conversationId, r]));
    assert.equal(byId.size, Object.keys(dc.expected).length, `dedupe[${dc.name}] size`);
    for (const [cid, exp] of Object.entries(dc.expected)) {
      const got = byId.get(cid);
      assert.ok(got, `dedupe[${dc.name}] missing ${cid}`);
      assert.equal(got.parentConversationId, exp.parentConversationId, `dedupe[${dc.name}] parent ${cid}`);
      assert.equal(got.agentName, exp.agentName, `dedupe[${dc.name}] agentName ${cid}`);
      assert.equal(got.nestingDepth, exp.nestingDepth, `dedupe[${dc.name}] depth ${cid}`);
    }
  }

  for (const rc of fixtures.resolveCases) {
    const resolved = resolveMergedTopology(
      rc.liveRows,
      new Set(rc.swarmCoordinatorIds),
      rc.persisted,
    );
    for (const [cid, exp] of Object.entries(rc.expected)) {
      const node = resolved.nodes.get(cid);
      const p = resolved.persistedEntries[cid];
      assert.ok(node, `resolve[${rc.name}] missing node ${cid}`);
      assert.ok(p, `resolve[${rc.name}] missing persisted ${cid}`);
      assert.equal(node.parentConversationId || undefined, exp.parentConversationId, `resolve[${rc.name}] parent ${cid}`);
      assert.equal(node.rootConversationId, exp.rootConversationId, `resolve[${rc.name}] root ${cid}`);
      assert.equal(node.nestingDepth, exp.nestingDepth, `resolve[${rc.name}] depth ${cid}`);
      assert.equal(node.mode, exp.mode, `resolve[${rc.name}] mode ${cid}`);
      assert.equal(Boolean(node.isBuiltinSubagent), exp.isBuiltinSubagent, `resolve[${rc.name}] builtin ${cid}`);
      assert.equal(p.parentConversationId, exp.parentConversationId, `resolve[${rc.name}] persisted parent ${cid}`);
      assert.equal(p.rootConversationId, exp.rootConversationId, `resolve[${rc.name}] persisted root ${cid}`);
      assert.equal(p.nestingDepth, exp.nestingDepth, `resolve[${rc.name}] persisted depth ${cid}`);
      assert.equal(p.mode, exp.mode, `resolve[${rc.name}] persisted mode ${cid}`);
      assert.equal(Boolean(p.isBuiltinSubagent), exp.isBuiltinSubagent, `resolve[${rc.name}] persisted builtin ${cid}`);
    }
    if (rc.expectedLiveOnly) {
      for (const [cid, exp] of Object.entries(rc.expectedLiveOnly)) {
        const node = resolved.nodes.get(cid);
        assert.equal(node?.mode, exp.mode, `resolve[${rc.name}] liveOnly mode ${cid}`);
        assert.equal(node?.rootConversationId, exp.rootConversationId, `resolve[${rc.name}] liveOnly root ${cid}`);
        assert.equal(resolved.persistedEntries[cid], undefined, `resolve[${rc.name}] trivial solo must not persist ${cid}`);
      }
    }
  }

  for (const mc of fixtures.mirrorCases) {
    const merged = mergeMirrorTopology(mc.local, mc.mirror);
    for (const [cid, exp] of Object.entries(mc.expected)) {
      const got = merged[cid];
      assert.ok(got, `mirror[${mc.name}] missing ${cid}`);
      assert.equal(got.parentConversationId, exp.parentConversationId, `mirror[${mc.name}] parent ${cid}`);
      assert.equal(got.rootConversationId, exp.rootConversationId, `mirror[${mc.name}] root ${cid}`);
      assert.equal(got.nestingDepth, exp.nestingDepth, `mirror[${mc.name}] depth ${cid}`);
      assert.equal(got.mode, exp.mode, `mirror[${mc.name}] mode ${cid}`);
      assert.equal(Boolean(got.isBuiltinSubagent), exp.isBuiltinSubagent, `mirror[${mc.name}] builtin ${cid}`);
    }
  }
});

test('Topology T2 (S3): >2000 rows, dual desktop DB merge, 6h expiry recompute, busy fallback, -journal symlink, mirror & custom dir isolation', async () => {
  let DatabaseSyncCtor: (new (p: string, opts?: { readOnly?: boolean; timeout?: number }) => { exec(sql: string): void; close(): void }) | null = null;
  try {
    const mod = (await import('node:sqlite')) as unknown as {
      DatabaseSync: new (p: string, opts?: { readOnly?: boolean; timeout?: number }) => { exec(sql: string): void; close(): void };
    };
    if (typeof mod.DatabaseSync === 'function') {
      DatabaseSyncCtor = mod.DatabaseSync;
    }
  } catch {
    DatabaseSyncCtor = null;
  }
  assert.ok(DatabaseSyncCtor, 'node:sqlite DatabaseSync must be available for T2 tests');

  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-topo-t2-'));
  try {
    const brainDir = path.join(root, 'brain');
    fs.mkdirSync(brainDir, { recursive: true });
    const db1 = path.join(root, 'desktop1.db');
    const db2 = path.join(root, 'desktop2.db');
    const missingCli = path.join(root, 'missing-cli.db');

    // 1. > 2000 rows in db1 (no LIMIT 2000 truncation) + cross-DB ancestor in db2
    const d1 = new DatabaseSyncCtor(db1);
    d1.exec(`
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT,
        status TEXT,
        killed INTEGER,
        nesting_depth INTEGER,
        parent_conversation_id TEXT,
        agent_name TEXT,
        last_modified_time TEXT
      );
      INSERT INTO conversation_summaries VALUES
        ('root-old', 'Old Swarm Root', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '', '', '2026-12-01 00:00:00+00:00'),
        ('active-1', 'Active Task', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, '', '', '2026-12-14 01:00:00+00:00');
    `);
    d1.exec('BEGIN;');
    for (let i = 0; i < 2050; i += 1) {
      d1.exec(
        `INSERT INTO conversation_summaries VALUES ('filler-${i}', 'F', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '', '', '2026-12-13 12:00:00+00:00');`,
      );
    }
    d1.exec('COMMIT;');
    d1.close();

    const d2 = new DatabaseSyncCtor(db2);
    d2.exec(`
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT,
        status TEXT,
        killed INTEGER,
        nesting_depth INTEGER,
        parent_conversation_id TEXT,
        agent_name TEXT,
        last_modified_time TEXT
      );
      INSERT INTO conversation_summaries VALUES
        ('worker-cross', 'Cross Worker', 'CASCADE_RUN_STATUS_IDLE', 0, 1, 'root-old', 'editor-canvas', '2026-12-14 01:05:00+00:00'),
        ('browser-cross', 'Cross Browser', 'CASCADE_RUN_STATUS_IDLE', 0, 1, 'root-old', 'browser', '2026-12-14 01:06:00+00:00');
    `);
    d2.close();

    const cache = new AgentInspectionCache();
    const t0 = new Date('2026-12-14T02:00:00Z');
    const res1 = await inspectRunningAgents({
      desktopDbCandidates: [db1, db2],
      cliDbPath: missingCli,
      brainDirs: [brainDir],
      now: t0,
      cache,
    });
    assert.equal(res1.runningAgents.desktopCount, 1);
    assert.equal(res1.conversationsById.get('active-1')?.isRunning, true);
    assert.equal(res1.conversationsById.get('worker-cross')?.rootConversationId, 'root-old');
    assert.equal(res1.conversationsById.get('worker-cross')?.collaborationMode, 'subagent');
    assert.equal(res1.conversationsById.get('browser-cross')?.isBuiltinSubagent, true);

    // 2. Cached raw rows must recompute 6h cutoffMs fresh & detect newly created swarm.json without DB write!
    const swarmMarkerDir = path.join(brainDir, 'root-old', '.system_generated', 'swarm');
    fs.mkdirSync(swarmMarkerDir, { recursive: true });
    fs.writeFileSync(path.join(swarmMarkerDir, 'swarm.json'), '{"version":1}', 'utf8');

    const tAfter7h = new Date('2026-12-14T08:05:00Z'); // > 6h after 01:00
    const res2 = await inspectRunningAgents({
      desktopDbCandidates: [db1, db2],
      cliDbPath: missingCli,
      brainDirs: [brainDir],
      now: tAfter7h,
      cache,
    });
    assert.equal(res2.runningAgents.desktopCount, 0, 'Cached raw rows must recompute 6h staleness cutoff on new now');
    assert.equal(res2.conversationsById.get('active-1')?.isRunning, false);
    assert.equal(res2.conversationsById.get('worker-cross')?.collaborationMode, 'swarm', 'New swarm.json upgrades cached raw rows immediately');
    assert.equal(res2.conversationsById.get('browser-cross')?.collaborationMode, 'subagent', 'Builtin browser stays subagent even with swarm.json');

    // 3. SQLITE_BUSY simulation: cold cache does NOT advance signature and retries cleanly on unlock
    let busyCalls = 0;
    const realSqliteLoader = async () => (await import('node:sqlite')) as unknown as { DatabaseSync: new (p: string, opts?: { readOnly?: boolean; timeout?: number }) => { prepare(sql: string): { all(...args: unknown[]): Array<Record<string, unknown>> }; close(): void } };
    const busyOnceLoader = async () => {
      busyCalls += 1;
      if (busyCalls === 1) {
        return {
          DatabaseSync: class {
            prepare(): { all(...args: unknown[]): Array<Record<string, unknown>> } {
              const err = new Error('database is locked') as Error & { errcode?: number };
              err.errcode = 5; // SQLITE_BUSY
              throw err;
            }
            close() {}
          },
        };
      }
      return realSqliteLoader();
    };
    const coldCache = new AgentInspectionCache();
    const busyCold = await inspectRunningAgents({
      desktopDbCandidates: [db2],
      cliDbPath: missingCli,
      brainDirs: [brainDir],
      now: t0,
      cache: coldCache,
      sqliteLoader: busyOnceLoader,
    });
    assert.equal(busyCold.conversationsById.size, 0);
    const recoveredCold = await inspectRunningAgents({
      desktopDbCandidates: [db2],
      cliDbPath: missingCli,
      brainDirs: [brainDir],
      now: t0,
      cache: coldCache,
      sqliteLoader: busyOnceLoader,
    });
    assert.equal(recoveredCold.conversationsById.get('worker-cross')?.collaborationMode, 'swarm', 'After busy on same DB signature, next call retries and succeeds');

    // 4. -journal symlink guard & ancestor symlink guard
    const secretFile = path.join(root, 'secret.txt');
    fs.writeFileSync(secretFile, 'top-secret', 'utf8');
    const jLink = `${db2}-journal`;
    fs.symlinkSync(secretFile, jLink);
    assert.equal(isDatabasePathSymlinkFree(db2), false);
    assert.equal(databaseFileSignature(db2), null);
    fs.unlinkSync(jLink);
    assert.equal(isDatabasePathSymlinkFree(db2), true);

    // 5. TopologyStore mirror merge: live builtin correction survives stale mirror update + unreadable mirror retries on same signature
    const localTopoPath = path.join(root, 'plugin-topology.json');
    const mirrorTopoPath = path.join(root, 'mac-topology.json');
    const store = new ConversationTopologyStore(localTopoPath, mirrorTopoPath);
    const step1 = store.mergeAndPersist(
      [{ conversationId: 'sw-b', parentConversationId: 'root-sw', agentName: 'browser', nestingDepth: 1 }],
      new Set(['root-sw']),
      t0,
    );
    assert.equal(step1.get('sw-b')?.mode, 'subagent');
    assert.equal(step1.get('sw-b')?.isBuiltinSubagent, true);

    // Write stale mirror saying sw-b is swarm + another entry sw-other is swarm
    fs.writeFileSync(
      mirrorTopoPath,
      JSON.stringify({
        version: 1,
        updatedAt: t0.toISOString(),
        conversations: {
          'sw-b': { parentConversationId: 'root-sw', rootConversationId: 'root-sw', nestingDepth: 1, mode: 'swarm' },
          'sw-other': { parentConversationId: 'root-sw', rootConversationId: 'root-sw', nestingDepth: 1, mode: 'swarm' },
        },
      }),
      'utf8',
    );
    const step2 = store.mergeAndPersist([], new Set(['root-sw']), new Date(t0.getTime() + 1000));
    assert.equal(step2.get('sw-b')?.mode, 'subagent', 'Stale mirror swarm must NOT revert local builtin browser correction');
    assert.equal(step2.get('sw-other')?.mode, 'swarm', 'Mirror fills missing swarm node');

    // Unreadable mirror (symlink or corrupt) must NOT advance lastLegacySignature permanently
    const retryMirrorPath = path.join(root, 'retry-mirror.json');
    const retryLocalPath = path.join(root, 'retry-local.json');
    fs.symlinkSync(secretFile, retryMirrorPath);
    const retryStore = new ConversationTopologyStore(retryLocalPath, retryMirrorPath);
    retryStore.mergeAndPersist([], new Set(), t0);
    fs.unlinkSync(retryMirrorPath);
    fs.writeFileSync(
      retryMirrorPath,
      JSON.stringify({
        version: 1,
        updatedAt: t0.toISOString(),
        conversations: {
          'mir-1': { parentConversationId: 'mir-root', rootConversationId: 'mir-root', nestingDepth: 1, mode: 'swarm' },
        },
      }),
      'utf8',
    );
    const afterFixedMirror = retryStore.mergeAndPersist([], new Set(), new Date(t0.getTime() + 2000));
    assert.equal(afterFixedMirror.get('mir-1')?.mode, 'swarm', 'Mirror retries after transient unreadable state');

    // close() prevents further writes
    const closePath = path.join(root, 'close-topo.json');
    const closeStore = new ConversationTopologyStore(closePath, null);
    closeStore.close();
    closeStore.mergeAndPersist(
      [{ conversationId: 'late-1', parentConversationId: 'late-root', agentName: 'w', nestingDepth: 1 }],
      new Set(),
      t0,
    );
    assert.equal(fs.existsSync(closePath), false, 'Closed topology store must not write disk');

    // Failed write retains dirty flag so subsequent unchanged refresh and close() retry persistence; close({ flush: false }) skips write
    const retryWritePath = path.join(root, 'retry-topo.json');
    const retryWriteStore = new ConversationTopologyStore(retryWritePath, null);
    // Load empty first, then temporarily place a symlink at target so savePrivateFileAtomic fails cleanly
    retryWriteStore.snapshot(t0);
    fs.symlinkSync(secretFile, retryWritePath);
    retryWriteStore.mergeAndPersist(
      [{ conversationId: 'dirty-1', parentConversationId: 'dirty-root', agentName: 'w', nestingDepth: 1 }],
      new Set(),
      t0,
    );
    assert.equal(fs.lstatSync(retryWritePath).isSymbolicLink(), true, 'Failed atomic write must not replace symlink target');
    assert.equal(fs.readFileSync(secretFile, 'utf8'), 'top-secret', 'Symlink target content must stay untouched');
    fs.unlinkSync(retryWritePath);
    // Same unchanged rows must retry and succeed once target is writable again!
    retryWriteStore.mergeAndPersist(
      [{ conversationId: 'dirty-1', parentConversationId: 'dirty-root', agentName: 'w', nestingDepth: 1 }],
      new Set(),
      new Date(t0.getTime() + 1000),
    );
    assert.equal(fs.lstatSync(retryWritePath).isFile(), true, 'Retained dirty state retries write on subsequent unchanged refresh');
    assert.equal(fs.readFileSync(retryWritePath, 'utf8').includes('dirty-1'), true);

    // Failed write flushed on graceful close() vs skipped on uninstall close({ flush: false })
    const closeFlushPath = path.join(root, 'close-flush-topo.json');
    const closeFlushStore = new ConversationTopologyStore(closeFlushPath, null);
    closeFlushStore.snapshot(t0);
    fs.symlinkSync(secretFile, closeFlushPath);
    closeFlushStore.mergeAndPersist(
      [{ conversationId: 'dirty-close', parentConversationId: 'dirty-root', agentName: 'w', nestingDepth: 1 }],
      new Set(),
      t0,
    );
    assert.equal(fs.lstatSync(closeFlushPath).isSymbolicLink(), true);
    fs.unlinkSync(closeFlushPath);
    closeFlushStore.close({ flush: true, now: t0 });
    assert.equal(fs.lstatSync(closeFlushPath).isFile(), true, 'Graceful close() flushes retained dirty topology');
    assert.equal(fs.readFileSync(closeFlushPath, 'utf8').includes('dirty-close'), true);

    const uninstallDir = path.join(root, 'uninstall-dir');
    fs.mkdirSync(uninstallDir, { recursive: true });
    const uninstallPath = path.join(uninstallDir, 'topo.json');
    const uninstallStore = new ConversationTopologyStore(uninstallPath, null);
    uninstallStore.snapshot(t0);
    fs.symlinkSync(secretFile, uninstallPath);
    uninstallStore.mergeAndPersist(
      [{ conversationId: 'dirty-uninst', parentConversationId: 'dirty-root', agentName: 'w', nestingDepth: 1 }],
      new Set(),
      t0,
    );
    fs.rmSync(uninstallDir, { recursive: true, force: true });
    uninstallStore.close({ flush: false });
    assert.equal(fs.existsSync(uninstallDir), false, 'Uninstall close({ flush: false }) must not recreate removed data dir');

    // Duplicate desktop DB status reconciliation: newer IDLE/killed or tie in primary DB overrides stale RUNNING in legacy DB
    const createSummaryDb = (
      dbPath: string,
      rows: Array<{ id: string; title: string; status: string; killed: number; depth: number; parent: string; agent: string; ts: string }>,
    ) => {
      const db = new DatabaseSyncCtor(dbPath);
      db.exec(`
        CREATE TABLE conversation_summaries (
          conversation_id TEXT PRIMARY KEY,
          title TEXT,
          status TEXT,
          killed INTEGER,
          nesting_depth INTEGER,
          parent_conversation_id TEXT,
          agent_name TEXT,
          last_modified_time TEXT
        );
      `);
      for (const r of rows) {
        db.exec(
          `INSERT INTO conversation_summaries VALUES ('${r.id}', '${r.title}', '${r.status}', ${r.killed}, ${r.depth}, '${r.parent}', '${r.agent}', '${r.ts}');`,
        );
      }
      db.close();
    };
    const primaryDeskDb = path.join(root, 'desk-primary.db');
    const legacyDeskDb = path.join(root, 'desk-legacy.db');
    const crossCliDb = path.join(root, 'cross-cli.db');
    createSummaryDb(primaryDeskDb, [
      { id: 'same-idle', title: 'current', status: 'CASCADE_RUN_STATUS_IDLE', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:59:00Z' },
      { id: 'same-killed', title: 'killed', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 1, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:58:00Z' },
      { id: 'same-tie', title: 'tie-primary', status: 'CASCADE_RUN_STATUS_IDLE', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:30:00.100000+00:00' },
      { id: 'subsec-running', title: 'old-idle-subsec', status: 'CASCADE_RUN_STATUS_IDLE', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:30:00.100000+00:00' },
      { id: 'subsec-idle', title: 'old-run-subsec', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:30:00.100000+00:00' },
      { id: 'still-running', title: 'old-idle', status: 'CASCADE_RUN_STATUS_IDLE', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:10:00Z' },
      { id: 'cross-running', title: 'desk-active', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:50:00Z' },
      { id: 'cross-sub', title: 'desk-sub', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 1, parent: 'cross-running', agent: 'w', ts: '2026-12-14 01:50:00Z' },
    ]);
    createSummaryDb(legacyDeskDb, [
      { id: 'same-idle', title: 'stale', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:00:00Z' },
      { id: 'same-killed', title: 'stale-live', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:00:00Z' },
      { id: 'same-tie', title: 'tie-legacy', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:30:00.100000+00:00' },
      { id: 'subsec-running', title: 'new-run-subsec', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:30:00.100005+00:00' },
      { id: 'subsec-idle', title: 'new-idle-subsec', status: 'CASCADE_RUN_STATUS_IDLE', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:30:00.900000+00:00' },
      { id: 'still-running', title: 'active-legacy', status: 'CASCADE_RUN_STATUS_RUNNING', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:55:00Z' },
    ]);
    // Independent CLI source has a newer IDLE row for cross-running -> must NOT hide desktop's running badge or subagentCount!
    createSummaryDb(crossCliDb, [
      { id: 'cross-running', title: 'cli-newer-idle', status: 'CASCADE_RUN_STATUS_IDLE', killed: 0, depth: 0, parent: '', agent: '', ts: '2026-12-14 01:59:00Z' },
    ]);
    const reconRes = await inspectRunningAgents({
      desktopDbCandidates: [primaryDeskDb, legacyDeskDb],
      cliDbPath: crossCliDb,
      brainDirs: [brainDir],
      now: t0,
    });
    assert.equal(reconRes.runningAgents.desktopCount, 3, 'still-running, subsec-running, and cross-running counted');
    assert.equal(reconRes.runningAgents.cliCount, 0);
    assert.equal(reconRes.conversationsById.get('same-idle')?.isRunning, false);
    assert.equal(reconRes.conversationsById.get('same-idle')?.title, 'current');
    assert.equal(reconRes.conversationsById.get('same-killed')?.isRunning, false);
    assert.equal(reconRes.conversationsById.get('same-tie')?.isRunning, false);
    assert.equal(reconRes.conversationsById.get('subsec-idle')?.isRunning, false);
    assert.equal(reconRes.conversationsById.get('subsec-running')?.isRunning, true);
    assert.equal(reconRes.conversationsById.get('subsec-running')?.title, 'new-run-subsec');
    assert.equal(reconRes.conversationsById.get('still-running')?.isRunning, true);
    assert.equal(reconRes.conversationsById.get('still-running')?.title, 'active-legacy');
    assert.equal(reconRes.conversationsById.get('cross-running')?.isRunning, true, 'Independent CLI IDLE copy must not hide desktop running metadata');
    assert.equal(reconRes.conversationsById.get('cross-running')?.subagentCount, 1);

    // 6. Custom AUM_BRAIN_DIR isolates desktop/cli DBs and macOS mirror + UsageMonitorEngine serves persisted topology when DB is absent
    const isoBrain = path.join(root, 'iso-brain');
    const isoData = path.join(root, 'iso-data');
    const isoLogDir = path.join(isoBrain, 'worker-cross', '.system_generated', 'logs');
    fs.mkdirSync(isoLogDir, { recursive: true });
    fs.writeFileSync(
      path.join(isoLogDir, 'transcript.jsonl'),
      `${JSON.stringify({
        created_at: '2026-12-14T01:55:00Z',
        model: 'gemini-4-carbon-high',
        input_tokens: 50_000,
        cache_read_tokens: 100_000,
        output_tokens: 2_000,
      })}\n`,
      'utf8',
    );
    const isoPaths = resolvePaths({
      platform: 'darwin',
      homeDir: root,
      dataDir: isoData,
      env: { AUM_BRAIN_DIR: isoBrain },
    });
    assert.deepEqual(isoPaths.desktopDbCandidates, [], 'Custom AUM_BRAIN_DIR must not fall back to host desktop DB');
    assert.equal(isoPaths.cliDbPath, '', 'Custom AUM_BRAIN_DIR must not fall back to host CLI DB');
    assert.equal(isoPaths.legacyMacTopologyPath, null, 'Custom AUM_BRAIN_DIR must not read default macOS mirror');

    // First run with explicit DBs populates persisted topology; second run with missing DBs still serves swarm sourceBreakdown!
    const engineWithDb = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir: root,
      dataDir: isoData,
      env: {
        AUM_BRAIN_DIR: isoBrain,
        AUM_DESKTOP_DB_PATH: db2,
        AUM_CLI_DB_PATH: missingCli,
        AUM_SNAPSHOT_PATH: path.join(root, 'no-snap.json'),
      },
    });
    const isoSwarmDir = path.join(isoBrain, 'root-old', '.system_generated', 'swarm');
    fs.mkdirSync(isoSwarmDir, { recursive: true });
    fs.writeFileSync(path.join(isoSwarmDir, 'swarm.json'), '{"version":1}', 'utf8');
    const p1 = await engineWithDb.buildPayload({ viewMode: 'dashboard', selectedPeriod: 'today', now: t0 });
    const carbon1 = p1.modelsByPeriod.today.find((m) => m.modelId === 'gemini-4-carbon-high');
    assert.equal(carbon1?.hasNonSoloSources, true);
    assert.equal(carbon1?.sourceBreakdown?.[0]?.mode, 'swarm');
    engineWithDb.close();

    const engineColdMissingDb = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir: root,
      dataDir: isoData,
      env: {
        AUM_BRAIN_DIR: isoBrain,
        AUM_SNAPSHOT_PATH: path.join(root, 'no-snap.json'),
      },
    });
    const p2 = await engineColdMissingDb.buildPayload({ viewMode: 'dashboard', selectedPeriod: 'today', now: t0 });
    const carbon2 = p2.modelsByPeriod.today.find((m) => m.modelId === 'gemini-4-carbon-high');
    assert.equal(carbon2?.hasNonSoloSources, true, 'Cold engine without DB still serves persisted swarm sourceBreakdown');
    assert.equal(carbon2?.sourceBreakdown?.[0]?.mode, 'swarm');
    engineColdMissingDb.close();
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('Focus priority, title merge/fallback, mirrored CLI dedup, CLI caller labels, and derived type-22 folding', async () => {
  // 1. CLI caller label parsing from script paths & ps output
  assert.equal(
    parseCLICallerLabelFromScriptPath('/Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh'),
    'task-review',
  );
  assert.equal(parseCLICallerLabelFromScriptPath('/tmp/scripts/my-job.sh'), 'my-job.sh');
  const psSample = [
    '  100   1 /Applications/Antigravity.app/Contents/MacOS/Antigravity',
    '  200 100 /bin/bash /Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh --repo /tmp/ledge-app',
    '  300 200 /Users/u/.local/bin/agy --model claude-opus-5-5-high -p review',
    '  400 100 /Users/u/.local/bin/agy --settings /tmp/agy-silent-sync-123/settings.json',
    '  500 100 /Users/u/.local/bin/agy --gemini-dir /tmp/t3 --app-data-dir antigravity-acp',
  ].join('\n');
  assert.equal(parseCLICallerLabelFromPsOutput(psSample), 'task-review');

  // Regression (Finding 5): script paths with spaces must not be truncated at first whitespace
  const psSpacedSkill = [
    '  100   1 /Applications/Antigravity.app/Contents/MacOS/Antigravity',
    '  200 100 /bin/bash /Users/u/Library/Application Support/skills/task-review/scripts/run-agy-review.sh --mode pr',
    '  300 200 /Users/u/.local/bin/agy -p review',
  ].join('\n');
  assert.equal(parseCLICallerLabelFromPsOutput(psSpacedSkill), 'task-review');

  const psSpacedExtensionless = [
    '  200   1 /bin/bash /Users/u/Library/Application Support/custom-runner --flag',
    '  300 200 /Users/u/.local/bin/agy -p review',
  ].join('\n');
  assert.equal(
    parseCLICallerLabelFromPsOutput(psSpacedExtensionless),
    null,
    'Ambiguous space-containing extensionless script path must return null instead of fabricating Application',
  );

  const psSpacedFallbackTerminal = [
    '  100   1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal',
    '  200 100 /bin/bash /Users/u/Library/Application Support/custom-runner --flag',
    '  300 200 /Users/u/.local/bin/agy -p review',
  ].join('\n');
  assert.equal(parseCLICallerLabelFromPsOutput(psSpacedFallbackTerminal), 'Terminal');

  const psVsCodeBundle = [
    '  100   1 /Applications/Visual Studio Code.app/Contents/MacOS/Electron --type=renderer',
    '  200 100 /bin/zsh -l',
    '  300 200 /Users/u/.local/bin/agy',
  ].join('\n');
  assert.equal(parseCLICallerLabelFromPsOutput(psVsCodeBundle), 'VS Code');

  // Regression (Finding 6): unresolved sibling default agy process must prevent propagating another runner label globally
  const psMixedResolvedAndOrphan = [
    '  100   1 /Applications/Antigravity.app/Contents/MacOS/Antigravity',
    '  200 100 /bin/bash /Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh',
    '  300 200 /Users/u/.local/bin/agy -p review',
    '  301   1 /Users/u/.local/bin/agy',
  ].join('\n');
  assert.equal(
    parseCLICallerLabelFromPsOutput(psMixedResolvedAndOrphan),
    null,
    'Any unresolved sibling default agy process must return null',
  );

  // Regression (Round 2 P1): combined inline-command flags (-xc, -cx, -ilc, -s, node -pe, python3 -uc) must never leak prompt text
  for (const inlineCmd of [
    '/bin/bash -xc agy -p confidential.sh',
    '/bin/bash -cx agy -p confidential.sh',
    '/bin/zsh -ilc agy -p confidential.sh',
    '/bin/bash -s confidential.sh',
    '/usr/local/bin/node -pe secret.js',
    '/usr/bin/python3 -uc secret.py',
    '/usr/bin/python3 -ucprint(1) confidential.py',
    '/usr/bin/osascript -e secret.scpt',
  ]) {
    const psInline = [
      '  100   1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal',
      `  200 100 ${inlineCmd}`,
      '  300 200 /Users/u/.local/bin/agy -p review',
    ].join('\n');
    assert.equal(
      parseCLICallerLabelFromPsOutput(psInline),
      'Terminal',
      `Inline runtime command (${inlineCmd}) must fall through to Terminal without leaking command payload`,
    );
  }
  // Regression (Round 3): perl/ruby -l must not consume the script argument; osascript -l must consume language name
  assert.equal(
    parseCLICallerLabelFromPsOutput(
      [
        '  200   1 /usr/bin/perl -l /tmp/review.pl confidential.py',
        '  300 200 /Users/u/.local/bin/agy -p review',
      ].join('\n'),
    ),
    'review.pl',
  );
  assert.equal(
    parseCLICallerLabelFromPsOutput(
      [
        '  200   1 /usr/bin/ruby -l /tmp/review.rb confidential.py',
        '  300 200 /Users/u/.local/bin/agy -p review',
      ].join('\n'),
    ),
    'review.rb',
  );
  assert.equal(
    parseCLICallerLabelFromPsOutput(
      [
        '  200   1 /usr/bin/osascript -l JavaScript /tmp/review.scpt',
        '  300 200 /Users/u/.local/bin/agy -p review',
      ].join('\n'),
    ),
    'review.scpt',
  );
  const psLoginShell = [
    '  100   1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal',
    '  200 100 -zsh',
    '  300 200 /Users/u/.local/bin/agy',
  ].join('\n');
  assert.equal(parseCLICallerLabelFromPsOutput(psLoginShell), 'Terminal', 'Login shell -zsh falls through to Terminal');

  // Regression (Round 2 & 3 P2): non-.app space-containing executable paths must not truncate into "application" or drop sibling agy
  const psSpacedNodeNoComm = [
    '  200   1 /Users/u/Library/Application Support/node/bin/node /Users/u/skills/task-review/scripts/run.mjs',
    '  300 200 /Users/u/.local/bin/agy -p review',
  ].join('\n');
  assert.equal(
    parseCLICallerLabelFromPsOutput(psSpacedNodeNoComm),
    null,
    'Without kernel comm, ambiguous space-containing executable must return null instead of fabricating application',
  );
  const commSpacedNode = [
    '  200   1 /Users/u/Library/Application Support/node/bin/node',
    '  300 200 /Users/u/.local/bin/agy',
  ].join('\n');
  assert.equal(
    parseCLICallerLabelFromPsOutput(psSpacedNodeNoComm, commSpacedNode),
    'task-review',
    'With kernel-verified comm, space-containing node path resolves its skill script cleanly',
  );

  const psSpacedSiblingAgy = [
    '  100   1 /Applications/Antigravity.app/Contents/MacOS/Antigravity',
    '  200 100 /bin/bash /Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh',
    '  300 200 /Users/u/.local/bin/agy -p review',
    '  301   1 /Users/u/Library/Application Support/bin/agy -p other',
  ].join('\n');
  assert.equal(
    parseCLICallerLabelFromPsOutput(psSpacedSiblingAgy),
    null,
    'Unresolved sibling agy under a space-containing non-.app path must still be detected and force null',
  );

  const psSpacedNodePrefixAgy = [
    '  100   1 /Applications/Antigravity.app/Contents/MacOS/Antigravity',
    '  200 100 /bin/bash /Users/u/.gemini/config/skills/task-review/scripts/run-agy-review.sh',
    '  300 200 /Users/u/.local/bin/agy -p review',
    '  301   1 /Users/u/node tools/bin/agy -p other',
  ].join('\n');
  assert.equal(
    parseCLICallerLabelFromPsOutput(psSpacedNodePrefixAgy),
    null,
    'Space-containing agy path whose first segment ends in a known binary name (node) must still be detected and force null',
  );

  // 2. Derived parent protobuf field 6 decoder
  const rootUuid = '2e47ae9f-1111-4111-8111-111111111111';
  const derivedUuid = '0b08aab7-2222-4222-8222-222222222222';
  const cliUuid = '8b9b7296-3333-4333-8333-333333333333';
  const encodePbBytes = (fieldNum: number, payload: Uint8Array): Uint8Array => {
    const tag = (fieldNum << 3) | 2;
    const out = [tag, payload.length, ...payload];
    return Uint8Array.from(out);
  };
  const validRefBlob = encodePbBytes(6, Buffer.from(rootUuid, 'utf8'));
  assert.equal(decodeDerivedParentCascadeId(validRefBlob), rootUuid);
  assert.equal(decodeDerivedParentCascadeId(encodePbBytes(6, Buffer.from('not-a-uuid', 'utf8'))), undefined);

  // 3. Desktop-first default activeSession priority + explicit focus flag + snapshot fallback title
  const now = new Date('2026-12-16T06:20:00Z');
  const deskRec: TranscriptRecord = {
    conversationId: rootUuid,
    timestampMs: now.getTime() - 60_000, // idle 1 min ago
    model: 'gemini-4-neon-xhigh',
    inputTokens: 1000,
    cacheReadTokens: 10000,
    outputTokens: 300,
  };
  const cliRec: TranscriptRecord = {
    conversationId: cliUuid,
    timestampMs: now.getTime() - 5_000, // running 5 sec ago
    model: 'claude-opus-5-5-high',
    inputTokens: 1000,
    cacheReadTokens: 5000,
    outputTokens: 300,
  };
  const convMap = new Map<string, ConversationMeta>([
    [
      rootUuid,
      {
        conversationId: rootUuid,
        title: 'Desktop Main Chat',
        source: 'desktop',
        isRunning: false,
        subagentCount: 0,
        lastModifiedMs: now.getTime() - 60_000,
        nestingDepth: 0,
        parentConversationId: '',
        agentName: '',
        rootConversationId: rootUuid,
        collaborationMode: 'solo',
      },
    ],
    [
      cliUuid,
      {
        conversationId: cliUuid,
        title: '', // empty DB title must allow snapshotConversationTitle fallback!
        source: 'cli',
        sourceLabel: 'task-review',
        isRunning: true,
        subagentCount: 0,
        lastModifiedMs: now.getTime() - 5_000,
        nestingDepth: 0,
        parentConversationId: '',
        agentName: '',
        rootConversationId: cliUuid,
        collaborationMode: 'solo',
      },
    ],
  ]);

  const aggAuto = aggregateUsage({
    records: [deskRec, cliRec],
    now,
    billingDay: 0,
    conversationsById: convMap,
    sourcesByConversationId: new Map([
      [rootUuid, 'desktop'],
      [cliUuid, 'cli'],
    ]),
    snapshotConversationId: cliUuid,
    snapshotConversationTitle: 'CLI Snapshot Title',
  });
  assert.equal(aggAuto.activeSession?.conversationId, rootUuid, 'Recent Desktop chat beats running background CLI');
  assert.equal(aggAuto.activeSessionExplicit, false);
  const cliSession = aggAuto.sessions.find((s) => s.conversationId === cliUuid);
  assert.equal(cliSession?.title, 'CLI Snapshot Title', 'Empty DB title falls back to snapshotConversationTitle');
  assert.equal(cliSession?.sourceLabel, 'task-review', 'CLI session carries live caller sourceLabel');

  // Explicit focusConversationId overrides Desktop preference and marks activeSessionExplicit = true
  const aggExplicit = aggregateUsage({
    records: [deskRec, cliRec],
    now,
    billingDay: 0,
    conversationsById: convMap,
    sourcesByConversationId: new Map([
      [rootUuid, 'desktop'],
      [cliUuid, 'cli'],
    ]),
    focusConversationId: cliUuid,
  });
  assert.equal(aggExplicit.activeSession?.conversationId, cliUuid);
  assert.equal(aggExplicit.activeSessionExplicit, true);

  // CLI-only user (Desktop idle > 2h) still auto-follows running CLI
  const staleDeskRec: TranscriptRecord = { ...deskRec, timestampMs: now.getTime() - 4 * 3600_000 };
  const aggCliOnly = aggregateUsage({
    records: [staleDeskRec, cliRec],
    now,
    billingDay: 0,
    conversationsById: convMap,
    sourcesByConversationId: new Map([
      [rootUuid, 'desktop'],
      [cliUuid, 'cli'],
    ]),
  });
  assert.equal(aggCliOnly.activeSession?.conversationId, cliUuid, 'Running CLI takes focus when Desktop has been idle > 2h');
  assert.equal(aggCliOnly.activeSessionExplicit, false);

  // Regression (Finding 4): Desktop root idle > 2h, but its attached derived/subagent child updated within 2h -> Desktop root still wins over running CLI
  const freshChildRec: TranscriptRecord = {
    conversationId: derivedUuid,
    timestampMs: now.getTime() - 60_000,
    model: 'gemini-4-neon-xhigh',
    inputTokens: 500,
    cacheReadTokens: 4000,
    outputTokens: 150,
  };
  const convMapWithSubtree = new Map(convMap);
  convMapWithSubtree.set(derivedUuid, {
    conversationId: derivedUuid,
    title: '',
    source: 'desktop',
    isRunning: false,
    subagentCount: 0,
    lastModifiedMs: now.getTime() - 60_000,
    nestingDepth: 1,
    parentConversationId: rootUuid,
    agentName: '',
    rootConversationId: rootUuid,
    collaborationMode: 'subagent',
  });
  const aggDesktopSubtree = aggregateUsage({
    records: [staleDeskRec, freshChildRec, cliRec],
    now,
    billingDay: 0,
    conversationsById: convMapWithSubtree,
    sourcesByConversationId: new Map([
      [rootUuid, 'desktop'],
      [derivedUuid, 'desktop'],
      [cliUuid, 'cli'],
    ]),
  });
  assert.equal(
    aggDesktopSubtree.activeSession?.conversationId,
    rootUuid,
    'Desktop root with recently active derived/subagent child (subtreeLastUpdatedAt within 2h) must beat background CLI',
  );

  // 4. End-to-end SQLite test: mirrored CLI row excluded from desktopCount, empty CLI title never overwrites Desktop title,
  //    live CLI caller label attaches, derived type-22 conversation folds under titled parent, and open_usage_dashboard accepts conversationId.
  const sqliteMod = (await import('node:sqlite').catch(() => null)) as {
    DatabaseSync?: new (p: string) => {
      exec(sql: string): void;
      prepare(sql: string): { run(...args: unknown[]): void };
      close(): void;
    };
  } | null;
  if (!sqliteMod?.DatabaseSync) return;

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-focus-title-'));
  try {
    const deskRoot = path.join(tmp, '.gemini', 'antigravity');
    const cliRoot = path.join(tmp, '.gemini', 'antigravity-cli');
    const dataDir = path.join(tmp, 'plugin-data');
    const deskBrain = path.join(deskRoot, 'brain');
    const deskConvs = path.join(deskRoot, 'conversations');
    const cliBrain = path.join(cliRoot, 'brain');
    fs.mkdirSync(path.join(deskBrain, rootUuid, '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(path.join(deskBrain, derivedUuid, '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(path.join(cliBrain, cliUuid, '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(deskConvs, { recursive: true });
    fs.mkdirSync(dataDir, { recursive: true });

    fs.writeFileSync(
      path.join(deskBrain, rootUuid, '.system_generated', 'logs', 'transcript.jsonl'),
      `${JSON.stringify({ created_at: '2026-12-16T06:15:00Z', model: 'gemini-4-neon-xhigh', input_tokens: 1000, cache_read_tokens: 10000, output_tokens: 300 })}\n`,
    );
    fs.writeFileSync(
      path.join(deskBrain, derivedUuid, '.system_generated', 'logs', 'transcript.jsonl'),
      `${JSON.stringify({ created_at: '2026-12-16T06:16:00Z', model: 'gemini-4-neon-xhigh', input_tokens: 500, cache_read_tokens: 8000, output_tokens: 120 })}\n`,
    );
    fs.writeFileSync(
      path.join(cliBrain, cliUuid, '.system_generated', 'logs', 'transcript.jsonl'),
      `${JSON.stringify({ created_at: '2026-12-16T06:19:00Z', model: 'claude-opus-5-5-high', input_tokens: 1000, cache_read_tokens: 5000, output_tokens: 250 })}\n`,
    );

    // Write desktop summary DB (with mirrored CLI row, an empty-parent row to backfill, and an existing-parent row to preserve)
    const emptyParentDerivedUuid = '1c1c1c1c-5555-4555-8555-555555555555';
    const fixedParentUuid = '2d2d2d2d-6666-4666-8666-666666666666';
    const existingParentChildUuid = '3e3e3e3e-7777-4777-8777-777777777777';
    const deskDbPath = path.join(deskRoot, 'conversation_summaries.db');
    const ddb = new sqliteMod.DatabaseSync(deskDbPath);
    ddb.exec(`
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT, status TEXT, killed INTEGER, nesting_depth INTEGER,
        parent_conversation_id TEXT, agent_name TEXT, source TEXT, last_modified_time TEXT
      );
      INSERT INTO conversation_summaries VALUES ('${rootUuid}','Real Desktop Title','CASCADE_RUN_STATUS_IDLE',0,0,'','','','2026-12-16 06:15:00Z');
      INSERT INTO conversation_summaries VALUES ('${fixedParentUuid}','Fixed Parent','CASCADE_RUN_STATUS_IDLE',0,0,'','','','2026-12-16 06:15:00Z');
      INSERT INTO conversation_summaries VALUES ('${emptyParentDerivedUuid}','','CASCADE_RUN_STATUS_IDLE',0,0,'','','','2026-12-16 06:16:00Z');
      INSERT INTO conversation_summaries VALUES ('${existingParentChildUuid}','','CASCADE_RUN_STATUS_IDLE',0,1,'${fixedParentUuid}','','','2026-12-16 06:16:00Z');
      INSERT INTO conversation_summaries VALUES ('${cliUuid}','','CASCADE_RUN_STATUS_RUNNING',0,0,'','','CORTEX_TRAJECTORY_SOURCE_CLI','2026-12-16 06:19:00Z');
    `);
    ddb.close();

    const cliDbPath = path.join(cliRoot, 'conversation_summaries.db');
    const cdb = new sqliteMod.DatabaseSync(cliDbPath);
    cdb.exec(`
      CREATE TABLE conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT, status TEXT, killed INTEGER, nesting_depth INTEGER,
        parent_conversation_id TEXT, agent_name TEXT, source TEXT, last_modified_time TEXT
      );
      INSERT INTO conversation_summaries VALUES ('${rootUuid}','','CASCADE_RUN_STATUS_IDLE',0,0,'','','','2026-12-16 06:16:00Z');
      INSERT INTO conversation_summaries VALUES ('${cliUuid}','','CASCADE_RUN_STATUS_RUNNING',0,0,'','','','2026-12-16 06:19:00Z');
    `);
    cdb.close();

    // Write derived type-22 conversation DB with parent_references pointing to rootUuid
    const derivedDbPath = path.join(deskConvs, `${derivedUuid}.db`);
    const drvDb = new sqliteMod.DatabaseSync(derivedDbPath);
    drvDb.exec(`
      CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
      CREATE TABLE trajectory_meta (trajectory_id TEXT, cascade_id TEXT, trajectory_type INTEGER, source INTEGER);
      CREATE TABLE parent_references (idx INTEGER PRIMARY KEY, data BLOB);
      INSERT INTO trajectory_meta VALUES ('traj-1','${derivedUuid}',22,1);
    `);
    drvDb.prepare('INSERT INTO parent_references (idx, data) VALUES (0, ?)').run(validRefBlob);
    drvDb.close();

    const inspected = await inspectRunningAgents({
      desktopDbCandidates: [deskDbPath],
      cliDbPath,
      now,
      derivedParentByConversationId: new Map([
        [derivedUuid, rootUuid],
        [emptyParentDerivedUuid, rootUuid],
        [existingParentChildUuid, rootUuid],
      ]),
      cliCallerDetector: () => 'task-review',
    });
    assert.equal(inspected.runningAgents.desktopCount, 0, 'Mirrored CLI row must not count in desktopCount');
    assert.equal(inspected.runningAgents.cliCount, 1);
    assert.equal(inspected.conversationsById.get(rootUuid)?.title, 'Real Desktop Title', 'Empty CLI overlap row must never overwrite Desktop title');
    assert.equal(inspected.conversationsById.get(cliUuid)?.title, '', 'Empty CLI title stays empty before display fallback');
    assert.equal(inspected.conversationsById.get(cliUuid)?.sourceLabel, 'task-review');
    // Regression (Finding 1): existing empty-parent row gets backfilled; existing non-empty parent is preserved
    assert.equal(
      inspected.conversationsById.get(emptyParentDerivedUuid)?.parentConversationId,
      rootUuid,
      'Existing DB row with empty parent_conversation_id must be backfilled from derived parent',
    );
    assert.equal(inspected.conversationsById.get(emptyParentDerivedUuid)?.nestingDepth, 1);
    assert.equal(
      inspected.conversationsById.get(existingParentChildUuid)?.parentConversationId,
      fixedParentUuid,
      'Existing DB row with non-empty parent_conversation_id must be preserved over derived parent',
    );

    const engine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir: tmp,
      dataDir,
      env: {
        AUM_SNAPSHOT_PATH: path.join(tmp, 'no-snap.json'),
      },
    });
    const payload = await engine.buildPayload({ viewMode: 'dashboard', selectedPeriod: 'today', now });
    assert.equal(payload.activeSession?.conversationId, rootUuid);
    assert.equal(payload.activeSession?.title, 'Real Desktop Title');
    assert.equal(payload.activeSessionExplicit, undefined);
    // Derived type-22 conversation must be folded under rootUuid rather than floating as nameless top-level row
    assert.equal(payload.sessions.some((s) => s.conversationId === derivedUuid), false);
    const rootSess = payload.sessions.find((s) => s.conversationId === rootUuid);
    assert.equal(rootSess?.childSessions?.some((c) => c.conversationId === derivedUuid), true);

    const pinned = await engine.buildPayload({
      viewMode: 'dashboard',
      selectedPeriod: 'today',
      conversationId: cliUuid,
      now,
    });
    assert.equal(pinned.activeSession?.conversationId, cliUuid);
    assert.equal(pinned.activeSessionExplicit, true);
    engine.close();

    // Verify open_usage_dashboard tool schema accepts optional conversationId
    const { server } = createUsageMonitorServer({
      pathOptions: { platform: 'darwin', homeDir: tmp, dataDir },
    });
    assert.ok(server);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
