# 上游变化与跨端边界

本轮同步以 v0.87.0 合并提交 `cf759fd81` 为基础。iOS 适配只补实际缺口，继续使用已发布的同步字段和账户合并规则。

| 上游变化 | Mac → Shared → iOS 处理 |
| --- | --- |
| Morse 余额、API key 限额及重置 | 使用上游 `details` 和额度窗口；仅余额账户没有进度条。无可靠账户 ID 时使用设备级记录；手机补上配色、详情本地化与通知目录。不记入 token/cost 账本。 |
| Grok CLI 周额度回退、xAI 团队及余额 | #246 对应 `1484d2b4` 已合入。`grok` 使用既有周额度及金额通道，与 `cursor` 独立。 |
| Cursor 改名 Grok Build、新用量计价和 Grok Bot 明细 | `cursor` ID、设置、账户及成本汇总通道不变。既有展示同步改名。Mac Grok Bot 独立账单不进入 iOS 账本：不把请求推算成 token，也不另造跨端账期或归属规则。 |
| Antigravity 官方 CLI、状态行与离线用量 | 使用既有窗口、来源和重置字段；没有可靠邮箱时按写入设备隔离，避免两台 Mac 的匿名额度合并。Mac 停发已退役的 OAuth 可切换账户列表，iOS 保留旧记录解码。CLI 配置和登录不镜像到手机。 |
| Nous、Mistral、Kiro | 复用周期、额外窗口和详情字段。Mistral 来源选择只在采集设备上；Kiro 附加额度按上游快照传递，手机不以套餐月重置推断赠额到期。 |
| Claude、Codex、OpenAI、Gemini、Perplexity、Google Developer Program、Qoder | 新来源和账户回退仍使用现有额度、金额和详情字段；保留 fork 的 Codex 周重置确认以及 Gemini 标签。Gemini Web 在 [上游 #5429](https://github.com/steipete/CodexBar/pull/5429) 修复 `Gemini app usage response changed`；手机继续读取同步配额，不接触浏览器凭据。 |
| Venice、Groq、Muse、Copilot、Doubao、Windsurf、Droid、DeepSeek、Kimi、OpenCode、MiniMax | 解析与采集变化进入原有状态、额度、重置、详情或请求计数；Mac 本地 switcher 偏好、登录和会话恢复不下放到 iOS。 |
| Codex/Claude 定价、计数、去重、SQLite 与缓存性能 | 继续复用 `SyncCostSummary` 和 fork 聚合、缓存及 provenance。iOS Cost、Summary、分享与 Widget 不另算账；核对 parser 缓存失效门槛。 |
| Mac 菜单、快捷键、Rex、Linux/CLI、QuickJS 和 Keychain | 保留上游本地能力，不引入 iOS 操作或云端数据。发行保留 fork 签名与下载名，Mac CLI 从已公证 App 取签名切片。 |

## CloudKit 审计

以已公开 `v0.85.0.3-mobile.3.6.0` 为对照：`Shared/iCloud/CloudConstants.swift`、`Shared/Models/UsageSnapshot.swift` 和 `Scripts/cloudkit/` 无 diff；新增订阅目录项用现有 `QuotaTransition` record type、字段和运行时 zone。无新增 record type、CloudKit 字段、索引或查询，代码审计判定 `NO_DEPLOY`。Production 签名必须从归档另验；本轮不读写用户记录或部署 schema。
