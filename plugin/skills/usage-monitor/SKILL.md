---
name: usage-monitor
description: Query local Antigravity token usage, estimated API-equivalent spend, cache savings, per-session costs, official 5h/weekly quota safe-pace lines, and background safety audit overhead. Use when the user asks how much they spent today/this week/this month, how much the current session cost, whether they are over their 5h or weekly quota pace, or wants to open the usage dashboard.
---

# Antigravity Usage Monitor

This plugin provides strictly local, read-only visibility into Antigravity usage metrics.

## Core Principles

- **Strictly local and read-only**: Reads local transcript logs (`~/.gemini/antigravity/brain/**/transcript.jsonl`), local `statusLine` snapshots (`~/.gemini/antigravity-cli/usage-monitor-snapshot.json`), local `conversation_summaries.db`, and local safety monitor logs. Never modifies `~/.gemini/antigravity-cli/settings.json`, never makes network calls, and never reads or returns prompt or reply text.
- **Estimated API-equivalent cost**: All monetary figures are **estimated API-equivalent costs** calculated from public model list prices and local token counts, not official subscription billing statements. State this distinction clearly when quoting dollar/CNY amounts.

## Tool Selection

| User Intent | Tool to Call | Notes |
| --- | --- | --- |
| Overall spend, tokens, cache hit rate, model breakdown (`5h` / `today` / `week` / `month` / `all`) | `get_usage_summary` | Pass `period` matching the requested window (`5h`, `today`, `week`, `month`, `all`). Renders an inline summary card. |
| Current session cost, specific conversation cost, or top recent sessions | `get_session_usage` | Pass optional `conversationId` (full ID, short prefix, or title keyword) and `limit`. Renders an inline session card. |
| Official 5h / weekly quota, reset countdown, safe-pace line, or background safety audit burn / 429s | `get_quota_and_audit` | Pass optional `auditWindow` (`5h`, `today`, `week`). Renders an inline quota & audit card. |
| Open the full interactive dashboard or side panel | `open_usage_dashboard` | Optional `period` and `auditWindow`. Can be opened with `{}` from the side pane `+` menu or left sidebar. |

## Reporting Guidelines

1. Always distinguish **official quota percentages** (from the local `statusLine` snapshot) from **estimated API-equivalent spend** (computed from local `transcript.jsonl`).
2. If `officialQuota.hasSnapshot` is `false`, tell the user no local `statusLine` snapshot was found and share `officialQuota.setupHintCommand` without modifying any config files on their behalf.
3. If `safetyAudit.shouldDisplay` is `false`, do not alarm the user — simply note that no background safety audit events were detected in local logs.
4. Keep replies concise when an inline MCP App card is rendered, highlighting the key numbers rather than repeating every table row.
