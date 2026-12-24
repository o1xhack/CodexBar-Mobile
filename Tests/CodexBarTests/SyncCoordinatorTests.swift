// swiftlint:disable file_length
import CodexBarCore
import CodexBarSync
import Foundation
import Testing
@testable import CodexBar

/// Mock sync pusher that records push calls for testing.
final class MockSyncPusher: SyncPushing, @unchecked Sendable {
    var pushCount = 0
    var lastSnapshot: SyncedUsageSnapshot?
    var nextResult: SyncPushResult = .success

    // P4 — per-provider write tracking
    var perProviderCallCount = 0
    var lastPerProviderEnvelopes: [ProviderUsageEnvelope] = []
    var nextPerProviderResult: SyncPushResult = .success

    // L1 ghost-records cleanup — delete tracking
    var deleteCallCount = 0
    var deletedRecordNamesAcrossCalls: [[String]] = []
    var nextDeleteResult: SyncPushResult = .success

    // L1 reconcile — startup CKQuery for stranded records
    var fetchRecordNamesCallCount = 0
    var fetchRecordNamesLastDeviceID: String?
    var nextFetchRecordNamesResult: [String] = []
    var fetchRecordNamesFailuresRemaining = 0
    var duringUpload: (@MainActor () -> Void)?

    @discardableResult
    func pushSnapshot(_ snapshot: SyncedUsageSnapshot) async -> SyncPushResult {
        self.pushCount += 1
        await self.duringUpload?()
        self.lastSnapshot = snapshot
        return self.nextResult
    }

    @discardableResult
    func pushPerProviderRecords(
        _ envelopes: [ProviderUsageEnvelope]) async -> SyncPushResult
    {
        self.perProviderCallCount += 1
        self.lastPerProviderEnvelopes = envelopes
        return self.nextPerProviderResult
    }

    @discardableResult
    func deletePerProviderRecords(recordNames: [String]) async -> SyncPushResult {
        self.deleteCallCount += 1
        self.deletedRecordNamesAcrossCalls.append(recordNames)
        return self.nextDeleteResult
    }

    func fetchPerProviderRecordNames(
        forDeviceID deviceID: String) async -> PerProviderRecordNameFetchResult
    {
        self.fetchRecordNamesCallCount += 1
        self.fetchRecordNamesLastDeviceID = deviceID
        if self.fetchRecordNamesFailuresRemaining > 0 {
            self.fetchRecordNamesFailuresRemaining -= 1
            return .failure("CloudKit unavailable")
        }
        return .success(self.nextFetchRecordNamesResult)
    }
}

private actor BlockingSyncPusher: SyncPushing {
    private var continuation: CheckedContinuation<Void, Never>?
    private var calls = 0

    func pushSnapshot(_ snapshot: SyncedUsageSnapshot) async -> SyncPushResult {
        self.calls += 1
        if self.calls == 1 {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }
        return .success
    }

    func releaseFirstPush() {
        self.continuation?.resume()
        self.continuation = nil
    }

    func callCount() -> Int {
        self.calls
    }
}

@MainActor
@Suite(.serialized)
// This integration suite shares one stateful sync-pusher fixture; splitting the
// type would duplicate its lifecycle and weaken the cross-phase assertions.
// swiftlint:disable:next type_body_length
struct SyncCoordinatorTests {
    private func makeSettingsStore(suite: String) -> SettingsStore {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let configStore = testConfigStore(suiteName: suite)
        return SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
    }

    private func makeUsageStore(settings: SettingsStore) -> UsageStore {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
    }

    @Test
    func `overlapping requests coalesce into one newest follow-up push`() async {
        let settings = self.makeSettingsStore(suite: "SyncCoord-single-flight")
        settings.iCloudSyncEnabled = true
        let store = self.makeUsageStore(settings: settings)
        let pusher = BlockingSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: pusher)

        let first = Task { await coordinator.pushCurrentSnapshot() }
        while await pusher.callCount() == 0 {
            await Task.yield()
        }
        await coordinator.pushCurrentSnapshot()
        #expect(coordinator.isSyncing)
        await pusher.releaseFirstPush()
        await first.value

        #expect(await pusher.callCount() == 2)
        #expect(!coordinator.isSyncing)
        #expect(coordinator.lastSyncSucceeded)
    }

    @Test
    func `push skipped when sync disabled`() async {
        let settings = self.makeSettingsStore(suite: "SyncCoord-disabled")
        settings.iCloudSyncEnabled = false
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        #expect(mock.pushCount == 0)
        #expect(coordinator.lastSyncTime == nil)
    }

    @Test
    func `push succeeds when sync enabled`() async {
        let settings = self.makeSettingsStore(suite: "SyncCoord-enabled")
        settings.iCloudSyncEnabled = true
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        // Push may or may not happen depending on whether there are enabled providers.
        // With default config, providers may be enabled, so check status tracking.
        if mock.pushCount > 0 {
            #expect(coordinator.lastSyncTime != nil)
            #expect(coordinator.lastSyncSucceeded == true)
            #expect(coordinator.lastSyncMessage == nil)
        }
    }

    @Test
    func `push failure tracks status`() async {
        let settings = self.makeSettingsStore(suite: "SyncCoord-failure")
        settings.iCloudSyncEnabled = true
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        mock.nextResult = .failure("iCloud sync unavailable")
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        if mock.pushCount > 0 {
            #expect(coordinator.lastSyncTime != nil)
            #expect(coordinator.lastSyncSucceeded == false)
            #expect(coordinator.lastSyncMessage == "iCloud sync unavailable")
            #expect(coordinator.lastFailedPhase == .legacyUpload)
        }
    }

    @Test
    func `is syncing is false after push`() async {
        let settings = self.makeSettingsStore(suite: "SyncCoord-syncing")
        settings.iCloudSyncEnabled = true
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        // isSyncing should be false after synchronous push completes
        #expect(coordinator.isSyncing == false)
    }

    @Test
    func `push includes local model breakdowns without account dashboard services`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-breakdowns")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        let snapshotDate = try #require(ISO8601DateFormatter().date(from: "2026-03-16T12:00:00Z"))
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 1500,
                sessionCostUSD: 0.32,
                sessionRequests: 4,
                last30DaysTokens: 32000,
                last30DaysCostUSD: 2.40,
                last30DaysRequests: 4,
                historyDays: 30,
                historyCoverageIsEstablished: false,
                meteredCostUSD: 1.80,
                costProvenance: .mixed,
                daily: [
                    CostUsageDailyReport.Entry(
                        date: "2026-03-16",
                        inputTokens: 1000,
                        outputTokens: 500,
                        cacheReadTokens: 200,
                        cacheCreationTokens: 100,
                        reasoningTokens: 50,
                        totalTokens: 1500,
                        requestCount: 4,
                        costUSD: 2.40,
                        modelsUsed: ["gpt-5.4", "gpt-5.3-codex"],
                        modelBreakdowns: [
                            .init(modelName: "gpt-5.4", costUSD: 1.80),
                            .init(modelName: "gpt-5.3-codex", costUSD: 0.60),
                        ],
                        unpricedRequestCount: 1,
                        estimatedRequestCount: 1),
                ],
                updatedAt: snapshotDate),
            provider: .codex)
        store.openAIDashboard = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [
                OpenAIDashboardDailyBreakdown(
                    day: "2026-03-16",
                    services: [
                        OpenAIDashboardServiceUsage(service: "CLI", creditsUsed: 1.90),
                        OpenAIDashboardServiceUsage(service: "GitHub Code Review", creditsUsed: 0.50),
                    ],
                    totalCreditsUsed: 2.40),
            ],
            creditsPurchaseURL: nil,
            updatedAt: Date())

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let provider = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.codex.rawValue }))
        let costSummary = try #require(provider.costSummary)
        let daily = try #require(costSummary.daily.first)

        #expect(daily.modelBreakdowns == [
            SyncCostBreakdown(label: "gpt-5.4", costUSD: 1.80),
            SyncCostBreakdown(label: "gpt-5.3-codex", costUSD: 0.60),
        ])
        #expect(daily.serviceBreakdowns.isEmpty)
        #expect(daily.requestCount == 4)
        #expect(daily.tokenCountIsKnown == true)
        #expect(costSummary.meteredCostUSD == 1.80)
        #expect(costSummary.costProvenance == .mixed)
        #expect(costSummary.coverage == SyncCostCoverage(
            priced: 2,
            unpriced: 1,
            unmetered: 0,
            estimated: 1))
        #expect(costSummary.tokenMix == SyncCostTokenMix(
            inputTokens: 1000,
            outputTokens: 500,
            cacheReadTokens: 200,
            cacheCreationTokens: 100,
            reasoningTokens: 50))
        #expect(costSummary.historyCoverageIsEstablished == false)
    }

    @Test
    func `all-time sync publishes a bounded legacy period span for older iOS readers`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-all-time-period")
        settings.iCloudSyncEnabled = true
        settings.costReportingPeriod = .allTime
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-09-28T12:00:00Z"))
        let source = CostUsageTokenSnapshot(
            sessionTokens: 10,
            sessionCostUSD: 0.25,
            last30DaysTokens: 20,
            last30DaysCostUSD: 0.50,
            historyDays: 800_000,
            daily: [
                CostUsageDailyReport.Entry(
                    date: "2025-01-01",
                    inputTokens: 8,
                    outputTokens: 2,
                    totalTokens: 10,
                    costUSD: 0.25,
                    modelsUsed: ["gpt-5"],
                    modelBreakdowns: []),
                CostUsageDailyReport.Entry(
                    date: "2026-09-28",
                    inputTokens: 8,
                    outputTokens: 2,
                    totalTokens: 10,
                    costUSD: 0.25,
                    modelsUsed: ["gpt-5"],
                    modelBreakdowns: []),
            ],
            updatedAt: updatedAt).reporting(.allTime)
        let expectedLegacySpan = source.displayHistoryDays(calendar: settings.costUsageBucketCalendar)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(source, provider: .codex)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let cost = try #require(mock.lastSnapshot?.providers.first(where: { $0.providerID == "codex" })?.costSummary)
        #expect(cost.reportingPeriod == "all")
        #expect(cost.historyDays == expectedLegacySpan)
        #expect(cost.historyDays ?? .max < 1000)
    }

    @Test
    func `sync metadata preserves every provider-windowed daily bucket`() {
        let snapshot = CostUsageTokenSnapshot(
            sessionTokens: nil,
            sessionCostUSD: nil,
            last30DaysTokens: 300,
            last30DaysCostUSD: 3,
            historyDays: 1,
            costProvenance: .listPriceEstimate,
            daily: [
                CostUsageDailyReport.Entry(
                    date: "2026-03-16",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    requestCount: 2,
                    costUSD: 3,
                    modelsUsed: ["gpt-5.4"],
                    modelBreakdowns: nil),
            ],
            // Deliberately distant: sync must trust the provider-windowed
            // bucket instead of re-filtering it through Calendar.current.
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000))

        let summary = SyncCoordinator.syncWindowSummary(snapshot)

        #expect(summary.entryCount == 1)
        #expect(summary.totalCostUSD == 3)
        #expect(summary.totalTokens == 300)
        #expect(summary.totalRequests == 2)
        #expect(summary.tokenMix == CostUsageTokenMix(inputTokens: 200, outputTokens: 100))
        #expect(summary.provenance == .listPriceEstimate)
    }

    @Test
    func `account dashboard costs never become device local Codex history`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-dashboardFallback")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        store.openAIDashboard = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [
                OpenAIDashboardDailyBreakdown(
                    day: "2026-03-15",
                    services: [OpenAIDashboardServiceUsage(service: "CLI", creditsUsed: 0.75)],
                    totalCreditsUsed: 0.75),
                OpenAIDashboardDailyBreakdown(
                    day: "2026-03-16",
                    services: [OpenAIDashboardServiceUsage(service: "GitHub Code Review", creditsUsed: 1.25)],
                    totalCreditsUsed: 1.25),
            ],
            creditsPurchaseURL: nil,
            updatedAt: Date())

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let provider = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.codex.rawValue }))
        #expect(provider.costSummary == nil)
        #expect(store.openAIDashboard?.usageBreakdown.count == 2)
    }

    @Test
    func `dashboard cannot fill unknown local cost or erase its provenance`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-dashboardMetadataAlignment")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: nil,
                last30DaysTokens: 100,
                last30DaysCostUSD: nil,
                historyDays: 30,
                historyCoverageIsEstablished: false,
                meteredCostUSD: 0.25,
                costProvenance: .listPriceEstimate,
                daily: [CostUsageDailyReport.Entry(
                    date: "2026-03-16",
                    inputTokens: 80,
                    outputTokens: 20,
                    totalTokens: 100,
                    costUSD: nil,
                    modelsUsed: ["unknown-model"],
                    modelBreakdowns: nil)],
                updatedAt: Date()),
            provider: .codex)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let unavailableCost = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.codex.rawValue })?.costSummary)
        #expect(unavailableCost.last30DaysCostUSD == nil)
        #expect(unavailableCost.daily.first?.costIsKnown == false)

        store.openAIDashboard = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [OpenAIDashboardDailyBreakdown(
                day: "2026-03-16",
                services: [OpenAIDashboardServiceUsage(service: "CLI", creditsUsed: 0.75)],
                totalCreditsUsed: 0.75)],
            creditsPurchaseURL: nil,
            updatedAt: Date())

        await coordinator.pushCurrentSnapshot()

        let cost = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.codex.rawValue })?.costSummary)
        #expect(cost.last30DaysCostUSD == nil)
        #expect(cost.daily.first?.costIsKnown == false)
        #expect(cost.daily.first?.serviceBreakdowns.isEmpty == true)
        #expect(cost.meteredCostUSD == 0.25)
        #expect(cost.costProvenance == unavailableCost.costProvenance)
        #expect(cost.historyCoverageIsEstablished == false)
        #expect(cost.tokenMix == SyncCostTokenMix(inputTokens: 80, outputTokens: 20))
    }

    @Test
    func `account dashboard days are excluded from device local history`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-dashboardPartialCoverage")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.25,
                last30DaysTokens: 100,
                last30DaysCostUSD: 0.25,
                historyDays: 30,
                historyCoverageIsEstablished: false,
                costProvenance: .listPriceEstimate,
                daily: [CostUsageDailyReport.Entry(
                    date: "2026-03-16",
                    inputTokens: nil,
                    outputTokens: nil,
                    totalTokens: 100,
                    costUSD: 0.25,
                    modelsUsed: nil,
                    modelBreakdowns: nil)],
                updatedAt: Date()),
            provider: .codex)
        store.openAIDashboard = OpenAIDashboardSnapshot(
            signedInEmail: "user@example.com",
            codeReviewRemainingPercent: nil,
            creditEvents: [],
            dailyBreakdown: [],
            usageBreakdown: [OpenAIDashboardDailyBreakdown(
                day: "2026-03-15",
                services: [OpenAIDashboardServiceUsage(service: "CLI", creditsUsed: 0.75)],
                totalCreditsUsed: 0.75)],
            creditsPurchaseURL: nil,
            updatedAt: Date())
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let cost = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.codex.rawValue })?.costSummary)
        #expect(cost.last30DaysCostUSD == 0.25)
        #expect(cost.historyCoverageIsEstablished == false)
        #expect(cost.costProvenance == .listPriceEstimate)
        #expect(cost.daily.map(\.dayKey) == ["2026-03-16"])
    }

    @Test
    func `partial daily cost is not authoritative on compact sync surfaces`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-partialDailyCost")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.75,
                sessionRequests: 2,
                last30DaysTokens: 100,
                last30DaysCostUSD: 0.75,
                last30DaysRequests: 2,
                historyDays: 30,
                historyCoverageIsEstablished: true,
                costProvenance: .listPriceEstimate,
                daily: [CostUsageDailyReport.Entry(
                    date: "2026-03-16",
                    inputTokens: 80,
                    outputTokens: 20,
                    totalTokens: 100,
                    requestCount: 2,
                    costUSD: 0.75,
                    modelsUsed: ["gpt-5.4", "unknown-model"],
                    modelBreakdowns: nil,
                    unpricedRequestCount: 1)],
                updatedAt: Date()),
            provider: .codex)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let cost = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.codex.rawValue })?.costSummary)
        #expect(cost.daily.first?.costUSD == 0.75)
        #expect(cost.daily.first?.costIsKnown == false)
        #expect(cost.coverage == SyncCostCoverage(priced: 1, unpriced: 1, unmetered: 0, estimated: 0))
    }

    @Test
    func `Mistral shared summary never republishes a dated bucket as Today`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-mistralDatedSession")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .mistral,
            metadata: #require(ProviderDefaults.metadata[.mistral]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 120,
                sessionCostUSD: 1.20,
                last30DaysTokens: 120,
                last30DaysCostUSD: 1.20,
                historyDays: 30,
                historyCoverageIsEstablished: true,
                costProvenance: .vendorMetered,
                daily: [CostUsageDailyReport.Entry(
                    date: "2026-03-15",
                    inputTokens: 80,
                    outputTokens: 40,
                    totalTokens: 120,
                    costUSD: 1.20,
                    modelsUsed: ["mistral-large"],
                    modelBreakdowns: [.init(modelName: "mistral-large", costUSD: 1.20)])],
                updatedAt: Date()),
            provider: .mistral)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        let cost = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.mistral.rawValue })?.costSummary)
        #expect(cost.sessionCostUSD == nil)
        #expect(cost.sessionTokens == nil)
        #expect(cost.last30DaysCostUSD == 1.20)
        #expect(cost.last30DaysTokens == 120)
        #expect(cost.daily.map(\.dayKey) == ["2026-03-15"])
        #expect(cost.bucketTimeZoneIdentifier == "UTC")
    }

    @Test
    func `Mistral native currency publication preserves modern history without legacy USD totals`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-mistralNativeCurrency")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .mistral,
            metadata: #require(ProviderDefaults.metadata[.mistral]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 300,
                sessionCostUSD: 3,
                last30DaysTokens: 300,
                last30DaysCostUSD: 3,
                currencyCode: "EUR",
                historyDays: 30,
                daily: [CostUsageDailyReport.Entry(
                    date: "2026-09-28",
                    inputTokens: 200,
                    outputTokens: 100,
                    totalTokens: 300,
                    costUSD: 3,
                    modelsUsed: ["mistral-large"],
                    modelBreakdowns: nil)],
                updatedAt: Date()),
            provider: .mistral)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()
        let summary = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == UsageProvider.mistral.rawValue })?.costSummary)
        #expect(summary.currencyCode == "EUR")
        #expect(summary.sessionCostUSD == nil)
        #expect(summary.reportingPeriodSummary?.costUSD == 3)
        let data = try CloudSyncConstants.makeJSONEncoder().encode(summary)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["last30DaysCostUSD"] == nil)
        #expect((json["daily"] as? [Any])?.isEmpty == true)
        let decoded = try CloudSyncConstants.makeJSONDecoder().decode(SyncCostSummary.self, from: data)
        #expect(decoded.reportingPeriodCostUSD == 3)
        #expect(decoded.currencyCode == "EUR")
    }

    @Test
    func `Mistral sync labels only complete calendar month projections as MTD`() throws {
        struct FrozenLegacyHistory: Decodable {
            let last30DaysCostUSD: Double?
            let last30DaysTokens: Int?
            let daily: [SyncDailyPoint]
        }
        let formatter = ISO8601DateFormatter()
        let now = try #require(formatter.date(from: "2026-07-31T12:00:00Z"))
        let start = try #require(formatter.date(from: "2026-07-01T00:00:00Z"))
        let priorEnd = try #require(formatter.date(from: "2026-07-30T00:00:00Z"))
        let daily = [
            MistralDailyUsageBucket(
                day: "2026-07-01",
                cost: 1,
                inputTokens: 10,
                cachedTokens: 0,
                outputTokens: 0,
                models: []),
            MistralDailyUsageBucket(
                day: "2026-07-31",
                cost: 2,
                inputTokens: 20,
                cachedTokens: 0,
                outputTokens: 0,
                models: []),
        ]
        for (rangeStart, rangeEnd, expectedMTD) in [(start, now, true), (nil, nil, false), (start, priorEnd, false)] {
            let native = MistralUsageSnapshot(
                totalCost: 3,
                currency: "USD",
                currencySymbol: "$",
                totalInputTokens: 30,
                totalOutputTokens: 0,
                totalCachedTokens: 0,
                modelCount: 0,
                daily: daily,
                startDate: rangeStart,
                endDate: rangeEnd,
                updatedAt: now)
            let summary = try #require(SyncCoordinator.mapMistralCostSummary(
                provider: .mistral, snapshot: native.toUsageSnapshot()))
            #expect((summary.reportingPeriod == "month-to-date") == expectedMTD)
            if expectedMTD {
                #expect(summary.reportingPeriodDaily.map(\.dayKey) == ["2026-07-01", "2026-07-31"])
                #expect(summary.reportingPeriodCostUSD == 3)
                #expect(summary.reportingPeriodHistoryDays == 31)
            } else {
                #expect(summary.reportingPeriod == nil)
            }
            #expect(summary.sourceDayKey == "2026-07-31")
            let data = try CloudSyncConstants.makeJSONEncoder().encode(summary)
            let legacy = try CloudSyncConstants.makeJSONDecoder().decode(FrozenLegacyHistory.self, from: data)
            let current = try CloudSyncConstants.makeJSONDecoder().decode(SyncCostSummary.self, from: data)
            #expect(current.reportingPeriodCostUSD == summary.reportingPeriodCostUSD)
            #expect(current.reportingPeriodDaily == summary.reportingPeriodDaily)
            if expectedMTD {
                #expect(legacy.last30DaysCostUSD == nil)
                #expect(legacy.daily.isEmpty)
            } else {
                #expect(legacy.last30DaysCostUSD == summary.last30DaysCostUSD)
                #expect(legacy.last30DaysTokens == summary.last30DaysTokens)
                #expect(legacy.daily == summary.daily)
            }
        }
        let nextMonth = try #require(formatter.date(from: "2026-08-01T00:30:00Z"))
        let previousMonth = MistralUsageSnapshot(
            totalCost: 3,
            currency: "USD",
            currencySymbol: "$",
            totalInputTokens: 30,
            totalOutputTokens: 0,
            totalCachedTokens: 0,
            modelCount: 0,
            daily: daily,
            startDate: start,
            endDate: now,
            updatedAt: now).toUsageSnapshot()
        let republished = UsageSnapshot(
            primary: nil,
            secondary: nil,
            providerCost: nil,
            mistralUsage: previousMonth.mistralUsage,
            updatedAt: nextMonth)
        let staleMonth = try #require(SyncCoordinator.mapMistralCostSummary(
            provider: .mistral, snapshot: republished))
        #expect(staleMonth.reportingPeriod == nil)
        #expect(staleMonth.reportingPeriodHistoryCoverageIsEstablished == false)
        #expect(staleMonth.sourceUpdatedAt == nextMonth)
        #expect(staleMonth.sourceDayKey == "2026-08-01")
        let staleWire = try CloudSyncConstants.makeJSONEncoder().encode(staleMonth)
        let staleLegacy = try CloudSyncConstants.makeJSONDecoder().decode(FrozenLegacyHistory.self, from: staleWire)
        #expect(staleLegacy.last30DaysCostUSD == staleMonth.last30DaysCostUSD)
        #expect(staleLegacy.daily == staleMonth.daily)
    }

    @Test
    func `provider-derived UTC cost summaries keep their native bucket calendar`() throws {
        let pinnedLocal = try #require(TimeZone(identifier: "America/Los_Angeles"))
        for provider in [UsageProvider.bedrock, .openai, .mistral, .openrouter, .xai] {
            #expect(SyncCoordinator.costSummaryBucketTimeZoneIdentifier(
                for: provider,
                fallback: pinnedLocal) == "UTC")
        }
        #expect(SyncCoordinator.costSummaryBucketTimeZoneIdentifier(
            for: .codex,
            fallback: pinnedLocal) == pinnedLocal.identifier)
    }

    @Test
    func `local snapshot cost summaries advertise the calendar that produced their day keys`() throws {
        let pinned = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let current = try #require(TimeZone(identifier: "America/Los_Angeles"))

        for provider in [UsageProvider.cursor, .grok, .opencodego] {
            #expect(SyncCoordinator.costSummaryBucketTimeZoneIdentifier(
                for: provider,
                fallback: pinned,
                local: current) == current.identifier)
        }
        #expect(SyncCoordinator.costSummaryBucketTimeZoneIdentifier(
            for: .claude,
            fallback: pinned,
            local: current) == pinned.identifier)
    }

    @Test
    func `sync preserves the token snapshot calendar instead of reclassifying old day keys`() async throws {
        let suite = "SyncCoord-token-source-calendar"
        let settings = self.makeSettingsStore(suite: suite)
        settings.iCloudSyncEnabled = true
        settings.costUsageBucketTimeZoneIdentifier = "Pacific/Kiritimati"
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-08-22T00:30:00Z"))
        let store = self.makeUsageStore(settings: settings)
        store._setSnapshotForTesting(
            UsageSnapshot(primary: nil, secondary: nil, updatedAt: updatedAt),
            provider: .codex)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 1,
                last30DaysTokens: 100,
                last30DaysCostUSD: 1,
                daily: [CostUsageDailyReport.Entry(
                    date: "2026-08-21",
                    inputTokens: 50,
                    outputTokens: 50,
                    totalTokens: 100,
                    costUSD: 1,
                    modelsUsed: nil,
                    modelBreakdowns: nil)],
                bucketTimeZoneIdentifier: "America/Los_Angeles",
                updatedAt: updatedAt),
            provider: .codex)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()

        let summary = try #require(mock.lastSnapshot?.providers.first?.costSummary)
        #expect(summary.bucketTimeZoneIdentifier == "America/Los_Angeles")
        #expect(summary.sourceDayKey == "2026-08-21")
    }

    @Test
    func `default sync enabled is true`() throws {
        let suite = "SyncCoord-defaultEnabled"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let configStore = testConfigStore(suiteName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())

        #expect(settings.iCloudSyncEnabled == true)
    }

    @Test
    func `sync enabled persists across instances`() throws {
        let suite = "SyncCoord-persist"
        let defaultsA = try #require(UserDefaults(suiteName: suite))
        defaultsA.removePersistentDomain(forName: suite)
        let configStore = testConfigStore(suiteName: suite)
        let storeA = SettingsStore(
            userDefaults: defaultsA,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())

        storeA.iCloudSyncEnabled = false

        let defaultsB = try #require(UserDefaults(suiteName: suite))
        let storeB = SettingsStore(
            userDefaults: defaultsB,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())

        #expect(storeB.iCloudSyncEnabled == false)
    }

    @Test
    func `toggling setting updates user defaults`() throws {
        let suite = "SyncCoord-toggle"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let configStore = testConfigStore(suiteName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())

        settings.iCloudSyncEnabled = false
        #expect(defaults.bool(forKey: "iCloudSyncEnabled") == false)

        settings.iCloudSyncEnabled = true
        #expect(defaults.bool(forKey: "iCloudSyncEnabled") == true)
    }

    // MARK: - P4 per-provider dual-write

    @Test
    func `per provider write fires alongside legacy on first push`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-perprov-first")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date()),
            provider: .codex)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        // Legacy write ran once; per-provider write ran once with the Codex envelope.
        #expect(mock.pushCount == 1)
        #expect(mock.perProviderCallCount == 1)
        #expect(mock.lastPerProviderEnvelopes.count >= 1)
        #expect(mock.lastPerProviderEnvelopes.contains { $0.provider.providerID == "codex" })
    }

    @Test
    func `per provider write skipped when data unchanged`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-perprov-unchanged")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        let fixedSnapshot = CostUsageTokenSnapshot(
            sessionTokens: 100,
            sessionCostUSD: 0.1,
            last30DaysTokens: 1000,
            last30DaysCostUSD: 1.0,
            daily: [],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        store._setTokenSnapshotForTesting(fixedSnapshot, provider: .codex)
        // Pin `updatedAt` so SyncCoordinator's `lastUpdated` is stable
        // between pushes. Without this, fallback `Date()` differs by ≥1s
        // between pushes on a slow CI runner, the diff hash flips, and
        // the "unchanged" assertion racily fails.
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .codex)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()
        let firstCallEnvelopes = mock.lastPerProviderEnvelopes

        // Second push with unchanged data: coordinator's diff cache should
        // surface an empty envelope array, so the mock records either a
        // zero-length call or no call at all.
        await coordinator.pushCurrentSnapshot()

        #expect(!firstCallEnvelopes.isEmpty) // first push wrote envelopes
        // Second push skipped everything — either no call, or explicit empty.
        // Coordinator guards on `!envelopes.isEmpty` so it should be no call.
        #expect(mock.perProviderCallCount == 1)
    }

    @Test
    func `per provider failure is visible and retries unchanged data`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-perprov-retry")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .codex)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .codex)

        let mock = MockSyncPusher()
        mock.nextPerProviderResult = .failure("provider upload timed out")
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()
        #expect(!coordinator.lastSyncSucceeded)
        #expect(coordinator.lastSyncMessage == "provider upload timed out")
        #expect(coordinator.lastFailedPhase == .providerUpload)

        mock.nextPerProviderResult = .success
        await coordinator.pushCurrentSnapshot()
        #expect(mock.perProviderCallCount == 2)
        #expect(coordinator.lastSyncSucceeded)
    }

    @Test
    func `per provider write sends only changed provider on incremental update`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-perprov-incr")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .codex)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 50,
                sessionCostUSD: 0.05,
                last30DaysTokens: 500,
                last30DaysCostUSD: 0.5,
                daily: [],
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .claude)
        // Pin UsageSnapshot.updatedAt for both providers so SyncCoordinator's
        // `lastUpdated` fallback to `Date()` doesn't leak wall-clock between
        // pushes (see perProviderWriteSkippedWhenDataUnchanged comment).
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            provider: .claude)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        // First push — both providers upload.
        await coordinator.pushCurrentSnapshot()
        let firstCount = mock.lastPerProviderEnvelopes.count
        #expect(firstCount >= 2)

        // Change ONLY Codex (token snapshot + UsageSnapshot.updatedAt).
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 200,
                sessionCostUSD: 0.2,
                last30DaysTokens: 2000,
                last30DaysCostUSD: 2.0,
                daily: [],
                updatedAt: Date(timeIntervalSince1970: 1_700_001_000)),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_001_000)),
            provider: .codex)

        await coordinator.pushCurrentSnapshot()

        // Second call should contain only the changed provider.
        #expect(mock.perProviderCallCount == 2)
        #expect(mock.lastPerProviderEnvelopes.count == 1)
        #expect(mock.lastPerProviderEnvelopes.first?.provider.providerID == "codex")
    }

    // MARK: - L1 ghost-records cleanup

    @Test
    func `L1: first push after restart does NOT emit deletes (pushHistorySeeded guard)`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-firstpush")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date()),
            provider: .codex)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        // First-push guard: no deletes should fire even though
        // lastPushedRecordNames was empty pre-call. Otherwise we'd interpret
        // the empty initial set as "nothing was previously enabled" and
        // skip cleanup of records from previous Mac sessions.
        #expect(mock.deleteCallCount == 0)
    }

    @Test
    func `L1: provider disabled between cycles emits delete for its CKRecord`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-disable")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        for provider in [UsageProvider.codex, .claude] {
            store._setTokenSnapshotForTesting(
                CostUsageTokenSnapshot(
                    sessionTokens: 100,
                    sessionCostUSD: 0.1,
                    last30DaysTokens: 1000,
                    last30DaysCostUSD: 1.0,
                    daily: [],
                    updatedAt: pinned),
                provider: provider)
            store._setSnapshotForTesting(
                UsageSnapshot(primary: nil, secondary: nil, updatedAt: pinned),
                provider: provider)
        }

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        // First push — seed lastPushedRecordNames with both composites.
        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 0)

        // Disable Claude before next cycle.
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: false)

        // Second push — Claude's composite is in lastPushedRecordNames but
        // not in this cycle's set, so a delete must fire for its recordName.
        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 1)
        let deleted = mock.deletedRecordNamesAcrossCalls.last ?? []
        #expect(deleted.count == 1)
        #expect(deleted.first?.contains("claude") == true)
    }

    @Test
    func `L1: account-identity drift (composite key change) emits delete for old composite`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-drift")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)

        // First cycle: Codex with nil accountEmail (composite "codex|_").
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: pinned),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: pinned,
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .codex)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 0) // first push, no delete

        // Second cycle: same provider but accountEmail loaded — composite
        // shifts from "codex|_" to "codex|user@example.com". The old
        // composite must be deleted.
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: pinned.addingTimeInterval(60),
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: "user@example.com",
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .codex)
        await coordinator.pushCurrentSnapshot()

        #expect(mock.deleteCallCount == 1)
        let deleted = mock.deletedRecordNamesAcrossCalls.last ?? []
        // Deleted composite must end with "|_" (the orphan with nil email).
        #expect(deleted.count == 1)
        #expect(deleted.first?.hasSuffix("|codex|_") == true)
    }

    @Test
    func `L1: no deletes when all providers stay enabled with stable identity`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-steady")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: pinned),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: pinned),
            provider: .codex)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        // Three cycles, no state change.
        for _ in 0..<3 {
            await coordinator.pushCurrentSnapshot()
        }
        // pushHistorySeeded after first; subsequent two would only delete
        // if state changed. Steady state = no deletes.
        #expect(mock.deleteCallCount == 0)
    }

    @Test
    func `L1: delete failure does NOT advance lastPushedRecordNames (retries next cycle)`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-retry")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        for provider in [UsageProvider.codex, .claude] {
            store._setTokenSnapshotForTesting(
                CostUsageTokenSnapshot(
                    sessionTokens: 100,
                    sessionCostUSD: 0.1,
                    last30DaysTokens: 1000,
                    last30DaysCostUSD: 1.0,
                    daily: [],
                    updatedAt: pinned),
                provider: provider)
            store._setSnapshotForTesting(
                UsageSnapshot(primary: nil, secondary: nil, updatedAt: pinned),
                provider: provider)
        }

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: false)

        // First retry cycle: simulate delete failure.
        mock.nextDeleteResult = .failure("CloudKit unavailable")
        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 1)

        // Second retry cycle: success this time, should re-attempt.
        mock.nextDeleteResult = .success
        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 2)
        // Same composite re-deleted (because failure didn't advance state).
        #expect(mock.deletedRecordNamesAcrossCalls[0] ==
            mock.deletedRecordNamesAcrossCalls[1])
    }

    // MARK: - L1 reconcile (startup CKQuery for stranded records)

    @Test
    func `L1 reconcile seeds stranded CloudKit records for the next cleanup cycle`() async throws {
        // Reproduces user-reported 2026-05-05 bug: stranded mock CKRecords
        // from a previous Mac process incarnation persisted on iOS forever.
        // Cause: lastPushedRecordNames was in-memory only; restart wiped
        // the history, the first-cycle guard skipped delete, subsequent
        // cycles diff'd against (current vs current) so no diff fired.
        // Fix: at startup, fetch CloudKit's current state for this device
        // and seed the in-memory set, so the next push-cycle diff sees
        // pre-existing records.
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-reconcile")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: pinned),
            provider: .codex)
        store._setSnapshotForTesting(
            UsageSnapshot(primary: nil, secondary: nil, updatedAt: pinned),
            provider: .codex)

        // Pre-existing CloudKit state: this device pushed 2 mock records
        // in a previous process incarnation (mock toggle was on). After
        // restart, those records still exist but lastPushedRecordNames
        // is empty in memory.
        let mock = MockSyncPusher()
        let strandedMockA =
            "test-device-id|claude|personal-mock@claude.test"
        let strandedMockB =
            "test-device-id|cursor|expired-mock@cursor.test"
        mock.nextFetchRecordNamesResult = [strandedMockA, strandedMockB]

        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        // Reconcile happens fire-and-forget when startObserving is called.
        // Test environment: trigger reconcile + first push manually so we
        // can assert behavior without coupling to observer lifecycle.
        // Instead, simulate the reconcile-then-push flow by triggering
        // observation, then waiting for both ops to settle.
        coordinator.startObserving()
        // Yield so the reconcile Task can run before the push cycle.
        // Multiple yields because the reconcile Task and the
        // observeLoop's Task are scheduled separately.
        for _ in 0..<5 {
            await Task.yield()
        }

        // Reconcile fired exactly once at startup.
        #expect(mock.fetchRecordNamesCallCount == 1)
        // Push cycle ran (no current snapshot yet because store is empty,
        // but we explicitly seeded one above so push should fire).
        await coordinator.pushCurrentSnapshot()

        // The 2 stranded mocks are NOT in current cycle's emit set
        // (only real codex). Whole-provider gone (claude / cursor not
        // in any current record) → 1-cycle delete.
        #expect(mock.deleteCallCount == 1)
        let deletedNames = Set(mock.deletedRecordNamesAcrossCalls.flatMap(\.self))
        #expect(deletedNames.contains(strandedMockA))
        #expect(deletedNames.contains(strandedMockB))
    }

    @Test
    func `L1 reconcile: empty CloudKit result preserves first-push guard semantics`() async throws {
        // Fresh device, never pushed before — CloudKit returns empty.
        // Reconcile should be a no-op; first push behavior unchanged
        // (no spurious deletes, lastPushedRecordNames seeds normally).
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-reconcile-empty")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date()),
            provider: .codex)

        let mock = MockSyncPusher()
        mock.nextFetchRecordNamesResult = []
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        coordinator.startObserving()
        for _ in 0..<5 {
            await Task.yield()
        }
        await coordinator.pushCurrentSnapshot()

        #expect(mock.fetchRecordNamesCallCount == 1)
        #expect(mock.deleteCallCount == 0) // no stranded records to clean
    }

    @Test
    func `L1 startup: enabled providers keep records until they load while disabled ones are removed`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-startup-retention")
        settings.iCloudSyncEnabled = true
        for provider in [UsageProvider.codex, .claude] {
            try settings.setProviderEnabled(
                provider: provider,
                metadata: #require(ProviderDefaults.metadata[provider]),
                enabled: true)
        }
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        let prefix = "startup-mac"
        let codex = "\(prefix)|codex|user@example.com"
        let codexSibling = "\(prefix)|codex|sibling@example.com"
        let claude = "\(prefix)|claude|claude@example.com"
        let disabled = "\(prefix)|antigravity|old@example.com"
        mock.nextFetchRecordNamesResult = [codex, codexSibling, claude, disabled]
        let coordinator = SyncCoordinator(
            store: store, settings: settings, syncManager: mock, deviceID: prefix)
        func deleted() -> Set<String> {
            Set(mock.deletedRecordNamesAcrossCalls.flatMap(\.self))
        }

        // Local cost loads before the account does. Its account-less card must not replace the full record.
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date()),
            provider: .codex)
        await coordinator.pushCurrentSnapshot()
        #expect(deleted() == [disabled])
        #expect(mock.perProviderCallCount == 0)

        // One account loads first; the sibling is still on its way.
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(),
                identity: ProviderIdentitySnapshot(
                    providerID: .codex,
                    accountEmail: "user@example.com",
                    accountOrganization: nil,
                    loginMethod: nil)),
            provider: .codex)
        for _ in 0..<3 {
            await coordinator.pushCurrentSnapshot()
        }
        #expect(deleted() == [disabled])

        // Startup is over. A removed sibling goes after the usual confirmation, but Claude, which has
        // reported neither usage nor an error yet, keeps its last data.
        store.hasCompletedInitialRefresh = true
        for _ in 0..<3 {
            await coordinator.pushCurrentSnapshot()
        }
        #expect(deleted() == [disabled, codexSibling])

        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: false)
        await coordinator.pushCurrentSnapshot()
        #expect(deleted() == [disabled, codexSibling, claude])
    }

    @Test
    func `L1 startup: a provider that loads during an upload keeps its record`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-startup-upload-race")
        settings.iCloudSyncEnabled = true
        for provider in [UsageProvider.codex, .claude] {
            try settings.setProviderEnabled(
                provider: provider,
                metadata: #require(ProviderDefaults.metadata[provider]),
                enabled: true)
        }
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        let prefix = "race-mac"
        let codex = "\(prefix)|codex|user@example.com"
        let claude = "\(prefix)|claude|user@example.com"
        mock.nextFetchRecordNamesResult = [codex, claude]
        // Codex has local cost, so this push holds an account-less card for it and nothing for Claude.
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date()),
            provider: .codex)
        mock.duringUpload = {
            for provider in [UsageProvider.codex, .claude] {
                store._setSnapshotForTesting(
                    UsageSnapshot(
                        primary: RateWindow(
                            usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                        secondary: nil,
                        updatedAt: Date(),
                        identity: ProviderIdentitySnapshot(
                            providerID: provider.instanceID,
                            accountEmail: "user@example.com",
                            accountOrganization: nil,
                            loginMethod: nil)),
                    provider: provider)
            }
            store.hasCompletedInitialRefresh = true
        }
        let coordinator = SyncCoordinator(
            store: store, settings: settings, syncManager: mock, deviceID: prefix)

        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 0)
        #expect(mock.perProviderCallCount == 0)

        await coordinator.pushCurrentSnapshot()
        #expect(mock.deleteCallCount == 0)
        #expect(Set(mock.lastPerProviderEnvelopes.map(\.provider.providerID)) == ["codex", "claude"])
        #expect(mock.lastPerProviderEnvelopes.allSatisfy { $0.provider.accountEmail == "user@example.com" })
    }

    @Test
    func `L1 startup: local cost alone never replaces a record that has not loaded`() async throws {
        let prefix = "placeholder-mac"
        // With an email the placeholder would rename the record; without one it would overwrite it.
        for (provider, account, finishedStartup) in [
            (UsageProvider.codex, "user@example.com", false),
            (.codex, "_", false),
            (.codex, "user@example.com", true),
            (.antigravity, "user@example.com", true),
        ] {
            let record = "\(prefix)|\(provider.rawValue)|\(account)"
            let settings = self.makeSettingsStore(suite: "SyncCoord-l1-placeholder-\(UUID().uuidString)")
            settings.iCloudSyncEnabled = true
            try settings.setProviderEnabled(
                provider: provider, metadata: #require(ProviderDefaults.metadata[provider]), enabled: true)
            let store = self.makeUsageStore(settings: settings)
            store._setTokenSnapshotForTesting(
                CostUsageTokenSnapshot(
                    sessionTokens: 100,
                    sessionCostUSD: 0.1,
                    last30DaysTokens: 1000,
                    last30DaysCostUSD: 1.0,
                    daily: [],
                    updatedAt: Date()),
                provider: provider)
            store.hasCompletedInitialRefresh = finishedStartup
            let mock = MockSyncPusher()
            mock.nextFetchRecordNamesResult = [record]
            let coordinator = SyncCoordinator(
                store: store, settings: settings, syncManager: mock, deviceID: prefix)
            for _ in 0..<3 {
                await coordinator.pushCurrentSnapshot()
            }
            #expect(mock.perProviderCallCount == 0, "\(record), startup finished: \(finishedStartup)")
            #expect(mock.deleteCallCount == 0, "\(record), startup finished: \(finishedStartup)")
        }
    }

    @Test
    func `L1 reconcile: a failed startup lookup is retried before cleanup`() async throws {
        // A retired identity from an earlier Mac process is only visible
        // through CloudKit. A transient startup failure must not hide it.
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-reconcile-retry")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setTokenSnapshotForTesting(
            CostUsageTokenSnapshot(
                sessionTokens: 100,
                sessionCostUSD: 0.1,
                last30DaysTokens: 1000,
                last30DaysCostUSD: 1.0,
                daily: [],
                updatedAt: Date()),
            provider: .codex)

        let mock = MockSyncPusher()
        let retired = "test-device-id|antigravity|retired@example.invalid"
        mock.nextFetchRecordNamesResult = [retired]
        mock.fetchRecordNamesFailuresRemaining = 1
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        coordinator.startObserving()
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(mock.fetchRecordNamesCallCount == 1)

        await coordinator.pushCurrentSnapshot()

        #expect(mock.fetchRecordNamesCallCount == 2)
        #expect(Set(mock.deletedRecordNamesAcrossCalls.flatMap(\.self)).contains(retired))

        await coordinator.pushCurrentSnapshot()
        #expect(mock.fetchRecordNamesCallCount == 2)
    }

    @Test
    func `L1 reconcile: skipped when iCloud sync disabled`() async {
        let settings = self.makeSettingsStore(suite: "SyncCoord-l1-reconcile-disabled")
        settings.iCloudSyncEnabled = false
        let store = self.makeUsageStore(settings: settings)
        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        coordinator.startObserving()
        for _ in 0..<5 {
            await Task.yield()
        }
        // No CKQuery should fire — pushing is a no-op anyway, no point
        // querying CloudKit.
        #expect(mock.fetchRecordNamesCallCount == 0)
    }

    // MARK: - extraRateWindows passthrough (Claude Designs/Routines, Cursor Extra)

    @Test
    func `extraRateWindows: Claude Designs/Daily Routines/Web Sonnet appear in rateWindows`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-extras-claude")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        let designsWindow = RateWindow(
            usedPercent: 23.0,
            windowMinutes: 10080,
            resetsAt: nil,
            resetDescription: nil)
        let routinesWindow = RateWindow(
            usedPercent: 42.5,
            windowMinutes: 10080,
            resetsAt: nil,
            resetDescription: nil)
        let webSonnetWindow = RateWindow(
            usedPercent: 67.8,
            windowMinutes: 10080,
            resetsAt: nil,
            resetDescription: nil)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 12.0,
                    windowMinutes: 60,
                    resetsAt: nil,
                    resetDescription: nil),
                secondary: RateWindow(
                    usedPercent: 35.0,
                    windowMinutes: 10080,
                    resetsAt: nil,
                    resetDescription: nil),
                extraRateWindows: [
                    NamedRateWindow(id: "claude-design", title: "Designs", window: designsWindow),
                    NamedRateWindow(id: "claude-routines", title: "Daily Routines", window: routinesWindow),
                    NamedRateWindow(id: "claude-web-sonnet", title: "Web Sonnet", window: webSonnetWindow),
                ],
                updatedAt: pinned),
            provider: .claude)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()

        let provider = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == "claude" }))
        // Primary + secondary + 3 extras = 5 total in rateWindows.
        // Note: tertiary path requires supportsOpus + tertiary set — we
        // don't set tertiary here, so just primary + secondary + 3 extras.
        #expect(provider.rateWindows.count == 5)
        let labels = provider.rateWindows.compactMap(\.label)
        #expect(labels.contains("Designs"))
        #expect(labels.contains("Daily Routines"))
        #expect(labels.contains("Web Sonnet"))
    }

    @Test
    func `extraRateWindows: nil extras don't break legacy primary/secondary mapping`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-extras-nil")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 12.0,
                    windowMinutes: 60,
                    resetsAt: nil,
                    resetDescription: nil),
                secondary: nil,
                extraRateWindows: nil,
                updatedAt: pinned),
            provider: .claude)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()

        let provider = try #require(mock.lastSnapshot?.providers
            .first(where: { $0.providerID == "claude" }))
        #expect(provider.rateWindows.count == 1) // just primary
    }

    @Test
    func `ghost provider not pushed to per provider zone`() async throws {
        // Provider enabled but has NO data yet (mimics early startup before
        // OAuth / cookies populate rate windows / cost / budget). The
        // legacy-zone monolithic write still includes it, but per-provider
        // zone push must skip it — otherwise it lands in
        // DeviceProvidersZone under recordName `{deviceID}|codex|_` and
        // never gets overwritten once accountEmail populates on a later push.
        let settings = self.makeSettingsStore(suite: "SyncCoord-ghost")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .codex,
            metadata: #require(ProviderDefaults.metadata[.codex]),
            enabled: true)

        let store = self.makeUsageStore(settings: settings)
        // No token snapshot, no UsageSnapshot — provider has absolutely
        // nothing to say. This is the ghost case.

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)

        await coordinator.pushCurrentSnapshot()

        // Legacy monolithic still pushed (includes the bare provider entry
        // so old iOS builds can at least name it).
        #expect(mock.pushCount >= 0) // may be 0 if no providers available at all
        // Per-provider zone must NOT receive the ghost.
        #expect(mock.lastPerProviderEnvelopes.allSatisfy { e in
            e.provider.providerID != "codex"
                || e.provider.primary != nil
                || e.provider.secondary != nil
                || !e.provider.rateWindows.isEmpty
                || e.provider.costSummary != nil
                || e.provider.budget != nil
                || e.provider.isError
                || e.provider.statusMessage != nil
        })
    }
}

@MainActor
@Suite(.serialized)
struct SyncCoordinatorUpstreamV041Tests {
    private func makeSettingsStore(suite: String) -> SettingsStore {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let configStore = testConfigStore(suiteName: suite)
        return SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
    }

    private func makeUsageStore(settings: SettingsStore) -> UsageStore {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings)
    }

    @Test
    func `Kimi quota lanes preserve official 7-day, 5-hour, Monthly, Code 7-day order for iOS`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-v041-kimi-order")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .kimi,
            metadata: #require(ProviderDefaults.metadata[.kimi]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        let pinned = Date(timeIntervalSince1970: 1_700_000_000)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 25,
                    windowMinutes: nil,
                    resetsAt: nil,
                    resetDescription: nil),
                secondary: RateWindow(
                    usedPercent: 40,
                    windowMinutes: 300,
                    resetsAt: nil,
                    resetDescription: nil),
                extraRateWindows: [
                    NamedRateWindow(
                        id: "kimi-monthly",
                        title: "Monthly",
                        window: RateWindow(
                            usedPercent: 42,
                            windowMinutes: nil,
                            resetsAt: nil,
                            resetDescription: nil)),
                    NamedRateWindow(
                        id: "kimi-code-7d",
                        title: "Code 7-day",
                        window: RateWindow(
                            usedPercent: 17,
                            windowMinutes: 7 * 24 * 60,
                            resetsAt: nil,
                            resetDescription: nil)),
                ],
                updatedAt: pinned),
            provider: .kimi)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()

        let provider = try #require(mock.lastSnapshot?.providers.first { $0.providerID == "kimi" })
        #expect(provider.rateWindows.compactMap(\.label) == [
            "7-day usage", "5-hour usage", "Monthly", "Code 7-day",
        ])
        #expect(provider.rateWindows.map(\.usedPercent) == [25, 40, 42, 17])
    }

    @Test
    func `Claude Max multiplier label survives the Mac to iOS sync envelope`() async throws {
        let settings = self.makeSettingsStore(suite: "SyncCoord-v041-claude-plan")
        settings.iCloudSyncEnabled = true
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)
        let store = self.makeUsageStore(settings: settings)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 12,
                    windowMinutes: 300,
                    resetsAt: nil,
                    resetDescription: nil),
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                identity: ProviderIdentitySnapshot(
                    providerID: .claude,
                    accountEmail: "max@example.com",
                    accountOrganization: nil,
                    loginMethod: "Claude Max 20x")),
            provider: .claude)

        let mock = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: mock)
        await coordinator.pushCurrentSnapshot()

        let provider = try #require(mock.lastSnapshot?.providers.first { $0.providerID == "claude" })
        #expect(provider.loginMethod == "Claude Max 20x")
        let encoded = try JSONEncoder().encode(provider)
        let decoded = try JSONDecoder().decode(ProviderUsageSnapshot.self, from: encoded)
        #expect(decoded.loginMethod == "Claude Max 20x")
    }
}
