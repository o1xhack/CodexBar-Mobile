# CodexBar v0.88.2–v0.88.3 同步候选

状态：in-progress。执行期间的新发布留到下一轮。

| 项目 | 冻结值 |
| --- | --- |
| Fork 起点 | `mobile-dev` `0b7cc450c`，独立工作树，分支 `upstream-sync/v0.88.3-mobile.3.9.0` |
| 同步基线 | `version.env`：v0.88.1，上游提交 `3320fb534` |
| 中间稳定版 | [v0.88.2](https://github.com/steipete/CodexBar/releases/tag/v0.88.2) `e2604c5d9` |
| 目标稳定版 | [v0.88.3](https://github.com/steipete/CodexBar/releases/tag/v0.88.3) `d96dcb15f`，共 97 个上游提交 |
| 提醒 issue | [#255](https://github.com/o1xhack/CodexBar-Mobile/issues/255)（v0.88.2）、[#256](https://github.com/o1xhack/CodexBar-Mobile/issues/256)（v0.88.3） |
| 版本计划 | Mac `0.88.3.1` / `184.1`，配套已交付的 `MOBILE_VERSION=3.8.0`；iOS `3.9.0 (269)`，因为新增 Proton Lumo |

iOS 3.8.0 (267) 在 2026-12-24 查询时已是 READY_FOR_DISTRIBUTION，所以这轮不能并入 3.8.0，需要新版本号。

## 范围

1. 一次 merge 接入两个稳定版。保留 fork 的 README、Appcast、PR Fast Checks、CI 触发方式、签名和 Production entitlements。
2. 保留的 fork 行为：费用时区、额度提醒周期、Mac 间配置同步、OpenAI 用量明细的时区、Pi 用量校验、按家族估算价格和“估算”标记、Memory Trail 用量发布、Alibaba 第三个限流 Cookie 和“Weekly”标签。
3. 采用的上游实现：按会话汇总的费用报告、共享状态请求、team ID 只读一次、Alibaba 与 Qwen 共用的登录会话。
4. 成本 parser 逻辑版本升到 32。已公开的 fork 0.88.1.1 使用的 parser hash `da5f20b27d452a13` 作为兼容前代，升级后保留已有数据。
5. README 只补四处经核对的事实：Proton Lumo、Google AI Ultra 支持 OMP、120 个服务、24 种语言。
6. 上游新增捷克语。fork 自己的 92 条文字一并补上捷克语，否则会显示键名。

同时处理上一轮留下的事：并入 `docs/v0.88.1-release-record`；更新本地 review 的规则、iOS 打包路径和发布清单里的 target 数量。

## 风险

- 合并冲突 36 个，集中在成本扫描和 `UsageStore`。用全量测试和定向用例验证。
- 上游压缩了 Codex 费用库，首次启动会转换一次。升级不能丢历史。
- 费用历史改为启动约 10 秒后才读取，会影响启动阶段的手机同步，见 `02-impact-and-schema.md`。
- 上一轮合并后，Swift 6.2 兼容编译才失败。这次在打最终包前先运行 `macos-compatibility.yml`。
