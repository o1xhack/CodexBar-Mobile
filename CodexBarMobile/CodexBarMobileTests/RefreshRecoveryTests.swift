import CloudKit
import CodexBarSync
import Foundation
import SwiftData
import Testing
@testable import CodexBarMobile

@MainActor
@Suite("Refresh recovery")
struct RefreshRecoveryTests {
    @Test(.timeLimit(.minutes(1)))
    func `Manual refresh replaces a stalled background refresh`() async {
        let data = SyncedUsageData(hydrateFromPersistence: false)
        var events: [String] = []
        let started = AsyncStream<Void>.makeStream()

        let stalled = Task {
            await data.coalesceRefresh(.incremental) {
                started.continuation.yield()
                try? await Task.sleep(for: .seconds(3600))
                events.append("background ended")
            }
        }
        for await _ in started.stream {
            break
        }

        await data.coalesceRefresh(.full) { events.append("manual ran") }
        await stalled.value

        // The order matters: an old delta must never land after newer data.
        #expect(events == ["background ended", "manual ran"])
    }

    @Test(.timeLimit(.minutes(1)))
    func `Background refresh joins a running manual refresh`() async {
        let data = SyncedUsageData(hydrateFromPersistence: false)
        var events: [String] = []
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()

        let manual = Task {
            await data.coalesceRefresh(.full) {
                started.continuation.yield()
                for await _ in release.stream {
                    break
                }
                events.append(Task.isCancelled ? "manual cancelled" : "manual finished")
            }
        }
        for await _ in started.stream {
            break
        }
        let background = Task {
            await data.coalesceRefresh(.incremental) { events.append("background ran") }
        }
        await Task.yield()
        release.continuation.yield()
        await manual.value
        await background.value

        #expect(events == ["manual finished"])
    }

    /// The change-token path never reaches the end of the zone's history.
    private final class UnfinishedHistoryReader: CloudSyncReader, @unchecked Sendable {
        let tokenExpiresFirst: Bool
        let partialChanges: [ProviderUsageEnvelope]
        let partialDeletions: [String]
        let missing: Set<String>
        let provider: MultiDeviceSyncResult
        let legacy: MultiDeviceSyncResult
        private let lock = NSLock()
        private var passes = 0

        init(
            provider: MultiDeviceSyncResult,
            legacy: MultiDeviceSyncResult = .empty,
            tokenExpiresFirst: Bool = false,
            partialChanges: [ProviderUsageEnvelope] = [],
            partialDeletions: [String] = [],
            missing: Set<String> = [])
        {
            self.partialDeletions = partialDeletions
            self.missing = missing
            self.partialChanges = partialChanges
            self.provider = provider
            self.legacy = legacy
            self.tokenExpiresFirst = tokenExpiresFirst
            super.init()
        }

        override func fetchPerProviderZoneChanges(
            since _: CKServerChangeToken?) async -> CloudSyncManager.PerProviderZoneChanges
        {
            let pass = self.lock.withLock { self.passes += 1; return self.passes }
            let expired = self.tokenExpiresFirst && pass == 1
            return .init(
                upserted: expired ? [] : self.partialChanges,
                deletedRecordNames: expired ? [] : self.partialDeletions, newToken: nil,
                tokenExpired: expired, zoneMissing: false, isIncomplete: !expired)
        }

        override func fetchPerProviderDeviceSnapshots() async -> MultiDeviceSyncResult { self.provider }
        override func missingProviderRecords(among recordNames: [String]) async throws -> Set<String> {
            self.missing.intersection(recordNames)
        }

        override func fetchLegacyDeviceSnapshots() async -> MultiDeviceSyncResult { self.legacy }
        override func fetchProviderAccountLinkages() async -> [ProviderAccountLinkage] { [] }
        override func fetchDeviceLifecycleEvents() async -> [DeviceLifecycleEvent] { [] }
    }

    @Test(arguments: [false, true])
    func `Push shows current data while the change history is still being replayed`(
        tokenExpiresFirst: Bool) async throws
    {
        let container = try ModelContainer(
            for: Schema(CodexBarSwiftDataSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let data = SyncedUsageData(
            reader: UnfinishedHistoryReader(
                provider: .success([self.snapshot("Studio")]), tokenExpiresFirst: tokenExpiresFirst),
            worker: CostHistoryWorker(container: container),
            hydrateFromPersistence: false)

        await data.refreshIncremental()

        #expect(data.deviceSnapshots.map(\.deviceName) == ["Studio"])
        #expect(data.snapshot?.providers.map(\.providerID) == ["codex"])
    }

    @Test
    func `Unfinished history pass adds missing records but never older ones`() async throws {
        let container = try ModelContainer(
            for: Schema(CodexBarSwiftDataSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let data = SyncedUsageData(
            reader: UnfinishedHistoryReader(
                provider: .success([self.snapshot("Studio")]),
                partialChanges: [
                    self.change("codex", usedPercent: 7, age: 60),
                    self.change("claude", usedPercent: 19, age: 60),
                ]),
            worker: CostHistoryWorker(container: container),
            hydrateFromPersistence: false)

        await data.refreshIncremental()

        let used = Dictionary(uniqueKeysWithValues: (data.snapshot?.providers ?? []).map {
            ($0.providerID, $0.primary?.usedPercent)
        })
        #expect(used == ["codex": 42, "claude": 19])
    }

    @Test
    func `Unfinished history pass does not hide other providers when the provider read fails`() async throws {
        let container = try ModelContainer(
            for: Schema(CodexBarSwiftDataSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let data = SyncedUsageData(
            reader: UnfinishedHistoryReader(
                provider: .error(.unknown("offline")),
                legacy: .success([self.snapshot("Studio")]),
                partialChanges: [self.change("claude", usedPercent: 19, age: 60)]),
            worker: CostHistoryWorker(container: container),
            hydrateFromPersistence: false)

        await data.refreshIncremental()

        #expect(data.snapshot?.providers.map(\.providerID) == ["codex"])
    }

    /// The query can lag a deletion, and a deleted record can be written again.
    @Test(arguments: [true, false])
    func `Unfinished history pass removes a deleted provider only when it is really gone`(
        stillMissing: Bool) async throws
    {
        let container = try ModelContainer(
            for: Schema(CodexBarSwiftDataSchema.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let studio = self.snapshot("Studio")
        let claude = self.change("claude", usedPercent: 19, age: 0).provider
        let data = SyncedUsageData(
            reader: UnfinishedHistoryReader(
                provider: .success([SyncedUsageSnapshot(
                    providers: studio.providers + [claude],
                    syncTimestamp: studio.syncTimestamp,
                    deviceName: studio.deviceName,
                    deviceID: studio.deviceID)]),
                partialDeletions: ["Studio|claude|_"],
                missing: stillMissing ? ["Studio|claude|_"] : []),
            worker: CostHistoryWorker(container: container),
            hydrateFromPersistence: false)

        await data.refreshIncremental()

        let shown = Set(data.snapshot?.providers.map(\.providerID) ?? [])
        #expect(shown == (stillMissing ? ["codex"] : ["codex", "claude"]))
    }

    private func change(_ providerID: String, usedPercent: Double, age: TimeInterval) -> ProviderUsageEnvelope {
        let time = Date(timeIntervalSince1970: 1_700_000_000 - age)
        return ProviderUsageEnvelope(
            deviceID: "Studio", deviceName: "Studio", appVersion: nil, mobileVersion: nil,
            syncTimestamp: time, notificationPushEnabled: nil,
            provider: ProviderUsageSnapshot(
                providerID: providerID, providerName: providerID,
                primary: SyncRateWindow(
                    usedPercent: usedPercent, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil, accountEmail: nil, loginMethod: nil, statusMessage: nil,
                isError: false, lastUpdated: time))
    }

    private func snapshot(_ name: String) -> SyncedUsageSnapshot {
        SyncedUsageSnapshot(
            providers: [ProviderUsageSnapshot(
                providerID: "codex",
                providerName: "Codex",
                primary: SyncRateWindow(
                    usedPercent: 42, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                accountEmail: nil,
                loginMethod: nil,
                statusMessage: nil,
                isError: false,
                lastUpdated: Date(timeIntervalSince1970: 1_700_000_000))],
            syncTimestamp: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: name,
            deviceID: name)
    }

    @Test
    func `KVS snapshot from an older Mac shows only while CloudKit has no data`() {
        let data = SyncedUsageData(hydrateFromPersistence: false)

        data.applyKVSResult(.success(self.snapshot("Old Mac")))
        #expect(data.usingKVSFallback)
        #expect(data.deviceSnapshots.map(\.deviceName) == ["Old Mac"])

        data.applyKVSResult(.success(self.snapshot("Other Mac")))
        #expect(data.deviceSnapshots.map(\.deviceName) == ["Old Mac"])
    }
}
