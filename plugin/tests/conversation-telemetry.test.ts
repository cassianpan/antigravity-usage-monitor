import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { aggregateUsage } from '../src/core/aggregator.ts';
import {
  ConversationTelemetryReader,
  loadNodeSqliteSync,
  type SqliteDatabaseSyncCtor,
} from '../src/core/conversationTelemetry.ts';
import { UsageMonitorEngine } from '../src/core/engine.ts';
import { UsageLedger } from '../src/core/ledger.ts';
import { resolvePaths } from '../src/core/paths.ts';
import { TranscriptIndex } from '../src/core/transcript.ts';

function encodeVarint(value: number | bigint): Buffer {
  let v = BigInt.asUintN(64, BigInt(value));
  const bytes: number[] = [];
  while (true) {
    let b = Number(v & 0x7fn);
    v >>= 7n;
    if (v !== 0n) {
      bytes.push(b | 0x80);
    } else {
      bytes.push(b);
      break;
    }
  }
  return Buffer.from(bytes);
}

function pbFieldVarint(field: number, value: number | bigint): Buffer {
  return Buffer.concat([encodeVarint((BigInt(field) << 3n) | 0n), encodeVarint(value)]);
}

function pbFieldBytes(field: number, payload: Buffer): Buffer {
  return Buffer.concat([
    encodeVarint((BigInt(field) << 3n) | 2n),
    encodeVarint(payload.length),
    payload,
  ]);
}

function pbDurationMs(ms: number): Buffer {
  const sec = Math.floor(ms / 1000);
  const nanos = Math.round((ms % 1000) * 1_000_000);
  const parts: Buffer[] = [];
  if (sec > 0) parts.push(pbFieldVarint(1, sec));
  if (nanos > 0) parts.push(pbFieldVarint(2, nanos));
  return Buffer.concat(parts);
}

function syntheticGenBlob(opts: {
  modelEnum?: number | null;
  modelName19?: string | null;
  modelName21?: string | null;
  executionModelEnum?: number | null;
  input: number;
  cache: number;
  output: number;
  thinking?: number;
  ttftMs?: number;
  streamingMs?: number;
}): Buffer {
  const usageParts: Buffer[] = [];
  if (opts.input > 0) usageParts.push(pbFieldVarint(2, opts.input));
  if (opts.output > 0) usageParts.push(pbFieldVarint(3, opts.output));
  if (opts.cache > 0) usageParts.push(pbFieldVarint(5, opts.cache));
  if ((opts.thinking ?? 0) > 0) usageParts.push(pbFieldVarint(9, opts.thinking!));

  const chatParts: Buffer[] = [];
  if (opts.modelEnum) chatParts.push(pbFieldVarint(3, opts.modelEnum));
  chatParts.push(pbFieldBytes(4, Buffer.concat(usageParts)));
  if (opts.ttftMs !== undefined) chatParts.push(pbFieldBytes(11, pbDurationMs(opts.ttftMs)));
  if (opts.streamingMs !== undefined) chatParts.push(pbFieldBytes(12, pbDurationMs(opts.streamingMs)));
  if (opts.modelName19) chatParts.push(pbFieldBytes(19, Buffer.from(opts.modelName19, 'utf8')));
  if (opts.modelName21) chatParts.push(pbFieldBytes(21, Buffer.from(opts.modelName21, 'utf8')));

  const genParts: Buffer[] = [pbFieldBytes(1, Buffer.concat(chatParts))];
  if (opts.executionModelEnum) {
    const planExec = pbFieldVarint(1, opts.executionModelEnum);
    const plannerConfig = pbFieldBytes(60, planExec);
    genParts.push(pbFieldBytes(3, plannerConfig));
  }
  return Buffer.concat(genParts);
}

function writeSyntheticConvDb(
  DatabaseSync: SqliteDatabaseSyncCtor,
  dbPath: string,
  blobs: Buffer[],
  walMode = false,
): void {
  fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  try {
    if (walMode) {
      db.exec('PRAGMA journal_mode=WAL;');
    }
    db.exec('CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);');
    const stmt = db.prepare('INSERT OR REPLACE INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);');
    blobs.forEach((blob, idx) => {
      stmt.run(idx, blob, blob.length);
    });
  } finally {
    db.close();
  }
}

function writeTranscript(brainDir: string, cid: string, lines: string[]): void {
  const dir = path.join(brainDir, cid, '.system_generated', 'logs');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'transcript.jsonl'), `${lines.join('\n')}\n`, 'utf8');
}

test('T3: node:sqlite loads in Node 22+ and enriches thinkingTokens, Orchestrator split pricing, Gemini denominator, and closed WAL DB', () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync, 'Test environment must load real node:sqlite (Node 22.13+)');

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-plugin-conv-'));
  try {
    const brainDir = path.join(tmp, 'brain');
    const convDir = path.join(tmp, 'conversations');
    const ledgerPath = path.join(tmp, 'ledger.json');

    // Non-Orchestrator Level 3 must keep original transcript model string even if DB uses display name
    writeTranscript(brainDir, 'conv-non-orch', [
      JSON.stringify({
        created_at: '2026-12-02T02:55:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 2000,
        cache_read_tokens: 20000,
        output_tokens: 1000,
      }),
    ]);
    writeSyntheticConvDb(
      DatabaseSync,
      path.join(convDir, 'conv-non-orch.db'),
      [
        syntheticGenBlob({
          modelEnum: 1532,
          modelName19: 'gemini-4-neon',
          modelName21: 'Gemini 4 Neon (High)',
          input: 2000,
          cache: 20000,
          output: 1000,
          thinking: 400,
          ttftMs: 1200,
          streamingMs: 5000,
        }),
      ],
      true, // WAL mode, closed cleanly so -wal/-shm are removed -> exercises immutable=1 path
    );

    // Orchestrator split pricing & protection
    writeTranscript(brainDir, 'conv-orch', [
      JSON.stringify({
        created_at: '2026-12-02T02:56:00Z',
        model: 'Orchestrator (Neon)',
        input_tokens: 1_000_000,
        cache_read_tokens: 0,
        output_tokens: 0,
      }),
      JSON.stringify({
        created_at: '2026-12-02T02:56:20Z',
        model: 'Orchestrator (Neon)',
        input_tokens: 1_000_000,
        cache_read_tokens: 0,
        output_tokens: 0,
      }),
      JSON.stringify({
        created_at: '2026-12-02T02:56:40Z',
        model: 'Orchestrator (Neon)',
        input_tokens: 100_000,
        cache_read_tokens: 0,
        output_tokens: 1000,
      }),
      JSON.stringify({
        created_at: '2026-12-02T02:57:00Z',
        model: 'Orchestrator',
        input_tokens: 50_000,
        cache_read_tokens: 0,
        output_tokens: 500,
      }),
    ]);
    writeSyntheticConvDb(DatabaseSync, path.join(convDir, 'conv-orch.db'), [
      syntheticGenBlob({
        modelEnum: 1525,
        executionModelEnum: 1525,
        input: 1_000_000,
        cache: 0,
        output: 0,
      }),
      syntheticGenBlob({
        modelEnum: 1402,
        modelName19: 'claude-opus-5-5',
        modelName21: 'Claude Opus 5.5 (High)',
        executionModelEnum: 1402,
        input: 1_000_000,
        cache: 0,
        output: 0,
      }),
      syntheticGenBlob({
        modelEnum: 99999,
        modelName19: 'mystery-future',
        modelName21: 'Mystery Future',
        input: 100_000,
        cache: 0,
        output: 1000,
        thinking: 1200, // invalid > output -> dropped
      }),
      syntheticGenBlob({
        modelEnum: 99998,
        modelName19: 'Orchestrator',
        modelName21: 'Orchestrator',
        input: 50_000,
        cache: 0,
        output: 500,
        thinking: 200,
      }),
    ]);

    const reader = new ConversationTelemetryReader(convDir, DatabaseSync);
    const ledger = new UsageLedger(ledgerPath);
    const index = new TranscriptIndex(brainDir, ledger, reader);
    const scan = index.refresh({ now: new Date('2026-12-02T03:00:00Z') });
    ledger.flush(new Date('2026-12-02T03:00:00Z'));

    const nonOrch = scan.records.find((r) => r.conversationId === 'conv-non-orch');
    assert.equal(nonOrch?.model, 'gemini-4-neon-high');
    assert.equal(nonOrch?.thinkingTokens, 400);

    const orch = scan.records
      .filter((r) => r.conversationId === 'conv-orch')
      .sort((a, b) => a.timestampMs - b.timestampMs);
    assert.equal(orch.length, 4);
    assert.equal(orch[0].model, 'Gemini 4 Hydrogen (High)');
    assert.equal(orch[1].model, 'Claude Opus 5.5 (High)');
    assert.equal(orch[2].model, 'Orchestrator (Neon)');
    assert.equal(orch[2].thinkingTokens, undefined);
    assert.equal(orch[3].model, 'Orchestrator');
    assert.equal(orch[3].thinkingTokens, 200);

    const agg = aggregateUsage({
      records: orch,
      now: new Date('2026-12-02T03:00:00Z'),
      billingDay: 0,
    });
    assert.ok(Math.abs((agg.periods.today.geminiCostUSD ?? 0) - (1.5 + 0.3 + 0.015)) < 1e-6);
    assert.equal(agg.periods.today.geminiUncachedInputTokens, 1_100_000);
    assert.deepEqual(agg.periods.today.unpricedModels, ['Orchestrator']);
    assert.equal(agg.periods.today.thinkingTokens, 200);
    assert.equal(agg.sessions[0].thinkingTokens, 200);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('T3: monotonic ledger merge, short-scan truncation guard, corrupt optional fields drop, legacy Swift import, late DB trigger, and null-sqlite fallback', async () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync);

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-plugin-ledger-'));
  try {
    const brainDir = path.join(tmp, 'brain');
    const convDir = path.join(tmp, 'conversations');
    const pluginLedgerPath = path.join(tmp, 'plugin-ledger.json');
    const swiftLegacyLedgerPath = path.join(tmp, 'swift-ledger.json');

    // 1) Corrupt optional fields (k > o, negative f, zero s) must drop only those fields and keep base entry
    fs.writeFileSync(
      swiftLegacyLedgerPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-02T03:00:00Z',
        conversations: {
          'conv-corrupt-opt': [
            { t: 1796179823, m: 'gemini-4-neon-high', i: 100, c: 200, o: 50, k: 999, f: -5, s: 0 },
          ],
          'conv-from-swift': [
            { t: 1796179823, m: 'Gemini 4 Hydrogen (High)', i: 1000, c: 5000, o: 400, k: 180, f: 900, s: 3200 },
          ],
        },
      }),
      'utf8',
    );

    // Pre-seed plugin ledger with unenriched Orchestrator entry for conv-from-swift
    fs.writeFileSync(
      pluginLedgerPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-02T02:59:00Z',
        conversations: {
          'conv-from-swift': [
            { t: 1796179823, m: 'Orchestrator (Neon)', i: 1000, c: 5000, o: 400 },
          ],
        },
      }),
      'utf8',
    );

    const ledger = new UsageLedger(pluginLedgerPath, swiftLegacyLedgerPath);
    const merged = ledger.mergeAndPersist({}, { now: new Date('2026-12-02T03:01:00Z'), forceFlush: true });
    const corruptRec = merged.records.find((r) => r.conversationId === 'conv-corrupt-opt');
    assert.ok(corruptRec, 'Base entry must survive invalid optional k/f/s');
    assert.equal(corruptRec.outputTokens, 50);
    assert.equal(corruptRec.thinkingTokens, undefined);

    const imported = merged.records.find((r) => r.conversationId === 'conv-from-swift');
    assert.equal(imported?.model, 'Gemini 4 Hydrogen (High)', 'Plugin must adopt Swift resolved model');
    assert.equal(imported?.thinkingTokens, 180, 'Plugin must adopt Swift k field');
    assert.equal(imported?.streamingMs, 3200, 'Plugin must adopt Swift s field');

    // 2) Growth + missing DB must NOT downgrade existing k/f/s, and short scan with differing k must NOT truncate tail
    const l1 = JSON.stringify({ created_at: '2026-12-02T02:50:23Z', model: 'gemini-4-neon-high', input_tokens: 1000, cache_read_tokens: 5000, output_tokens: 400 });
    const l2 = JSON.stringify({ created_at: '2026-12-02T02:51:00Z', model: 'gemini-4-neon-high', input_tokens: 1200, cache_read_tokens: 6000, output_tokens: 600 });
    writeTranscript(brainDir, 'conv-grow', [l1]);
    writeSyntheticConvDb(DatabaseSync, path.join(convDir, 'conv-grow.db'), [
      syntheticGenBlob({ input: 1000, cache: 5000, output: 400, thinking: 150, ttftMs: 700, streamingMs: 2500 }),
    ]);

    const growLedger = new UsageLedger(path.join(tmp, 'grow-ledger.json'));
    const idx1 = new TranscriptIndex(brainDir, growLedger, new ConversationTelemetryReader(convDir, DatabaseSync));
    const g1 = idx1.refresh({ now: new Date('2026-12-02T02:52:00Z') });
    growLedger.flush();
    assert.equal(g1.records[0].thinkingTokens, 150);

    fs.rmSync(path.join(convDir, 'conv-grow.db'));
    writeTranscript(brainDir, 'conv-grow', [l1, l2]);
    const idx2 = new TranscriptIndex(brainDir, new UsageLedger(path.join(tmp, 'grow-ledger.json')), new ConversationTelemetryReader(convDir, DatabaseSync));
    const g2 = idx2.refresh({ now: new Date('2026-12-02T02:53:00Z') });
    assert.equal(g2.records.length, 2);
    assert.equal(g2.records[0].thinkingTokens, 150, 'Growth without DB must not downgrade row 0');

    // Short scan back to 1 line without k must not truncate row 1
    writeTranscript(brainDir, 'conv-grow', [l1]);
    const idx3 = new TranscriptIndex(brainDir, new UsageLedger(path.join(tmp, 'grow-ledger.json')), new ConversationTelemetryReader(convDir, DatabaseSync));
    const g3 = idx3.refresh({ now: new Date('2026-12-02T02:54:00Z') });
    assert.equal(g3.records.length, 2, 'Short scan must not truncate persisted tail');
    assert.equal(g3.records[0].thinkingTokens, 150);

    // 3) Late DB arrival triggers re-enrichment when transcript metadata is unchanged
    writeTranscript(brainDir, 'conv-late', [l1]);
    const lateIdx = new TranscriptIndex(brainDir, new UsageLedger(path.join(tmp, 'late-ledger.json')), new ConversationTelemetryReader(convDir, DatabaseSync));
    const lr1 = lateIdx.refresh({ now: new Date('2026-12-02T02:55:00Z') });
    assert.equal(lr1.records.find((r) => r.conversationId === 'conv-late')?.thinkingTokens, undefined);
    writeSyntheticConvDb(DatabaseSync, path.join(convDir, 'conv-late.db'), [
      syntheticGenBlob({ input: 1000, cache: 5000, output: 400, thinking: 175 }),
    ]);
    const lr2 = lateIdx.refresh({ now: new Date('2026-12-02T02:56:00Z') });
    assert.equal(lr2.records.find((r) => r.conversationId === 'conv-late')?.thinkingTokens, 175);

    // 4) Null sqlite degrades safely with identical baseline tokens & cost
    const baselineIndex = new TranscriptIndex(brainDir, null, new ConversationTelemetryReader(convDir, null));
    const baseScan = baselineIndex.refresh({ now: new Date('2026-12-02T02:56:00Z') });
    assert.ok(baseScan.records.length >= 2);
    assert.equal(baseScan.records.every((r) => r.thinkingTokens === undefined), true);

    // 5) Engine builds payload end-to-end with conversationsDir
    const engine = new UsageMonitorEngine({
      homeDir: tmp,
      dataDir: path.join(tmp, 'plugin-data'),
      env: {
        AUM_BRAIN_DIR: brainDir,
        AUM_CONVERSATIONS_DIR: convDir,
      },
    });
    const payload = await engine.buildPayload({
      viewMode: 'dashboard',
      selectedPeriod: 'today',
      now: new Date('2026-12-02T03:00:00Z'),
    });
    assert.ok((payload.periods.today.thinkingTokens ?? 0) >= 175);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('T3 Hardening: untrusted DB modelName rejected (never persisted), and persistent transientFailure backs off after 3 attempts until signature changes', () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync);

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-plugin-hardening-'));
  try {
    const brainDir = path.join(tmp, 'brain');
    const convDir = path.join(tmp, 'conversations');
    const ledgerPath = path.join(tmp, 'hardening-ledger.json');

    writeTranscript(brainDir, 'conv-untrusted', [
      JSON.stringify({ created_at: '2026-12-02T02:50:00Z', model: 'Orchestrator', input_tokens: 1000, cache_read_tokens: 0, output_tokens: 200 }),
      JSON.stringify({ created_at: '2026-12-02T02:52:00Z', model: 'Orchestrator', input_tokens: 1200, cache_read_tokens: 0, output_tokens: 200 }),
    ]);
    writeSyntheticConvDb(DatabaseSync, path.join(convDir, 'conv-untrusted.db'), [
      syntheticGenBlob({ modelEnum: null, modelName21: 'SECRET_PROMPT_TEXT\nLINE2', input: 1000, cache: 0, output: 200, thinking: 50 }),
      syntheticGenBlob({ modelEnum: 1525, modelName21: 'user prompt /path/secret', input: 1200, cache: 0, output: 200, thinking: 50 }),
    ]);
    writeTranscript(brainDir, 'conv-untrusted-unknown', [
      JSON.stringify({ created_at: '2026-12-02T02:51:00Z', model: 'unknown', input_tokens: 1100, cache_read_tokens: 0, output_tokens: 200 }),
    ]);
    writeSyntheticConvDb(DatabaseSync, path.join(convDir, 'conv-untrusted-unknown.db'), [
      syntheticGenBlob({ modelEnum: null, modelName21: 'a'.repeat(80), input: 1100, cache: 0, output: 200, thinking: 50 }),
    ]);

    const ledger = new UsageLedger(ledgerPath);
    const idx = new TranscriptIndex(brainDir, ledger, new ConversationTelemetryReader(convDir, DatabaseSync));
    const scan = idx.refresh({ now: new Date('2026-12-02T03:00:00Z') });
    ledger.flush(new Date('2026-12-02T03:00:00Z'));

    const recs = scan.records
      .filter((r) => r.conversationId === 'conv-untrusted')
      .sort((a, b) => a.timestampMs - b.timestampMs);
    const uRec = scan.records.find((r) => r.conversationId === 'conv-untrusted-unknown');
    assert.equal(recs.length, 2);
    assert.equal(recs[0].model, 'Orchestrator');
    assert.equal(uRec?.model, 'unknown');
    assert.equal(recs[1].model, 'Gemini 4 Hydrogen (High)');

    const persisted = fs.readFileSync(ledgerPath, 'utf8');
    assert.ok(!persisted.includes('SECRET_PROMPT_TEXT'));
    assert.ok(!persisted.includes('/path/secret'));

    // Persistent transientFailure backoff & recovery when DB signature changes
    writeTranscript(brainDir, 'conv-backoff', [
      JSON.stringify({ created_at: '2026-12-02T02:50:00Z', model: 'gemini-4-neon-high', input_tokens: 700, cache_read_tokens: 0, output_tokens: 100 }),
    ]);
    const brokenDbPath = path.join(convDir, 'conv-backoff.db');
    fs.writeFileSync(brokenDbPath, 'NOT_A_VALID_SQLITE_DB', 'utf8');

    let readAttempts = 0;
    const baseReader = new ConversationTelemetryReader(convDir, DatabaseSync);
    const spyReader = Object.assign(Object.create(ConversationTelemetryReader.prototype), baseReader, {
      readGenMetadata(cid: string) {
        if (cid === 'conv-backoff') readAttempts += 1;
        return baseReader.readGenMetadata(cid);
      },
    }) as ConversationTelemetryReader;

    const bIdx = new TranscriptIndex(brainDir, null, spyReader);
    for (let i = 0; i < 6; i += 1) {
      bIdx.refresh({ now: new Date('2026-12-02T03:00:00Z') });
    }
    assert.equal(readAttempts, 3, 'Persistent transientFailure must back off after 3 consecutive failures on the same signature');

    // Replacing the broken DB with a valid DB changes signature -> resets backoff and enriches immediately
    fs.rmSync(brokenDbPath);
    writeSyntheticConvDb(DatabaseSync, brokenDbPath, [
      syntheticGenBlob({ input: 700, cache: 0, output: 100, thinking: 35 }),
    ]);
    const recovered = bIdx.refresh({ now: new Date('2026-12-02T03:01:00Z') });
    assert.equal(readAttempts, 4);
    assert.equal(recovered.records.find((r) => r.conversationId === 'conv-backoff')?.thinkingTokens, 35);

    // Extreme t (1e306) and above-24h f/s (5e18) must match Swift sanitization rules
    const extremeLedgerPath = path.join(tmp, 'extreme-ledger.json');
    fs.writeFileSync(
      extremeLedgerPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-02T03:00:00Z',
        conversations: {
          'conv-extreme': [
            { t: 1e306, m: 'gemini-4-neon-high', i: 100, c: 200, o: 50, f: 5000000000000000000, s: 5000000000000000000 },
          ],
        },
      }),
      'utf8',
    );
    const extremeLedger = new UsageLedger(extremeLedgerPath, null);
    const extremeRecords = extremeLedger.mergeAndPersist({}).records;
    assert.equal(extremeRecords.length, 1);
    assert.equal(extremeRecords[0].timestampMs, 0);
    assert.equal(extremeRecords[0].ttftMs, undefined);
    assert.equal(extremeRecords[0].streamingMs, undefined);

    // resolvePaths aligns with Swift: custom AUM_BRAIN_DIR isolates from host conversationsDir unless AUM_CONVERSATIONS_DIR is explicitly set
    const defaultResolved = resolvePaths({ platform: 'darwin', homeDir: '/Users/tester', env: {} });
    assert.equal(defaultResolved.conversationsDir, '/Users/tester/.gemini/antigravity/conversations');
    const isolatedResolved = resolvePaths({
      platform: 'darwin',
      homeDir: '/Users/tester',
      env: { AUM_BRAIN_DIR: '/tmp/custom-brain' },
    });
    assert.equal(isolatedResolved.conversationsDir, null);
    const explicitResolved = resolvePaths({
      platform: 'darwin',
      homeDir: '/Users/tester',
      env: { AUM_BRAIN_DIR: '/tmp/custom-brain', AUM_CONVERSATIONS_DIR: '/tmp/custom-convs' },
    });
    assert.equal(explicitResolved.conversationsDir, '/tmp/custom-convs');

    // syncFromLegacyReadOnly must NOT overwrite a longer/equal plugin history when legacy diverges (non-prefix)
    const pluginLedgerPath = path.join(tmp, 'diverge-plugin-ledger.json');
    const legacyLedgerPath = path.join(tmp, 'diverge-legacy-ledger.json');
    fs.writeFileSync(
      pluginLedgerPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-02T03:00:00Z',
        conversations: {
          'conv-deleted': [
            { t: 1796179800, m: 'gemini-4-neon-high', i: 1000, c: 2000, o: 300, k: 120 },
            { t: 1796179860, m: 'gemini-4-neon-high', i: 1200, c: 3000, o: 400, k: 150 },
          ],
        },
      }),
      'utf8',
    );
    fs.writeFileSync(
      legacyLedgerPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-02T03:05:00Z',
        conversations: {
          'conv-deleted': [
            // Diverged identity (different i=999) and shorter length (1 < 2)
            { t: 1796179800, m: 'gemini-4-neon-high', i: 999, c: 2000, o: 300 },
          ],
        },
      }),
      'utf8',
    );
    const divergeLedger = new UsageLedger(pluginLedgerPath, legacyLedgerPath);
    const divergeResult = divergeLedger.mergeAndPersist({});
    assert.equal(divergeResult.records.length, 2, 'Diverged shorter legacy must not overwrite deleted plugin history');
    assert.equal(divergeResult.records[0].inputTokens, 1000);
    assert.equal(divergeResult.records[0].thinkingTokens, 120);
    assert.equal(divergeResult.records[1].outputTokens, 400);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('Multi-source desktop + CLI scanning pairs telemetry DBs, isolates custom env, and tags session sources', async () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync, 'node:sqlite DatabaseSync must be available');

  // 1) resolvePaths default dual-source vs custom AUM_BRAIN_DIR isolation
  const defaultResolved = resolvePaths({ platform: 'darwin', homeDir: '/Users/tester', env: {} });
  assert.equal(defaultResolved.cliBrainDir, '/Users/tester/.gemini/antigravity-cli/brain');
  assert.equal(defaultResolved.cliConversationsDir, '/Users/tester/.gemini/antigravity-cli/conversations');
  assert.equal(defaultResolved.transcriptSources.length, 2);
  assert.deepEqual(
    defaultResolved.transcriptSources.map((s) => s.source),
    ['desktop', 'cli'],
  );

  const customOnly = resolvePaths({
    platform: 'darwin',
    homeDir: '/Users/tester',
    env: { AUM_BRAIN_DIR: '/tmp/custom-brain' },
  });
  assert.equal(customOnly.cliBrainDir, null);
  assert.equal(customOnly.cliConversationsDir, null);
  assert.equal(customOnly.transcriptSources.length, 1);

  const customDual = resolvePaths({
    platform: 'darwin',
    homeDir: '/Users/tester',
    env: {
      AUM_BRAIN_DIR: '/tmp/custom-brain',
      AUM_CONVERSATIONS_DIR: '/tmp/custom-convs',
      AUM_CLI_BRAIN_DIR: '/tmp/custom-cli-brain',
      AUM_CLI_CONVERSATIONS_DIR: '/tmp/custom-cli-convs',
    },
  });
  assert.equal(customDual.transcriptSources.length, 2);
  assert.equal(customDual.transcriptSources[1].brainDir, '/tmp/custom-cli-brain');
  assert.equal(customDual.transcriptSources[1].conversationsDir, '/tmp/custom-cli-convs');

  // 2) End-to-end UsageMonitorEngine scans both desktop & CLI sources, enriches each from its paired DB, and tags source
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-dual-source-'));
  try {
    const desktopBrain = path.join(tmp, 'desktop-brain');
    const desktopConvs = path.join(tmp, 'desktop-convs');
    const cliBrain = path.join(tmp, 'cli-brain');
    const cliConvs = path.join(tmp, 'cli-convs');

    writeTranscript(desktopBrain, 'conv-desktop-1', [
      JSON.stringify({
        created_at: '2026-12-02T03:10:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 1200,
        cache_read_tokens: 4000,
        output_tokens: 200,
      }),
    ]);
    writeSyntheticConvDb(DatabaseSync, path.join(desktopConvs, 'conv-desktop-1.db'), [
      syntheticGenBlob({
        input: 1200,
        cache: 4000,
        output: 200,
        thinking: 60,
        ttftMs: 500,
        streamingMs: 2000,
      }),
    ]);

    writeTranscript(cliBrain, 'conv-cli-1', [
      JSON.stringify({
        created_at: '2026-12-02T03:11:00Z',
        model: 'Orchestrator (Neon)',
        input_tokens: 2500,
        cache_read_tokens: 9000,
        output_tokens: 400,
      }),
    ]);
    writeSyntheticConvDb(DatabaseSync, path.join(cliConvs, 'conv-cli-1.db'), [
      syntheticGenBlob({
        modelEnum: 1532,
        modelName21: 'Gemini 4 Neon (High)',
        input: 2500,
        cache: 9000,
        output: 400,
        thinking: 150,
        ttftMs: 800,
        streamingMs: 3200,
      }),
    ]);

    // Duplicate conversationId across both sources: longer list wins deterministically
    writeTranscript(desktopBrain, 'conv-dup-1', [
      JSON.stringify({
        created_at: '2026-12-02T03:12:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 100,
        cache_read_tokens: 0,
        output_tokens: 20,
      }),
    ]);
    writeTranscript(cliBrain, 'conv-dup-1', [
      JSON.stringify({
        created_at: '2026-12-02T03:12:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 100,
        cache_read_tokens: 0,
        output_tokens: 20,
      }),
      JSON.stringify({
        created_at: '2026-12-02T03:12:30Z',
        model: 'gemini-4-neon-high',
        input_tokens: 200,
        cache_read_tokens: 0,
        output_tokens: 40,
      }),
    ]);

    const engine = new UsageMonitorEngine({
      platform: 'linux',
      dataDir: path.join(tmp, 'data'),
      env: {
        AUM_BRAIN_DIR: desktopBrain,
        AUM_CONVERSATIONS_DIR: desktopConvs,
        AUM_CLI_BRAIN_DIR: cliBrain,
        AUM_CLI_CONVERSATIONS_DIR: cliConvs,
        AUM_SNAPSHOT_PATH: path.join(tmp, 'missing-snapshot.json'),
        AUM_DESKTOP_DB_PATH: path.join(tmp, 'missing-desktop.db'),
        AUM_CLI_DB_PATH: path.join(tmp, 'missing-cli.db'),
        AUM_DESKTOP_LOG_PATH: path.join(tmp, 'missing.log'),
        AUM_CLI_LOG_DIR: path.join(tmp, 'missing-cli-logs'),
      },
    });

    const payload = await engine.buildPayload({
      viewMode: 'dashboard',
      selectedPeriod: 'today',
      now: new Date('2026-12-02T03:15:00Z'),
    });

    assert.equal(payload.sessions.length, 3);
    const desktopSession = payload.sessions.find((s) => s.conversationId === 'conv-desktop-1');
    const cliSession = payload.sessions.find((s) => s.conversationId === 'conv-cli-1');
    const dupSession = payload.sessions.find((s) => s.conversationId === 'conv-dup-1');

    assert.ok(desktopSession);
    assert.equal(desktopSession.source, 'desktop');
    assert.equal(desktopSession.thinkingTokens, 60);

    assert.ok(cliSession);
    assert.equal(cliSession.source, 'cli');
    assert.equal(cliSession.primaryModel, 'Gemini 4 Neon (High)');
    assert.equal(cliSession.thinkingTokens, 150);

    assert.ok(dupSession);
    assert.equal(dupSession.turnCount, 2);
    assert.equal(dupSession.source, 'cli');

    // Missing CLI directory must not wipe desktop cursors
    const partialIndex = new TranscriptIndex([
      {
        source: 'desktop',
        brainDir: desktopBrain,
        telemetryReader: new ConversationTelemetryReader(desktopConvs, DatabaseSync),
      },
      {
        source: 'cli',
        brainDir: path.join(tmp, 'nonexistent-cli-brain'),
        telemetryReader: null,
      },
    ]);
    const partialScan = partialIndex.refresh({ now: new Date('2026-12-02T03:15:00Z') });
    assert.equal(partialScan.conversationCount, 2);
    assert.equal(partialScan.sourcesByConversationId?.get('conv-desktop-1'), 'desktop');
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});
