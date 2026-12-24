import CodexBarCore
import Foundation

extension UsageStore {
    func grokLocalTokenSnapshot(
        from providerSnapshot: UsageSnapshot?,
        historyDays: Int) -> CostUsageTokenSnapshot?
    {
        let published = providerSnapshot?.costUsage
            ?? (providerSnapshot == nil ? self.tokenSnapshotPublications[.grok]?.snapshot : nil)
        guard let published else { return nil }
        let days = max(1, historyDays)
        // Wider views retain the scan's actual coverage; only narrower views need projection.
        guard days < published.historyDays else { return published }

        let calendar = published.bucketCalendar ?? CostUsageBucketTimeZone.calendar(
            identifier: published.bucketTimeZoneIdentifier ?? TimeZone.current.identifier)
        let today = calendar.startOfDay(for: published.updatedAt)
        guard let start = calendar.date(byAdding: .day, value: -(days - 1), to: today),
              let firstDay = GrokLocalSessionScanner.dayKey(for: start, calendar: calendar),
              let lastDay = GrokLocalSessionScanner.dayKey(for: today, calendar: calendar)
        else { return nil }
        let daily = published.daily.filter { $0.date >= firstDay && $0.date <= lastDay }
        guard !daily.isEmpty || published.historyScanIsPartial else { return nil }
        let summary = published.summary(forLastDays: days, calendar: calendar)

        var projected = CostUsageTokenSnapshot(
            sessionTokens: published.sessionTokens,
            sessionCostUSD: published.sessionCostUSD,
            sessionRequests: published.sessionRequests,
            last30DaysTokens: summary.totalTokens,
            last30DaysCostUSD: summary.totalCostUSD,
            last30DaysRequests: summary.totalRequests,
            currencyCode: published.currencyCode,
            historyDays: days,
            historyCoverageIsEstablished: published.historyCoverageIsEstablished,
            historyScanIsPartial: published.historyScanIsPartial,
            // The wider scan label does not describe the narrower window.
            historyLabel: nil,
            meteredCostUSD: published.meteredCostUSD,
            costProvenance: summary.provenance,
            credentialScopeFingerprint: published.credentialScopeFingerprint,
            daily: daily,
            projects: published.projects,
            sessions: published.sessions,
            hourly: published.hourly,
            bucketTimeZoneIdentifier: published.bucketTimeZoneIdentifier,
            windowEndDayKey: published.windowEndDayKey,
            quotaSlices: published.quotaSlices,
            updatedAt: published.updatedAt)
        projected.reportingPeriod = .rolling(days: days)
        return projected
    }

    func loadGrokLocalTokenSnapshot(historyDays: Int) async throws -> CostUsageTokenSnapshot? {
        let summary = try await GrokLocalSessionScanner.summarizeOffMainThread(
            env: self.environmentBase,
            lookbackDays: historyDays)
        return summary.toCostUsageTokenSnapshot(historyDays: historyDays)
    }
}
