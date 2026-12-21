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

## iOS：全量单测、Duo 回归与候选 Archive 通过

- 当前候选 iOS Archive：Xcode 27.2 (27B52) 本地 Release Archive `CodexBarMobile-7c945911f.xcarchive`，3.7.0 (265)，源码 `7c945911f031aad154af601f7a4623b802815504`，Git tree `bd45e62381f9a3b2ffb87ecd0a1bc01750415ea5`。之后的提交只改 Research 文档，不影响产物。主 App 和三项 extension 版本一致，`codesign --verify --deep --strict` 通过（团队 3TUERHN53E，Archive 为开发签名，App Store 导出时重签为分发）；主 App 与 Push Extension 的 CloudKit 权限均为 `Production`。归档 ZIP SHA-256：`89526baed0beb11613372c2636dbd126e5a4ac53447bd58c680ebf5f0861d44e`。未上传。早先的 `6f455a4a9` Archive（ZIP `09a2e36c…`）已作废。
- 最终单测（`7c945911f`）：iOS Swift Testing 1,313 项、XCTest 75 项，0 失败（`ios-unit-r13.xcresult`）；Mac 定向 1,503 项通过（`mac-test-r7.log`）；完整 lint 0 违规，四语与 parser-version 审计通过（`lint-r7.log`）。Duo 回归在 `87a1ab5d1` 完成，之后的改动只涉及同步数据层、小组件名称和推送文案，未改布局。
- 普通 iPhone 18 Pro Max / 27.2 初轮 Cost 分享旋转和 Summary 筛选两条 UI 用例通过。同轮单测的 CloudKit 静态审计未覆盖三个实际写入点；扩大审计清单后用 `sim-run` 复跑全量单测：Swift Testing 1,308 项、XCTest 75 项，0 失败（`ios-unit-r2.xcresult`）。
- Duo 1 / iOS 27.2 Duo runtime，合成预览数据，均经 `sim-run` 占用并关闭：

| 姿态 | 结果 | 证据 |
| --- | --- | --- |
| 外屏竖屏 | 账号与分享草稿旋转后保留、取消不导出；Cost/分享可达；Summary 配额模块当前姿态通过。宽栏独立滚动因宽度 < 760 按设计跳过 | `duo1-r1.xcresult` |
| 内屏（`serve-sim fold 180`） | Cost/分享可达、双栏独立滚动、Summary 配额模块均通过 | `duo-inner.xcresult` |
| 原生折叠再展开 | 内屏建立热图草稿，铰链 0° 后外屏保留模板、范围和服务商选择；取消后展开，账号仍为 Codex，新草稿回到 Classic | `duo-fold.xcresult`，57 秒通过 |

  截图核对：内屏 2006 px 宽、外屏 1398 px 宽，两屏截图为真实窗口尺寸变化，不是旋转回执。Summary 跨姿态与普通设备分享旋转同由上表与初轮用例覆盖；部分折叠角度、键盘与大字号未改动，不在本轮范围。

## Mac：Gemini 离线回归、签名公证与草稿通过

`gemini-only.log`：直接运行已构建的 `CodexBarPluginTests` 并核对 bundle 中的脚本与候选源码逐字节一致。30 项 Gemini 测试在 QuickJS、JavaScriptCore 上通过，覆盖新旧额度响应、次账号回退、重定向和解析失败。未访问真实账号。将已删除接口上的 Alibaba 标签测试迁到实际卡片模型，保留仅周限额和完整额度两种行为；移除完全重复的模型名归一化用例。全包重新编译后定向运行通过，`mac-focused-r5.log` 记录 58 项 Mac 测试和 30 项 Gemini 插件测试，未启动 App UI。

`lint-retry.log`：用支持 `waitid` 的 Python 重跑；通过检查脚本及本地化阶段，SwiftLint 报 9 项错误（其中定价测试长度报告早于移除重复用例）。该结果不是绿色门槛。

Mac 签名公证候选：`Scripts/sign-and-notarize.sh`，源码 `476f3c2002ab3de88605fdd8bcee4f35ac1a7f69`（与 iOS Archive 源码 `7c945911f` 之间只有 Research 文档提交）。`CodexBar-0.87.0.1-mobile.3.6.0.zip` SHA-256 `974cbb21c61ca8610c4e1e290f6d17e1ddbfd6c54538fa2ffd23d8d436856012`，dSYM ZIP SHA-256 `8a048d6d28957748a57fe8f613b504f8cee9b5aeb07361ffdddfe13d4a782a68`，公证 ID `bca129ff-bb8a-47cd-8c51-b473d9d23ad4`（Accepted）。从发布 ZIP 解压核对：`0.87.0.1` / `180.1.3.6.0`，Developer ID 签名、`codesign --strict` 通过、Gatekeeper `accepted`（Notarized Developer ID）、staple 有效、CloudKit `Production`、含 `embedded.provisionprofile`。第一次运行因工作树缺少 git 忽略的本地 provisioning profile 失败，按脚本提示从主 checkout 复制后重跑通过。

启动冒烟的替代验证：打包脚本的启动冒烟会在日常 Aqua 会话中直接启动 App，可能弹 Keychain 提示并以本机 deviceID 写入 CloudKit，违反仓库“不跑可能弹 Keychain 的检查”的规则。本轮用脚本自带的 `CODEXBAR_SKIP_LAUNCH_SMOKE=1` 跳过该步，改为从解压副本运行内置 `CodexBarCLI --version`（输出 `CodexBar 0.87.0.1`，退出码 0），验证签名包在新位置可被 AMFI 放行并加载资源包。菜单栏 App 本身的图形启动未验证，正式发布前建议在隔离图形会话或人工安装时确认。

Mac 草稿：新建私有草稿 release `490913378`（tag 名 `v0.87.0.1-mobile.3.6.0`，target 占位为 `476f3c2`，未推送 tag），附件为上述两个 ZIP。旧草稿 `484379640`（附件来自已作废的 `a54413bad`）未改动，正式发布前应删除其一。

## 已知限制

- Antigravity 提醒标记（P3）：Mac 按 5 小时和周模型家族窗口发提醒，iOS 对无周期窗口仍按位置判断标记，只显示前两个槽位。例如只有周额度且关闭会话提醒时，iOS 卡片可能不显示周标记，而 Mac 会推送。额度数值与推送本身不受影响。经用户确认本轮不修，见 [第 2 轮本地审查](evidence/local-review-r2.md)。
- Grok 周期未知（P3）：v0.87 Mac 只把已知短于 28 天的回退读数（如每周）排除在月度账单之外。上游 CLI 解析器在 `period` 缺失或无法识别时不给周期，这类读数仍会同时出现在额度窗口和 iOS 账单卡中。这是上游解析行为，按本轮范围不改；周期已知时表现正确，网页端月度账单照常显示。
- `CWLPerformanceTests` 的后台历史刷新用例与时段有关：数据按 UTC 日期生成、窗口按本地时间截取，部分时段会少算一天（14560 对 14600）。测试和存储代码与 `origin/mobile-dev` 一致，属主线已有问题，本轮不改。
- Grok 混合版本（P3）：0.85 Mac 把周额度复制进账单时，若那条记录本身没有周期信息（`windowMinutes` 缺失），iOS 无法从该记录判断它是周额度，仍可能在账单卡显示，与 0.85 时相同；那台 Mac 升级后消失。有周期信息的副本已在合并前按记录逐条排除。
- Grok 设备别名（P3）：两个设备 ID 被关联为别名，且旧 ID 的月度网页账单与新 ID 的周读数恰好同为 0%、重置时间相同，又有另一台 Mac 报告同一账号时，最终合并可能把有效月度账单当作周额度副本排除（第 10 轮审查）。条件极少同时成立，本轮记为已知限制。
- 第 11 轮确认审查的三项边缘情形（P2，记为已知限制，均不影响单一新版 Mac 的主路径）：
  - Antigravity 过期判断的时间基准取自同设备全部真实记录；若同设备另有一条刚更新、随后被孤儿规则丢弃的匿名记录，可能让 40 分钟前的新格式记录被判为过期，界面暂时停在旧邮箱记录上，直至该 Mac 下次刷新。
  - 只有一台 0.85 Mac 报告某 Grok 账号时，它把周额度复制进账单的数据仍原样显示，与 0.85 时相同；升级该 Mac 后消失。
  - Mac 对账查询中若某条无关记录持续读取失败，本轮会一直重试且暂不删除已识别的退役记录；原先的做法是直接标记完成而永不重试，本轮选择保守重试。
- 本地审查共 11 轮（第 1–5 轮完整审查，第 6–11 轮针对修复的确认审查），报告见 `evidence/local-review-r*.md`。按 Owner 2026-12-21“自己全部做完、不要再问”的指示，第 11 轮后不再继续本地审查循环，剩余边缘情形记录于此，交由 PR 审查复核。
