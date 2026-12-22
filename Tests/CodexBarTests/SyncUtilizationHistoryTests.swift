import CodexBarSync
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct SyncUtilizationHistoryTests {
    private static let hour: TimeInterval = 3600
    private static let day: TimeInterval = 24 * 3600
    private static let origin = Date(timeIntervalSince1970: 1_780_000_000)

    /// Hourly weekly-quota samples. Each window climbs to its peak; `length` is when it really
    /// reset, which may be earlier than the scheduled seven days.
    private static func weekly(_ windows: [(length: TimeInterval, peak: Double, keepsSchedule: Bool)])
        -> (entries: [PlanUtilizationHistoryEntry], ends: [Date])
    {
        var entries: [PlanUtilizationHistoryEntry] = []
        var ends: [Date] = []
        var start = self.origin
        var scheduled = start.addingTimeInterval(7 * self.day)
        for window in windows {
            let count = Int(window.length / self.hour)
            for index in 0..<count {
                entries.append(.init(
                    capturedAt: start.addingTimeInterval(Double(index) * self.hour + 60),
                    usedPercent: (window.peak * Double(index) / Double(count - 1)).rounded(),
                    // Providers jitter the same reset by a second.
                    resetsAt: scheduled.addingTimeInterval(index.isMultiple(of: 2) ? 0 : -1)))
            }
            start = start.addingTimeInterval(window.length)
            ends.append(start)
            if !window.keepsSchedule { scheduled = start.addingTimeInterval(7 * self.day) }
        }
        return (entries, ends)
    }

    private static func series(_ entries: [PlanUtilizationHistoryEntry]) -> SyncUtilizationSeries {
        SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: entries.map {
            .init(capturedAt: $0.capturedAt, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
        })
    }

    @Test
    func `Thinning keeps every window peak including early resets on an unchanged schedule`() {
        let fixture = Self.weekly([
            (4 * Self.day, 87, true), // reset early, next window keeps the same scheduled reset
            (3 * Self.day, 95, false), // and climbs above the previous peak
            (2 * Self.day, 30, false), // reset early with a new schedule
            (7 * Self.day, 100, false),
            (7 * Self.day, 20, false),
            (7 * Self.day, 61, false),
            (7 * Self.day, 44, false),
            (7 * Self.day, 72, false),
            (7 * Self.day, 35, false),
            (7 * Self.day, 80, false),
            (7 * Self.day, 52, false),
            (7 * Self.day, 91, false),
            (7 * Self.day, 26, false),
            (3 * Self.day, 13, false),
        ])
        let full = Self.series(fixture.entries)
        let thinned = full.thinnedForSync()

        #expect(full.cycles.map(\.usedPercent) == [87, 95, 30, 100, 20, 61, 44, 72, 35, 80, 52, 91, 26, 13])
        #expect(thinned.cycles == full.cycles)
        #expect(thinned.entries.count < full.entries.count)
        // The iPhone's 30-day comparison uses its own day boundaries, so any sample there may be a daily peak.
        let comparisonStart = Self.origin.addingTimeInterval((82 - 61) * Self.day)
        #expect(thinned.entries.filter { $0.capturedAt >= comparisonStart }
            == full.entries.filter { $0.capturedAt >= comparisonStart })
        #expect(thinned.entries.allSatisfy(full.entries.contains))
    }

    @Test
    func `An unused window that slides its reset forward stays one cycle`() {
        let samples = (0..<48).map { index -> SyncUtilizationEntry in
            let captured = Self.origin.addingTimeInterval(Double(index) * Self.hour)
            let firstUse = Self.origin.addingTimeInterval(24 * Self.hour)
            return .init(
                capturedAt: captured,
                usedPercent: index <= 24 ? 0 : Double(index),
                resetsAt: min(captured, firstUse).addingTimeInterval(7 * Self.day))
        }
        let cycles = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: samples).cycles
        #expect(cycles.map(\.usedPercent) == [47])
        #expect(cycles.first?.end == Self.origin.addingTimeInterval(8 * Self.day))
    }

    @Test
    func `Thinning keeps one bar when an unused window starts without a reset`() {
        // Unknown reset at first, then sliding until first use at hour 80; enough newer days to thin it.
        let samples = (0..<2000).map { hour -> SyncUtilizationEntry in
            let captured = Self.origin.addingTimeInterval(Double(hour) * Self.hour)
            let inFirst = hour < 248
            let windowStart = inFirst ? min(hour, 80) : 248 + (hour - 248) / 168 * 168
            return .init(
                capturedAt: captured,
                usedPercent: inFirst ? Double(max(0, hour - 80) / 4) : Double((hour - 248) % 168) / 2,
                resetsAt: hour == 0 ? nil : Self.origin.addingTimeInterval(Double(windowStart + 168) * Self.hour))
        }
        let full = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: samples)
        #expect(full.cycles.first?.usedPercent == 41)
        #expect(full.thinnedForSync().cycles.map(\.usedPercent) == full.cycles.map(\.usedPercent))
        #expect(full.thinnedForSync().entries.count < full.entries.count)
    }

    @Test
    func `A brief disagreement between two Macs is not a reset`() {
        let reset = Self.origin.addingTimeInterval(7 * Self.day)
        let used: [Double] = [50, 40, 51, 41, 52]
        let samples = used.enumerated().map { index, value in
            SyncUtilizationEntry(
                capturedAt: Self.origin.addingTimeInterval(Double(index) * 600),
                usedPercent: value,
                // The two Macs also report the same reset a second apart.
                resetsAt: reset.addingTimeInterval(index.isMultiple(of: 2) ? 0 : -1))
        }
        let cycles = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: samples).cycles
        #expect(cycles.map(\.usedPercent) == [52])
    }

    @Test
    func `A late report of the old window from another Mac does not add a cycle`() {
        let oldReset = Self.origin.addingTimeInterval(3 * Self.day)
        let newReset = Self.origin.addingTimeInterval(8 * Self.day)
        // Reset early after one day; the second Mac still reports the old window seven minutes later.
        let samples: [(minutes: Double, used: Double, reset: Date)] = [
            (0, 40, oldReset), (1380, 60, oldReset),
            (1440, 1, newReset), (1447, 62, oldReset), (1500, 2, newReset), (1507, 3, newReset),
        ]
        let entries = samples.map {
            SyncUtilizationEntry(
                capturedAt: Self.origin.addingTimeInterval($0.minutes * 60),
                usedPercent: $0.used,
                resetsAt: $0.reset)
        }
        let cycles = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: entries).cycles
        #expect(cycles.map(\.usedPercent) == [62, 3])
        #expect(cycles.map(\.end) == [Self.origin.addingTimeInterval(Self.day), newReset])
    }

    @Test
    func `A late report of the first reset does not split a window whose usage kept rising`() {
        let day = Self.day
        let samples: [(minutes: Double, used: Double, resetDays: Double)] = [
            (0, 14, 6), (5, 65, 1), (7, 14, 6), (12, 65, 1), (180, 66, 1),
        ]
        let entries = samples.map {
            SyncUtilizationEntry(
                capturedAt: Self.origin.addingTimeInterval($0.minutes * 60),
                usedPercent: $0.used,
                resetsAt: Self.origin.addingTimeInterval($0.resetDays * day))
        }
        let cycles = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: entries).cycles
        #expect(cycles.map(\.usedPercent) == [66])
        #expect(cycles.first?.end == Self.origin.addingTimeInterval(day))
    }

    @Test
    func `Older history goes to provider records and leaves the uncompressed legacy record capped`() async throws {
        let settings = testSettingsStore(
            suiteName: "SyncUtilizationHistoryTests",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { false }))
        settings.iCloudSyncEnabled = true
        settings.refreshFrequency = .manual
        settings.statusChecksEnabled = false
        try settings.setProviderEnabled(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            enabled: true)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(
                homeDirectory: "/nonexistent",
                cacheTTL: 0,
                fileExists: { _ in false },
                directoryContents: { _ in [] }),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let entries = Self.weekly(Array(repeating: (7 * Self.day, 90, false), count: 12)).entries
        let last = try #require(entries.last)
        store._setSnapshotForTesting(
            UsageSnapshot(
                primary: nil,
                secondary: RateWindow(
                    usedPercent: last.usedPercent,
                    windowMinutes: 10080,
                    resetsAt: last.resetsAt,
                    resetDescription: nil),
                updatedAt: last.capturedAt),
            provider: .claude)
        store.planUtilizationHistory[.claude] = PlanUtilizationHistoryBuckets(unscoped: [
            PlanUtilizationSeriesHistory(name: .weekly, windowMinutes: 10080, entries: entries),
        ])
        let pusher = MockSyncPusher()
        let coordinator = SyncCoordinator(store: store, settings: settings, syncManager: pusher)
        await coordinator.pushCurrentSnapshot()

        let full = Self.series(entries)
        let legacy = try #require(pusher.lastSnapshot?.providers.first { $0.providerID == "claude" })
        #expect(legacy.utilizationHistory?.first?.entries == Array(full.entries.suffix(730)))
        let provider = try #require(
            pusher.lastPerProviderEnvelopes.first { $0.provider.providerID == "claude" }?.provider)
        #expect(provider.utilizationHistory?.first?.cycles == full.cycles)
        #expect(full.cycles.count == 12)
    }
}
