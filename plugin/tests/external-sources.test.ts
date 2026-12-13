import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { UsageMonitorEngine } from '../src/core/engine.ts';
import { loadNodeSqliteSync, type SqliteDatabaseSyncCtor } from '../src/core/conversationTelemetry.ts';
import { parseExtraDataDirEnv, resolveExtraSources, resolvePaths } from '../src/core/paths.ts';
import { inspectRunningAgents } from '../src/core/runningAgents.ts';

function encodeVarint(value: number | bigint): Buffer {
  let v = BigInt.asUintN(64, BigInt(value));
  const bytes: number[] = [];
  while (true) {
    const b = Number(v & 0x7fn);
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

function writeSyntheticConvDb(
  DatabaseSync: SqliteDatabaseSyncCtor,
  dbPath: string,
  opts: {
    input: number;
    cache: number;
    output: number;
    thinking?: number;
    ttftMs?: number;
    streamingMs?: number;
  },
): void {
  const usageParts: Buffer[] = [];
  if (opts.input > 0) usageParts.push(pbFieldVarint(2, opts.input));
  if (opts.output > 0) usageParts.push(pbFieldVarint(3, opts.output));
  if (opts.cache > 0) usageParts.push(pbFieldVarint(5, opts.cache));
  if ((opts.thinking ?? 0) > 0) usageParts.push(pbFieldVarint(9, opts.thinking!));

  const chatParts: Buffer[] = [pbFieldBytes(4, Buffer.concat(usageParts))];
  if (opts.ttftMs !== undefined) chatParts.push(pbFieldBytes(11, pbDurationMs(opts.ttftMs)));
  if (opts.streamingMs !== undefined) chatParts.push(pbFieldBytes(12, pbDurationMs(opts.streamingMs)));
  const blob = pbFieldBytes(1, Buffer.concat(chatParts));

  fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  try {
    db.exec('CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);');
    db.prepare('INSERT OR REPLACE INTO gen_metadata (idx, data, size) VALUES (?, ?, ?);').run(
      0,
      blob,
      blob.length,
    );
  } finally {
    db.close();
  }
}

function writeSummaryDb(
  DatabaseSync: SqliteDatabaseSyncCtor,
  dbPath: string,
  rows: Array<{ id: string; title: string; status: string; lastModifiedMs: number }>,
): void {
  fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  try {
    db.exec(`
      CREATE TABLE IF NOT EXISTS conversation_summaries (
        conversation_id TEXT PRIMARY KEY,
        title TEXT,
        status TEXT,
        killed INTEGER,
        nesting_depth INTEGER,
        parent_conversation_id TEXT,
        last_modified_time INTEGER
      );
    `);
    const stmt = db.prepare(`
      INSERT OR REPLACE INTO conversation_summaries
        (conversation_id, title, status, killed, nesting_depth, parent_conversation_id, last_modified_time)
      VALUES (?, ?, ?, 0, 0, '', ?);
    `);
    for (const row of rows) {
      stmt.run(row.id, row.title, row.status, row.lastModifiedMs);
    }
  } finally {
    db.close();
  }
}

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('parseExtraDataDirEnv and resolvePaths handle Windows drive/UNC/case dedupe and AUM_BRAIN_DIR isolation', () => {
  // Windows path rules: semicolon delimiter, drive letters, UNC, spaces, case-insensitive dedupe
  const winExtra = parseExtraDataDirEnv(
    'C:\\Users\\Alice Smith\\.t3\\userdata\\providers\\antigravity\\h1\\antigravity-acp;c:\\users\\alice smith\\.t3\\userdata\\providers\\antigravity\\h1\\antigravity-acp;\\\\NAS\\share\\agy data',
    {
      platform: 'win32',
      homeDir: 'C:\\Users\\Alice Smith',
    },
  );
  assert.equal(winExtra.length, 2);
  assert.equal(winExtra[0].label, 'T3 Code');
  assert.equal(winExtra[1].rootPath, '\\\\NAS\\share\\agy data');
  assert.equal(winExtra[1].label, 'agy data');

  // AUM_BRAIN_DIR custom isolation skips host shared sources config unless explicitly provided via AUM_EXTRA_DATA_DIRS
  const isolated = resolvePaths({
    platform: 'darwin',
    homeDir: '/Users/alice',
    env: {
      AUM_BRAIN_DIR: '/tmp/custom-brain',
    },
  });
  assert.deepEqual(isolated.sourcesConfigCandidates, []);

  // Explicit AUM_EXTRA_DATA_DIRS still applies even when AUM_BRAIN_DIR is set (explicit env authorization)
  const isolatedWithEnv = resolvePaths({
    platform: 'darwin',
    homeDir: '/Users/alice',
    env: {
      AUM_BRAIN_DIR: '/tmp/custom-brain',
      AUM_EXTRA_DATA_DIRS: '/tmp/custom-acp-data',
    },
  });
  assert.equal(isolatedWithEnv.extraDataDirsEnvRaw, '/tmp/custom-acp-data');
});

test('UsageMonitorEngine hot-reloads usage-monitor-sources-v1.json, excludes pending/disabled, overrides via AUM_EXTRA_DATA_DIRS, and blocks intermediate symlinks', async () => {
  const root = makeTempDir('aum-plugin-ext-');
  try {
    const homeDir = path.join(root, 'home');
    const dataDir = path.join(root, 'plugin-data');
    const legacyMacDir = path.join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor');
    const desktopBrain = path.join(homeDir, '.gemini', 'antigravity', 'brain');
    const t3Root = path.join(homeDir, '.t3', 'userdata', 'providers', 'antigravity', 'h1', 'antigravity-acp');
    const t3Brain = path.join(t3Root, 'brain');
    const t3Convs = path.join(t3Root, 'conversations');

    fs.mkdirSync(path.join(desktopBrain, 'desk-1', '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(path.join(t3Brain, 't3-1', '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(t3Convs, { recursive: true });
    fs.mkdirSync(legacyMacDir, { recursive: true });
    fs.mkdirSync(dataDir, { recursive: true });

    const now = new Date('2026-12-13T10:00:00Z');
    fs.writeFileSync(
      path.join(desktopBrain, 'desk-1', '.system_generated', 'logs', 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:00:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 1000,
        cache_read_tokens: 0,
        output_tokens: 100,
      }) + '\n',
      'utf8',
    );
    fs.writeFileSync(
      path.join(t3Brain, 't3-1', '.system_generated', 'logs', 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:30:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 5000,
        cache_read_tokens: 0,
        output_tokens: 500,
      }) + '\n',
      'utf8',
    );

    // Intermediate symlink inside T3 brain must be skipped
    const secretLogs = path.join(root, 'secret-logs');
    fs.mkdirSync(secretLogs, { recursive: true });
    fs.writeFileSync(
      path.join(secretLogs, 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:35:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 999999,
        cache_read_tokens: 0,
        output_tokens: 1,
      }) + '\n',
      'utf8',
    );
    const symSys = path.join(t3Brain, 't3-sym', '.system_generated');
    fs.mkdirSync(symSys, { recursive: true });
    fs.symlinkSync(secretLogs, path.join(symSys, 'logs'));

    const legacySourcesPath = path.join(legacyMacDir, 'usage-monitor-sources-v1.json');
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:35:00Z',
        sources: [
          {
            id: 'ext-t3',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'pending',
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
      env: {},
    });

    // 1. Pending source must NOT appear in payload before confirmation
    const p1 = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(p1.sessions.length, 1);
    assert.equal(p1.sessions[0].conversationId, 'desk-1');

    // 2. Confirm T3 Code in shared config -> engine hot-reloads on next buildPayload
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:40:00Z',
        sources: [
          {
            id: 'ext-t3',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:35:00Z',
            updatedAt: '2026-12-13T09:40:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );

    const p2 = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(p2.sessions.length, 2, 'Confirmed T3 Code included while symlinked intermediate dir skipped');
    const t3Sess = p2.sessions.find((s) => s.conversationId === 't3-1');
    assert.ok(t3Sess);
    assert.equal(t3Sess.source, 'external');
    assert.equal(t3Sess.sourceLabel, 'T3 Code');
    assert.equal(t3Sess.uncachedInputTokens, 5000);

    // 3. Explicit AUM_EXTRA_DATA_DIRS overrides disabled/ignored state in config
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:45:00Z',
        sources: [
          {
            id: 'ext-t3',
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
        ignoredPaths: [t3Root],
      }),
      'utf8',
    );
    const pathsWithEnv = resolvePaths({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: t3Root },
    });
    const extraWithEnv = resolveExtraSources({ paths: pathsWithEnv, skipFsValidation: true });
    assert.equal(extraWithEnv.length, 1);
    assert.equal(extraWithEnv[0].label, 'T3 Code');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('hot-added external source enriches SQLite gen_metadata, archived sessions keep attribution, and inspectRunningAgents tracks external counts with symlink refusal', async () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync, 'Test requires node:sqlite');

  const root = makeTempDir('aum-plugin-ext-sqlite-');
  try {
    const homeDir = path.join(root, 'home');
    const dataDir = path.join(root, 'plugin-data');
    const legacyMacDir = path.join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor');
    const desktopBrain = path.join(homeDir, '.gemini', 'antigravity', 'brain');
    const t3Root = path.join(homeDir, '.t3', 'userdata', 'providers', 'antigravity', 'h2', 'antigravity-acp');
    const t3Brain = path.join(t3Root, 'brain');
    const t3Convs = path.join(t3Root, 'conversations');
    const t3SummaryDb = path.join(t3Root, 'conversation_summaries.db');

    fs.mkdirSync(desktopBrain, { recursive: true });
    fs.mkdirSync(path.join(t3Brain, 't3-sqlite', '.system_generated', 'logs'), { recursive: true });
    fs.mkdirSync(t3Convs, { recursive: true });
    fs.mkdirSync(legacyMacDir, { recursive: true });
    fs.mkdirSync(dataDir, { recursive: true });

    const now = new Date('2026-12-13T10:00:00Z');
    fs.writeFileSync(
      path.join(t3Brain, 't3-sqlite', '.system_generated', 'logs', 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:50:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 4000,
        cache_read_tokens: 0,
        output_tokens: 3000,
      }) + '\n',
      'utf8',
    );
    writeSyntheticConvDb(DatabaseSync, path.join(t3Convs, 't3-sqlite.db'), {
      input: 4000,
      cache: 0,
      output: 3000,
      thinking: 2500,
      ttftMs: 420,
      streamingMs: 2000,
    });
    writeSummaryDb(DatabaseSync, t3SummaryDb, [
      {
        id: 't3-sqlite',
        title: 'T3 SQLite Session',
        status: 'CASCADE_RUN_STATUS_RUNNING',
        lastModifiedMs: now.getTime() - 10_000,
      },
    ]);

    const legacySourcesPath = path.join(legacyMacDir, 'usage-monitor-sources-v1.json');
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:49:00Z',
        sources: [],
        ignoredPaths: [],
      }),
      'utf8',
    );

    const engine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: {},
    });

    // Initial scan sees zero sessions before T3 Code is enabled
    const initial = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(initial.sessions.length, 0);
    assert.equal(initial.runningAgents.totalCount, 0);

    // Hot-add T3 Code -> dynamic telemetry reader must attach & enrich gen_metadata
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:51:00Z',
        sources: [
          {
            id: 'ext-t3-hot',
            label: 'T3 Code',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:50:00Z',
            updatedAt: '2026-12-13T09:51:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );

    const hotPayload = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(hotPayload.sessions.length, 1);
    const hotSess = hotPayload.sessions[0];
    assert.equal(hotSess.conversationId, 't3-sqlite');
    assert.equal(hotSess.thinkingTokens, 2500);
    assert.equal(hotSess.outputSpeed?.averageTtftMs, 420);
    assert.equal(hotSess.source, 'external');
    assert.equal(hotSess.sourceLabel, 'T3 Code');
    assert.equal(hotPayload.runningAgents.externalCount, 1);
    assert.deepEqual(hotPayload.runningAgents.externalLabels, ['T3 Code']);

    // Delete brain/<cid> and rename enabled source in fresh engine -> archived session picks up live label
    fs.rmSync(path.join(t3Brain, 't3-sqlite'), { recursive: true, force: true });
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:53:00Z',
        sources: [
          {
            id: 'ext-t3-hot',
            label: 'T3 Work',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:50:00Z',
            updatedAt: '2026-12-13T09:53:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const renamedEngine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: {},
    });
    const renamedPayload = await renamedEngine.buildPayload({ viewMode: 'dashboard', forceRescan: true, now });
    assert.equal(renamedPayload.sessions.length, 1);
    assert.equal(renamedPayload.sessions[0].source, 'external');
    assert.equal(renamedPayload.sessions[0].sourceLabel, 'T3 Work');

    // Disable source -> excluded immediately from sessions and spend while UsageLedger preserves backup
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:55:00Z',
        sources: [
          {
            id: 'ext-t3-hot',
            label: 'T3 Work',
            rootPath: t3Root,
            status: 'disabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:50:00Z',
            updatedAt: '2026-12-13T09:55:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const freshEngine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: {},
    });
    const excludedPayload = await freshEngine.buildPayload({ viewMode: 'dashboard', forceRescan: true, now });
    assert.equal(excludedPayload.sessions.length, 0, 'Disabled external source sessions immediately excluded');

    // Re-enable source -> archived ledger history immediately restored with updated label
    fs.writeFileSync(
      legacySourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:56:00Z',
        sources: [
          {
            id: 'ext-t3-hot',
            label: 'T3 Work',
            rootPath: t3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:50:00Z',
            updatedAt: '2026-12-13T09:56:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const restoredPayload = await freshEngine.buildPayload({ viewMode: 'dashboard', forceRescan: true, now });
    assert.equal(restoredPayload.sessions.length, 1);
    assert.equal(restoredPayload.sessions[0].conversationId, 't3-sqlite');
    assert.equal(restoredPayload.sessions[0].source, 'external');
    assert.equal(restoredPayload.sessions[0].sourceLabel, 'T3 Work');

    // Direct inspectRunningAgents test: counts valid external DB and refuses symlinked DB
    const targetSecretDb = path.join(root, 'secret-summary.db');
    writeSummaryDb(DatabaseSync, targetSecretDb, [
      { id: 'sym-1', title: 'Symlinked', status: 'CASCADE_RUN_STATUS_RUNNING', lastModifiedMs: now.getTime() },
      { id: 'sym-2', title: 'Symlinked 2', status: 'CASCADE_RUN_STATUS_RUNNING', lastModifiedMs: now.getTime() },
    ]);
    const symDbPath = path.join(root, 'sym-acp', 'conversation_summaries.db');
    fs.mkdirSync(path.dirname(symDbPath), { recursive: true });
    fs.symlinkSync(targetSecretDb, symDbPath);

    const agentsRes = await inspectRunningAgents({
      desktopDbCandidates: [path.join(root, 'missing-desktop.db')],
      cliDbPath: path.join(root, 'missing-cli.db'),
      externalSources: [
        { sourceId: 'ext-t3-hot', label: 'T3 Code', dbPath: t3SummaryDb, brainDir: t3Brain },
        { sourceId: 'ext-sym', label: 'Bad Symlink', dbPath: symDbPath, brainDir: path.join(root, 'sym-acp', 'brain') },
      ],
      now,
    });
    assert.equal(agentsRes.runningAgents.totalCount, 1);
    assert.equal(agentsRes.runningAgents.externalCount, 1);
    assert.deepEqual(agentsRes.runningAgents.externalLabels, ['T3 Code']);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('env source IDs do not collide on shared prefixes, delayed dirs/conversations auto-attach, and legacy attribution import flushes immediately', async () => {
  const DatabaseSync = loadNodeSqliteSync();
  assert.ok(DatabaseSync, 'Test requires node:sqlite');

  const root = makeTempDir('aum-plugin-ext-regressions-');
  try {
    const homeDir = path.join(root, 'home');
    const dataDir = path.join(root, 'plugin-data');
    const appSupport = path.join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor');
    const desktopBrain = path.join(homeDir, '.gemini', 'antigravity', 'brain');
    fs.mkdirSync(desktopBrain, { recursive: true });
    fs.mkdirSync(appSupport, { recursive: true });
    fs.mkdirSync(dataDir, { recursive: true });

    // 1. Two env paths sharing identical long prefix must yield distinct source IDs
    const sharedEnv = '/Users/alice/.t3/account-alpha:/Users/alice/.paseo/account-beta';
    const envPaths = resolvePaths({
      platform: 'darwin',
      homeDir: '/Users/alice',
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: sharedEnv },
    });
    const envResolved = resolveExtraSources({ paths: envPaths, skipFsValidation: true });
    assert.equal(envResolved.length, 2);
    assert.notEqual(envResolved[0].id, envResolved[1].id);

    // 2. Seed enabled external source + legacy macOS attribution without any live external session;
    //    must flush to plugin attribution file immediately and show archived session while enabled
    const now = new Date('2026-12-13T10:00:00Z');
    const archivedTs = Math.floor(Date.parse('2026-12-13T08:00:00Z') / 1000);
    const savedT3Root = path.join(root, 'saved-t3-root');
    fs.mkdirSync(savedT3Root, { recursive: true });
    fs.writeFileSync(
      path.join(appSupport, 'usage-monitor-sources-v1.json'),
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T08:05:00Z',
        sources: [
          {
            id: 'ext-saved',
            label: 'T3 Code',
            rootPath: savedT3Root,
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T08:00:00Z',
            updatedAt: '2026-12-13T08:05:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    fs.writeFileSync(
      path.join(appSupport, 'usage-monitor-ledger-v1.json'),
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T08:05:00Z',
        conversations: {
          'ext-legacy-arch': [
            { t: archivedTs, m: 'gemini-4-neon-high', i: 1000, c: 0, o: 100 },
          ],
        },
      }),
      'utf8',
    );
    const macAttrPath = path.join(appSupport, 'usage-monitor-attribution-v1.json');
    fs.writeFileSync(
      macAttrPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T08:05:00Z',
        conversations: {
          'ext-legacy-arch': {
            sourceId: 'ext-saved',
            kind: 'external',
            label: 'T3 Code',
          },
        },
      }),
      'utf8',
    );

    // 3. Point AUM_EXTRA_DATA_DIRS at a not-yet-created directory
    const delayedRoot = path.join(root, 'delayed-acp');
    const engine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: delayedRoot },
    });

    const pInitial = await engine.buildPayload({ viewMode: 'dashboard', now });
    assert.ok(fs.existsSync(path.join(dataDir, 'usage-monitor-attribution-v1.json')), 'Initial legacy attribution import must flush to plugin store');
    assert.equal(pInitial.sessions.find((s) => s.conversationId === 'ext-legacy-arch')?.sourceLabel, 'T3 Code');

    // Remove macOS attribution file -> fresh engine must keep attribution from flushed plugin file
    fs.rmSync(macAttrPath);
    const reloadedEngine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: delayedRoot },
    });
    const pAfterMacRemoved = await reloadedEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(pAfterMacRemoved.sessions.find((s) => s.conversationId === 'ext-legacy-arch')?.source, 'external');
    assert.equal(pAfterMacRemoved.sessions.find((s) => s.conversationId === 'ext-legacy-arch')?.sourceLabel, 'T3 Code');

    // 4. Create delayedRoot + brain WITHOUT conversations/ -> watch signature detects new dir automatically
    const delayedLogs = path.join(delayedRoot, 'brain', 'delayed-1', '.system_generated', 'logs');
    fs.mkdirSync(delayedLogs, { recursive: true });
    fs.writeFileSync(
      path.join(delayedLogs, 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:50:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 4000,
        cache_read_tokens: 0,
        output_tokens: 3000,
      }) + '\n',
      'utf8',
    );
    const pNoConv = await reloadedEngine.buildPayload({ viewMode: 'dashboard', now });
    const delayedNoConv = pNoConv.sessions.find((s) => s.conversationId === 'delayed-1');
    assert.ok(delayedNoConv);
    assert.equal(delayedNoConv.thinkingTokens, undefined);

    // 5. Create conversations/<id>.db later -> watch signature detects conversations/ and attaches SQLite reader without restart
    writeSyntheticConvDb(DatabaseSync, path.join(delayedRoot, 'conversations', 'delayed-1.db'), {
      input: 4000,
      cache: 0,
      output: 3000,
      thinking: 2400,
      ttftMs: 380,
      streamingMs: 1900,
    });
    const pWithConv = await reloadedEngine.buildPayload({ viewMode: 'dashboard', now });
    const delayedWithConv = pWithConv.sessions.find((s) => s.conversationId === 'delayed-1');
    assert.equal(delayedWithConv?.thinkingTokens, 2400);
    assert.equal(delayedWithConv?.outputSpeed?.averageTtftMs, 380);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('temporarily unavailable enabled roots preserve archived visibility, symlinked roots stay refused, and env<->config transitions migrate archived attribution', async () => {
  const root = makeTempDir('aum-plugin-ext-alias-offline-');
  try {
    const homeDir = path.join(root, 'home');
    const dataDir = path.join(root, 'plugin-data');
    const appSupport = path.join(homeDir, 'Library', 'Application Support', 'AntigravityUsageMonitor');
    const desktopBrain = path.join(homeDir, '.gemini', 'antigravity', 'brain');
    const acpRoot = path.join(root, 'portable-acp');
    const acpBrain = path.join(acpRoot, 'brain');
    fs.mkdirSync(desktopBrain, { recursive: true });
    fs.mkdirSync(appSupport, { recursive: true });
    fs.mkdirSync(dataDir, { recursive: true });
    fs.mkdirSync(path.join(acpBrain, 'env-arch', '.system_generated', 'logs'), { recursive: true });

    const now = new Date('2026-12-13T10:00:00Z');
    fs.writeFileSync(
      path.join(acpBrain, 'env-arch', '.system_generated', 'logs', 'transcript.jsonl'),
      JSON.stringify({
        created_at: '2026-12-13T09:10:00Z',
        model: 'gemini-4-neon-high',
        input_tokens: 1000000,
        cache_read_tokens: 0,
        output_tokens: 1000000,
      }) + '\n',
      'utf8',
    );

    // 1. Start via AUM_EXTRA_DATA_DIRS only (`env-...` ID), ingest & flush, then delete live transcript folder (archived).
    const envEngine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: acpRoot },
    });
    const envPayload = await envEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(envPayload.sessions.length, 1);
    assert.equal(envPayload.sessions[0].conversationId, 'env-arch');
    fs.rmSync(acpRoot, { recursive: true, force: true });

    // 2. Switch to matching enabled config (`ext-...`) WITHOUT AUM_EXTRA_DATA_DIRS and WITH temporarily missing dir:
    //    archived `env-...` conversation must migrate to `ext-...` and stay visible in payload + getSessionRequests.
    const deterministicConfigId = 'ext-' + crypto.createHash('sha256').update(acpRoot).digest('hex').slice(0, 16);
    const sourcesPath = path.join(appSupport, 'usage-monitor-sources-v1.json');
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:20:00Z',
        sources: [
          {
            id: deterministicConfigId,
            label: 'Portable ACP',
            rootPath: acpRoot,
            status: 'enabled',
            origin: 'manual',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:20:00Z',
            updatedAt: '2026-12-13T09:20:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const cfgEngine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: {},
    });
    const cfgPayload = await cfgEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(cfgPayload.sessions.length, 1);
    assert.equal(cfgPayload.sessions[0].sourceLabel, 'Portable ACP');
    const reqs = await cfgEngine.getSessionRequests({ conversationId: 'env-arch', now });
    assert.equal(reqs.requests.length, 1);

    // 3. Removing config entry while AUM_EXTRA_DATA_DIRS is active restores `env-...` visibility seamlessly.
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:25:00Z',
        sources: [],
        ignoredPaths: [acpRoot],
      }),
      'utf8',
    );
    const revertedEnvEngine = new UsageMonitorEngine({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: acpRoot },
    });
    const revertedPayload = await revertedEnvEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(revertedPayload.sessions.length, 1);
    assert.equal(revertedPayload.sessions[0].conversationId, 'env-arch');

    // 4. Disabling config entry without AUM_EXTRA_DATA_DIRS excludes it cleanly.
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:30:00Z',
        sources: [
          {
            id: deterministicConfigId,
            label: 'Portable ACP',
            rootPath: acpRoot,
            status: 'disabled',
            origin: 'manual',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:20:00Z',
            updatedAt: '2026-12-13T09:30:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const disabledPayload = await cfgEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(disabledPayload.sessions.length, 0);
    const disabledReqs = await cfgEngine.getSessionRequests({ conversationId: 'env-arch', now });
    assert.equal(disabledReqs.requests.length, 0);

    // 5. Runtime watch signature transition on the same engine instance without changing JSON:
    //    missing enabled -> symlinked (refused immediately) -> symlink removed back to missing (restored)
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:35:00Z',
        sources: [
          {
            id: deterministicConfigId,
            label: 'Portable ACP',
            rootPath: acpRoot,
            status: 'enabled',
            origin: 'manual',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:20:00Z',
            updatedAt: '2026-12-13T09:35:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const missingEnabledPayload = await cfgEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(missingEnabledPayload.sessions.length, 1);

    const symlinkTarget = path.join(root, 'symlink-target');
    fs.mkdirSync(symlinkTarget, { recursive: true });
    fs.symlinkSync(symlinkTarget, acpRoot);
    const symPayload = await cfgEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(symPayload.sessions.length, 0);

    fs.rmSync(acpRoot);
    const recoveredMissingPayload = await cfgEngine.buildPayload({ viewMode: 'dashboard', now });
    assert.equal(recoveredMissingPayload.sessions.length, 1);

    // 6. Legacy non-hash ID recorded in `retiredIdsByPath` stays aliased when AUM_EXTRA_DATA_DIRS takes over.
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:40:00Z',
        sources: [],
        ignoredPaths: [acpRoot],
        retiredIdsByPath: {
          [acpRoot]: 'legacy-uuid-retired',
        },
      }),
      'utf8',
    );
    const retiredPaths = resolvePaths({
      platform: 'darwin',
      homeDir,
      dataDir,
      env: { AUM_EXTRA_DATA_DIRS: acpRoot },
    });
    const retiredResolved = resolveExtraSources({ paths: retiredPaths, skipFsValidation: true });
    assert.equal(retiredResolved.length, 1);
    assert.ok(retiredResolved[0].aliasIds?.includes('legacy-uuid-retired'));

    // 7. Bidirectional Darwin /tmp <-> /private/tmp spelling aliases regardless of which spelling is in config vs env
    fs.writeFileSync(
      sourcesPath,
      JSON.stringify({
        version: 1,
        updatedAt: '2026-12-13T09:42:00Z',
        sources: [
          {
            id: 'ext-tmp-canon',
            label: 'Tmp Canon',
            rootPath: '/private/tmp/acp-sym-test',
            status: 'enabled',
            origin: 'discovered',
            discoveredBy: 't3code',
            includeInQuotaCalibration: false,
            createdAt: '2026-12-13T09:42:00Z',
            updatedAt: '2026-12-13T09:42:00Z',
          },
        ],
        ignoredPaths: [],
      }),
      'utf8',
    );
    const darwinPaths = resolvePaths({ platform: 'darwin', homeDir, dataDir, env: {} });
    const darwinResolved = resolveExtraSources({ paths: darwinPaths, skipFsValidation: true });
    const expectedEnvTmpId = 'env-' + crypto.createHash('sha256').update('/tmp/acp-sym-test').digest('hex').slice(0, 16);
    assert.ok(darwinResolved[0].aliasIds?.includes(expectedEnvTmpId));
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
