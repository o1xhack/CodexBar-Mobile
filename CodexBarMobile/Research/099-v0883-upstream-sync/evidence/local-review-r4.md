# 本地 review 第 4 轮

模型 Opus 5.6，只读。审查 `c139a9131` 之上的 Kiro 重置日期改动。没有 P1、P2。

- 四种新旧 Mac 和 iPhone 组合都不比原来差。旧手机忽略 `expiresAt`，不会把额度当成过期。
- Mac 端只有同步映射读取 `expiresAt`，菜单、CLI 文本和提醒不受影响。
- 逐项查了上游这两个版本里由 Mac 拼好再同步的文字，新手机都能翻译。

## P3：新的错误提示在手机上显示英文

Lumo、Google AI Ultra、豆包、Kimi、WorkBuddy 新增的登录过期、限流和缺凭据提示原样显示。其他服务的错误一直如此，本轮不改。

## 原来就有的缺口

WorkBuddy 奖励到期日、Nous 续费日、Perplexity 奖励额度、TypeSafe 到期日和 Kiro 赠送额度，日期或说明仍是 Mac 的文字。本轮不改。
