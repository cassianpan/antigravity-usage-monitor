import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js';
import {
  createUsageMonitorServer,
  DASHBOARD_RESOURCE_URI,
  MCP_APP_MIME_TYPE,
  startUninstallWatchdog,
} from '../src/server.ts';
import type { DashboardPayload, SessionRequestsPayload } from '../src/shared/types.ts';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const pluginRoot = path.resolve(__dirname, '..');

const ALLOWED_PLUGIN_MANIFEST_KEYS = new Set([
  'name',
  'displayName',
  'version',
  'description',
  'logo',
  'homepage',
  'repository',
  'author',
  'suggestedPrompts',
  'disabled',
]);

test('plugin.json and mcp_config.json strictly follow Antigravity plugin schema', () => {
  const manifest = JSON.parse(
    fs.readFileSync(path.join(pluginRoot, 'plugin.json'), 'utf8'),
  ) as Record<string, unknown>;

  for (const key of Object.keys(manifest)) {
    assert.ok(ALLOWED_PLUGIN_MANIFEST_KEYS.has(key), `Unexpected plugin.json top-level key: ${key}`);
  }
  assert.equal(manifest.name, 'antigravity-usage-monitor');
  assert.equal(manifest.displayName, 'Antigravity Usage Monitor');
  assert.equal(manifest.version, '0.7.0');
  assert.equal(manifest.logo, 'assets/brand-logo.svg');
  assert.ok(Array.isArray(manifest.suggestedPrompts) && manifest.suggestedPrompts.length === 3);
  assert.ok(fs.existsSync(path.join(pluginRoot, 'assets', 'brand-logo.svg')));

  const mcpConfig = JSON.parse(
    fs.readFileSync(path.join(pluginRoot, 'mcp_config.json'), 'utf8'),
  ) as { mcpServers: Record<string, { command: string; args: string[] }> };
  assert.equal(mcpConfig.mcpServers.usage.command, 'node');
  assert.deepEqual(mcpConfig.mcpServers.usage.args, [
    '${PLUGIN_ROOT}/dist/server.mjs',
    '--data-dir',
    '${PLUGIN_DATA}',
  ]);
});

test('MCP server exposes required tools, _meta entrypoints/visibility, resource, and full DashboardPayload', async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-mcp-'));
  try {
    const brainDir = path.join(root, 'brain');
    const dataDir = path.join(root, 'data');
    const convLogs = path.join(brainDir, 'session-12345678', '.system_generated', 'logs');
    fs.mkdirSync(convLogs, { recursive: true });
    fs.writeFileSync(
      path.join(convLogs, 'transcript.jsonl'),
      JSON.stringify({
        created_at: new Date().toISOString(),
        model: 'gemini-4-neon-high',
        input_tokens: 20_000,
        cache_read_tokens: 80_000,
        output_tokens: 5_000,
      }) + '\n',
      'utf8',
    );

    const olderConvLogs = path.join(brainDir, 'session-older999', '.system_generated', 'logs');
    fs.mkdirSync(olderConvLogs, { recursive: true });
    fs.writeFileSync(
      path.join(olderConvLogs, 'transcript.jsonl'),
      JSON.stringify({
        created_at: new Date(Date.now() - 60_000).toISOString(),
        model: 'claude-sonnet-4-5',
        input_tokens: 5_000,
        cache_read_tokens: 15_000,
        output_tokens: 1_000,
      }) + '\n',
      'utf8',
    );

    const { server } = createUsageMonitorServer({
      pathOptions: {
        dataDir,
        env: {
          AUM_BRAIN_DIR: brainDir,
          AUM_CONVERSATIONS_DIR: path.join(root, 'no-conversations'),
          AUM_SNAPSHOT_PATH: path.join(root, 'no-snapshot.json'),
          AUM_DESKTOP_DB_PATH: path.join(root, 'no-desktop.db'),
          AUM_CLI_DB_PATH: path.join(root, 'no-cli.db'),
          AUM_DESKTOP_LOG_PATH: path.join(root, 'no-desktop.log'),
          AUM_CLI_LOG_DIR: path.join(root, 'no-cli-logs'),
          AUM_LEGACY_MAC_DIR: path.join(root, 'no-legacy'),
        },
      },
      serverDir: path.join(root, 'dist-empty'),
    });

    const client = new Client({ name: 'test-client', version: '1.0.0' });
    const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
    await Promise.all([server.connect(serverTransport), client.connect(clientTransport)]);

    // 1. Resources (v14 primary + legacy v13..v1 compatibility)
    assert.equal(DASHBOARD_RESOURCE_URI, 'ui://antigravity-usage-monitor/dashboard-v14.html');
    const resources = await client.listResources();
    assert.equal(resources.resources.length, 1);
    assert.equal(resources.resources[0].uri, DASHBOARD_RESOURCE_URI);
    assert.equal(resources.resources[0].mimeType, MCP_APP_MIME_TYPE);

    const readRes = await client.readResource({ uri: DASHBOARD_RESOURCE_URI });
    assert.equal(readRes.contents.length, 1);
    assert.equal(readRes.contents[0].mimeType, MCP_APP_MIME_TYPE);
    assert.ok('text' in readRes.contents[0] && readRes.contents[0].text.includes('<!doctype html>'));

    const legacyV13Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v13.html',
    });
    assert.equal(legacyV13Res.contents.length, 1);
    assert.ok('text' in legacyV13Res.contents[0] && legacyV13Res.contents[0].text.includes('<!doctype html>'));

    const legacyV12Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v12.html',
    });
    assert.equal(legacyV12Res.contents.length, 1);
    assert.ok('text' in legacyV12Res.contents[0] && legacyV12Res.contents[0].text.includes('<!doctype html>'));

    const legacyV11Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v11.html',
    });
    assert.equal(legacyV11Res.contents.length, 1);
    assert.ok('text' in legacyV11Res.contents[0] && legacyV11Res.contents[0].text.includes('<!doctype html>'));

    const legacyV8Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v8.html',
    });
    assert.equal(legacyV8Res.contents.length, 1);
    assert.ok('text' in legacyV8Res.contents[0] && legacyV8Res.contents[0].text.includes('<!doctype html>'));

    const legacyV7Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v7.html',
    });
    assert.equal(legacyV7Res.contents.length, 1);
    assert.ok('text' in legacyV7Res.contents[0] && legacyV7Res.contents[0].text.includes('<!doctype html>'));

    const legacyV6Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v6.html',
    });
    assert.equal(legacyV6Res.contents.length, 1);
    assert.ok('text' in legacyV6Res.contents[0] && legacyV6Res.contents[0].text.includes('<!doctype html>'));

    const legacyV5Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v5.html',
    });
    assert.equal(legacyV5Res.contents.length, 1);
    assert.ok('text' in legacyV5Res.contents[0] && legacyV5Res.contents[0].text.includes('<!doctype html>'));

    const legacyV4Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v4.html',
    });
    assert.equal(legacyV4Res.contents.length, 1);
    assert.ok('text' in legacyV4Res.contents[0] && legacyV4Res.contents[0].text.includes('<!doctype html>'));

    const legacyV3Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v3.html',
    });
    assert.equal(legacyV3Res.contents.length, 1);
    assert.ok('text' in legacyV3Res.contents[0] && legacyV3Res.contents[0].text.includes('<!doctype html>'));

    const legacyV2Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard-v2.html',
    });
    assert.equal(legacyV2Res.contents.length, 1);
    assert.ok('text' in legacyV2Res.contents[0] && legacyV2Res.contents[0].text.includes('<!doctype html>'));

    const legacyV1Res = await client.readResource({
      uri: 'ui://antigravity-usage-monitor/dashboard.html',
    });
    assert.equal(legacyV1Res.contents.length, 1);
    assert.ok('text' in legacyV1Res.contents[0] && legacyV1Res.contents[0].text.includes('<!doctype html>'));

    // 2. Tools & _meta
    const toolList = await client.listTools();
    const byName = new Map(toolList.tools.map((t) => [t.name, t]));
    assert.equal(toolList.tools.length, 7);

    const openDash = byName.get('open_usage_dashboard');
    assert.ok(openDash);
    assert.deepEqual(openDash._meta, {
      ui: { resourceUri: DASHBOARD_RESOURCE_URI },
      'com.google.antigravity/ui': {
        entrypoints: [
          { type: 'aux_pane', title: 'Usage Monitor' },
          { type: 'global', title: 'Usage Monitor' },
        ],
      },
    });

    assert.deepEqual(byName.get('get_usage_summary')?._meta, {
      ui: { resourceUri: DASHBOARD_RESOURCE_URI },
    });
    assert.deepEqual(byName.get('get_session_usage')?._meta, {
      ui: { resourceUri: DASHBOARD_RESOURCE_URI },
    });
    assert.deepEqual(byName.get('get_quota')?._meta, {
      ui: { resourceUri: DASHBOARD_RESOURCE_URI },
    });
    assert.deepEqual(byName.get('app_refresh_data')?._meta, {
      ui: { visibility: ['app'] },
    });
    assert.deepEqual(byName.get('app_set_preferences')?._meta, {
      ui: { visibility: ['app'] },
    });
    assert.deepEqual(byName.get('app_get_session_requests')?._meta, {
      ui: { visibility: ['app'] },
    });

    // 3. Call open_usage_dashboard with {} (entrypoint invocation contract)
    const dashCall = await client.callTool({ name: 'open_usage_dashboard', arguments: {} });
    const payload = dashCall.structuredContent as unknown as DashboardPayload;
    assert.equal(payload.schemaVersion, 1);
    assert.equal(payload.pluginVersion, '0.7.0');
    assert.equal(payload.viewMode, 'dashboard');
    assert.equal(payload.periods.today.requestCount, 2);
    assert.equal(payload.sessions.length, 2);
    assert.equal(payload.activeSession?.conversationId, 'session-12345678');
    assert.equal(payload.preferences.showCollapsedPeakCost, true);
    assert.ok(payload.activeSession?.contextSummary);
    assert.equal(payload.activeSession?.contextSummary.currentTokens, 105_000);
    assert.equal(payload.activeSession?.contextSummary.contextWindowTokens, 1_000_000);
    assert.ok(payload.activeSession?.peakRequest);
    assert.equal(payload.activeSession?.peakRequest.turnIndex, 1);

    // 4. Call inline tools
    const summaryCall = await client.callTool({
      name: 'get_usage_summary',
      arguments: { period: 'week' },
    });
    assert.equal((summaryCall.structuredContent as unknown as DashboardPayload).viewMode, 'inline_summary');
    assert.equal((summaryCall.structuredContent as unknown as DashboardPayload).selectedPeriod, 'week');

    const sessionCall = await client.callTool({
      name: 'get_session_usage',
      arguments: { conversationId: 'session-older999' },
    });
    const sessionPayload = sessionCall.structuredContent as unknown as DashboardPayload;
    assert.equal(sessionPayload.viewMode, 'inline_session');
    assert.equal(sessionPayload.activeSession?.conversationId, 'session-older999');

    const quotaCall = await client.callTool({
      name: 'get_quota',
      arguments: {},
    });
    const quotaPayload = quotaCall.structuredContent as unknown as DashboardPayload;
    assert.equal(quotaPayload.viewMode, 'inline_quota');

    const legacyQuotaCall = await client.callTool({
      name: 'get_quota_and_audit',
      arguments: { auditWindow: '5h' },
    });
    const legacyQuotaPayload = legacyQuotaCall.structuredContent as unknown as DashboardPayload;
    assert.equal(legacyQuotaPayload.viewMode, 'inline_quota');

    // 5. Call app_set_preferences and app_refresh_data preserving inline_session + conversationId
    const prefCall = await client.callTool({
      name: 'app_set_preferences',
      arguments: {
        language: 'en',
        currency: 'CNY',
        billingDay: 12,
        cnyRate: 7.3,
        collapsedSections: ['quota', 'sessions'],
        showCollapsedPeakCost: false,
        viewMode: 'inline_session',
        conversationId: 'session-older999',
      },
    });
    const prefPayload = prefCall.structuredContent as unknown as DashboardPayload;
    assert.deepEqual(prefPayload.preferences, {
      language: 'en',
      currency: 'CNY',
      billingDay: 12,
      cnyRate: 7.3,
      collapsedSections: ['quota', 'sessions'],
      showCollapsedPeakCost: false,
    });
    assert.equal(prefPayload.viewMode, 'inline_session');
    assert.equal(prefPayload.activeSession?.conversationId, 'session-older999');

    const refreshCall = await client.callTool({
      name: 'app_refresh_data',
      arguments: {
        forceRescan: true,
        viewMode: 'inline_session',
        conversationId: 'session-older999',
      },
    });
    const refreshPayload = refreshCall.structuredContent as unknown as DashboardPayload;
    assert.deepEqual(refreshPayload.preferences, {
      language: 'en',
      currency: 'CNY',
      billingDay: 12,
      cnyRate: 7.3,
      collapsedSections: ['quota', 'sessions'],
      showCollapsedPeakCost: false,
    });
    assert.equal(refreshPayload.viewMode, 'inline_session');
    assert.equal(refreshPayload.activeSession?.conversationId, 'session-older999');

    // 6. Call app_get_session_requests (exact match, unique prefix, ambiguous prefix, missing ID)
    const reqExactCall = await client.callTool({
      name: 'app_get_session_requests',
      arguments: { conversationId: 'session-12345678' },
    });
    const reqExact = reqExactCall.structuredContent as unknown as SessionRequestsPayload;
    assert.equal(reqExact.schemaVersion, 1);
    assert.equal(reqExact.conversationId, 'session-12345678');
    assert.equal(reqExact.shortId, 'session-');
    assert.equal(reqExact.totalCount, 1);
    assert.equal(reqExact.peakTurnIndex, 1);
    assert.equal(reqExact.compactionCount, 0);
    assert.equal(reqExact.requests.length, 1);
    assert.equal(reqExact.requests[0].isPeakCost, true);
    assert.equal(reqExact.requests[0].contextTokens, 100_000);

    const reqPrefixCall = await client.callTool({
      name: 'app_get_session_requests',
      arguments: { conversationId: 'conversation://session-older' },
    });
    const reqPrefix = reqPrefixCall.structuredContent as unknown as SessionRequestsPayload;
    assert.equal(reqPrefix.conversationId, 'session-older999');
    assert.equal(reqPrefix.totalCount, 1);
    assert.equal(reqPrefix.requests[0].model, 'claude-sonnet-4-5');

    // Ambiguous prefix matches both session-12345678 and session-older999 -> graceful empty result
    const reqAmbiguousCall = await client.callTool({
      name: 'app_get_session_requests',
      arguments: { conversationId: 'session-' },
    });
    const reqAmbiguous = reqAmbiguousCall.structuredContent as unknown as SessionRequestsPayload;
    assert.equal(reqAmbiguous.totalCount, 0);
    assert.equal(reqAmbiguous.peakTurnIndex, null);
    assert.equal(reqAmbiguous.compactionCount, 0);
    assert.deepEqual(reqAmbiguous.requests, []);

    // Non-existent session -> graceful empty result without throwing
    const reqMissingCall = await client.callTool({
      name: 'app_get_session_requests',
      arguments: { conversationId: 'does-not-exist-999' },
    });
    const reqMissing = reqMissingCall.structuredContent as unknown as SessionRequestsPayload;
    assert.equal(reqMissing.conversationId, 'does-not-exist-999');
    assert.equal(reqMissing.totalCount, 0);
    assert.equal(reqMissing.estimatedCostUSD, 0);
    assert.equal(reqMissing.peakTurnIndex, null);
    assert.deepEqual(reqMissing.requests, []);

    await client.close();
    await server.close();
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('startUninstallWatchdog debounces transient removal and triggers on persistent removal', async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-watchdog-'));
  try {
    const manifestPath = path.join(root, 'plugin.json');
    fs.writeFileSync(manifestPath, '{"name":"antigravity-usage-monitor","version":"0.3.0"}\n', 'utf8');

    let triggered = 0;
    const stop = startUninstallWatchdog({
      manifestPath,
      intervalMs: 250,
      confirmMs: 120,
      onUninstalled: () => {
        triggered += 1;
      },
    });

    // Simulate transient rename gap: unlink and immediately restore before confirmMs
    fs.unlinkSync(manifestPath);
    await new Promise((resolve) => setTimeout(resolve, 40));
    fs.writeFileSync(manifestPath, '{"name":"antigravity-usage-monitor","version":"0.3.1"}\n', 'utf8');
    await new Promise((resolve) => setTimeout(resolve, 420));
    assert.equal(triggered, 0, 'Transient rename gap must not kill running server');

    // Genuine persistent uninstall triggers after interval + confirmMs
    fs.unlinkSync(manifestPath);
    await new Promise((resolve) => setTimeout(resolve, 480));
    stop();
    assert.equal(triggered, 1);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('server freezes app.html in memory and reports pendingPluginVersion on disk version drift', async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'aum-freeze-'));
  try {
    const distDir = path.join(root, 'dist');
    const brainDir = path.join(root, 'brain');
    const dataDir = path.join(root, 'data');
    fs.mkdirSync(distDir, { recursive: true });
    fs.mkdirSync(brainDir, { recursive: true });
    // Deliberately boot with a prerelease version different from hardcoded PLUGIN_VERSION
    // to prove no false-positive banner fires while disk manifest remains unchanged.
    fs.writeFileSync(path.join(root, 'plugin.json'), JSON.stringify({ name: 'antigravity-usage-monitor', version: '0.3.1-beta.1' }), 'utf8');
    fs.writeFileSync(path.join(distDir, 'app.html'), '<!doctype html><html><body>initial-bundle</body></html>', 'utf8');

    const { server } = createUsageMonitorServer({
      pathOptions: {
        dataDir,
        env: {
          AUM_BRAIN_DIR: brainDir,
          AUM_CONVERSATIONS_DIR: path.join(root, 'no-convs'),
          AUM_SNAPSHOT_PATH: path.join(root, 'no-snap.json'),
          AUM_DESKTOP_DB_PATH: path.join(root, 'no-desk.db'),
          AUM_CLI_DB_PATH: path.join(root, 'no-cli.db'),
          AUM_DESKTOP_LOG_PATH: path.join(root, 'no-desk.log'),
          AUM_CLI_LOG_DIR: path.join(root, 'no-cli-log'),
          AUM_LEGACY_MAC_DIR: path.join(root, 'no-legacy'),
        },
      },
      serverDir: distDir,
      manifestPath: path.join(root, 'plugin.json'),
    });

    const client = new Client({ name: 'freeze-test', version: '1.0.0' });
    const [ct, st] = InMemoryTransport.createLinkedPair();
    await Promise.all([server.connect(st), client.connect(ct)]);

    // Before disk changes, pendingPluginVersion must stay undefined even when boot version != PLUGIN_VERSION
    const initialDash = await client.callTool({ name: 'open_usage_dashboard', arguments: {} });
    const initialPayload = initialDash.structuredContent as unknown as DashboardPayload;
    assert.equal(initialPayload.pendingPluginVersion, undefined);

    // Simulate on-disk upgrade to v9.9.9 while server process stays alive
    fs.writeFileSync(path.join(root, 'plugin.json'), JSON.stringify({ name: 'antigravity-usage-monitor', version: '9.9.9' }), 'utf8');
    fs.writeFileSync(path.join(distDir, 'app.html'), '<!doctype html><html><body>upgraded-bundle</body></html>', 'utf8');

    // app.html stays frozen to the version loaded at server boot (prevents server/UI skew)
    const res = await client.readResource({ uri: DASHBOARD_RESOURCE_URI });
    const html = (res.contents[0] as { text?: string }).text ?? '';
    assert.ok(html.includes('initial-bundle'), 'app.html must stay frozen to boot version without dev override');
    assert.ok(!html.includes('upgraded-bundle'));

    // Payload surfaces pendingPluginVersion so UI displays restart banner
    const dash = await client.callTool({ name: 'open_usage_dashboard', arguments: {} });
    const payload = dash.structuredContent as unknown as DashboardPayload;
    assert.equal(payload.pendingPluginVersion, '9.9.9');

    await client.close();
    await server.close();
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
