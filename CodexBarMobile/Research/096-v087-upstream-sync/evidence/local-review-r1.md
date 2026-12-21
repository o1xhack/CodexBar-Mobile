Reviewed HEAD `486d75391a79286476bb4918e3c4ca24a84788a8`

1. **P2 — Upgrading can discard the published fork’s cost cache.** [CostUsageStore.swift:124](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Sources/CodexBarCore/Vendored/CostUsage/CostUsageStore.swift:124)  
   The published `0.85.0.3` fork writes parser hash `ed4b6a81a915b4f8`, which the candidate’s predecessor list omits. If the database contains no archived Codex rollouts, the candidate rejects it and deletes the entire SQLite cache, including unrelated OpenCode history. The smallest fix is to register the published fork hash as a compatible predecessor, retain its rows and checkpoints, and let parser revision 16 reparse affected Codex rows.

2. **P2 — A retired Antigravity OAuth record can hide live CLI quotas after upgrade.** [SyncCoordinator.swift:235](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Sources/CodexBar/Sync/SyncCoordinator.swift:235), [SnapshotCache.swift:436](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/CodexBarMobile/CodexBarMobile/Models/SnapshotCache.swift:436)  
   If the Mac’s one-shot CloudKit record lookup fails during upgrade, later successful pushes can write the new device-keyed snapshot without discovering the old email-keyed record. The iPhone then discards the live anonymous snapshot because its same-device bucket still contains an email record. It can keep showing the retired OAuth account list and stale quotas until a successful startup reconciliation. Retry the record lookup until it succeeds so the existing cleanup can remove the old record for both iOS versions.

3. **P2 — The Grok CLI weekly fallback uses session warning settings and also appears as billing.** [GrokStatusProbe.swift:77](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Sources/CodexBarCore/Providers/Grok/GrokStatusProbe.swift:77), [SyncCoordinator.swift:1852](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Sources/CodexBar/Sync/SyncCoordinator.swift:1852)  
   When `grok usage --json` explicitly reports a weekly period, the snapshot carries the duration but leaves `period` unset. A user who enables weekly warnings and disables session warnings gets neither the expected warning nor its iOS marker. The bridge also copies that same percentage into `monthlyUsedPercent`, so iOS renders it again in the billing card. Set `.weekly` for the explicitly weekly window and publish the fallback percentage only through the existing quota window.

4. **P3 — A new iPhone still shows “Cursor” in Usage when synced to an older Mac.** [ProviderUsageView.swift:187](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/CodexBarMobile/CodexBarMobile/Views/ProviderUsageView.swift:187)  
   Summary resolves `cursor` to “Grok Build,” while the Usage card and detail title display the name from the snapshot. A phone paired with an older Mac can show both names for the same account. Resolve the display name by provider ID at the shared iOS presentation boundary and keep `cursor` as the identity.

VERDICT: FINDINGS (4)
---

## 处理结果（第 1 轮本地审查，审查对象 `486d75391`）

| # | 结论 | 修复 | 验证 |
| --- | --- | --- | --- |
| 1 | 属实：公开 0.85.0.3 写入的 parser hash `ed4b6a81a915b4f8` 不在兼容列表，升级会删掉整个成本缓存 | 登记为兼容前代，revision 29 重解析受影响行 | `CostUsageStoreTests` 前代清单用例 |
| 2 | 属实：启动时一次性 CloudKit 记录查询失败后不再重试，旧 Antigravity 邮箱记录会一直留在 iOS | 每次推送在清理前补做查询，直到成功一次 | 新增“启动查询失败后重试并清理”用例 |
| 3 | 属实：`grok usage --json` 周额度未标记 `.weekly`，并被重复写进 iOS 月度账单卡 | 7 天窗口标记 `.weekly`；周回退不进入 `SyncGrokBilling` | `GrokUsageCommandTests` 增加两项断言 |
| 4 | 属实：旧 Mac 同步来的 `cursor` 在 Usage 仍显示 Cursor | iOS 与小组件共用的合并入口把 `cursor` 的 “Cursor” 名称换成 “Grok Build”，线格式与 ID 不变（先试过在解码时改名，破坏了编码往返测试，已撤回） | `CloudKitMergeTests` 新增合并用例 |

Mac 定向测试 413 项通过（`mac-review-r1-fix3.log`）；iOS 全量单测 Swift Testing 1,309 项、XCTest 75 项通过（`ios-unit-r4.xcresult`）。第 4 项改动 `Shared/`，iOS 二进制输入已变，`6f455a4a9` 的 Archive 作废，需在审查收敛后重新归档。
