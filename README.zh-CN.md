<div align="center">

<img src="docs/images/icon.png" width="112" alt="Antigravity Usage Monitor 图标">

# Antigravity Usage Monitor

**把 Antigravity 的官方配额与本地 Token 消耗，直接放进 macOS 菜单栏。**

通过官方 `agy` CLI 获取 5 小时 / 每周配额与安全线，结合本地对话日志统计缓存命中率、模型分布与 API 等效费用。<br>
纯 Swift 6 原生实现，零第三方依赖，零抓包。

[![Release](https://img.shields.io/github/v/release/cassianpan/antigravity-usage-monitor?style=flat-square&color=4F7BFF&label=release)](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-2b2b2b?style=flat-square&logo=apple&logoColor=white)](#安装方式)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-4a4a4a?style=flat-square)](LICENSE)
[![LINUX DO](https://img.shields.io/badge/LINUX_DO-Community-2b2b2b?style=flat-square)](https://linux.do)

[**下载最新版**](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest) · [English README](README.md) · [更新日志](CHANGELOG.zh-CN.md)

</div>

> [!NOTE]
> **非官方独立开源项目** — Antigravity Usage Monitor 是由社区独立开发与维护的 macOS 工具，**与 Google 无任何关联，未获得 Google 的官方认可或赞助**。文中涉及的产品名称与商标均归其各自所有者所有。

## 核心特性

<table>
<tr>
<td width="50%" valign="top">

**官方配额，不做猜测**<br>
通过官方 `agy` CLI 的 `statusLine` 契约读取 5 小时与每周额度（`gemini-5h`、`gemini-weekly`、`3p-5h`、`3p-weekly`），绝不抓包、不调未公开接口、不读系统钥匙串。

</td>
<td width="50%" valign="top">

**菜单栏与面板按需定制**<br>
菜单栏默认仅显示纯白/纯黑单色倒置反重力图标（同步刷新时点亮彩色流光）与 5 小时用量百分比；可在设置中一键开关周限额、缓存命中率、今日消费或上下文占比，面板各模块均支持「详细 / 简洁 / 隐藏」。

</td>
</tr>
<tr>
<td valign="top">

**安全线提前预警节奏**<br>
每条配额进度条都带有白色安全线刻度，直观显示按当前时间进度消耗到哪里刚好撑到重置；超速即高亮预警，超过重置时间后本地自动归零。

</td>
<td valign="top">

**后台静默同步**<br>
通过后台 PTY 以临时 `--settings` 会话静默拉取最新官方配额——无需常驻打开终端、不消耗任何模型 Token，也不会篡改你的 `~/.gemini/antigravity/settings.json`。

</td>
</tr>
<tr>
<td valign="top">

**消耗、Thinking 占比与 Orchestrator 拆价**<br>
增量解析本地 `transcript.jsonl` 并只读关联会话 DB `gen_metadata`，统计本期/本周/今日 API 等效费用（USD / CNY）、缓存命中率与节省金额、**Thinking Token 占比**、**Orchestrator 真实子模型拆价**及 14 天趋势柱图。

</td>
<td valign="top">

**原生轻量，零第三方依赖**<br>
纯 Swift 6 + SwiftUI + AppKit 打造（macOS 15+ Apple Silicon），深色半透明毛玻璃浮层面板、悬停提示气泡、**精确流式输出速度（`tok/s`）与平均首字延迟（`TTFT`）**及本地提醒通知。

</td>
</tr>
</table>

## 界面预览

### macOS 菜单栏客户端

<table>
<tr>
<td width="44%" align="center" valign="top">
<img src="docs/images/zh/panel.png" alt="Antigravity Usage Monitor 主面板"><br>
<sub><b>主面板</b> · 官方配额与安全线、输出速度、消耗统计与 14 天趋势</sub>
</td>
<td width="56%" align="center" valign="top">
<img src="docs/images/zh/settings.png" alt="Antigravity Usage Monitor 设置窗口"><br>
<sub><b>设置 › 菜单栏</b> · 实时菜单栏预览与一键点击开关列</sub>
</td>
</tr>
</table>

### Antigravity 插件（MCP App · 跨平台）

<table>
<tr>
<td width="34%" align="center" valign="top">
<img src="docs/images/zh/plugin-sidebar.png" alt="Antigravity 插件右侧辅助面板"><br>
<sub><b>右侧辅助面板（aux_pane）</b> · 当前会话三项拆解、安全线与半透明毛玻璃气泡</sub>
</td>
<td width="66%" align="center" valign="top">
<img src="docs/images/zh/plugin-dashboard.png" alt="Antigravity 插件全屏双栏看板"><br>
<sub><b>全屏双栏看板（global）</b> · 左侧 356px 原生轨道 + 右侧焦点会话与可排序会话明细表</sub>
</td>
</tr>
</table>

## 安装方式

> **Windows / Linux 用户？** 可直接安装下方的跨平台 **Antigravity 插件（MCP App）**，在 Antigravity 内部使用侧边栏面板、全屏看板与对话查询功能。如果你需要独立的 Windows 原生系统托盘客户端，可前往 [@imhu](https://github.com/imhu) 维护的独立项目 [**cc-usage-monitor**](https://github.com/imhu/cc-usage-monitor)。

### Antigravity 插件 · MCP App（macOS / Windows / Linux）

无需脱离 IDE，直接在 Antigravity 左侧栏全屏页、右侧辅助面板 `+` 菜单和对话内联卡片中查看配额、周期花费、缓存命中率、**Thinking Token 占比**、**Orchestrator 子模型拆价**与单会话估算开销（需本机具备 **Node.js 20+**，推荐 **22.5+** 启用内置只读 `node:sqlite`）：

- **macOS（客户端离线一键安装与静默同步）**：打开菜单栏客户端「**设置 › 通用 › Antigravity 插件**」，点击「**安装插件**」即可离线部署并自动绑定本机可用的 Node.js 20+（兼容 Homebrew / `fnm` / `mise` / `nvm` / `Volta`）。后续升级客户端时已安装的插件会自动静默同步，看板顶部会提示重启 MCP Server 或按 `⌘R` 切换至新版本。
- **Windows / Linux / 手动安装**：前往 [GitHub Releases](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest) 下载 `AntigravityUsageMonitor-Plugin-<version>.zip`，解压至：
  - macOS / Linux：`~/.gemini/config/plugins/antigravity-usage-monitor/`
  - Windows：`%USERPROFILE%\.gemini\config\plugins\antigravity-usage-monitor\`
- **第三方客户端集成规范**：标准目录结构、`plugin.json` 版本检测与 `SHA256SUMS.txt` 校验约定详见 [`plugin/README.md`](plugin/README.md)。

### 方式一：Homebrew Cask（macOS 菜单栏客户端 · 推荐，免弹窗）

```bash
brew tap cassianpan/antigravity-usage-monitor https://github.com/cassianpan/antigravity-usage-monitor
brew install --cask antigravity-usage-monitor
```

安装脚本会自动清除 macOS 的 `com.apple.quarantine` 隔离标记，安装完成后可直接打开使用，无需手动放行。

### 方式二：GitHub Releases（`.dmg` 或 `.zip`）

前往 [GitHub Releases](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest) 下载最新的 `AntigravityUsageMonitor-*-macOS-arm64.dmg`（或 `.zip`），将 **`Antigravity Usage Monitor.app`** 拖入 `/Applications` 即可使用。

### 方式三：从源码构建

需要 macOS 15+ 及 Swift 6（Xcode 16+ 或 Apple Command Line Tools）：

```bash
git clone https://github.com/cassianpan/antigravity-usage-monitor.git
cd antigravity-usage-monitor
make test
make app
make dmg # 可选：在 dist/ 目录生成 .dmg 安装镜像
```

### 自签说明与首次打开放行

本项目为开源 **ad-hoc 自签名**打包（`codesign --force --deep --sign -`），未经过付费 Apple Developer ID 公证。因此通过浏览器下载 `.dmg` / `.zip` 首次打开时，macOS Gatekeeper 可能会弹出“Apple 无法验证……”。

任选以下一种方式放行即可：

1. **系统设置放行（图形界面）**：在弹窗中点击「完成」→ 打开「系统设置 › 隐私与安全性」→ 滑到底部点击「仍要打开」。
2. **终端一行命令放行**：
   ```bash
   xattr -dr com.apple.quarantine "/Applications/Antigravity Usage Monitor.app"
   ```

如需在本地重新自签（或使用你自己钥匙串里的代码签名证书重签）：

```bash
# 本地 ad-hoc 自签
codesign --force --deep --sign - "/Applications/Antigravity Usage Monitor.app"

# 或使用本机钥匙串中的自建/个人证书签名
codesign --force --deep --sign "<你的证书名称>" "/Applications/Antigravity Usage Monitor.app"
```

## 隐私、数据来源与免责声明

本项目严格区分官方配额数据与本地统计数据，不触碰任何登录凭据或未公开接口：

| 数据类别 | 来源 | 说明 |
| :--- | :--- | :--- |
| **官方配额与订阅** | 官方 `agy` CLI `statusLine` JSON | 5 小时 / 每周额度、重置时间、订阅档位、账号邮箱 |
| **本地消耗统计** | `~/.gemini/antigravity/brain/**/transcript.jsonl`、默认 CLI 及已确认的外部目录 | 新增输入 / 缓存命中 / 输出 Token、缓存命中率、模型分布、API 等效估算费用 |
| **会话遥测增强** | `<数据目录>/conversations/<id>.db`（只读 `gen_metadata`） | 仅提取数值与模型枚举（`thinkingTokens`、`ttftMs`、`streamingMs`、真实子模型），绝不读取对话正文；缺失时静默回退 `transcript.jsonl` |
| **运行中 Agent** | 本地 SQLite `conversation_summaries.db`（只读） | 顶层运行中会话数、任务标题、外部工具来源标签与子 Agent 计数 |
| **抓包 / 凭据读取** | **无** | 零抓包、零未公开 HTTP 接口、零 Keychain 与 OAuth 凭据访问 |

### 外部扫描源（T3 Code 与自定义隔离目录）

通过 `--gemini-dir` 或 `--app-data-dir` 启动隔离目录的第三方工具（例如 **T3 Code** 的 `~/.t3/userdata/providers/antigravity/<hash>/antigravity-acp`）不会混入默认目录，应用按以下规则纳入统计：

- **静默发现与单独剔除（macOS 客户端）**：自动识别的第三方工具或进程目录会静默加入本地统计，可在 **设置 › 数据** 中单独关闭开关、移除（不再被后台重加）、重命名或手动选择文件夹（含 4 态目录预检，默认显示隐藏目录）。关闭或移除后立即从统计和会话中剔除，底层账本保留备份，重新加入即可恢复。
- **独立来源标识与配额校准隔离**：已启用的外部来源会在会话和运行中 Agent 中显示对应标签（如 `T3 Code`）；为避免不同账号间的消耗互相干扰，外部目录默认不参与主账号的周限额校准计算，可按目录单独开启。
- **跨端共享配置与插件同步**：目录配置保存于 `~/Library/Application Support/AntigravityUsageMonitor/usage-monitor-sources-v1.json`（`0600` 权限），MCP App 插件会自动热加载其中已启用的来源。Windows / Linux 或独立使用插件时，可通过环境变量 `AUM_EXTRA_DATA_DIRS`（macOS/Linux 用 `:` 分隔，Windows 用 `;` 分隔）或 `${PLUGIN_DATA}/usage-monitor-sources-v1.json` 配置。所有路径逐段拒绝符号链接与目录联接。

**免责声明**：本项目为非官方独立开源工具，按 MIT 协议以“现状（AS IS）”提供，与 Google 无任何关联。本工具不提取、不代理、不复用任何 OAuth Token，也不代发任何模型推理请求，官方配额快照均由用户本机官方 `agy` CLI 通过 `statusLine` 机制生成。请在使用任何第三方伴生工具时自行遵守服务提供商的相关服务条款（ToS）。

## 参考 / Fork 适配其他 AI Agent

如果你想为其他 AI 编程工具（如 **Codex**、**Cursor**、**OpenCode**、**Gemini CLI** 或自研 Agent）做一个同款原生 macOS 菜单栏用量监控，**非常欢迎直接 Fork、参考或复制本仓库的代码！**

项目结构特意保持了清晰的两层解耦：
- `Sources/UsageCore/`：核心数据模型、增量 JSONL 日志解析器、聚合器、配额评估器、价格目录与 CLI 同步器——只需替换或扩展解析器与配额同步器，即可快速接入任意 Agent 的本地日志和额度源。
- `Sources/AntigravityUsageMonitor/`：纯 SwiftUI + AppKit 打造的毛玻璃浮层面板、菜单栏渲染器、悬停提示与设置窗口，几乎可以直接复用。

## 致谢

- [**claude-usage-monitor**](https://github.com/kittors/claude-usage-monitor)（[@kittors](https://github.com/kittors)）：本项目深受其启发，无论是菜单栏信息密度、配额安全线设计、深色毛玻璃面板质感，还是对 macOS 原生体验的打磨，都参考并致敬了原项目的优秀理念。
- [**cc-usage-monitor**](https://github.com/imhu/cc-usage-monitor)（[@imhu](https://github.com/imhu)）：由另一位开发者独立构建并维护的 Windows 版本，支持 Antigravity 与 Claude 用量监控。

## 开源协议

[MIT](LICENSE)
