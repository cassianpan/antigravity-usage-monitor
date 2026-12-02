# 跨平台 Antigravity 插件（Plugin + MCP App）

- 状态：已对齐
- 更新时间：2026-12-02

## 目标
在本仓库 `plugin/` 目录下新增一个跨平台（macOS / Windows / Linux）的 **Antigravity 插件（Plugin + MCP App）**，以纯本地只读方式读取 Antigravity 本地对话日志、官方 `statusLine` 快照与后台安全审查日志，在 Antigravity 内部提供交互式用量看板和对话内查询工具，同时保持现有 macOS Swift App 的代码结构与发版流程零侵入。

## 边界与合规底线
- **纯本地只读**：仅读取 Antigravity 落盘的本地文件，不修改 `~/.gemini/antigravity-cli/settings.json`，不调用未公开私有 RPC，不做网络抓包。
- **隐私与口径**：MCP 工具与前端 UI 仅处理纯数字指标、模型名、时间戳与会话标题，绝不读取或回传对话正文与命令原文；费用均明确标注为**估算等值 API 费用（Estimated API-equivalent cost）**。
- **数据隔离**：插件自有账本与偏好文件仅写入 Antigravity 分配的 `${PLUGIN_DATA}`，绝不写入 macOS 菜单栏 App 的 `~/Library/Application Support/AntigravityUsageMonitor/`。

## 已确定的决策

### D1：功能范围采用「全量对齐 + 优雅降级」
- 决定：
  - **跨平台全量可用**：本地 `transcript.jsonl` 增量解析、周期花费与 Token 统计（5h / 今日 / 本周 / 本月账单周期 / 全部）、14/30 天趋势、缓存命中率与缓存节省、按模型拆解、**单会话消耗明细与排行（支持查看当前/指定会话估算开销）**。
  - **按需自动展示与优雅降级**：
    - 官方 5h / 周配额与安全配速线：检测到本地 `statusLine` 快照即展示；未配置快照时显示纯只读引导提示与可复制配置命令。
    - 后台安全审查损耗：在 macOS / Windows / Linux 对应日志路径检测到审查日志或账本时展示，否则静默隐藏。
    - 运行中 Agent 指示：在 Node 22.5+ 内置 `node:sqlite` 可用且 `conversation_summaries.db` 存在时只读展示；低版本 Node 或数据库缺失时优雅跳过。
- 来源：用户确认

### D2：技术栈采用「全 TypeScript / Node.js 单文件打包」
- 决定：
  - 插件目录收敛在 `plugin/`，前后端统一使用 TypeScript，共享 `structuredContent` 类型定义。
  - 服务端通过 `esbuild` 打包为单个零外部依赖文件 `dist/server.mjs`，前端基于 `@modelcontextprotocol/ext-apps` 打包为单文件 `dist/app.html`。
  - `mcp_config.json` 仓库源码模板与手动安装压缩包保持 `node "${PLUGIN_ROOT}/dist/server.mjs" --data-dir "${PLUGIN_DATA}"`；macOS 客户端一键安装或自动同步落盘时，自动探测本机可用的独立 Node.js 20+ 稳定路径（支持 Homebrew / `fnm` / `mise` / `nvm` / `Volta`）并写入目标 `mcp_config.json` 的 `command` 字段，避免 GUI 宿主脱离 shell `PATH` 触发 `spawn node ENOENT`。
- 来源：用户确认

### D3：模型价目表唯一来源与历史账本隔离
- 决定：
  - 在仓库根目录建立 `shared/pricing-catalog.json` 作为模型公开单价（含日期生效规则与长上下文阶梯价）的唯一数据源。
  - `plugin/` 构建时内联该 JSON；Swift 侧保持 `PricingCatalog.swift` 零运行时资源变动，并在测试与 CI 中逐条校验 `PricingCatalog.swift` 与 `shared/pricing-catalog.json` 完全一致。
  - 插件自身的历史数字账本与用户偏好（中英文、USD/CNY、账单日）持久化在 `${PLUGIN_DATA}`（`0600` 权限、防符号链接、原子落盘）。在 macOS 上若检测到菜单栏 App 已有的 `usage-monitor-ledger-v1.json` / `usage-monitor-safety-audit-v1.json`，以**只读合并**方式兼容历史记录，绝不反向回写。
- 来源：用户确认

### D4：交互入口采用「三入口 + 100% 纯只读」
- 决定：
  - **三入口形态**：同一份响应式单文件 `dist/app.html` 自动跟随宿主明暗主题变量（`applyDocumentTheme` + `applyHostStyleVariables`），通过 `com.google.antigravity/ui.entrypoints` 注册：
    1. **`global`（左侧边栏全屏看板）**：宽屏多列分析视图（KPI 卡片、官方配额安全线、趋势图、模型拆解、单会话消耗搜索与排行、后台审查明细、偏好设置）。
    2. **`aux_pane`（右侧辅助面板 `+` 菜单）**：窄屏紧凑卡片布局，方便编码时常驻对照。
    3. **对话内联卡片 + Skill（`skills/usage-monitor/SKILL.md`）**：提供只读 MCP 工具（总览、单会话消耗、官方配额与后台审查），支持在对话中直接询问并内联渲染可视化卡片。
  - **严格纯只读**：插件不提供修改 `~/.gemini/antigravity-cli/settings.json` 的写入工具；对 `global` 视图按 `app.getHostCapabilities()` 隐藏依赖对话上下文的操作按钮。
- 来源：用户确认

### D5：源码入库 + Release 自动打零依赖插件 Zip
- 决定：
  - Git 仅提交 `plugin/` 源码、配置模板、测试与图标，不提交编译产物 `plugin/dist/`。
  - GitHub Actions `ci.yml` 新增插件构建、单元测试与 `shared/pricing-catalog.json` 双端一致性校验 job。
  - GitHub Actions `release.yml` 在 `v*` 发版时额外打包发布 `AntigravityUsageMonitor-Plugin-<version>.zip`（内含 `plugin.json`、`mcp_config.json`、`skills/`、`assets/` 与构建好的 `dist/server.mjs`、`dist/app.html`），并纳入 `SHA256SUMS.txt`；同时提供本地安装脚本支持软链/安装到 `~/.gemini/config/plugins/antigravity-usage-monitor/` 便于开发与实机验证。
- 来源：用户确认

### D6：客户端一键安装与社区 Windows 对接契约
- 决定：
  - **macOS 客户端离线一键安装与静默同步**：构建 `.app`（`Scripts/build-app.sh` 与 `release.yml`）时将构建好的零依赖插件包内置到 `Antigravity Usage Monitor.app/Contents/Resources/AntigravityPlugin/`；在 App「设置 › 通用」新增 **Antigravity 插件** 区块，展示当前状态（未安装 / 已安装版本 / 可更新 / 已绑定 Node 失效）并提供一键安装、更新与卸载（防符号链接校验 + 优先 `RENAME_SWAP` 单步原子交换写入 `~/.gemini/config/plugins/antigravity-usage-monitor/`；客户端启动时若检测到插件已安装且版本低于内置包，后台自动静默同步，不向运行中旧进程发 `SIGTERM`；卸载时同步清空 `plugin_data` 缓存并清理残留进程；`server.mjs` 启动时冻结内存 `app.html` 防版本错位、内置 500ms 二次复核卸载看门狗，并在磁盘 `plugin.json` 版本变化时于看板顶部提示重启 MCP Server 或按 `⌘R` 生效）。
  - **社区 Windows / 第三方客户端对接契约**：在 `plugin/README.md` 明确记录标准安装目录（`~/.gemini/config/plugins/antigravity-usage-monitor/` / `%USERPROFILE%\.gemini\config\plugins\antigravity-usage-monitor\`）、`plugin.json` 版本号比对方式、GitHub Release `AntigravityUsageMonitor-Plugin-<version>.zip` 命名与 `SHA256SUMS.txt` 校验约定，便于社区 Windows 项目直接实现一键安装与更新。
- 来源：用户确认

### D7：UI 视觉风格与信息架构采用「风格 1 · 原味分隔流」
- 决定：
  - 延续 macOS 菜单栏 App 的克制极简语言：使用宿主注入的语义主题变量（自动适配明暗主题）、`1px` 极细水平分割线、`4px` 配速进度条与安全配速竖线、等宽表格数字（`tabular-nums`），避免厚重嵌套卡片噪音。
  - **右侧辅助面板（`aux_pane`，窄栏）**：单列清晰分隔流（顶栏状态 → 官方配额与安全配速线 → 后台审查损耗 → 周期花费/趋势/模型拆解 → 当前与近期会话估算开销 → 底部设置条含中英/USD-CNY/账单日/刷新）。
  - **左侧全屏看板（`global`，宽屏）**：双栏无冗余卡片布局（左栏展示官方配额、后台审查明细与按模型拆解；右栏展示周期总览、14 日消耗柱图与可搜索过滤的单会话估算明细表）。
  - **对话内联卡片（`inline`）**：紧凑无内部滚动的三栏摘要（当前会话估算、今日/本期估算、官方配额与审查倍率）+ 极简配速条。
- 来源：用户确认（原型对比后拍板）

## 待定
无。

## 关键术语
- 见 [GLOSSARY.md](file:///Users/panmingxuan/project/workspace/private/antigravity-usage-monitor/GLOSSARY.md) 中的 `MCP App 插件`、`共享价目表`、`单会话估算开销`。
