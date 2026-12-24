# 本地 review 第 1 轮

模型 Opus 5.6，只读。审查 `c8e6fbd4d`，对比 fork 基线 `0b7cc450c` 和上游 v0.88.1、v0.88.3。没有 P1。

## P2：使用 claude-swap 或 tcr 时，启动阶段可能误删 Claude 本机费用的云端记录

- 位置：`Sources/CodexBar/Sync/SyncCoordinator.swift` 的 `startupRetainedRecordNames` 和 `computeStaleRecordNames`。
- 过程：上游把费用历史延后约 10 秒读取。首轮刷新已结束而费用未读出时，`claude-local-cost` 记录不发送，也不再受启动保护，连续两次推送后被删除。
- 后果：手机账本不丢，但 Cost 页会暂时少掉这台 Mac 的 Claude 费用，扫完才恢复。
- 处理：已修。费用未读出时保留记录，并补回归测试。

## P3：开启 Memory Trail 发布时，启动仍马上读本地历史

- 位置：`UsageStore.swift` 的 `productivityFeed?.refresh(...)`。
- 处理：fork 原有行为，数据不会错，本轮不改，已写入 `02-impact-and-schema.md`。

## 可疑但未证实

- 已压缩的 Codex 会话会计入费用，但不进 Memory Trail。旧版也读不到，不是回退。
- 从上游官方 0.88.3 换到 fork 时，可能要重建 Codex 费用库。以往也没有把上游 hash 列为兼容前代。

## 没有审查

`CostUsageStore+CodexCache`、`+Reads`、`+ReadView`（只确认与上游相同）、`OpenCodexUsage`、测试代码的正确性。
