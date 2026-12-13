# 领域术语表（GLOSSARY）

| 术语 | 定义 | 备注 |
| --- | --- | --- |
| 5 小时限额（5-hour limit） | Antigravity 按 5 小时滚动窗口计算的模型配额上限，由官方 `statusLine` 的 `quota` 字段推送剩余比例与重置时间 | 与官方 `/usage` 面板口径一致 |
| 周限额（Weekly limit） | Antigravity 按 7 天周期计算的模型配额上限，由官方 `statusLine` 的 `quota` 字段推送剩余比例与重置时间 | 对应如 `gemini-weekly` 等配额桶 |
| 安全配速线（Safe Line） | 进度条上随当前时间推进的基准消耗线（5h 窗口按分钟线性推进，周窗口按天 1/7 推进），实际使用率超过基准线时预警变红 | 参考 `kittors/claude-usage-monitor` |
| 缓存命中率（Cache Hit Rate） | `cache_read_tokens / (input_tokens + cache_read_tokens)`（或按实际字段口径精确定义），用于衡量上下文缓存节省比例 | 来源于本地 `transcript.jsonl` |
| statusLine 桥接（StatusLine Bridge） | 配置在 `~/.gemini/antigravity-cli/settings.json` 中的轻量脚本，接收 `agy` CLI 通过 `stdin` 推送的 JSON 状态并原子写入本地快照文件供 App 读取 | 不抓包、不调用未公开接口 |
| 本地对话日志（Transcript） | `~/.gemini/antigravity/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`，记录每步模型调用的时间、模型名与 Token 消耗 | 桌面端与 CLI 会话均落盘于此 |
| MCP App 插件（Antigravity Plugin） | 位于仓库 `plugin/` 的跨平台 Antigravity 插件包（含 `plugin.json`、`mcp_config.json`、`skills/` 与单文件 MCP Server/HTML UI），通过 `global`、`aux_pane` 和对话内联卡片在 Antigravity 内部呈现用量监控 | 纯本地只读，状态写入 `${PLUGIN_DATA}` |
| 共享价目表（Pricing Catalog JSON） | 仓库根目录 `shared/pricing-catalog.json`，定义各模型公开 API 单价、日期生效规则与长上下文阶梯阈值 | 由插件构建内联，并与 Swift `PricingCatalog.swift` 在 CI 中做一致性校验 |
| 单会话估算开销（Session Estimated Spend） | 基于单个 `conversation-id` 的 `transcript.jsonl` 汇总得到的输入/缓存/输出 Token、缓存命中率与按公开价目表折算的等效 API 费用 | 仅包含数字指标与会话标题，不读取对话正文 |
| 首字延迟（TTFT / Time To First Token） | 从发起模型请求到收到首个流式输出分片的耗时，只读提取自本地 `conversations/<id>.db` 的 `gen_metadata` | 仅在精确流式样本达到阈值时展示，无 DB 时静默隐藏 |
| 思考 Token（Thinking Token） | 模型输出中用于内部推理链路的 Token 数量（`thinkingTokens ≤ outputTokens`，已包含在总输出 Token 与输出计费口径内），只读提取自本地 `conversations/<id>.db` 的 `gen_metadata` | 持久化账本（`UsageLedger` v1）以可选字段 `k` 只升不降保留 |
| 外部扫描源（External Scan Source） | 默认 Antigravity 桌面端与默认 CLI 目录之外，由第三方工具或自定义 `--gemini-dir`/`--app-data-dir` 产生的隔离 `agy` 数据根目录（如 T3 Code） | 发现后静默加入统计，可在设置中单独停用或移除（停用后立即从统计中剔除）；默认不参与主账号周限额校准 |
