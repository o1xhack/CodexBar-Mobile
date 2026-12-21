Reviewed HEAD `e651b7deb39369841a16a3d3178bfbc72747c7b6`

1. **P2 — Grok CLI can repeat the same weekly quota warning on every refresh.** The fallback puts a `.weekly` window with a nil ID in the primary slot. The empty secondary slot is also processed as `.weekly` with a nil ID, so it deletes the warning state just saved by the primary slot. If usage stays below a threshold, every refresh can fire the warning again. Give the Grok weekly fallback window a stable ID and test two consecutive readings below the same threshold. [UsageStore+QuotaWarnings.swift:121](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Sources/CodexBar/UsageStore/UsageStore+QuotaWarnings.swift:121)

2. **P2 — CloudKit reconciliation can still leave a retired Antigravity record hiding live quotas.** The record-name lookup discards CloudKit’s continuation cursor and reports the first page as a complete success. If a retired email-keyed record is on a later page, the coordinator stops reconciling and iOS can continue to hide the new device-keyed CLI record. Read every page before marking reconciliation complete, and leave it retryable if any page fails. [CloudSyncManager.swift:879](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Shared/iCloud/CloudSyncManager.swift:879)

3. **P3 — Antigravity warning markers on iOS can disagree with Mac alerts.** Mac now applies thresholds to each known five-hour or weekly family window. The iOS resolver still assigns period-less windows by position and suppresses markers after the first two slots. With a weekly-only Gemini quota and session warnings disabled, the first card can omit the weekly marker even though Mac can send the alert. Resolve Antigravity family warning lanes from the synced window ID and duration, regardless of slot. [ProviderUsageSnapshot+QuotaWarnings.swift:36](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/CodexBarMobile/CodexBarMobile/Models/ProviderUsageSnapshot+QuotaWarnings.swift:36)

4. **P3 — Quota pushes from older Macs still say “Cursor” on the new iPhone.** The notification extension formats the title and body from the old Mac’s `providerName`, bypassing the snapshot rename. Resolve `cursor` to “Grok Build” using the parsed zone provider ID before formatting the notification. [NotificationService.swift:152](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/CodexBarMobile/CodexBarMobilePushExtension/NotificationService.swift:152)

VERDICT: FINDINGS (4)

---

## 处理结果（第 2 轮本地审查，审查对象 `e651b7deb`）

第 1、2、4 项与第 1 轮同类，触发“同类问题重现提前停”。根因是第 1 轮顺手修改了上游 Mac 自身的 Grok 提醒行为，超出 fork 适配范围。用户批准的收敛方案：

| # | 处理 | 验证 |
| --- | --- | --- |
| 1 | 撤回第 1 轮给 Grok CLI 周回退加的 `.weekly` 标记，Mac 提醒保持上游 v0.87 原样；只保留“周回退不进入 iOS 月度账单卡”的 fork 修复 | `GrokUsageCommandTests` |
| 2 | Mac 对账查询读完 CloudKit 所有分页，任一页失败即整体失败、下次推送重试 | 编译 + `SyncCoordinatorTests`；分页需真实 CloudKit，未做活体验证 |
| 3 | **已知限制（P3），本轮不修**：iOS 对无周期 Antigravity 窗口按位置判断提醒标记，可能与 Mac 按模型家族发出的提醒不一致。只影响标记，不影响额度数值和推送 | — |
| 4 | 改名规则移入 Shared `ProviderUsageSnapshot.currentProviderName`，合并层与推送扩展共用 | `CloudKitMergeTests` |

第 3 轮审查限定为 fork 改动与冲突解决；上游 Mac 行为不计为 fork 缺陷。第 3 轮仍出现同类问题则停下做架构复盘。
