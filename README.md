<div align="center">

<img src="docs/images/icon.png" width="112" alt="Antigravity Usage Monitor icon">

# Antigravity Usage Monitor

**Your exact Antigravity limits and local token spend, right in the menu bar.**

Official 5-hour and weekly quota from the `agy` CLI, paired with local transcript analytics<br>
for cache hit rate, model split, and API-equivalent spend. Native Swift 6, zero dependencies, zero packet capture.

[![Release](https://img.shields.io/github/v/release/cassianpan/antigravity-usage-monitor?style=flat-square&color=4F7BFF&label=release)](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-2b2b2b?style=flat-square&logo=apple&logoColor=white)](#install)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-4a4a4a?style=flat-square)](LICENSE)
[![LINUX DO](https://img.shields.io/badge/LINUX_DO-Community-2b2b2b?style=flat-square)](https://linux.do)

[**Download**](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest) · [中文说明](README.zh-CN.md) · [Changelog](CHANGELOG.md)

</div>

> [!NOTE]
> **Unofficial & Independent Open-Source Project** — Antigravity Usage Monitor is an independent, community-maintained macOS utility and is **not affiliated with, endorsed by, or sponsored by Google**. All product names and trademarks belong to their respective owners.

## Highlights

<table>
<tr>
<td width="50%" valign="top">

**Official limits, never guessed**<br>
Reads official 5-hour and weekly buckets (`gemini-5h`, `gemini-weekly`, `3p-5h`, `3p-weekly`) through the official `agy` CLI `statusLine` contract — no packet capture, no private APIs, no Keychain access.

</td>
<td width="50%" valign="top">

**Only what you want in the menu bar**<br>
Shows the 5-hour usage percentage by default alongside an inverted monochrome Antigravity mark that lights up with flowing color during sync. Optionally add Weekly, Cache Hit Rate, Today's Spend, or Context, and configure every panel section as Detailed, Simple, or Hidden.

</td>
</tr>
<tr>
<td valign="top">

**See a limit coming with Safe Line**<br>
Each quota bar includes a white safe-pace tick showing how much you can spend by now and still last until reset. Usage past the pace line turns warm/red, and expired windows auto-zero locally.

</td>
<td valign="top">

**Silent background sync**<br>
Syncs fresh official quota silently via an ephemeral `agy --settings` session in a background PTY — without keeping Terminal open, spending LLM tokens, or modifying your `~/.gemini/antigravity/settings.json`.

</td>
</tr>
<tr>
<td valign="top">

**Spend, Thinking share & Orchestrator split**<br>
Parses local `transcript.jsonl` incrementally and reads conversation DB `gen_metadata` in read-only mode to compute API-equivalent spend (USD / CNY), cache savings, **Thinking token breakdown**, **Orchestrator child-model pricing**, and a 14-day trend bar chart.

</td>
<td valign="top">

**Native, fast & zero-dependency**<br>
Built with pure Swift 6 + SwiftUI + AppKit for macOS 15+ (Apple Silicon). Zero third-party Swift packages, translucent dark frosted glass panel, hover tooltips, **exact streaming output speed (`tok/s`) & mean `TTFT`**, and optional local alerts.

</td>
</tr>
</table>

## Screenshots

### macOS Menu Bar App

<table>
<tr>
<td width="44%" align="center" valign="top">
<img src="docs/images/en/panel.png" alt="Antigravity Usage Monitor panel"><br>
<sub><b>The panel</b> · official limits with safe lines, output speed, spend & 14-day trend</sub>
</td>
<td width="56%" align="center" valign="top">
<img src="docs/images/en/settings.png" alt="Antigravity Usage Monitor settings"><br>
<sub><b>Settings › Menu Bar</b> · live preview and one-click column toggles</sub>
</td>
</tr>
</table>

### Antigravity Plugin (MCP App · Cross-Platform)

<table>
<tr>
<td width="34%" align="center" valign="top">
<img src="docs/images/en/plugin-sidebar.png" alt="Antigravity Plugin side pane"><br>
<sub><b>Auxiliary Side Pane (aux_pane)</b> · current session cost split, safe lines & frosted hover tips</sub>
</td>
<td width="66%" align="center" valign="top">
<img src="docs/images/en/plugin-dashboard.png" alt="Antigravity Plugin full-page dashboard"><br>
<sub><b>Full-Page Dashboard (global)</b> · fixed 356px rail + focused session inspector & sortable session table</sub>
</td>
</tr>
</table>

## Install

> **Using Windows or Linux?** Install the cross-platform **Antigravity Plugin (MCP App)** below to open the full usage dashboard and chat tools directly inside Antigravity. If you want a standalone native Windows system-tray utility, check out [**cc-usage-monitor**](https://github.com/imhu/cc-usage-monitor) by [@imhu](https://github.com/imhu).

### Antigravity Plugin — MCP App (macOS / Windows / Linux)

Run the usage dashboard right inside Antigravity (left sidebar full-page view, right auxiliary pane `+` menu, and inline chat cards) with official quotas, spend, **Thinking token breakdown**, **Orchestrator child-model pricing**, and per-session costs (requires **Node.js 20+**, **22.5+** recommended for built-in read-only `node:sqlite`):

- **macOS (One-Click Install & Silent Sync):** Launch **Antigravity Usage Monitor**, open **Settings › General › Antigravity Plugin**, and click **Install** — automatically binds your local Node.js 20+ binary (Homebrew / `fnm` / `mise` / `nvm` / `Volta`). Future app upgrades silently sync installed plugins in the background and display a top banner to restart the MCP server or press `⌘R`.
- **Windows / Linux / Manual:** Download `AntigravityUsageMonitor-Plugin-<version>.zip` from [GitHub Releases](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest) and extract its contents into:
  - macOS / Linux: `~/.gemini/config/plugins/antigravity-usage-monitor/`
  - Windows: `%USERPROFILE%\.gemini\config\plugins\antigravity-usage-monitor\`
- **Third-Party Client Integration:** See [`plugin/README.md`](plugin/README.md) for the standardized directory layout, `plugin.json` version check, and SHA-256 verification spec.

### Option 1: Homebrew Cask (macOS Menu Bar App — Recommended)

```bash
brew tap cassianpan/antigravity-usage-monitor https://github.com/cassianpan/antigravity-usage-monitor
brew install --cask antigravity-usage-monitor
```

The Cask automatically clears the macOS quarantine attribute during installation, so you can launch the app right away without a Gatekeeper warning.

### Option 2: GitHub Releases (`.dmg` or `.zip`)

Download the latest `AntigravityUsageMonitor-*-macOS-arm64.dmg` (or `.zip`) from [GitHub Releases](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest), drag **`Antigravity Usage Monitor.app`** into `/Applications`, and launch.

### Option 3: Build from Source

Requires macOS 15+ and Swift 6 (Xcode 16+ or Apple Command Line Tools):

```bash
git clone https://github.com/cassianpan/antigravity-usage-monitor.git
cd antigravity-usage-monitor
make test
make app
make dmg # optional: generates dist/AntigravityUsageMonitor-*-macOS-arm64.dmg
```

### Code Signing & First-Launch Gatekeeper Note

Release builds are **ad-hoc self-signed** (`codesign --force --deep --sign -`) rather than notarized with a paid Apple Developer ID. If you download `.dmg` or `.zip` via a browser, macOS Gatekeeper may block the first launch with *"Apple could not verify..."*.

You can allow it in either way:

1. **System Settings (GUI):** Click **Done** on the warning dialog, open **System Settings › Privacy & Security**, scroll to the bottom, and click **Open Anyway**.
2. **Terminal (one-liner):**
   ```bash
   xattr -dr com.apple.quarantine "/Applications/Antigravity Usage Monitor.app"
   ```

If you want to re-sign the app locally (e.g., ad-hoc or with your own local Keychain certificate):

```bash
# Ad-hoc self-sign
codesign --force --deep --sign - "/Applications/Antigravity Usage Monitor.app"

# Or sign with your own Keychain certificate
codesign --force --deep --sign "<Your Certificate Name>" "/Applications/Antigravity Usage Monitor.app"
```

## Privacy, Data Sources & Disclaimer

This project strictly separates official quota from local analytics and never touches credentials or private endpoints:

| Data | Source | Scope |
| :--- | :--- | :--- |
| **Official Quota & Plan** | Official `agy` CLI `statusLine` JSON | 5-hour / weekly limits, reset timestamps, plan tier, account email |
| **Local Usage Analytics** | `~/.gemini/antigravity/brain/**/transcript.jsonl`, CLI logs, & confirmed external sources | Input / cache-read / output tokens, cache hit rate, model split, API-equivalent cost |
| **Conversation Telemetry** | `<dataRoot>/conversations/<id>.db` (read-only `gen_metadata`) | Extracts numeric metrics and model enums only (`thinkingTokens`, `ttftMs`, `streamingMs`, child models); never reads prompts or message text; falls back cleanly to `transcript.jsonl` |
| **Running Agents** | Local SQLite `conversation_summaries.db` (read-only) | Active top-level agent count, session titles, external source labels, and nested subagent counts |
| **Network / Credentials** | **None** | Zero packet capture, zero undocumented HTTP endpoints, zero Keychain or OAuth token access |

### External CLI & Agent Data Sources

Third-party tools that launch `agy` with an isolated directory (such as **T3 Code** under `~/.t3/userdata/providers/antigravity/<hash>/antigravity-acp`, or processes with `--gemini-dir` / `--app-data-dir`) write transcripts outside the default desktop and CLI folders:

- **Silent discovery & per-source opt-out (macOS App):** Detected harnesses and running isolated `agy` processes are added automatically without interrupting the panel. Open **Settings › Data** to disable, remove (suppressing future silent re-adds), rename, or manually add folders via a 4-state directory check. Disabling or removing a source immediately excludes its usage and sessions while keeping its backup in your local ledger.
- **Cross-account quota calibration:** Confirmed external sources appear with source tags (e.g., `T3 Code`) across sessions and running agents while keeping weekly quota calibration disabled by default (`includeInQuotaCalibration: false`) so separate accounts do not skew your primary weekly pace estimate.
- **Shared configuration & Plugin sync:** Confirmed entries live in `~/Library/Application Support/AntigravityUsageMonitor/usage-monitor-sources-v1.json` (`0600`) and hot-reload in the Antigravity MCP App plugin. On Windows, Linux, or standalone plugin setups, set `AUM_EXTRA_DATA_DIRS` (`;` separated on Windows, `:` on macOS/Linux) or configure `${PLUGIN_DATA}/usage-monitor-sources-v1.json`. All data paths reject symlinks segment-by-segment.

**Disclaimer:** This is an unofficial, independent open-source utility provided "as is" under the MIT License. It does not extract, proxy, or reuse OAuth tokens, nor does it route any LLM requests on your behalf — official quota snapshots are produced locally by your own official `agy` CLI installation. Users remain responsible for complying with Google's Terms of Service when using any third-party utility alongside Antigravity.

## Fork & Adapt for Other AI Agents

Want a similar native macOS menu bar monitor for another AI coding agent (such as **Codex**, **Cursor**, **OpenCode**, **Gemini CLI**, or an internal agent)? **Feel free to fork, copy, or reuse any part of this codebase!**

The repository is intentionally split into two clean layers:
- `Sources/UsageCore/` — Data models, incremental JSONL transcript parser, aggregator, quota evaluator, pricing catalog, and CLI syncer. Swap or adapt the parser/syncer to point at your target agent's local logs and quota source.
- `Sources/AntigravityUsageMonitor/` — Pure SwiftUI + AppKit translucent floating panel, menu bar renderer, tooltips, and settings window. Ready to reuse with minimal changes.

## Credits & Acknowledgements

- [**claude-usage-monitor**](https://github.com/kittors/claude-usage-monitor) by [@kittors](https://github.com/kittors) — This project is deeply inspired by its menu bar density, safe-pace line concept, frosted glass panel aesthetics, and attention to native macOS craft.
- [**cc-usage-monitor**](https://github.com/imhu/cc-usage-monitor) by [@imhu](https://github.com/imhu) — Built and maintained independently for Windows users, supporting both Antigravity and Claude usage monitoring.

## License

[MIT](LICENSE)
