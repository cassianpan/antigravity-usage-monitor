Closes #

## 改动说明
<!-- 1~2 句话说明改了什么、为什么改 -->

## 风险自查（涉及请勾选）
- [ ] 涉及价目表、Token/配额/安全审计统计口径或双端一致性
- [ ] 涉及持久化账本 schema、桥接配置或插件安装路径
- [ ] 涉及 CI / 发布脚本 / Homebrew Cask 或 Swift 6 并发回调

## 验证方式
- [ ] 本地已运行 `make test` 与 `swift test`
- [ ] 如涉及插件或价目表，已运行 `make plugin-test` 与 `make plugin`

## 回滚方式
直接 revert
