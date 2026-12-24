# 上游变化与跨端边界

手机端只补实际缺口，继续使用已发布的同步字段和账户合并规则。

| 上游变化 | Mac → Shared → iOS 处理 |
| --- | --- |
| Meshy、Higgsfield 余额 | 走现有 `details`，只有余额，没有进度条，不注册额度推送。没有可靠账户 ID，记录按设备隔离。手机补配色和本地化。 |
| Google AI Ultra 月度额度 | 走现有额度窗口，注册额度推送（目录 100 → 101，订阅 300 → 303）。没有账户 ID，记录按设备隔离。手机补配色和“Monthly allowance”翻译。 |
| Claude Duet credit | 走现有 `details`，Mac 写入 ISO 时间。手机按本地格式显示重置或到期时间，过期后不再显示旧余额。3.7.1 及更早版本会显示 `Resets 2026-…Z` 原文。 |
| Codex 无上限账户的本月已用额度（#5550） | 原同步没有这个值。Mac 在 Codex 的 `details` 增加一行，手机翻译“已用 N · 无上限”。旧手机显示英文原文。 |
| Antigravity 周额度用尽后挡住 5 小时额度（#5595） | 上游把该窗口标为用量未知，手机会显示“Usage unavailable”。在 `SyncRateWindow` 增加可选字段 `isBlockedByWeeklyLimit`，手机的额度卡显示“已达每周上限”，Summary 卡显示“被其他额度限制”。旧手机忽略该字段。 |
| Antigravity 分组改名 Claude（#5647） | 窗口 ID 不变，手机按后缀翻译，历史和小组件选择不受影响。 |
| Antigravity 只有 Claude 模型时，次要窗口改叫 Claude | 原同步固定发送“Claude and GPT”。改为使用 Mac 描述符的标签。 |
| Vercel Token Pass | 走现有窗口和 `details`。手机补标签和每月重置日的翻译。 |
| Ollama 按模型的活动（24 小时、30 天、每日请求） | 走现有 `details` 和图表。手机补标题与数值翻译，模型名保持原文。费用是账户活动，不进入 Cost 账本。 |
| Grok CLI、Muse Code 本地费用估算 | 走现有 `SyncCostSummary`，带来源、覆盖率和部分历史标记，按设备相加。手机的本机费用名单原来没有 `muse`，两台 Mac 只显示其中一台，已补上。手机 Cost、Summary 和分享沿用现有估算规则。`grok` 与 `cursor`（Grok Build）仍是两个服务。 |
| Muse（muse.ai）订阅恢复（#5736） | 只改 Mac 采集，额度窗口不变。 |
| Muse Code CLI 登录（只有套餐，没有账户） | 两台 Mac 可能登录不同账户，所以没有邮箱时按设备隔离。Mac 不再显示的旧账户利用率历史也不再同步。自定义周期的窗口使用 Mac 标签，例如 `3h`。 |
| Sakana API key 来源的计费方式 | 手机补四种方式的翻译。 |
| Sakana、StepFun、Qoder、MiniMax、Alibaba、DeepSeek、Kimi、MiMo、Doubao、WorkBuddy、z.ai、Trae CN、SiliconFlow 等 | 解析、登录、区域和 Cookie 变化进入现有状态、额度、重置和余额字段。区域与凭据留在 Mac。 |
| Codex／Claude 成本增量、ledger 位置和内存优化 | 继续复用 `SyncCostSummary`。手机不另算账。 |
| 代理、四账户并排、倒计时加时钟、Command-F、Mac 小组件、Linux CLI | Mac 或 CLI 本地功能，不进手机。 |

## CloudKit 审计

无新增 record type、CloudKit 字段、索引或查询。新字段位于已有的 JSON payload 内，旧版本忽略。新增的额度推送使用已有的 `QuotaTransition` record type 和运行时创建的 zone。结论：`NO_DEPLOY`。Production entitlement 从最终归档另行检查。
