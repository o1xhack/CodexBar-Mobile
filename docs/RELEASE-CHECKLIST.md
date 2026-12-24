# Release Acceptance Checklist — "Definition of Done"

> **给 agent（必读，别等用户提醒）**：先按
> [通用开发交付规范](development-quality.md) 完成本地验证/独立审查，再 push PR
> 并完成当前 head 的 PR 审查；默认停在决策交接点，询问合并及适用的 Mac/iOS
> 发布动作。候选交付与正式发布是两个状态。本清单中的打包、上传和发布步骤
> 仅在对应授权范围内执行；不能为了满足清单而擅自 merge、推 tag 或发布。
>
> 凭证都在用户 Mac 上：`~/.codexbar-secrets/`（CodexBar Sparkle key 等项目私有
> release secret）+ `~/.codex-secrets/apple/app-store-connect/`（全局 Apple App
> Manager / App Store Connect 凭据）+ keychain 里的
> `Developer ID Application: Yuxiao Wang (3TUERHN53E)`。
> **直接在用户的 Mac 上跑这些命令，不要只把命令列给用户让他自己跑。**

## 0. 什么叫"做完"
- 开发候选完成：适用本地验证与独立 review 通过，PR 当前 head clean、threads 清零、PR checks 和 review gate 通过；等待用户决定 merge/release。仅 push 不算完成。
- 已授权 Mac draft：签名公证与附件核对完成；未授权 tag push 时用 `./Scripts/release.sh --draft-no-tag-push`，记录真实 source commit 及占位 target。draft 不代表公开发布。
- 已授权 Mac 正式发布：通过 gate，用户授权 merge/tag/publish 后执行正式流程与 `--finalize`，验证 live release/appcast。
- 已授权 iOS 交付：按授权完成 Archive、TestFlight、App Review 或公开发布的具体阶段，不将其中一个状态冒充另一个。
- Todoist 按真实交付状态流转；候选 PR 不提前移到 Release 或标记 done。

## 1. 代码 & 测试闸门（`release.sh` phase1 会强制跑，先自己过一遍）
- [ ] CI 触发符合 `docs/ci-policy.md`：PR review 轮次只跑 `PR Fast Checks`；普通改动 merge 后按最终 diff 跑一次 Final CI；不要为了远端重复验证而跳过本节要求的本地 release gate
- [ ] `swift build` 干净
- [ ] `bash Scripts/lint.sh lint` 全过 = swiftformat --lint + swiftlint --strict + `audit_xcstrings` + `audit_parser_version` + `check_codex_parser_hash`
- [ ] 全量 `swift test` 绿。**已知 flake**：`SyncCoordinatorTests` 的「L1 retry test flake」在全套件并行下偶发（Todoist 有立项 P3），独立 / filter 运行能过 → **不算回归**，别为它阻塞
- [ ] 多账号 / 多设备枚举：`swift test --filter 'AccountIdentity|MultiAccount|DualZoneReader'` 全过（用户最在意这块）
- [ ] 如果本轮改动触及 iOS widgets、Cost dashboard、provider display data、CloudKit/KVS fallback 或多设备费用聚合：必须跑 `CodexBarMobileTests/WidgetSnapshotBuilderTests`，确认 widget Today totals、tokens、top provider rows 与 Cost dashboard 同一批 synced snapshots 一致；不能靠 TestFlight 截图兜底
- [ ] 如果本轮改动触及 widget 布局、配置 intent、mode/color style 或 WidgetKit rendering：必须跑 `CodexBarMobileTests/CodexBarWidgetRenderMatrixTests`，覆盖 mode × family × color style × Light/Dark × fullColor/accented rendering 的渲染分支，并断言渲染图像存在明暗对比、Colorful full-color 分支有可见色彩；还必须跑真实 SpringBoard widget gate（至少打开系统编辑面板、确认可配置选项、实际切换一个 mode 并截图）；Settings preview 不能代替真实 Home Screen widget
- [ ] 如果本轮改动触及 Mac→CloudKit→iOS sync、Shared payload、CloudKit schema、provider 显示数据、缓存或跨版本渲染：按 `docs/ios-sync-compatibility-testing.md` 执行 2 Mac × 2 iPhone old/new 兼容矩阵，并把本轮证据写入 `CodexBarMobile/Research/NNN-*/03-testing.md`

## 2. 上游 merge 特有
- [ ] 保留 fork CI 策略：`.github/workflows/pr-fast.yml`、`.github/workflows/ci.yml`、`Scripts/check_ci_policy.sh` 和 `docs/ci-policy.md` 不得被上游 workflow 覆盖；`bash Scripts/check_ci_policy.sh` 必须通过
- [ ] `upstream-sync/*` 复用上游重型 CI 时，Final CI 必须记录 published upstream tag、tag ancestry 和 upstream checks 证据；验证失败时自动回退到本仓库按路径选择的重型矩阵
- [ ] Codex/Claude parser 文件（`CostUsageScanner*.swift` / `CostUsageJsonl.swift`）只要动了 → **bump `parserLogicVersion`**（`CostUsagePricing.swift`）+ **重生成** `CodexParserHash`（`bash Scripts/regenerate-codex-parser-hash.sh`）。两个失效轴都要滚。
- [ ] 新 `UsageProvider` case → 补齐 fork 端**所有** `switch`（`AccountIdentityComputer` / `SyncCoordinator.isModelEstimated` / `UsageStore` …）；`swift build` 的 non-exhaustive 报错会逐个点出来
- [ ] 冲突解决里 fork 自定义的 release 脚本（`release.sh` / `make_appcast.sh` / `sign-and-notarize.sh` …）保 fork 版（上游把它们改成了 `exec mac-release` wrapper，会打断 fork pipeline）

## 3. iOS 端新 provider 全套（缺一不可）
- [ ] `Shared/Notifications/QuotaProviderList.swift`（**tail 追加**，保 CK 订阅 ID 稳定）
- [ ] `MockProviderInjector.swift`：`realProviderIDsBorrowedByMocks` **和** `simpleProviderProfiles` 两处同步 + 所有 test 计数断言（allMocks / uniqueIDs / realBorrowedMocks / mockEnvelopes / QuotaProviderList count×3）
- [ ] `ProviderColorPalette.swift`：注意 **substring 匹配顺序**（如 `azureopenai` 必须在 generic `openai`→green 之前）
- [ ] `MobileReleaseNotesCatalog`（ContentView）新版本条目 + 旧版本降级 "Latest" + **4 语言** `Localizable.xcstrings`（`bash Scripts/lint.sh audit-i18n` 必过）
- [ ] mock 描述文案 `mobile_toggle_mock_subtitle`（en + zh-Hans 的计数）
- [ ] `PreviewData.swift`：**按卡片类型**收录（不是每 provider 都加）；新的 generic provider 若已有同类样例可不加 —— 但**每次主动确认一次**，别默认跳过

## 4. 版本号（决策树见 `docs/versioning.md`）
- [ ] `version.env`（MARKETING / BUILD / MOBILE / UPSTREAM）
- [ ] `CodexBarMobile/project.yml`（所有带版本号的 target，目前 5 个，MARKETING + CURRENT_PROJECT_VERSION 一起改）+ `xcodegen generate`
- [ ] iOS `CHANGELOG.md`（技术）+ 根 `CHANGELOG.md` fork 叙述段（= Sparkle 用户文案，用 `bash Scripts/changelog-to-html.sh <MARKETING>` 验证提取的是 fork 段不是上游技术段）

## 5. CloudKit
- [ ] 跑 `docs/cloudkit-deploy-audit.md` 审计 → 判断是否要 Dashboard deploy 到 Production。新 provider = runtime zone 复用 `QuotaTransition` record type → 通常**不**需要；新 record type / field / index → **需要**

## 6. CR（每一大轮）
- [ ] 首次 push/PR 前及每次修复后 push 前，按 Git skill 完成本地自查、独立的本地 review（模型由用户指定，默认 Opus 5.6）和适用复测；保存覆盖完整当前候选的报告。本地 review 不替代开 PR 后的 GitHub Codex review
- [ ] merge 轮 / bridge 轮 / iOS 轮先自查 diff，再做独立的本地 review（模型由用户指定，默认 Opus 5.6）；开 PR 后执行下述 GitHub Codex Code Review。两者都循环到 clean，findings 全修（含 stale 注释 / @Test 标题）
- [ ] 每个 GitHub PR（含 docs/review-fix/release-closeout PR）必须在**当前 `headRefOid`** 上完成 Codex Code Review；Fast Checks 绿不代表 review 完成
- [ ] 每个 finding：修复并复测 → 在线程回复 commit/证据 → 明确 Resolve conversation → push → 再次 `@codex review`
- [ ] merge 前运行 `Scripts/check_pr_review_gate.sh <pr>`：当前 head 必须收到 connector 的 `Didn't find any major issues`，或按 [独立子线程审查](independent-subthread-review.md) 保存明确获用户授权的真实完整审查；所有 thread（含 outdated）必须 `isResolved=true`
- [ ] 第 5 轮后仍有新 finding：第 6 轮前停止补小洞，在 PR 写 `Codex review architecture audit`，并填写非空的 `Head`、`Repeated finding pattern`、`Root design/requirements problem`、`Revised approach` 四个字段；重审方向后再继续，audit 不能替代最终 clean review
- [ ] 上述 gate 未通过时，禁止 merge、tag、Mac live release/appcast publish；TestFlight 内测上传独立于该 gate
- [ ] 当前 head clean、threads 清零、PR checks 及 review gate 通过后，交接用户决定 merge 与适用发布动作；没有既有明确授权时禁止 auto-merge/merge 或发布。合并后的 Final CI 仍须在公开发布前验证

## 7. 发布（在用户 Mac 上实跑）

TestFlight 是独立内测流程。用户授权上传后，不要求先创建 PR、通过 CR、merge 或等远端 CI；不得为了上传 TF 而强制创建 PR。仍完成适用的本地构建/测试、版本号、四语言说明、签名及 CloudKit Production 检查，记录 source commit、版本/build、Apple 处理与 beta 可用状态以及未验证风险。后续合并和公开发布仍执行各自 gate。

- [ ] 已授权候选打包：可从任务分支生成 Mac no-tag draft，无须提前 merge；TestFlight 也可在独立上传授权后从任务分支上传
- [ ] 已授权正式发布：`Scripts/check_pr_review_gate.sh <pr>` + PR CI 均通过后，才 merge sync 分支 → `mobile-dev`；确认 merge 后适用的 Final CI，再从 `mobile-dev` 完成 Mac 正式 release/appcast
- [ ] Sparkle 工具加进 PATH：`export PATH="$PWD/.build/artifacts/sparkle/Sparkle/bin:$PATH"`
- [ ] 已授权 draft：未授权 tag push 时执行 `./Scripts/release.sh --draft-no-tag-push`；默认 phase1 会推 tag，仅在对应授权与 gate 完成后使用。发布前校正 draft target、tag 与 reviewed release commit
- [ ] iOS 正式审核/公开发布前核对所选 ASC build 的 archive source commit/tree、archive/IPA hash 与 build ID；其代码、资源、构建配置和版本必须与已 clean review 的发布输入完全一致。若 CR 后有影响二进制的变化，或来源无法证明，重新归档上传新 build 并绑定新包；后续纯文档差异不要求重打相同二进制。
- [ ] iOS：`xcodegen generate` → Archive（`-allowProvisioningUpdates`）→ export/upload 到 App Store Connect（TestFlight）
- [ ] 用户 QA 通过后 → `./Scripts/release.sh --finalize`（publish draft + 生成签名 appcast + push 到 mobile-dev）
- [ ] Mac public release 公开后，逐个找到本 train 对应的 open `upstream-sync` issue，回复正式 release URL 与完成说明，再手动选择 `Close as completed`。PR 只关联这些 issue，不用 closing keyword 提前关闭；draft release 也不关闭 issue
- [ ] Todoist：任务移到 **Release**，附 release URL + TestFlight build 号
