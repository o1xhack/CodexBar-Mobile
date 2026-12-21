# CodexBar v0.86.0–v0.87.0 同步候选

状态：in-progress。恢复执行时重新核对 GitHub Releases 和 `upstream-sync` issues；执行期间的新发布留到下一轮。

| 项目 | 冻结值 |
| --- | --- |
| Fork 起点 | `origin/mobile-dev` `91839054e73563abaaaf615fff847cf0d0d074aa`，独立工作树 |
| 同步基线 | `version.env`：v0.85.0，2026-11-24；上游提交 `5dd48cab770a326691b25a124d37ffee12c5f7ac` |
| 中间稳定版 | [v0.86.0](https://github.com/steipete/CodexBar/releases/tag/v0.86.0) `c440f9992fc9076beaba66c5347c120678d5f111`，没有独立提醒 |
| 目标稳定版 | [v0.87.0](https://github.com/steipete/CodexBar/releases/tag/v0.87.0) `edd7b8be10ddb4deb3138c8dd4c443d1b0d88626`，关联 [#245](https://github.com/o1xhack/CodexBar-Mobile/issues/245) |
| Grok CLI 修复 | 上游 `1484d2b4` 已是目标祖先；[PR #246](https://github.com/o1xhack/CodexBar-Mobile/pull/246) 不单独合并，也不重复移植 |
| 版本计划 | Mac `0.87.0.1` / `180.1`，配套 `MOBILE_VERSION=3.6.0`；iOS `3.7.0 (265)`。打包前重新核对实际已交付版本和 build 号 |

## 合入及适配边界

1. 一次 merge 接入两个稳定版的 204 个上游提交。保留 fork 的 README、Appcast、PR Fast Checks、签名和 Production entitlements；README 事实变化单独核对。旧候选 `cf51e9958` 及其未提交工作原样保留，仅作为冲突与风险排查参考，不搬运后续提交。
2. 按上游发布内容追踪 Mac 采集、Shared 编码、CloudKit、iOS 缓存与合并、Usage/Summary/Cost 及小组件。先确认现有数据路径是否已经足够，缺失且属于兼容范围才改。Grok CLI 的回退应继续发布既有周额度；Grok Build 的新独立跨端账单显示不作为本轮适配的默认要求。两者不是同一个 provider。
3. 对账号归属、采样时间、重置和到期、旧客户端读取以及设备别名，用多来源、离线和旧记录等能区分错误行为的夹具先验证规则。覆盖受影响的普通设备和 Duo 流程，按仓库规则记录 16 种新旧组合、替代验证及剩余风险；CloudKit 只做 schema 审计。
4. 开发阶段跑定向检查，候选收敛后再跑适用全量门槛。Mac 原生 UI 测试和打包启动不在日常桌面会话批量运行；没有隔离会话就明确记录缺失，不以测试退出代替桌面恢复验收。正式审查按本地／PR 分开计数：同类问题重现提前停，第五轮仍有问题硬停，未经批准不启动第六轮。
5. 记录四语文案、版本和产物与审查源码的对应关系。适用签名、归档与私有草稿操作按本轮授权执行；不自动合并 PR、推 tag、正式发布、上传 iOS、部署 CloudKit 或关闭 #245。
