# Antigravity Usage Monitor Plugin

跨平台（macOS / Windows / Linux）的 **Antigravity 插件（Plugin + MCP App）**，以**纯本地只读**方式统计本地对话 Token 与估算 API 费用、缓存节省、单会话消耗及官方 5h/周配额安全配速线。

- **纯本地只读**：不修改 `~/.gemini/antigravity-cli/settings.json`，不调用私有接口，不做网络请求。
- **隐私安全**：仅处理时间戳、模型名、Token 数量与会话标题，不读取也不持久化任何对话正文或命令原文。
- **费用口径**：所有金额均为按公开模型单价折算的**估算等值 API 费用（Estimated API-equivalent cost）**。
- **数据隔离**：插件账本与偏好设置保存在 Antigravity 分配的 `${PLUGIN_DATA}` 目录；在 macOS 上自动只读合并菜单栏客户端的历史账本，并实时继承客户端的账单日、语言、币种、汇率与周配额校准基准。

## 界面预览

<table>
<tr>
<td width="34%" align="center" valign="top">
<img src="../docs/images/zh/plugin-sidebar.png" alt="Antigravity 插件右侧辅助面板"><br>
<sub><b>右侧辅助面板（aux_pane）</b> · 当前会话三项拆解与毛玻璃悬停气泡</sub>
</td>
<td width="66%" align="center" valign="top">
<img src="../docs/images/zh/plugin-dashboard.png" alt="Antigravity 插件全屏双栏看板"><br>
<sub><b>全屏双栏看板（global）</b> · 左侧 356px 轨道 + 右侧焦点会话与可排序会话表</sub>
</td>
</tr>
</table>

## 前置要求

- **Node.js 20+**（推荐 **Node.js 22.5+** 以启用内置只读 `node:sqlite`，支持展示运行中 Agent 数量、会话标题、**Thinking Token 占比**与 **Orchestrator 子模型拆价**；低版本 Node 或缺失 DB 时自动优雅降级，不影响核心用量统计）。

## 安装方式

### 方式 1：macOS 客户端一键安装（推荐）

在 macOS 版 Antigravity Usage Monitor 客户端打开 **设置 › 通用 › Antigravity 插件**，点击一键安装即可离线部署（自动绑定本机可用的 Node.js 20+ 绝对路径，兼容 Homebrew / `fnm` / `mise` / `nvm` / `Volta`）。后续升级 macOS 客户端后，已安装的插件会在客户端启动时自动静默同步到最新版本；若 Antigravity 正在运行，看板顶部会自动提示点击 MCP Servers 的 **Restart** 或按 **`⌘R`** 切换至新版本。

### 方式 2：从 GitHub Release 手动安装（macOS / Windows / Linux）

1. 从 [GitHub Releases](https://github.com/cassianpan/antigravity-usage-monitor/releases/latest) 下载 `AntigravityUsageMonitor-Plugin-<version>.zip` 与 `SHA256SUMS.txt`。
2. 校验压缩包 SHA-256 与 `SHA256SUMS.txt` 中对应条目一致。
3. 将压缩包内容直接解压到 Antigravity 插件目录（确保 `plugin.json` 位于目录根层）：
   - **macOS / Linux**：`~/.gemini/config/plugins/antigravity-usage-monitor/`
   - **Windows**：`%USERPROFILE%\.gemini\config\plugins\antigravity-usage-monitor\`
4. Antigravity 会自动发现并加载插件，无需重启。可在左侧边栏、右侧辅助面板 `+` 菜单打开 **Usage Monitor**，或在对话中直接询问用量。

### 方式 3：本地源码构建与安装

```bash
# 1. 构建 MCP 服务端（单文件 dist/server.mjs）
cd plugin
npm install
npm run build:server

# 2. 构建前端单文件 UI（dist/app.html）
cd ui
npm install
npm run build

# 3. 安装到本地 Antigravity 插件目录
cd ..
npm run install:local
```

开发调试时也可使用 `node scripts/install-local.mjs --symlink` 建立软链接。

---

## 社区 Windows / 第三方客户端一键安装对接契约

以下契约供社区 Windows 客户端及其他第三方客户端实现「一键安装 / 检测更新 / 卸载」：

### 1. 标准安装路径

| 平台 | 插件安装目录 |
| --- | --- |
| Windows | `%USERPROFILE%\.gemini\config\plugins\antigravity-usage-monitor\` |
| macOS / Linux | `~/.gemini/config/plugins/antigravity-usage-monitor/` |

解压完成后，以下关键文件必须直接位于该目录内（无多余嵌套父目录）：

```text
antigravity-usage-monitor/
├── plugin.json
├── mcp_config.json
├── assets/
│   ├── brand-logo.svg
│   └── logo.svg
├── skills/usage-monitor/SKILL.md
└── dist/
    ├── server.mjs
    └── app.html
```

### 2. 版本检测与更新比对

- 读取 `<插件目录>/plugin.json` 中的顶层 `version` 字段（标准 SemVer，如 `"0.2.0"`）。
- 与 GitHub Release 最新 tag（去除前缀 `v` 后，如 `v0.2.0` → `0.2.0`）按语义化版本逐段比对；远端版本高于本地版本时提示可更新。

### 3. Release 资产命名与完整性校验

- **插件包文件名**：`AntigravityUsageMonitor-Plugin-<version>.zip`（例如 `AntigravityUsageMonitor-Plugin-0.2.0.zip`）。
- **校验清单文件名**：`SHA256SUMS.txt`（同一 Release 下，每行格式 `<64位十六进制SHA256>  <文件名>`）。
- **强制校验要求**：
  - 仅接受来自 `https://github.com/`、`https://objects.githubusercontent.com/` 或 `https://release-assets.githubusercontent.com/` 的 HTTPS 下载链接。
  - 下载完成后必须先在 `SHA256SUMS.txt` 中精确匹配 `AntigravityUsageMonitor-Plugin-<version>.zip`，并校验实际文件 SHA-256 完全一致；任何不匹配或缺失时中止安装。

### 4. 安全替换与卸载要求

- **防符号链接**：安装、更新、卸载前检查插件父目录与目标目录均不为符号链接 / Junction。
- **原子替换与防错位**：先解压到同父目录下的临时目录，验证 `plugin.json`、`mcp_config.json`、`dist/server.mjs`、`dist/app.html` 完整存在后再与旧目录原子交换（macOS 优先使用 `RENAME_SWAP` 单步互换），失败时回滚旧版本。更新时**不要**强杀运行中的旧 `server.mjs` 进程：`server.mjs` 启动时已将 `app.html` 与启动版本冻结在内存中防版本错位，并在磁盘 `plugin.json` 版本变化时于看板顶部提示重启 MCP Server 或按 `Cmd/Ctrl+R` 生效。
- **卸载边界**：卸载时一并清理插件安装目录与插件专属数据目录（`~/.gemini/antigravity/plugin_data/antigravity-usage-monitor/`、`plugin-data/` 及 `~/.gemini/antigravity-cli/plugin_data/antigravity-usage-monitor/`），不得触碰其他插件目录或 macOS 客户端自有数据目录；运行中的 `dist/server.mjs` 监测到 `plugin.json` 被移除并经 `500ms` 二次复核确认后自动退出，若卸载时 Antigravity 正在运行，提示用户按 `Cmd/Ctrl+R`（`View → Reload`）或重启 Antigravity 清除前端缓存的侧边栏图标。
- **运行时检测**：安装界面可检测 `PATH` 中是否存在可执行 `node`（建议 20+），缺失时提示用户安装 Node.js LTS。

---

## 外部扫描源与跨平台目录配置（T3 Code / 隔离 `agy` 目录）

插件除默认扫描 Antigravity 桌面端与 `agy` CLI 数据目录外，还支持统计第三方工具（如 **T3 Code**）使用 `--gemini-dir` / `--app-data-dir` 产生的隔离目录：

- **macOS 自动同步**：菜单栏客户端静默加入或手动添加的目录保存在 `~/Library/Application Support/AntigravityUsageMonitor/usage-monitor-sources-v1.json`，插件会在刷新时按文件与目录状态自动热加载其中已启用的来源；在客户端关闭或移除来源后，插件端也会同步停止扫描并在统计和会话列表中剔除该来源。
- **环境变量 `AUM_EXTRA_DATA_DIRS`（跨平台 / CI / 快速覆盖）**：在 `mcp_config.json` 或启动环境中传入额外数据根目录列表（macOS / Linux 使用 `:` 分隔，Windows 使用 `;` 分隔，支持多路径与 UNC 路径）：
  - 传入根目录应包含 `brain/`（例如 `~/.t3/userdata/providers/antigravity/<hash>/antigravity-acp`）。
  - 通过环境变量显式传入的目录会在当次运行直接生效，即使设置了 `AUM_BRAIN_DIR` 做测试隔离也不会被屏蔽。
- **插件本地配置文件（Windows / Linux / 无菜单栏客户端）**：可在 `${PLUGIN_DATA}/usage-monitor-sources-v1.json` 写入标准版本化配置：

```json
{
  "version": 1,
  "updatedAt": "2026-12-13T10:00:00Z",
  "sources": [
    {
      "id": "ext-t3-1",
      "label": "T3 Code",
      "rootPath": "/Users/alice/.t3/userdata/providers/antigravity/<hash>/antigravity-acp",
      "status": "enabled",
      "origin": "discovered",
      "discoveredBy": "t3code",
      "includeInQuotaCalibration": false,
      "createdAt": "2026-12-13T10:00:00Z",
      "updatedAt": "2026-12-13T10:00:00Z"
    }
  ],
  "ignoredPaths": []
}
```

> 安全说明：插件会逐段校验所有外部数据目录、子目录与 SQLite 数据库文件，遇到符号链接或目录联接时直接跳过，不读取任何越权目标。

---

## 本地开发与验证

```bash
cd plugin
npm run typecheck
npm test
npm run build:server
```
