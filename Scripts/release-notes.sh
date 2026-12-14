#!/usr/bin/env bash
# Generate bilingual GitHub Release notes from CHANGELOG.zh-CN.md + CHANGELOG.md + install instructions.
# Usage: Scripts/release-notes.sh <version> [zip_sha256]
set -euo pipefail

VERSION="${1:?usage: Scripts/release-notes.sh <version> [zip_sha256]}"
VERSION="${VERSION#v}"
SHA="${2:-}"
cd "$(dirname "$0")/.."

extract_section() {
  local file="$1"
  [ -f "$file" ] || return 0
  awk -v v="$VERSION" '
    /^## / { if (found) exit; if (index($0, "## [" v "]") == 1) { found = 1; next } }
    found { print }
  ' "$file" | sed -e '/./,$!d'
}

zh_section="$(extract_section CHANGELOG.zh-CN.md)"
en_section="$(extract_section CHANGELOG.md)"

if [ -z "$zh_section" ] && [ -z "$en_section" ]; then
  echo "Neither CHANGELOG.md nor CHANGELOG.zh-CN.md has a section for $VERSION" >&2
  exit 1
fi

PLUGIN_SHA=""
if [ -f "dist/SHA256SUMS.txt" ]; then
  PLUGIN_SHA="$(grep "AntigravityUsageMonitor-Plugin-${VERSION}\.zip$" dist/SHA256SUMS.txt | awk '{print $1}' || true)"
fi

if [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.0($|[-+]) ]] && [ -f "docs/images/zh/plugin-sidebar.png" ] && [ -f "docs/images/zh/plugin-dashboard.png" ]; then
  cat <<PREVIEW
<table>
<tr>
<td width="34%" align="center" valign="top">
<img src="https://raw.githubusercontent.com/cassianpan/antigravity-usage-monitor/v${VERSION}/docs/images/zh/plugin-sidebar.png" alt="Antigravity Plugin Sidebar"><br>
<sub><b>右侧辅助面板（aux_pane）</b> · 当前会话三项拆解与毛玻璃气泡</sub>
</td>
<td width="66%" align="center" valign="top">
<img src="https://raw.githubusercontent.com/cassianpan/antigravity-usage-monitor/v${VERSION}/docs/images/zh/plugin-dashboard.png" alt="Antigravity Plugin Dashboard"><br>
<sub><b>全屏双栏看板（global）</b> · 左侧 356px 原生轨道 + 右侧焦点会话与可排序会话表</sub>
</td>
</tr>
</table>

PREVIEW
fi

if [ -n "$zh_section" ]; then
  printf '## 更新内容\n\n%s\n' "$zh_section"
fi

if [ -n "$en_section" ]; then
  if [ -n "$zh_section" ]; then
    printf '\n---\n\n'
  fi
  printf '## What'\''s New\n\n%s\n' "$en_section"
fi

cat <<NOTES

---

## Install / 安装与升级

### 1. macOS Menu Bar App — Homebrew Cask (Recommended / 推荐，免弹窗)

\`\`\`bash
# First-time install / 首次安装
brew tap cassianpan/antigravity-usage-monitor https://github.com/cassianpan/antigravity-usage-monitor
brew install --cask antigravity-usage-monitor

# Upgrade / 从旧版本升级
brew update && brew upgrade --cask antigravity-usage-monitor
\`\`\`

### 2. Antigravity Plugin — MCP App (macOS / Windows / Linux, Node.js 20+)

- **macOS 一键安装 / One-Click Install**：打开菜单栏客户端「**设置 › 通用 › Antigravity 插件**」，点击「**安装插件**」即可离线完成安装（Open **Settings › General › Antigravity Plugin** and click **Install**）。
- **Windows / Linux / 手动安装**：下载下方 \`AntigravityUsageMonitor-Plugin-$VERSION.zip\`，解压至：
  - macOS / Linux: \`~/.gemini/config/plugins/antigravity-usage-monitor/\`
  - Windows: \`%USERPROFILE%\\.gemini\\config\\plugins\\antigravity-usage-monitor\\\`

### 3. macOS App Archive (\`.dmg\` / \`.zip\`)

Download \`AntigravityUsageMonitor-$VERSION-macOS-arm64.dmg\` (or \`.zip\`) below and drag **Antigravity Usage Monitor.app** into \`/Applications\`.

Because this build is ad-hoc self-signed (not notarized by Apple), if macOS Gatekeeper blocks the first launch, choose **Open Anyway** in **System Settings › Privacy & Security**, or run:

\`\`\`bash
xattr -dr com.apple.quarantine "/Applications/Antigravity Usage Monitor.app"
\`\`\`

Requires macOS 15+ (Apple Silicon) for the menu bar app; Node.js 20+ for the cross-platform Antigravity plugin.
NOTES

if [ -n "$SHA" ] || [ -n "$PLUGIN_SHA" ]; then
  printf '\n### SHA-256 Checksums\n\n'
  if [ -n "$SHA" ]; then
    printf -- '- `AntigravityUsageMonitor-%s-macOS-arm64.zip`: `%s`\n' "$VERSION" "$SHA"
  fi
  if [ -n "$PLUGIN_SHA" ]; then
    printf -- '- `AntigravityUsageMonitor-Plugin-%s.zip`: `%s`\n' "$VERSION" "$PLUGIN_SHA"
  fi
fi
