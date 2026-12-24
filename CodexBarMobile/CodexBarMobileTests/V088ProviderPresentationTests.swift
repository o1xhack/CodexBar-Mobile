import CodexBarSync
import Foundation
import Testing
@testable import CodexBarMobile

@Suite("v0.88 provider presentation")
struct V088ProviderPresentationTests {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)

    private func duet(_ timing: String, at deadline: Date) -> SyncProviderDetailSection.Row {
        .init(
            id: "claude-duet-credit",
            label: "Claude Duet credit",
            value: "$60.00 of $80.00 remaining",
            secondaryValue: "\(timing) \(deadline.ISO8601Format())",
            progress: .init(used: 20, total: 80),
            usageValue: 60)
    }

    private func present(_ row: SyncProviderDetailSection.Row, at now: Date) -> ProviderDetailRowPresentation {
        ProviderDetailRowPresentation(
            providerID: "claude", row: row, sectionTitle: "Claude Duet credit", now: now,
            locale: Locale(identifier: "en"))
    }

    @Test func `Claude Duet credit shows a readable date and drops the balance after it passes`() {
        let deadline = self.now.addingTimeInterval(3600)
        let current = self.present(self.duet("Resets", at: deadline), at: self.now)
        #expect(current.value == "$60.00 of $80.00 remaining")
        #expect(current.progressFraction == 0.25)
        #expect(current.secondaryValue?.hasPrefix("Resets ") == true)
        #expect(current.secondaryValue?.contains(deadline.ISO8601Format()) == false)

        let reset = self.present(self.duet("Resets", at: deadline), at: deadline)
        #expect(reset.value == "Waiting for update")
        #expect(reset.progressFraction == nil)

        let expiring = self.present(self.duet("Expires", at: deadline), at: self.now)
        #expect(expiring.secondaryValue?.hasPrefix("Expires ") == true)
        #expect(self.present(self.duet("Expires", at: deadline), at: deadline).value == "Expired")
    }

    @Test(arguments: [
        ("en", "123.5 used · No cap"), ("zh-Hans", "已用 123.5 · 无上限"),
        ("zh-Hant", "已用 123.5 · 無上限"), ("ja", "123.5 使用済み · 上限なし"),
    ])
    func `Uncapped Codex credits translate the Mac text`(language: String, expected: String) {
        #expect(ProviderDetailLocalization.localizedValue(
            "123.5 used · No cap", providerID: "codex", rowLabel: "Monthly credits", sectionTitle: "Credits",
            locale: Locale(identifier: language)) == expected)
    }

    @Test func `Ollama activity translates counts and keeps model names verbatim`() {
        let locale = Locale(identifier: "zh-Hans")
        let title = "Models (last 24 hours)"
        func value(_ text: String) -> String {
            ProviderDetailLocalization.localizedValue(
                text, providerID: "ollama", rowLabel: "gpt-oss:120b", sectionTitle: title, locale: locale)
        }
        #expect(value("1 request · $0.02") == "1 次请求 · $0.02")
        #expect(value("1.2K requests · <$0.000001") == "1.2K 次请求 · <$0.000001")
        #expect(value("3M in · 1.5M cached · 20K out") == "输入 3M · 缓存 1.5M · 输出 20K")

        func label(_ text: String) -> String {
            let row = SyncProviderDetailSection.Row(label: text, value: "1 request")
            let section = SyncProviderDetailSection(title: title, rows: [row])
            return ProviderDetailLocalization.localized(
                text, providerID: "ollama",
                context: ProviderDetailLocalization.rowContext(
                    providerID: "ollama", section: section, row: row, index: 0),
                locale: locale)
        }
        // A model that happens to share a semantic label must not be translated.
        #expect(label("Credits") == "Credits")
        #expect(label("Other models") == "其他模型")
    }

    @Test func `Allowance window labels translate only for their provider`() {
        let locale = Locale(identifier: "zh-Hant")
        #expect(ProviderWindowLabel.localized(
            "Token Pass 5-hour", fallback: "", providerID: "vercel", locale: locale) == "Token Pass · 5 小時")
        #expect(ProviderWindowLabel.localized(
            "Token Pass monthly", fallback: "", providerID: "vercel", locale: locale) == "Token Pass · 每月")
        #expect(ProviderWindowLabel.localized(
            "Token Pass 5-hour", fallback: "", providerID: "plugin:fixture", locale: locale) == "Token Pass 5-hour")
        #expect(ProviderWindowLabel.localized(
            "Monthly allowance", fallback: "", providerID: "googleaiultra", locale: locale) == "每月額度")
    }

    @Test func `Sakana billing modes and the Vercel reset day use the reader's language`() {
        let locale = Locale(identifier: "zh-Hans")
        #expect(ProviderDetailLocalization.localizedValue(
            "Subscription, then pay-as-you-go", providerID: "sakana", locale: locale) == "先用订阅额度，再按量付费")
        #expect(ProviderDetailLocalization.localizedValue(
            "Jan 5", providerID: "vercel", rowLabel: "Monthly reset", sectionTitle: "Token Pass",
            locale: locale) == "1月5日")
        #expect(ProviderDetailLocalization.localizedValue(
            "Unavailable", providerID: "vercel", rowLabel: "Monthly reset", sectionTitle: "Token Pass",
            locale: Locale(identifier: "en")) == "Unavailable")
    }

    @Test(arguments: [
        ("lumo", "1 credit", "1 额度"), ("lumo", "12.5 credits", "12.5 额度"),
        ("alibabatokenplan", "1,250 / 5,000 credits used", "已用 1,250 / 5,000 额度"),
        ("alibabatokenplan", "3,750 / 5,000 credits left", "剩余 3,750 / 5,000 积分"),
        ("plugin:fixture", "12.5 credits", "12.5 credits"),
    ])
    func `Credit amounts translate the unit and keep the numbers`(
        providerID: String, value: String, expected: String)
    {
        #expect(ProviderDetailLocalization.localizedValue(
            value, providerID: providerID, locale: Locale(identifier: "zh-Hans")) == expected)
    }

    @Test(arguments: [
        ("en", "Resets Jan 5, 2027", ""), ("zh-Hans", "2027年1月5日", "重置"),
        ("zh-Hant", "2027年1月5日", "重置"), ("ja", "2027年1月5日", "にリセット"),
    ])
    func `A Kiro reset beside the credits used ignores the Mac's language`(
        language: String, prefix: String, suffix: String) throws
    {
        let reset = try #require(Calendar.current.date(
            from: DateComponents(year: 2027, month: 1, day: 5, hour: 9, minute: 30)))
        func secondary(expiresAt: Date?, now: Date) -> String? {
            ProviderDetailRowPresentation(
                providerID: "kiro",
                row: .init(
                    label: "Credits used", value: "0.22", secondaryValue: "Setzt sich am 5. Jan. zurück",
                    expiresAt: expiresAt),
                sectionTitle: nil, now: now, locale: Locale(identifier: language)).secondaryValue
        }
        // The clock style between the two parts is the system's.
        let shown = try #require(secondary(expiresAt: reset, now: reset.addingTimeInterval(-60)))
        #expect(shown.hasPrefix(prefix) && shown.hasSuffix(suffix) && shown.contains("9:30"))
        #expect(secondary(expiresAt: reset, now: reset) == nil)
        // A Mac that sends no date keeps its own text.
        #expect(secondary(expiresAt: nil, now: reset) == "Setzt sich am 5. Jan. zurück")
    }

    @Test func `Recovery steps from the Mac use the reader's language`() {
        func shown(_ message: String, _ language: String, isError: Bool = true) -> String {
            ProviderDetailLocalization.localizedStatusMessage(
                message, isError: isError, locale: Locale(identifier: language))
        }
        let expired = "Lumo session expired. Replace the AUTH cookie from lumo.proton.me."
        #expect(shown(expired, "en") == expired)
        #expect(shown(expired, "zh-Hans") == "Lumo 登录已过期。请在 Mac 上更换来自 lumo.proton.me 的 AUTH Cookie。")
        #expect(shown(expired, "zh-Hant") == "Lumo 登入已過期。請在 Mac 上更換來自 lumo.proton.me 的 AUTH Cookie。")
        #expect(shown(expired, "ja")
            == "Lumoのセッションの有効期限が切れました。Macでlumo.proton.meのAUTH Cookieを置き換えてください。")
        #expect(shown("OMP usage timed out.", "zh-Hans") == "读取 OMP 用量超时。")
        // A countdown from the Mac is already out of date on the phone.
        let limited = "Lumo is rate limiting requests. Try again in 30 seconds."
        #expect(shown(limited, "en") == "Lumo is rate limiting requests. Try again later.")
        #expect(shown(limited, "zh-Hans") == "Lumo 限制了请求频率。请稍后再试。")
        #expect(shown("Something new", "zh-Hans") == "Something new")
        #expect(shown(expired, "zh-Hans", isError: false) == expired)
    }

    @Test func `An absent weekly block decodes as unblocked and a present one survives a round trip`() throws {
        let window = SyncRateWindow(
            id: "antigravity-quota-summary-3p-5h", label: "Claude 5-hour", usedPercent: 40, usageKnown: false,
            windowMinutes: 300, resetsAt: nil, resetDescription: nil, isBlockedByWeeklyLimit: true)
        let data = try JSONEncoder().encode(window)
        #expect(try JSONDecoder().decode(SyncRateWindow.self, from: data) == window)

        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["isBlockedByWeeklyLimit"] = nil
        let old = try JSONDecoder().decode(
            SyncRateWindow.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.isBlockedByWeeklyLimit == nil)
        #expect(old.usageKnown == false)
    }
}
