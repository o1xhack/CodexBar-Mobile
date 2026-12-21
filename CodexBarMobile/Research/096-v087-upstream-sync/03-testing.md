# v0.87 工作候选验证

候选尚未过本地或 PR 审查，也未发布。以下区分已执行、替代与阻塞。构建产物和日志保存在 StudioSSD `Developer/BuildScratch/CodexBar/upstream-v087-retry/`。

## CloudKit：16 种组合的线格式替代验证通过

当前执行环境没有可供这轮验证控制的两台 Mac 和两台 iPhone，不改动用户正在使用的设备或生产数据。旧版用已发布源码 `37aeb96b98fe1fda116f3f51709d019ecde1ee09`，新版用 `6f455a4a9338d4225f8b86b3f03c33bd58a99b1a`。分别编译生产 Shared Codable 类型和 `ProviderSnapshotMerger`。每例中两个写入方有独立设备 ID，两个读取方各解码两份记录，并以相反顺序合并。断言 Grok Build 继续使用 `cursor` 并保留 61% 额度、旧 Antigravity OAuth 记录可解码、新匿名账户不跨设备合并、Morse 余额正负及设备键保留。

| # | Mac A | Mac B | iPhone A | iPhone B | 结果 | 证据 |
|---:|---|---|---|---|---|---|---|
| 1 | 旧 | 旧 | 旧 | 旧 | 替代通过 | `wire/matrix.tsv` 第 1 行 |
| 2 | 旧 | 旧 | 旧 | 新 | 替代通过 | 第 2 行 |
| 3 | 旧 | 旧 | 新 | 旧 | 替代通过 | 第 3 行 |
| 4 | 旧 | 旧 | 新 | 新 | 替代通过 | 第 4 行 |
| 5 | 旧 | 新 | 旧 | 旧 | 替代通过 | 第 5 行 |
| 6 | 旧 | 新 | 旧 | 新 | 替代通过 | 第 6 行 |
| 7 | 旧 | 新 | 新 | 旧 | 替代通过 | 第 7 行 |
| 8 | 旧 | 新 | 新 | 新 | 替代通过 | 第 8 行 |
| 9 | 新 | 旧 | 旧 | 旧 | 替代通过 | 第 9 行 |
| 10 | 新 | 旧 | 旧 | 新 | 替代通过 | 第 10 行 |
| 11 | 新 | 旧 | 新 | 旧 | 替代通过 | 第 11 行 |
| 12 | 新 | 旧 | 新 | 新 | 替代通过 | 第 12 行 |
| 13 | 新 | 新 | 旧 | 旧 | 替代通过 | 第 13 行 |
| 14 | 新 | 新 | 旧 | 新 | 替代通过 | 第 14 行 |
| 15 | 新 | 新 | 新 | 旧 | 替代通过 | 第 15 行 |
| 16 | 新 | 新 | 新 | 新 | 替代通过 | 第 16 行 |

16 行均未连接 CloudKit。实际 record 所有权、push 后前后台收敛、持久缓存、旧记录重现及线上数据对应 UI 不在这组断言内。Schema 静态审计为 `NO_DEPLOY`，见 [跨端影响](02-impact-and-schema.md)。

## iOS：全量单测与 Duo 回归通过，Archive 待重做

- Xcode 27.2 (27B52) 本地 Release Archive `CodexBarMobile-6f455a4a9.xcarchive`，3.7.0 (265)，源码 `6f455a4a9338d4225f8b86b3f03c33bd58a99b1a`，Git tree `17dda647af9a77d0194fc6db350fe328a8e4f503`。主 App 和三项 extension 版本一致，`codesign --verify --deep --strict` 通过；主 App 和 Push Extension 的 CloudKit 权限均为 `Production`。归档 ZIP SHA-256：`09a2e36c3fbaa74496dc956e89e2e7d229cab525378b552e3407962cc39bbc66`。未上传。**此 Archive 已作废**：之后的审查修复改动了 Shared 模型、CloudKit 客户端、合并层和推送扩展，均属 iOS 输入。不得使用 build 265 的这份产物，审查收敛后须从最终审查源码重新归档。
- 普通 iPhone 18 Pro Max / 27.2 初轮 Cost 分享旋转和 Summary 筛选两条 UI 用例通过。同轮单测的 CloudKit 静态审计未覆盖三个实际写入点；扩大审计清单后用 `sim-run` 复跑全量单测：Swift Testing 1,308 项、XCTest 75 项，0 失败（`ios-unit-r2.xcresult`）。
- Duo 1 / iOS 27.2 Duo runtime，合成预览数据，均经 `sim-run` 占用并关闭：

| 姿态 | 结果 | 证据 |
| --- | --- | --- |
| 外屏竖屏 | 账号与分享草稿旋转后保留、取消不导出；Cost/分享可达；Summary 配额模块当前姿态通过。宽栏独立滚动因宽度 < 760 按设计跳过 | `duo1-r1.xcresult` |
| 内屏（`serve-sim fold 180`） | Cost/分享可达、双栏独立滚动、Summary 配额模块均通过 | `duo-inner.xcresult` |
| 原生折叠再展开 | 内屏建立热图草稿，铰链 0° 后外屏保留模板、范围和服务商选择；取消后展开，账号仍为 Codex，新草稿回到 Classic | `duo-fold.xcresult`，57 秒通过 |

  截图核对：内屏 2006 px 宽、外屏 1398 px 宽，两屏截图为真实窗口尺寸变化，不是旋转回执。Summary 跨姿态与普通设备分享旋转同由上表与初轮用例覆盖；部分折叠角度、键盘与大字号未改动，不在本轮范围。

## Mac：Gemini 离线回归通过，图形验证待隔离会话

`gemini-only.log`：直接运行已构建的 `CodexBarPluginTests` 并核对 bundle 中的脚本与候选源码逐字节一致。30 项 Gemini 测试在 QuickJS、JavaScriptCore 上通过，覆盖新旧额度响应、次账号回退、重定向和解析失败。未访问真实账号。将已删除接口上的 Alibaba 标签测试迁到实际卡片模型，保留仅周限额和完整额度两种行为；移除完全重复的模型名归一化用例。全包重新编译后定向运行通过，`mac-focused-r5.log` 记录 58 项 Mac 测试和 30 项 Gemini 插件测试，未启动 App UI。

`lint-retry.log`：用支持 `waitid` 的 Python 重跑；通过检查脚本及本地化阶段，SwiftLint 报 9 项错误（其中定价测试长度报告早于移除重复用例）。该结果不是绿色门槛。

当前 runner 只有日常 Aqua 图形会话，未找到隔离桌面。按本轮限制未在该会话运行 Mac 原生 UI 测试或签名包的图形启动冒烟。仓库打包脚本要求真实启动；不跳过，不上传旧候选。对应的本轮 Mac 草稿尚未创建或更新。

## 已知限制

- Antigravity 提醒标记（P3）：Mac 按 5 小时和周模型家族窗口发提醒，iOS 对无周期窗口仍按位置判断标记，只显示前两个槽位。例如只有周额度且关闭会话提醒时，iOS 卡片可能不显示周标记，而 Mac 会推送。额度数值与推送本身不受影响。经用户确认本轮不修，见 [第 2 轮本地审查](evidence/local-review-r2.md)。
- Grok 周期未知（P3）：v0.87 Mac 只把已知短于 28 天的回退读数（如每周）排除在月度账单之外。上游 CLI 解析器在 `period` 缺失或无法识别时不给周期，这类读数仍会同时出现在额度窗口和 iOS 账单卡中。这是上游解析行为，按本轮范围不改；周期已知时表现正确，网页端月度账单照常显示。
- `CWLPerformanceTests` 的后台历史刷新用例与时段有关：数据按 UTC 日期生成、窗口按本地时间截取，部分时段会少算一天（14560 对 14600）。测试和存储代码与 `origin/mobile-dev` 一致，属主线已有问题，本轮不改。
- Grok 混合版本（P3）：0.85 Mac 把周额度复制进账单时，若那条记录本身没有周期信息（`windowMinutes` 缺失），iOS 无法从该记录判断它是周额度，仍可能在账单卡显示，与 0.85 时相同；那台 Mac 升级后消失。有周期信息的副本已在合并前按记录逐条排除。
- Grok 设备别名（P3）：两个设备 ID 被关联为别名，且旧 ID 的月度网页账单与新 ID 的周读数恰好同为 0%、重置时间相同，又有另一台 Mac 报告同一账号时，最终合并可能把有效月度账单当作周额度副本排除（第 10 轮审查）。条件极少同时成立，本轮记为已知限制。
