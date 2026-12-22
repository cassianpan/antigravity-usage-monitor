import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import {
  CallToolRequestSchema,
  ListResourcesRequestSchema,
  ListToolsRequestSchema,
  ReadResourceRequestSchema,
  type Tool,
} from '@modelcontextprotocol/sdk/types.js';
import { z } from 'zod';
import type { DashboardPayload, PeriodKey, ViewMode } from './shared/types.ts';
import {
  formatQuotaText,
  formatSessionRequestsText,
  formatSessionText,
  formatSummaryText,
  PLUGIN_VERSION,
  UsageMonitorEngine,
} from './core/engine.ts';
import type { PathResolverOptions } from './core/paths.ts';

export const DASHBOARD_RESOURCE_URI = 'ui://antigravity-usage-monitor/dashboard-v14.html';
const LEGACY_DASHBOARD_RESOURCE_URIS = new Set([
  'ui://antigravity-usage-monitor/dashboard-v13.html',
  'ui://antigravity-usage-monitor/dashboard-v12.html',
  'ui://antigravity-usage-monitor/dashboard-v11.html',
  'ui://antigravity-usage-monitor/dashboard-v10.html',
  'ui://antigravity-usage-monitor/dashboard-v9.html',
  'ui://antigravity-usage-monitor/dashboard-v8.html',
  'ui://antigravity-usage-monitor/dashboard-v7.html',
  'ui://antigravity-usage-monitor/dashboard-v6.html',
  'ui://antigravity-usage-monitor/dashboard-v5.html',
  'ui://antigravity-usage-monitor/dashboard-v4.html',
  'ui://antigravity-usage-monitor/dashboard-v3.html',
  'ui://antigravity-usage-monitor/dashboard-v2.html',
  'ui://antigravity-usage-monitor/dashboard.html',
]);
export const MCP_APP_MIME_TYPE = 'text/html;profile=mcp-app';

const DashboardPeriodEnum = z.enum(['month', 'week', 'today']);
const PeriodEnum = z.enum(['5h', 'today', 'week', 'month']);
const ViewModeEnum = z.enum(['dashboard', 'inline_summary', 'inline_session', 'inline_quota']);
const LanguageEnum = z.enum(['zh', 'en']);
const CurrencyEnum = z.enum(['USD', 'CNY']);

const OpenDashboardArgs = z.object({
  period: DashboardPeriodEnum.optional(),
  conversationId: z.string().max(200).optional(),
});

const UsageSummaryArgs = z.object({
  period: PeriodEnum.optional(),
  forceRescan: z.boolean().optional(),
});

const SessionUsageArgs = z.object({
  conversationId: z.string().max(200).optional(),
  limit: z.number().int().min(1).max(100).optional(),
});

const QuotaArgs = z.object({});

const RefreshDataArgs = z.object({
  period: PeriodEnum.optional(),
  forceRescan: z.boolean().optional(),
  viewMode: ViewModeEnum.optional(),
  conversationId: z.string().max(200).optional(),
});

const SetPreferencesArgs = z.object({
  language: LanguageEnum.optional(),
  currency: CurrencyEnum.optional(),
  billingDay: z.number().int().min(-1).max(31).optional(),
  cnyRate: z.number().finite().positive().max(1000).optional(),
  collapsedSections: z.array(z.string().max(40)).max(16).optional(),
  showCollapsedPeakCost: z.boolean().optional(),
  markRoutingReadKeys: z.array(z.string().min(1).max(256)).min(1).max(64).optional(),
  period: PeriodEnum.optional(),
  viewMode: ViewModeEnum.optional(),
  conversationId: z.string().max(200).optional(),
});

const SessionRequestsArgs = z.object({
  conversationId: z.string().min(1).max(200),
  forceRescan: z.boolean().optional(),
});

const FALLBACK_APP_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>Antigravity Usage Monitor</title>
  <style>
    body {
      margin: 0;
      padding: 16px;
      font-family: var(--font-sans, system-ui, -apple-system, sans-serif);
      background: transparent;
      color: var(--color-text-primary, #1f1f1f);
      font-size: 13px;
      line-height: 1.5;
    }
    .muted { color: var(--color-text-secondary, #666666); }
  </style>
</head>
<body>
  <strong>Antigravity Usage Monitor</strong>
  <p class="muted">UI bundle (dist/app.html) has not been built yet. Run <code>npm run build</code> inside <code>plugin/ui/</code>.</p>
</body>
</html>`;

export function resolveAppHtmlPath(serverDir: string, env: NodeJS.ProcessEnv = process.env): string {
  const override = env.AUM_PLUGIN_APP_HTML?.trim();
  if (override) return override;
  return path.join(serverDir, 'app.html');
}

export function loadAppHtml(serverDir: string, env: NodeJS.ProcessEnv = process.env): string {
  const target = resolveAppHtmlPath(serverDir, env);
  try {
    const st = fs.lstatSync(target);
    if (!st.isSymbolicLink() && st.isFile() && st.size > 0 && st.size <= 10 * 1024 * 1024) {
      return fs.readFileSync(target, 'utf8');
    }
  } catch {
    // Fall back to minimal self-contained HTML when app.html has not been built yet.
  }
  return FALLBACK_APP_HTML;
}

export function getToolDefinitions(): Tool[] {
  return [
    {
      name: 'open_usage_dashboard',
      title: 'Usage Monitor',
      description:
        'Open the interactive Antigravity Usage Monitor dashboard (read-only local quota pace lines, estimated API-equivalent spend, cache savings, and per-session costs).',
      inputSchema: {
        type: 'object',
        properties: {
          period: {
            type: 'string',
            enum: ['month', 'week', 'today'],
            description: 'Initial spend period tab to display.',
          },
          conversationId: {
            type: 'string',
            description: 'Optional conversation ID to pin the dashboard focus to a specific session.',
          },
        },
        additionalProperties: false,
      },
      _meta: {
        ui: {
          resourceUri: DASHBOARD_RESOURCE_URI,
        },
        'com.google.antigravity/ui': {
          entrypoints: [
            { type: 'aux_pane', title: 'Usage Monitor' },
            { type: 'global', title: 'Usage Monitor' },
          ],
        },
      },
    },
    {
      name: 'get_usage_summary',
      title: 'Get Usage Summary',
      description:
        'Read-only summary of local Antigravity token usage, estimated API-equivalent spend, cache hit rate, model breakdown, and official quota status.',
      inputSchema: {
        type: 'object',
        properties: {
          period: {
            type: 'string',
            enum: ['5h', 'today', 'week', 'month'],
            description: 'Time window to summarize (default: today).',
          },
          forceRescan: {
            type: 'boolean',
            description: 'Re-scan local transcript files from scratch.',
          },
        },
        additionalProperties: false,
      },
      _meta: {
        ui: {
          resourceUri: DASHBOARD_RESOURCE_URI,
        },
      },
    },
    {
      name: 'get_session_usage',
      title: 'Get Session Usage',
      description:
        'Read-only breakdown of estimated API-equivalent cost, tokens, and cache hit rate for the current or specified Antigravity conversation session.',
      inputSchema: {
        type: 'object',
        properties: {
          conversationId: {
            type: 'string',
            description: 'Optional conversation ID, short ID prefix, or title keyword.',
          },
          limit: {
            type: 'integer',
            minimum: 1,
            maximum: 100,
            description: 'Maximum number of recent sessions to return (default: 20).',
          },
        },
        additionalProperties: false,
      },
      _meta: {
        ui: {
          resourceUri: DASHBOARD_RESOURCE_URI,
        },
      },
    },
    {
      name: 'get_quota',
      title: 'Get Quota',
      description:
        'Read-only inspection of official 5h/weekly quota safe-pace lines and reset countdowns (from local statusLine snapshot).',
      inputSchema: {
        type: 'object',
        properties: {},
        additionalProperties: false,
      },
      _meta: {
        ui: {
          resourceUri: DASHBOARD_RESOURCE_URI,
        },
      },
    },
    {
      name: 'app_refresh_data',
      title: 'Refresh Usage Data',
      description: 'App-only tool to refresh local usage, quota, and session data.',
      inputSchema: {
        type: 'object',
        properties: {
          period: { type: 'string', enum: ['5h', 'today', 'week', 'month'] },
          forceRescan: { type: 'boolean' },
          viewMode: {
            type: 'string',
            enum: ['dashboard', 'inline_summary', 'inline_session', 'inline_quota'],
          },
          conversationId: {
            type: 'string',
            description: 'Optional conversation ID to preserve focus in inline_session view.',
          },
        },
        additionalProperties: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    {
      name: 'app_set_preferences',
      title: 'Set Preferences',
      description:
        'App-only tool to persist display preferences (language, currency, billingDay, cnyRate) in plugin data directory.',
      inputSchema: {
        type: 'object',
        properties: {
          language: { type: 'string', enum: ['zh', 'en'] },
          currency: { type: 'string', enum: ['USD', 'CNY'] },
          billingDay: {
            type: 'integer',
            minimum: -1,
            maximum: 31,
            description: 'Billing day (1-31), 0 for rolling 30 days, or -1 to follow the macOS app setting.',
          },
          cnyRate: { type: 'number', exclusiveMinimum: 0, maximum: 1000 },
          collapsedSections: {
            type: 'array',
            items: {
              type: 'string',
              enum: ['quota', 'output-speed', 'spend', 'models', 'sessions'],
            },
          },
          showCollapsedPeakCost: {
            type: 'boolean',
            description:
              'Whether to show the peak single-request cost summary on the collapsed request details bar.',
          },
          markRoutingReadKeys: {
            type: 'array',
            items: { type: 'string', minLength: 1, maxLength: 256 },
            minItems: 1,
            maxItems: 64,
            description:
              'Stable routing anomaly event keys to mark as read for the current user.',
          },
          period: { type: 'string', enum: ['5h', 'today', 'week', 'month'] },
          viewMode: {
            type: 'string',
            enum: ['dashboard', 'inline_summary', 'inline_session', 'inline_quota'],
          },
          conversationId: {
            type: 'string',
            description: 'Optional conversation ID to preserve focus in inline_session view.',
          },
        },
        additionalProperties: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
    {
      name: 'app_get_session_requests',
      title: 'Get Session Requests',
      description:
        'App-only tool to fetch per-turn request details, peak cost turn, and context compaction events for a conversation session.',
      inputSchema: {
        type: 'object',
        properties: {
          conversationId: {
            type: 'string',
            minLength: 1,
            maxLength: 200,
            description: 'Conversation ID or unique ID prefix.',
          },
          forceRescan: {
            type: 'boolean',
            description: 'Re-scan local transcript files from scratch.',
          },
        },
        required: ['conversationId'],
        additionalProperties: false,
      },
      _meta: {
        ui: {
          visibility: ['app'],
        },
      },
    },
  ];
}

export function readDiskPluginVersion(manifestPath: string): string | null {
  try {
    const st = fs.lstatSync(manifestPath);
    if (st.isSymbolicLink() || !st.isFile() || st.size <= 0 || st.size > 512 * 1024) {
      return null;
    }
    const raw = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { version?: unknown };
    if (typeof raw?.version !== 'string') return null;
    const trimmed = raw.version.trim().replace(/^v/i, '');
    return trimmed.length > 0 && trimmed.length <= 64 ? trimmed : null;
  } catch {
    return null;
  }
}

export function createUsageMonitorServer(options?: {
  engine?: UsageMonitorEngine;
  pathOptions?: PathResolverOptions;
  serverDir?: string;
  manifestPath?: string;
  env?: NodeJS.ProcessEnv;
}): { server: Server; engine: UsageMonitorEngine } {
  const engine = options?.engine ?? new UsageMonitorEngine(options?.pathOptions);
  const serverDir = options?.serverDir ?? path.dirname(fileURLToPath(import.meta.url));
  const manifestPath = options?.manifestPath ?? path.resolve(serverDir, '..', 'plugin.json');
  const env = options?.env ?? process.env;
  const hasDevHtmlOverride = Boolean(env.AUM_PLUGIN_APP_HTML?.trim());
  // Freeze both the matching app.html and the on-disk plugin version observed at server boot.
  // Comparing subsequent disk reads against bootDiskVersion prevents permanent false-positive banners
  // if a prerelease tag or bundle build differs from hardcoded PLUGIN_VERSION.
  const cachedAppHtml = hasDevHtmlOverride ? null : loadAppHtml(serverDir, env);
  const bootDiskVersion = readDiskPluginVersion(manifestPath) ?? PLUGIN_VERSION;

  const attachPendingVersion = (payload: DashboardPayload): DashboardPayload => {
    const diskVersion = readDiskPluginVersion(manifestPath);
    if (diskVersion && diskVersion !== bootDiskVersion) {
      return { ...payload, runningPluginVersion: bootDiskVersion, pendingPluginVersion: diskVersion };
    }
    return payload;
  };

  const server = new Server(
    {
      name: 'antigravity-usage-monitor',
      version: PLUGIN_VERSION,
    },
    {
      capabilities: {
        tools: {},
        resources: {},
      },
    },
  );

  server.setRequestHandler(ListResourcesRequestSchema, async () => ({
    resources: [
      {
        uri: DASHBOARD_RESOURCE_URI,
        name: 'Antigravity Usage Monitor Dashboard',
        description: 'Self-contained interactive MCP App dashboard for Antigravity Usage Monitor.',
        mimeType: MCP_APP_MIME_TYPE,
        _meta: {
          ui: {
            prefersBorder: false,
          },
        },
      },
    ],
  }));

  server.setRequestHandler(ReadResourceRequestSchema, async (request) => {
    const reqUri = request.params.uri;
    if (reqUri !== DASHBOARD_RESOURCE_URI && !LEGACY_DASHBOARD_RESOURCE_URIS.has(reqUri)) {
      throw new Error(`Unknown resource URI: ${reqUri}`);
    }
    const html = cachedAppHtml ?? loadAppHtml(serverDir, env);
    return {
      contents: [
        {
          uri: reqUri,
          mimeType: MCP_APP_MIME_TYPE,
          text: html,
          _meta: {
            ui: {
              prefersBorder: false,
            },
          },
        },
      ],
    };
  });

  server.setRequestHandler(ListToolsRequestSchema, async () => ({
    tools: getToolDefinitions(),
  }));

  server.setRequestHandler(CallToolRequestSchema, async (request) => {
    const toolName = request.params.name;
    const rawArgs = request.params.arguments ?? {};

    if (toolName === 'open_usage_dashboard') {
      const args = OpenDashboardArgs.parse(rawArgs);
      const payload = attachPendingVersion(
        await engine.buildPayload({
          viewMode: 'dashboard',
          selectedPeriod: (args.period as PeriodKey | undefined) ?? 'today',
          conversationId: args.conversationId,
        }),
      );
      return {
        content: [{ type: 'text', text: formatSummaryText(payload) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    if (toolName === 'get_usage_summary') {
      const args = UsageSummaryArgs.parse(rawArgs);
      const payload = attachPendingVersion(
        await engine.buildPayload({
          viewMode: 'inline_summary',
          selectedPeriod: (args.period as PeriodKey | undefined) ?? 'today',
          forceRescan: args.forceRescan,
        }),
      );
      return {
        content: [{ type: 'text', text: formatSummaryText(payload) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    if (toolName === 'get_session_usage') {
      const args = SessionUsageArgs.parse(rawArgs);
      const payload = attachPendingVersion(
        await engine.buildPayload({
          viewMode: 'inline_session',
          selectedPeriod: 'today',
          conversationId: args.conversationId,
          sessionLimit: args.limit ?? 20,
        }),
      );
      return {
        content: [{ type: 'text', text: formatSessionText(payload) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    if (toolName === 'get_quota' || toolName === 'get_quota_and_audit') {
      QuotaArgs.parse(rawArgs);
      const payload = attachPendingVersion(
        await engine.buildPayload({
          viewMode: 'inline_quota',
          selectedPeriod: 'today',
        }),
      );
      return {
        content: [{ type: 'text', text: formatQuotaText(payload) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    if (toolName === 'app_refresh_data') {
      const args = RefreshDataArgs.parse(rawArgs);
      const payload = attachPendingVersion(
        await engine.buildPayload({
          viewMode: (args.viewMode as ViewMode | undefined) ?? 'dashboard',
          selectedPeriod: (args.period as PeriodKey | undefined) ?? 'today',
          forceRescan: args.forceRescan,
          conversationId: args.conversationId,
        }),
      );
      return {
        content: [{ type: 'text', text: formatSummaryText(payload) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    if (toolName === 'app_set_preferences') {
      const args = SetPreferencesArgs.parse(rawArgs);
      engine.updatePreferences({
        language: args.language,
        currency: args.currency,
        billingDay: args.billingDay,
        cnyRate: args.cnyRate,
        collapsedSections: args.collapsedSections,
        showCollapsedPeakCost: args.showCollapsedPeakCost,
        markRoutingReadKeys: args.markRoutingReadKeys,
      });
      const payload = attachPendingVersion(
        await engine.buildPayload({
          viewMode: (args.viewMode as ViewMode | undefined) ?? 'dashboard',
          selectedPeriod: (args.period as PeriodKey | undefined) ?? 'today',
          conversationId: args.conversationId,
        }),
      );
      return {
        content: [{ type: 'text', text: formatSummaryText(payload) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    if (toolName === 'app_get_session_requests') {
      const args = SessionRequestsArgs.parse(rawArgs);
      const payload = await engine.getSessionRequests({
        conversationId: args.conversationId,
        forceRescan: args.forceRescan,
      });
      const prefs = engine.getPreferences();
      return {
        content: [{ type: 'text', text: formatSessionRequestsText(payload, prefs) }],
        structuredContent: payload as unknown as Record<string, unknown>,
      };
    }

    throw new Error(`Unknown tool: ${toolName}`);
  });

  return { server, engine };
}

export function parseDataDirArg(argv: string[]): string | undefined {
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--data-dir' && i + 1 < argv.length) {
      return argv[i + 1];
    }
    if (arg.startsWith('--data-dir=')) {
      return arg.slice('--data-dir='.length);
    }
    if (arg.startsWith('--data_dir=')) {
      return arg.slice('--data_dir='.length);
    }
  }
  return undefined;
}

export function startUninstallWatchdog(options: {
  manifestPath: string;
  intervalMs?: number;
  confirmMs?: number;
  onUninstalled: () => void | Promise<void>;
}): () => void {
  const intervalMs = Math.max(250, options.intervalMs ?? 2500);
  const confirmMs = Math.max(50, options.confirmMs ?? 500);
  // Only arm the watchdog if plugin.json existed when the server booted.
  if (fs.lstatSync(options.manifestPath, { throwIfNoEntry: false }) === undefined) {
    return () => {};
  }
  let stopping = false;
  let confirmTimer: ReturnType<typeof setTimeout> | null = null;
  const timer = setInterval(() => {
    if (stopping || confirmTimer !== null) return;
    const st = fs.lstatSync(options.manifestPath, { throwIfNoEntry: false });
    if (st === undefined) {
      // Double-check after confirmMs to stay immune to transient rename windows during fallback upgrades.
      confirmTimer = setTimeout(() => {
        confirmTimer = null;
        if (stopping) return;
        const recheck = fs.lstatSync(options.manifestPath, { throwIfNoEntry: false });
        if (recheck === undefined) {
          stopping = true;
          clearInterval(timer);
          void Promise.resolve(options.onUninstalled()).catch(() => {});
        }
      }, confirmMs);
      confirmTimer.unref();
    }
  }, intervalMs);
  timer.unref();
  return () => {
    stopping = true;
    clearInterval(timer);
    if (confirmTimer !== null) {
      clearTimeout(confirmTimer);
      confirmTimer = null;
    }
  };
}

async function main(): Promise<void> {
  const dataDir = parseDataDirArg(process.argv.slice(2));
  const selfDir = path.dirname(fileURLToPath(import.meta.url));
  const manifestPath = path.resolve(selfDir, '..', 'plugin.json');
  const { server, engine } = createUsageMonitorServer({
    pathOptions: { dataDir },
    serverDir: selfDir,
  });
  const transport = new StdioServerTransport();
  await server.connect(transport);
  startUninstallWatchdog({
    manifestPath,
    onUninstalled: async () => {
      engine.close({ flush: false });
      try {
        await server.close();
      } catch {
        // ignore shutdown errors
      }
      process.exit(0);
    },
  });
}

const isEntrypoint = (() => {
  try {
    const entry = process.argv[1];
    if (!entry) return false;
    const selfPath = fileURLToPath(import.meta.url);
    try {
      return fs.realpathSync(entry) === fs.realpathSync(selfPath);
    } catch {
      return path.resolve(entry) === path.resolve(selfPath);
    }
  } catch {
    return false;
  }
})();

if (isEntrypoint) {
  main().catch((err) => {
    process.stderr.write(
      `[antigravity-usage-monitor] fatal error: ${err instanceof Error ? err.stack ?? err.message : String(err)}\n`,
    );
    process.exit(1);
  });
}
