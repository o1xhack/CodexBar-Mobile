import CodexBarSync
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct SyncV088BridgeTests {
    @Test
    func `iPhone receives uncapped Codex spend and the reason an Antigravity allowance is unavailable`() async throws {
        let settings = testSettingsStore(
            suiteName: "SyncV088Bridge-\(UUID().uuidString)", userDefaults: InMemoryUserDefaults())
        settings.iCloudSyncEnabled = true
        for provider in [UsageProvider.codex, .antigravity] {
            try settings.setProviderEnabled(
                provider: provider, metadata: #require(ProviderDefaults.metadata[provider]), enabled: true)
        }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        func window(_ used: Double, _ minutes: Int) -> RateWindow {
            RateWindow(usedPercent: used, windowMinutes: minutes, resetsAt: nil, resetDescription: nil)
        }
        store._setSnapshotForTesting(
            UsageSnapshot(primary: window(10, 300), secondary: nil, updatedAt: now), provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                extraRateWindows: [
                    NamedRateWindow(
                        id: "five-hour", title: "Claude 5-hour", window: window(40, 300),
                        isBlockedByWeeklyLimit: true),
                    NamedRateWindow(id: "weekly", title: "Claude weekly", window: window(100, 10080)),
                ],
                updatedAt: now),
            provider: .antigravity)
        let pusher = MockSyncPusher()
        let sync = SyncCoordinator(store: store, settings: settings, syncManager: pusher)
        func provider(_ id: String) throws -> ProviderUsageSnapshot {
            try #require(pusher.lastSnapshot?.providers.first { $0.providerID == id })
        }

        store.credits = CreditsSnapshot(
            remaining: 0, events: [], updatedAt: now, codexMonthlyCreditsUsed: 1234.5, balanceReadSucceeded: false)
        await sync.pushCurrentSnapshot()

        let row = try #require(provider("codex").details.flatMap(\.rows).first { $0.label == "Monthly credits" })
        #expect(row.value == "1234.5 used · No cap")
        #expect(row.usageValue == 1234.5)
        let windows = try provider("antigravity").rateWindows
        #expect(windows.map(\.isBlockedByWeeklyLimit) == [true, nil])
        #expect(windows.map(\.usageKnown) == [false, true])

        // Once a cap exists it is the budget; the "No cap" row must disappear.
        store.credits = CreditsSnapshot(
            remaining: 0,
            events: [],
            updatedAt: now.addingTimeInterval(60),
            codexCreditLimit: CodexCreditLimitSnapshot(
                title: "Monthly credit limit", used: 20, limit: 100, remainingPercent: 80, resetsAt: nil,
                updatedAt: now.addingTimeInterval(60)),
            balanceReadSucceeded: false)
        await sync.pushCurrentSnapshot()
        let capped = try provider("codex")
        #expect(capped.details.flatMap(\.rows).contains { $0.label == "Monthly credits" } == false)
        #expect(capped.budget?.limitAmount == 100)
    }
}
