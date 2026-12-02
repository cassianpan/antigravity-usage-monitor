# AGENTS.md

## 任务平台
- 平台：github（仓库 `cassianpan/antigravity-usage-monitor`）
- 计划位置：issue
- 创建 issue 前：不需要

## 项目约定
- 纯 Swift 6 + SwiftPM（macOS 15+），零第三方依赖。
- 严格区分官方配额数据（来自 `agy` CLI 官方 `statusLine` 桥接快照）与本地统计数据（主账本来自 `~/.gemini/antigravity/brain/**/transcript.jsonl` + `UsageLedger`，允许只读读取本地 `conversation_summaries.db` 与 `conversations/<id>.db` 作为可回退增强源，仅提取数值、枚举、工具名与状态位，绝不读取对话正文、绝不做抓包或调用未公开接口）。
- 提交记录与 PR 不添加 AI 署名行。
