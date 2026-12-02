# Antigravity Usage Monitor

- 状态：已对齐
- 更新时间：2026-12-02

## 目标
- 参考 `kittors/claude-usage-monitor` 的设计思路，构建一个本地编译、自签的原生 macOS（Swift 6）菜单栏统计 App。
- 不依赖抓包、不读取未公开接口或 Keychain，基于 Antigravity 官方 CLI（`agy`）的 `statusLine` 机制、本地 `transcript.jsonl` 主账本，并以本地 `conversations/<id>.db`（`gen_metadata` 表）作为只读可回退增强源，直观展示官方 5 小时限额、周限额、缓存命中、输入/输出/思考 Token、按模型分布、14 天趋势、输出速度与首字延迟（TTFT）、活跃上下文窗口及 API 等价费用估算。

## 非目标
- 不做网络抓包、逆向或调用未公开后端 API。
- 不管理账号登录态、不做 Token 自动续期、不做网络出口/代理地区检测。
- 不修改或干预 Antigravity 的对话流程，仅做只读统计与展示（桥接配置除外）。

## 已确定的决策

### D1：采用双源融合与本地 DB 可回退增强架构
- 决定：同时使用两个官方/本地基准数据源——增量解析本地 `transcript.jsonl`（配合 `UsageLedger`）负责全量历史 Token、缓存、按模型拆分、14 天趋势与费用估算；通过 `agy` CLI 官方 `statusLine` 桥接脚本落盘 JSON 快照，负责官方 5 小时限额、周限额、重置倒计时与活跃会话上下文窗口。同时只读接入本地 `conversations/<id>.db`（`gen_metadata` 表）作为**可回退增强源**，仅提取数值与枚举，不替代主账本；缺失、损坏或加锁时静默回退到 `transcript.jsonl` 原有逻辑。
- 理由：既能做到零抓包、零 429 频控风险，又能同时获得官方真实限额百分比、跨会话全量统计，并在本地 DB 可用时补充精确流式速度、TTFT、Thinking Token 占比与 Orchestrator 子模型归属。
- 否掉的方案：纯本地日志（拿不到官方真实剩余百分比与官方重置时间）；纯 `statusLine` 快照（无法统计跨会话历史 Token 与缓存汇总）；用 `conversations/<id>.db` 替代 `transcript.jsonl` 作为主账本（删除会话或字段号变动时风险过高）。
- 来源：用户确认（Issue #9 更新）

### D2：首版功能范围（核心 + 全部四项增强）
- 决定：首版包含核心模块（官方 5 小时/周限额与倒计时、今日/本周/近 5 小时输入/输出/缓存 Token 与缓存命中率），并全部纳入四项增强模块：安全配速线（Safe Line）、按模型拆分与 14 天趋势图、当前活跃会话上下文窗口占比、API 等价费用与缓存省钱估算。
- 理由：完整对齐 `claude-usage-monitor` 的核心观测体验，兼顾配额预警、缓存效率与成本体感。
- 来源：用户确认

### D3：`agy` CLI 接入改为「在终端打开 `agy` 登录并同步」
- 决定：去掉顶部显眼的横幅，在 `Limits` 区块（暂无官方快照时）和设置页「CLI 与数据」提供「在终端打开 `agy` 登录并同步」入口；点击后自动备份 `~/.gemini/antigravity-cli/settings.json` 并安全准备 `statusLine` 桥接脚本（无自定义脚本时启用 `stack_with_default: true` 保留官方默认状态栏；已有自定义脚本时链式包装原脚本），同时调起 `Terminal.app` 启动 `agy` 引导登录与 `/usage` 同步，支持随时一键移除并还原配置。
- 理由：交互与 `claude-usage-monitor` 的终端登录引导一致，降低理解门槛同时保持配置安全可逆。
- 来源：用户确认（验收纠偏后更新）

### D4：1:1 对齐 `claude-usage-monitor` 视觉与交互
- 决定：采用无框深炭灰圆角浮层（356pt 宽、14pt 圆角、极细分割线）+ Antigravity 品牌蓝（`#4F8CFF`）主强调色；菜单栏采用双行堆叠紧凑列（上方极小标签 + 下方等宽彩色数值），设置页顶部提供实时菜单栏预览条与可点击亮灭的指标切换栏；保留 `Processes` 进程行，输出速度区在 `conversations/<id>.db` 提供足够真实流式耗时样本时展示精确 `tok/s` 与 `TTFT`，否则回退近似 `~tok/s` 并保留活跃上下文窗口；完整复刻 `Spend` 区（本月/本周/今日切换、大号金额 + 右侧 14 天柱状图、Token 构成圆点、缓存命中率与省钱金额、模型拆分与思考 Token 占比）与三等分底栏；支持中/英双语切换（默认跟随系统）与各区块详细/简洁/隐藏模式及开机自启。
- 理由：完整继承参考项目的克制紧凑质感，同时通过品牌蓝与真实数据源保持 Antigravity 辨识度与数据诚实度。
- 来源：用户确认（UI 对齐与 Issue #9 更新）

### D5：边界与异常严格区分官方值与本地值
- 决定：`statusLine` 快照过期时保留上次官方值并标注「更新于 X 分钟前」，到达 `reset_time` 时本地自动归零；从未同步时限额区置灰提示运行一次 `agy` 即可同步，绝不用本地 Token 冒充官方百分比。本地 `transcript.jsonl` 遇到内置价格表未收录的新模型时，正常计入 Token 与缓存统计，费用区明确标注「含未定价模型」而不编造单价。
- 理由：保持数据诚实度，避免真实配额与估算数字混淆，与 `claude-usage-monitor`「官方数字绝不靠猜」的原则一致。
- 否掉的方案：本地估算兜底替代官方百分比与近似单价折算。
- 来源：用户确认

### D6：工程构建与自签打包采用 SwiftPM + Makefile
- 决定：采用纯 Swift 6 + SwiftPM（零第三方依赖），拆分为无 UI 的 `UsageCore`（含完整 `swift test` 单元测试）与 macOS 菜单栏 App 目标；通过 `Makefile` 与构建脚本一键编译、组装 `.app` 并默认执行 ad-hoc 自签（`codesign --force --deep --sign -`），同时支持通过 `CODESIGN_IDENTITY` 环境变量切换本机自建代码签名证书。
- 理由：与 `kittors/claude-usage-monitor` 结构一致，命令行一键可复现、测试轻快、无 Xcode 工程文件维护负担。
- 否掉的方案：Xcode 工程（`.xcodeproj`）打包。
- 来源：用户确认

### D7：会话 DB 遥测增强（Issue #9）
- 决定：双端以 `transcript.jsonl` + `UsageLedger`（`version: 1`，可选字段 `k/f/s` 只升不降）为基准，只读接入 `conversations/<id>.db`（`gen_metadata` 表）补齐三项能力：macOS 原生 App 升级真实流式 `tok/s` 与 `TTFT`（近 1h 精确样本 `≥ 3` 条或占比 `≥ 50%` 时启用，分子含 thinking token）、Thinking Token 占比、Orchestrator 子模型拆价（仅针对 Orchestrator 家族或 `unknown` 记录，裸名与未知 enum 遵守 D5 保持未定价）；插件端同步补齐 Thinking 占比（展示于模型悬浮提示与焦点会话，`PeriodSummary` payload 提供该字段，周期汇总三列保持精简）与 Orchestrator 拆价。
- 理由：在不破坏历史账本稳定性与隐私边界的前提下，显著提升输出速度精度、推理档位成本透明度与 Orchestrator 会话计价准确性。
- 来源：用户确认（Issue #9）

## 待定
无。

## 关键术语
- 项目通用术语：见 `GLOSSARY.md` 中的 `5 小时限额`、`周限额`、`安全配速线`、`缓存命中率`、`statusLine 桥接`、`本地对话日志`。
