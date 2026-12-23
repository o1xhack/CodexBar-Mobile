# CodexBar v0.88.0–v0.88.1 同步候选

状态：in-progress。执行期间的新发布留到下一轮。

| 项目 | 冻结值 |
| --- | --- |
| Fork 起点 | `mobile-dev` `a0dea37c059d09a13ed1910498e0ca7ee9b7db88`，独立工作树 |
| 同步基线 | `version.env`：v0.87.0，上游提交 `edd7b8be10ddb4deb3138c8dd4c443d1b0d88626` |
| 中间稳定版 | [v0.88.0](https://github.com/steipete/CodexBar/releases/tag/v0.88.0) |
| 目标稳定版 | [v0.88.1](https://github.com/steipete/CodexBar/releases/tag/v0.88.1) `3320fb53470de6536691c42612e14e74c1181d38`，共 219 个上游提交 |
| 不在范围 | v0.88.2：范围冻结时只有 tag，没有 GitHub Release |
| 提醒 issue | 冻结时没有未关闭的 `upstream-sync` issue。用户反馈 [#251](https://github.com/o1xhack/CodexBar-Mobile/issues/251)（Muse 每周用量）由上游 #5736 覆盖 |
| 版本计划 | Mac `0.88.1.1` / `182.1`，配套已交付的 `MOBILE_VERSION=3.7.1`；iOS `3.8.0 (267)`。打包前重新核对 App Store Connect |

## 范围

1. 一次 merge 接入两个稳定版。保留 fork 的 README、Appcast、PR Fast Checks、六分片 CI、签名和 Production entitlements。README 只补经核对的事实变化。
2. 保留的 fork 行为：Kiro 超额“已启用但无上限”仍算启用；插件费用历史上限 365 天（Shared 只接受 1–365，上游为 366）；Alibaba 第三个限流 Cookie；Aixy 额度提醒规则；PR #250 的利用率历史同步和显示。
3. 上游 Mac 之间的同步开关是 `macFleetSync*`；`iCloudSyncEnabled` 仍是手机同步开关，两者不合并。
4. 成本 parser 逻辑版本升到 31。已公开的 fork 0.87.0.1／0.87.0.2 使用的 parser hash `f9dd062c10e44110` 继续作为兼容前代，升级后不重扫。

## 本轮附带的两个修复

### Mac 启动时手机短暂少几个服务

`SyncCoordinator` 启动后先从 CloudKit 取回已有记录名，再删除当前没有快照的记录。启动初期多数服务还没读完，于是被当作“已停用”删掉，几秒后又重新上传。

修复：首轮刷新完成前，仍启用但还没有数据的服务，以及只读出一部分账户的服务，保留云端已有记录，也不上传会覆盖旧数据的空卡片。用户停用的服务仍立即删除。首轮刷新后，既无数据也无错误的启用服务同样保留。

### OpenAI 卡片提示 `Provider plugin timed out`

费用历史设为 365 天时，插件要依次发 24 个历史请求和 1 个当前请求，而整个插件的时限是 20 秒。QuickJS 桥接一次只执行一个请求，所以改成并发没有效果。修复是把 OpenAI 插件的时限提高到 60 秒，单个请求的时限不变。真实账户实测确认：旧版在 20.0 秒时被取消，新版 7 轮用时 24.1–29.1 秒，见 `03-testing.md`。

## 风险

- 合并冲突 56 个，集中在成本扫描、CloudKit 引擎和 Alibaba。以全量 Mac 测试和定向用例验证。
- 上游把 Codex 成本 ledger 移到 Application Support。升级和回退都不能丢历史。
- 启动保留逻辑若过宽，会让停用的服务留在手机上，所以测试同时覆盖“停用后立即删除”。
