# Memory Trail：CodexBar 生产力用量连接 V1

这是一个可选、只读的 iCloud 连接。Memory Trail 不需要安装 CodexBar iOS、不启动 Mac 程序、不调用 HTTP、不配对，也不持有任何模型 API key。Mac 与 iPhone 需要使用同一个 iCloud Apple Account；V1 不提供跨账户共享。

## iOS 开发者接入

1. 在 Memory Trail 的显式 App ID 上关联专用 CloudKit 容器 `iCloud.com.o1xhack.productivity`；更新签名配置和 profile，保留 App 原有的容器和能力。测试与交付使用相同的 **Production** 环境。不要给 Memory Trail 添加 CodexBar 原有容器权限。容器关联和签名是开发工作，用户打开开关不会修改它们。
2. 提供默认关闭的「CodexBar 生产力活动」连接。只有启用后才创建 `CKContainer(identifier:)`、检查 `accountStatus` 并请求数据。显示用户是否已登录和上次成功读取时间，不能推断 Mac 的开关是否开启。首次找不到 zone 可以表示还没有发布端；不要由接收方创建它。
3. 指定该容器的 `privateCloudDatabase`，读取 `CKRecordZone.ID(zoneName: "ProductivityV1", ownerName: CKCurrentUserDefaultName)`。不要扫描其他 zone，不要用日期查询模拟增量。第一次以 nil change token 拉取已有记录；之后用该 zone 返回的 `CKServerChangeToken` 续读。运行可发生在连接启用、App 回到前台或获得后台机会时；不承诺后台实时送达。
4. [ProductivityReader.swift](ProductivityReader.swift) 是不依赖 CodexBar 的 Swift 读取示例。将 `commit` 接到自己的 SQLite/SwiftData 事务：按 record ID 替换或撤销事实、处理 zone change 中的删除、保存同页游标，必须一起成功。`moreComing` 表示还有下一页。明细并非天然按发生时间或版本号抵达。对事件重放不要做 `total += tokens`。

## 记录格式：`ProductivityUsageV1`

Record type 和 zone 名中的 `V1` 是协议版本。唯一键是 CloudKit 的 `recordID.recordName`：`来源-64位小写十六进制摘要`。接收端把它当 opaque key 存储，不尝试解码，不添加 Mac 名称。例：对同一 record name 收到修改应替换本地记录，而不是插入第二行。[ProductivityMeasurement.swift](ProductivityMeasurement.swift) 可直接解码三种形态：

| `kind` (STRING) | 需要读取的字段 | 应用到本地 |
|---|---|---|
| `event` | `source` STRING，`occurredAt` TIMESTAMP，`tokens` INT64 ≥ 0 | 一笔可定位到时刻的活动，用于时段查询和日历。|
| `day` | `source` STRING，`calendarDay` STRING (`yyyy-MM-dd`)，`timeZone` STRING，`tokens` INT64 ≥ 0 | 来源日历的一天；同 ID 的多次观测不是多天或新增 token。|
| `revoked` | `source` STRING；ID 与原记录相同 | 撤销该记录对所有时段和日历的贡献，持久记住失效状态；它是正常 CKRecord 修改，不是仅靠 CloudKit 删除通知。|

`timeZone` 为 `source-local` 时，来源只提供日历日期、不提供时区。保留原始日期用于日历，不能假定它是 UTC 或手机时区。缺少日期的账单也不能拿抓取时间代替。

V1 来源名：`codex`、`claude`（Claude Code）、`pi`（含 OMP）、`cursor`、`minimax`。MiniMax 仅发布日级账单，不把套餐额度作为活动；其他来源只发布可识别且 token 数已知的事件。可识别记录的小计不是完整账户总量。**没有费用、线程 ID、线程数、设备名称或邮箱字段。** CloudKit 的系统 `creationDate` / `modificationDate` 是写云时间，严禁用来匹配 Visit。

| 来源 | 可观察范围与限制 |
|---|---|
| Codex | 可归属到具体响应的本地用量。只有累计计数、没有请求时间或缺少稳定标识的旧记录不能补为 Visit 明细。子代理日志必须明确标出它自己的历史起点，且请求序号在起点或之后，才会上报；不能确认归属的部分不计入，也不代表没有使用。 |
| Claude Code | 仅计入本地可识别、计量完整且有明确结束标记（`message.stop_reason`）的助手响应。流式中间值、无结束标记的旧日志和仅在云端发生的使用均不计入。 |
| Pi / OMP | 有会话与条目标识、时间和计量的助手活动；统一归入 `pi`，不再作为 Codex 或 Claude 重复展示。 |
| Cursor | 请求明细须有事件标识、有效时间和计数。套餐额度、只有费用的记录及无法区分归属的缓存行都不是明细。 |
| MiniMax | 仅已结束且能确认归属和计数的账单日。无法确定分页边界是否重复、缺少计数或源数据矛盾时，不把该日当作完整日总量。 |

## 接收端的恢复与隐私

- 每个 iCloud 用户、容器、环境、zone 各有独立的本地数据和游标。账户切换或关闭连接时取消旧任务；在本地提交前检查连接状态和账户代次。不得在新账户下展示旧账户数据。账户身份只作本机隔离键，不显示、不记日志、不传给分析服务。
- `.changeTokenExpired` 或不可解码的游标：新建暂存代次从 nil 全量读取，最后一页成功才原子替换之前的数据。只重置游标而保留旧行，会让已删除的记录永久残留。zone 删除/重建也要重新建立基线；网络失败则保留原缓存，按 CloudKit 的 `retryAfterSeconds` 重试。
- 不要将「空结果」「未登录」「尚未完成回填」显示为确定的零。未知记录类型应跳过；无法安全解释的 V1 字段/版本要保留诊断并标记覆盖不完整，不制造用量。不要打印 CloudKit 记录全文。
- Mac 关闭发布不等于云端删除；Memory Trail 的本地保留和用户删除政策由 Memory Trail 管理。V1 接收方不写入共享容器。

## 统计口径

- Visit / 行程：只计算已确认的、未撤销的事件，时间范围用 `[start, end)`；同一事件不因重复回放或多个 Mac 重复上报而累加。以绝对时间比较，不把设备时区转换为偏移后再比较。活动和访问时间重合不代表请求来自该地点。
- 人生热力图：事件按选定显示时区归日。日级来源保留来源日期及时区，不把其总量摊到小时、分配到 Visit，或声称能精确转换成旅行地的某一天。一天有日汇总和它所覆盖的明细时，不叠加。日历上的非零观测日才是已知活跃日。
- 只展示记录到的 token。不要推导费用、会话数、使用时长、工作效率、精准位置或订阅消耗。不要请求会话名、提示词、路径、邮箱或凭证。

## 最小联调验收

在 CodexBar 源码目录运行 `Integrations/MemoryTrail/check-contract.sh` 可在不登录 iCloud 的情况下确认实际 Mac 编码器与独立 iOS 参考解码器一致。CloudKit 实机验收是另一道门槛，见[签名与 Production 验证](../../docs/productivity-provisioning.md)。

示例（合成数据）：Visit 为 `[14:10, 15:40)`，有两笔已确认事件：14:10 的 27 token 和 15:40 的 80 token，另有 MiniMax 当日 190 token。该 Visit 应为 **27**，不是 107 或 297。重放第一笔仍是 27；如果其记录变成 `revoked`，该 Visit 不再有可显示明细。同源日期和显示时区一致时，当日日历由 297 变为 270。若在保存变更后、保存游标前强制退出，两者必须一起回滚；再次启动读取相同一页，结果不能翻倍。

关闭接收开关后不再访问 CloudKit；使用不同 Apple Account 时不展示上一账户历史。重新打开、离线恢复、跨午夜、DST 重复小时及有日汇总无明细的日期都应列入接收端验收。当前协议不发送“这一天已完整采集”的证明；无记录的日期默认未知，不能宣称确认零使用。
