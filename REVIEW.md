---
high_risk_paths:
  - "Package.swift"
  - "shared/pricing-catalog.json"
  - "Sources/UsageCore/PricingCatalog.swift"
  - "Sources/UsageCore/TranscriptParser.swift"
  - "Sources/UsageCore/ConversationTelemetryReader.swift"
  - "Sources/UsageCore/UsageAggregator.swift"
  - "Sources/UsageCore/UsageLedger.swift"
  - "Sources/UsageCore/VersionedJSONFileStore.swift"
  - "Sources/UsageCore/SafetyAuditMonitor.swift"
  - "Sources/UsageCore/StatusLineBridgeInstaller.swift"
  - "Sources/UsageCore/AntigravityPluginInstaller.swift"
  - "Sources/UsageCore/RunningAgentDetector.swift"
  - "Sources/AntigravityUsageMonitor/NotificationManager.swift"
  - "plugin/package.json"
  - "plugin/ui/package.json"
  - "plugin/src/core/paths.ts"
  - "plugin/src/core/engine.ts"
  - "plugin/src/core/pricing.ts"
  - "plugin/src/core/transcript.ts"
  - "plugin/src/core/conversationTelemetry.ts"
  - "plugin/src/core/aggregator.ts"
  - "plugin/src/core/ledger.ts"
  - "plugin/src/core/fsSafe.ts"
  - "plugin/src/core/safetyAudit.ts"
  - "plugin/src/core/runningAgents.ts"
  - ".github/workflows/**"
  - "Scripts/**"
  - "Casks/**"
ignore_paths:
  - "plugin/package-lock.json"
  - "plugin/ui/package-lock.json"
large_pr_files: 15
large_pr_lines: 500
max_rounds: 3
---

# Review Rules

## 必查红线
- **数据源与隐私边界**：官方配额只读 `statusLine` 桥接快照，本地统计只读本地文件；禁止抓包或调用未公开接口，持久化账本只存数字指标，不落盘提示词、正文、路径或凭据。
- **双端口径与价目表一致**：修改 `shared/pricing-catalog.json`、Token 统计、计费、配额或安全审计口径时，必须同步核对 Swift（`Sources/UsageCore/`）与插件（`plugin/src/core/`）双端逻辑及 parity 测试。
- **持久化兼容与文件安全**：修改账本/快照 schema、桥接配置或插件安装路径时，必须向后兼容旧数据，读写遵循防符号链接与原子落盘，并保留可逆清理能力。
- **零依赖与插件 CSP 合规**：`Package.swift` 保持纯 Swift 6 零第三方依赖；插件产物 `plugin/dist/app.html` 小于 500KB 且禁止外部 `http(s)://` 脚本或样式链接。
- **Swift 6 并发隔离安全**：系统框架异步回调（通知、定时、文件/SQLite 监听）必须明确线程与 Actor 隔离边界，避免触发运行时隔离断言。

## 明确不报（控噪）
- `swift build`、`swift test` 与 `tsc` 已覆盖的语法、类型错误及编译警告不重复报告。
- `Tests/`、`Sources/UsageCoreSelfTest/`、`plugin/tests/` 中的重复测试夹具不要求抽离重构。
- 与本次改动无关的既有代码格式、命名或注释措辞偏好不报。

## 历史教训
- **Swift 6 隔离断言崩溃（`#7`）**：`UNUserNotificationCenter` 等回调需显式处理隔离域，防止非预期线程触发 `SIGTRAP`。
- **账本去重与双端窗口漂移（`c08ac8f`、`3c99d30`）**：改动账本去重键或统计窗口时，必须补齐重读/截断与旧账本升级回归测试，并同步核对双端展示。
