# 上游变化与跨端边界

手机端只补实际缺口，没有新增同步字段。

| 上游变化 | Mac → Shared → iOS 处理 |
| --- | --- |
| Proton Lumo API 余额（#5734） | 走现有 `details`。只有余额，不注册额度推送。Lumo 不提供账户身份，记录按设备隔离。手机补配色和翻译。 |
| Vercel Token Pass 本月用量（#5835） | 走现有额度窗口和 `details`，手机补标签翻译。v0.88.0 加入 5 小时窗口时漏了注册额度推送，这次补上（目录 101 → 102，订阅 303 → 306）。 |
| Alibaba Token Plan、Qwen Cloud 的每月额度和额度数字（#5828） | 窗口走现有通道。Mac 在每月窗口上同时显示数字和重置时间，原同步只对前两个窗口发送数字，现在按 Mac 描述符的规则对附加窗口也发送。Sub2API、WorkBuddy 奖励、Perplexity 组织额度和 Mistral 月度计划因此也与 Mac 一致。手机补 Alibaba 的单位翻译。 |
| Kiro 显示套餐，不再显示登录方式（#5867） | 手机卡片的标签来自登录方式。改为有套餐时发送套餐，没有时保留登录方式。 |
| Kiro 组织额度池成员的已用额度（#5865） | 走现有 `details`。重置日期放在明细行已有的 `expiresAt`，手机用自己的语言显示，过期后不再显示。旧手机忽略它，仍显示 Mac 的原文。 |
| Antigravity 的 Claude 各档位费用（#5850） | 只改 Mac 的定价。金额走现有 `SyncCostSummary`，手机不用改。 |
| 压缩的 Codex 会话、从其他磁盘链接的会话（#5851、#5802） | 进入现有费用通道，手机不用改。旧日期的费用可能增加。 |
| 费用历史延后读取（#5843） | 见下节。 |
| WorkBuddy 多账户（#5842） | 走现有的账户通道，每个账户有自己的记录键。 |
| Doubao 个人 Agent Plan（#5780） | 窗口原本已同步。上游只改 Mac 菜单栏和小组件的选择。 |
| Google AI Ultra 支持 OMP（#5834） | 窗口 ID 和标签不变。 |
| DeepSeek、Kimi、MiniMax、StepFun、Qoder、Trae CN、Manus、MiMo、SiliconFlow、ZenMux、Mistral、Moonshot 等 | 登录、限流、取消和解析的修复，进入现有状态、额度和余额字段。 |
| 选择自动导入 Cookie 的浏览器（#5844） | Mac 本地设置，凭据不离开 Mac。 |
| 内存、CPU、CLI、`codexbar serve`、菜单、Mac 小组件、捷克语 | 只影响 Mac 或 CLI。 |

## 启动阶段的费用

上游把本地费用的读取推迟到启动约 10 秒后，或菜单打开时。在读完之前，Mac 上传的 Claude 等记录不带费用。Codex 启动时先读保存的费用，不受影响。

- 手机的费用历史存在自己的账本里，不带费用的记录不会删除它，Cost 页面的历史保留。
- 服务详情页的费用一栏来自最新记录，这段时间会暂时不显示，读完后恢复。
- 旧版 Mac 在首轮扫描完成前也有这个空档，这次约多 10 秒。Mac 没有保存上次发送的费用，补发要新增一份本地缓存，所以保留这个取舍。

用 claude-swap 或 tcr 管理 Claude 账户时，这台 Mac 的费用是一条单独的记录，只有知道费用后才发送。原来的清理规则会在读完之前把它当作已移除的账户删掉，手机的 Cost 页面随之少掉这部分，直到 Mac 读完再上传。旧版也有这个空档，延后读取把它拉长。现在只要 Claude 费用还没读出来就不删这条记录，读取失败时也一样，手机继续显示上次的费用；读完确认没有费用时，发送清除标记。关闭费用或停用 Claude 时照常清理。

开启 Memory Trail 用量发布时，首轮刷新后仍会马上读本地历史，不等这 10 秒。这是 fork 原有的行为，只影响启动时的占用，本轮不改。

## CloudKit 审计

没有新增 record type、字段、索引或查询，也没有新的 JSON 字段。Vercel 的额度推送使用已有的 `QuotaTransition` record type 和运行时创建的 zone。结论：`NO_DEPLOY`。Production entitlement 从最终归档另行检查。
