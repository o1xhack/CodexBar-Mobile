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
                        id: "five-hour",
                        title: "Claude 5-hour",
                        window: window(40, 300),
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
                title: "Monthly credit limit",
                used: 20,
                limit: 100,
                remainingPercent: 80,
                resetsAt: nil,
                updatedAt: now.addingTimeInterval(60)),
            balanceReadSucceeded: false)
        await sync.pushCurrentSnapshot()
        let capped = try provider("codex")
        #expect(capped.details.flatMap(\.rows).contains { $0.label == "Monthly credits" } == false)
        #expect(capped.budget?.limitAmount == 100)
    }

    @Test
    func `A Muse CLI login without an account stays separate per Mac and hides older history`() async throws {
        let settings = testSettingsStore(
            suiteName: "SyncV088Bridge-\(UUID().uuidString)", userDefaults: InMemoryUserDefaults())
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .muse, metadata: #require(ProviderDefaults.metadata[.muse]), enabled: true)
        let auth = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        try Data(#"{"providers":{"meta":{"access_token":"fixture"}}}"#.utf8).write(to: auth)
        defer { try? FileManager.default.removeItem(at: auth) }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: ["MUSE_AUTH_PATH": auth.path])
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        store.planUtilizationHistory[.muse] = PlanUtilizationHistoryBuckets(accounts: ["previous": [
            PlanUtilizationSeriesHistory(name: .weekly, windowMinutes: 10080, entries: [
                PlanUtilizationHistoryEntry(capturedAt: now, usedPercent: 50, resetsAt: nil),
            ]),
        ]])
        let pusher = MockSyncPusher()
        let sync = SyncCoordinator(store: store, settings: settings, syncManager: pusher, deviceID: "Mac-A")
        func push(email: String?) async throws -> ProviderUsageSnapshot {
            store._setSnapshotForTesting(
                UsageSnapshot(
                    primary: RateWindow(
                        usedPercent: 10, windowMinutes: 180, resetsAt: nil, resetDescription: nil),
                    secondary: RateWindow(
                        usedPercent: 20, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
                    updatedAt: now,
                    identity: ProviderIdentitySnapshot(
                        providerID: .muse, accountEmail: email, accountOrganization: nil, loginMethod: "Pro")),
                provider: .muse)
            await sync.pushCurrentSnapshot()
            return try #require(pusher.lastSnapshot?.providers.first { $0.providerID == "muse" })
        }

        let anonymous = try await push(email: nil)
        #expect(anonymous.accountRecordKey == "device-mac-a")
        #expect(anonymous.rateWindows.map(\.label) == ["3h", "Weekly"])
        #expect(anonymous.utilizationHistory == nil)

        let known = try await push(email: "user@example.com")
        #expect(known.accountRecordKey == nil)
        #expect(known.utilizationHistory?.isEmpty == false)
    }

    @Test
    func `iPhone receives monthly credit amounts and the Kiro plan instead of its sign-in method`() async throws {
        let settings = testSettingsStore(
            suiteName: "SyncV0883Bridge-\(UUID().uuidString)", userDefaults: InMemoryUserDefaults())
        settings.iCloudSyncEnabled = true
        for provider in [UsageProvider.qwencloud, .vercel, .kiro] {
            try settings.setProviderEnabled(
                provider: provider, metadata: #require(ProviderDefaults.metadata[provider]), enabled: true)
        }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let reset = now.addingTimeInterval(86400)
        let monthly = RateWindow(
            usedPercent: 25, windowMinutes: 43200, resetsAt: reset, resetDescription: "1,250 / 5,000 credits used")
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: reset, resetDescription: nil),
                secondary: nil,
                extraRateWindows: [NamedRateWindow(id: "monthly", title: "Monthly", window: monthly)],
                updatedAt: now),
            provider: .qwencloud)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                extraRateWindows: [NamedRateWindow(
                    id: "token-pass-monthly",
                    title: "Token Pass monthly",
                    window: RateWindow(
                        usedPercent: 40, windowMinutes: nil, resetsAt: reset, resetDescription: "$2.00 / $5.00"))],
                updatedAt: now),
            provider: .vercel)
        func kiro(plan: String?) -> UsageSnapshot {
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                details: plan.map { [.makeSection(rows: [.makeRow(label: "Plan", value: $0)])] } ?? [],
                updatedAt: now,
                identity: ProviderIdentitySnapshot(
                    providerID: .kiro,
                    accountEmail: "a@example.com",
                    accountOrganization: nil,
                    loginMethod: "Google"))
        }
        store._setSnapshotForTesting(kiro(plan: "KIRO PRO"), provider: .kiro)
        let pusher = MockSyncPusher()
        let sync = SyncCoordinator(store: store, settings: settings, syncManager: pusher)
        func provider(_ id: String) throws -> ProviderUsageSnapshot {
            try #require(pusher.lastSnapshot?.providers.first { $0.providerID == id })
        }
        await sync.pushCurrentSnapshot()

        let qwen = try #require(provider("qwencloud").rateWindows.first { $0.id == "monthly" })
        #expect(qwen.balanceDescription == "1,250 / 5,000 credits used")
        #expect(qwen.resetsAt == reset)
        // Vercel already lists these amounts as a detail row, so the window does not repeat them.
        let vercel = try #require(provider("vercel").rateWindows.first { $0.id == "token-pass-monthly" })
        #expect(vercel.usedPercent == 40)
        #expect(vercel.balanceDescription == nil)
        #expect(try provider("kiro").loginMethod == "KIRO PRO")

        store._setSnapshotForTesting(kiro(plan: nil), provider: .kiro)
        await sync.pushCurrentSnapshot()
        #expect(try provider("kiro").loginMethod == "Google")
    }

    /// A launch reads the cost histories last, and a read can fail, so pushes can lack the Claude cost.
    @Test
    func `the Claude cost record stays until Claude cost has been read`() async throws {
        let settings = testSettingsStore(
            suiteName: "SyncV0883LocalCost-\(UUID().uuidString)", userDefaults: InMemoryUserDefaults())
        settings.iCloudSyncEnabled = true
        settings.costUsageEnabled = true
        settings.claudeSwapEnabled = true
        settings.claudeSwapShowSingleAccount = true
        try settings.setProviderEnabled(
            provider: .claude, metadata: #require(ProviderDefaults.metadata[.claude]), enabled: true)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let usage = UsageSnapshot(
            primary: RateWindow(usedPercent: 20, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: now)
        store._setSnapshotForTesting(usage, provider: .claude)
        let account = ProviderAccountUsageSnapshot(
            id: .init(source: "claude-swap", opaqueID: "1"),
            provider: .claude,
            displayLabel: "Fixture",
            isActive: true,
            snapshot: usage,
            error: nil,
            sourceLabel: "claude-swap")
        store.claudeSwapAccountSnapshots = [account]
        store.hasCompletedInitialRefresh = true
        let accountKey = SyncCoordinator.adapterAccountRecordKey(account, deviceID: "cost-mac")
        let costRecord = "cost-mac|claude|claude-local-cost:cost-mac"
        let pusher = MockSyncPusher()
        pusher.nextFetchRecordNamesResult = ["cost-mac|claude|\(accountKey)", costRecord]
        let sync = SyncCoordinator(store: store, settings: settings, syncManager: pusher, deviceID: "cost-mac")

        for _ in 0..<3 {
            await sync.pushCurrentSnapshot()
        }
        #expect(pusher.deleteCallCount == 0)

        // A read that finds no cost keeps the record and tells the iPhone to clear the amount.
        store.publishTokenSnapshot(nil, for: .claude)
        for _ in 0..<3 {
            await sync.pushCurrentSnapshot()
        }
        let cost = try #require(pusher.lastSnapshot?.providers.first {
            $0.accountRecordKey == "claude-local-cost:cost-mac"
        })
        #expect(cost.costSummaryCleared == true)
        #expect(pusher.deleteCallCount == 0)

        // Turning cost off removes the record after the usual two cycles.
        settings.costUsageEnabled = false
        store.tokenSnapshotPublications[.claude] = nil
        for _ in 0..<3 {
            await sync.pushCurrentSnapshot()
        }
        #expect(pusher.deletedRecordNamesAcrossCalls == [[costRecord]])
    }
}
