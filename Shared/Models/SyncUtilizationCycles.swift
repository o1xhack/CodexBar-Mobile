import Foundation

/// One observed quota window, from its first sample until it reset.
public struct SyncUtilizationCycle: Sendable, Equatable {
    /// First observation inside the window.
    public let start: Date
    /// When the window reset: early if a new one began first, otherwise as scheduled.
    public let end: Date
    public let usedPercent: Double
}

/// The Mac thins old history with the same cycle rules the iPhone draws bars with, so the bars
/// match. Around an unused window, whose reset slides until first use, a boundary can still
/// differ slightly because not every intermediate reset is kept. Rarely, with long gaps or
/// missing resets, one bar can be split or joined.
extension SyncUtilizationSeries {
    /// Newest samples sent unthinned (about 30 days of hourly samples).
    public static let recentEntryLimit = 730
    /// Most windows sent and drawn per series.
    public static let maxCycles = 366
    /// The Cost tab compares the last 30 days with the 30 days before by daily peak.
    private static let dailyPeakDays = 62
    /// How long two Macs may report different states around a reset.
    private static let disagreementWindow: TimeInterval = 2 * 60 * 60

    private struct CycleRun {
        var first: SyncUtilizationEntry
        var peak: SyncUtilizationEntry
        /// The first sample that reported a reset. Without it, a run that began with unknown
        /// resets would split when thinned samples are read back.
        var firstScheduled: SyncUtilizationEntry?
        /// The sample that established the current reset, when any did.
        var scheduled: SyncUtilizationEntry?
        var reset: Date? { self.scheduled?.resetsAt }
    }

    public var cycles: [SyncUtilizationCycle] {
        let runs = self.cycleRuns()
        let window = Double(self.windowMinutes) * 60
        return runs.indices.map { index in
            let run = runs[index]
            let scheduled = run.reset ?? run.first.capturedAt.addingTimeInterval(window)
            let next = index + 1 < runs.count ? runs[index + 1].first.capturedAt : scheduled
            return SyncUtilizationCycle(
                start: run.first.capturedAt, end: min(scheduled, next), usedPercent: run.peak.usedPercent)
        }
    }

    /// Only the newest samples. The legacy monolithic record is uncompressed and shares one
    /// 1 MB limit across all providers, so it must not carry older history.
    public var recentOnly: SyncUtilizationSeries {
        guard self.entries.count > Self.recentEntryLimit else { return self }
        return SyncUtilizationSeries(
            name: self.name, windowMinutes: self.windowMinutes,
            entries: Array(self.entries.suffix(Self.recentEntryLimit)))
    }

    /// Keeps the newest samples as they are and, before them, only the samples that define each
    /// window (first, peak, reset) plus recent daily peaks. Every kept entry is an original observation.
    /// `entries` must be in capture order.
    public func thinnedForSync(calendar: Calendar = .current) -> SyncUtilizationSeries {
        let recent = self.recentOnly.entries
        guard self.entries.count > recent.count, let newest = recent.last?.capturedAt else { return self }

        var kept: Set<Date> = []
        for run in self.cycleRuns().suffix(Self.maxCycles) {
            kept.insert(run.first.capturedAt)
            kept.insert(run.peak.capturedAt)
            kept.formUnion([run.firstScheduled, run.scheduled].compactMap { $0?.capturedAt })
        }
        let older = self.entries.dropLast(recent.count)
        let dailyStart = newest.addingTimeInterval(-Double(Self.dailyPeakDays) * 86400)
        var dailyPeaks: [Date: SyncUtilizationEntry] = [:]
        for entry in older where entry.capturedAt >= dailyStart {
            let day = calendar.startOfDay(for: entry.capturedAt)
            if let peak = dailyPeaks[day], peak.usedPercent >= entry.usedPercent { continue }
            dailyPeaks[day] = entry
        }
        kept.formUnion(dailyPeaks.values.map(\.capturedAt))
        return SyncUtilizationSeries(
            name: self.name, windowMinutes: self.windowMinutes,
            entries: older.filter { kept.contains($0.capturedAt) } + recent)
    }

    private func cycleRuns() -> [CycleRun] {
        guard self.windowMinutes > 0 else { return [] }
        let window = Double(self.windowMinutes) * 60
        // Providers report the same reset with a little jitter.
        let tolerance = max(120, window / 100)
        let samples = self.entries.compactMap { entry -> SyncUtilizationEntry? in
            guard entry.capturedAt.timeIntervalSince1970.isFinite,
                  entry.usedPercent.isFinite, (0...100).contains(entry.usedPercent)
            else { return nil }
            // A reset further away than one window cannot belong to this series.
            let reset = entry.resetsAt.flatMap { reset -> Date? in
                let remaining = reset.timeIntervalSince(entry.capturedAt)
                return remaining.isFinite && abs(remaining) <= window + tolerance ? reset : nil
            }
            return SyncUtilizationEntry(
                capturedAt: entry.capturedAt, usedPercent: entry.usedPercent, resetsAt: reset)
        }.sorted { $0.capturedAt < $1.capturedAt }

        var runs: [CycleRun] = []
        for (index, sample) in samples.enumerated() {
            // One Mac can still report the old window just after another saw the reset.
            if let run = runs.last, let previous = runs.dropLast().last,
               let reset = sample.resetsAt, let previousReset = previous.reset,
               abs(reset.timeIntervalSince(previousReset)) <= tolerance,
               run.reset.map({ abs(reset.timeIntervalSince($0)) > tolerance }) ?? true,
               sample.capturedAt.timeIntervalSince(run.first.capturedAt) <= Self.disagreementWindow
            {
                if sample.usedPercent > previous.peak.usedPercent { runs[runs.count - 2].peak = sample }
                continue
            }
            // The same without a new run: usage rose as the reset moved, then the other Mac
            // still reports the run's first reset with its lower usage.
            if let run = runs.last, let current = run.scheduled, let currentReset = run.reset,
               let reset = sample.resetsAt, let firstReset = run.firstScheduled?.resetsAt,
               abs(reset.timeIntervalSince(firstReset)) <= tolerance,
               reset.timeIntervalSince(currentReset) > tolerance,
               sample.capturedAt < currentReset,
               sample.usedPercent < run.peak.usedPercent - 5,
               sample.capturedAt.timeIntervalSince(current.capturedAt) <= Self.disagreementWindow
            {
                continue
            }
            guard var run = runs.last,
                  !Self.startsNewCycle(samples, at: index, after: run, window: window, tolerance: tolerance)
            else {
                let scheduled = sample.resetsAt == nil ? nil : sample
                runs.append(CycleRun(
                    first: sample, peak: sample, firstScheduled: scheduled, scheduled: scheduled))
                continue
            }
            if sample.usedPercent > run.peak.usedPercent { run.peak = sample }
            if let reset = sample.resetsAt,
               run.reset.map({ abs(reset.timeIntervalSince($0)) > tolerance }) ?? true
            {
                run.scheduled = sample
                run.firstScheduled = run.firstScheduled ?? sample
            }
            runs[runs.count - 1] = run
        }
        return runs
    }

    private static func startsNewCycle(
        _ samples: [SyncUtilizationEntry],
        at index: Int,
        after run: CycleRun,
        window: TimeInterval,
        tolerance: TimeInterval) -> Bool
    {
        let sample = samples[index]
        let elapsed = sample.capturedAt.timeIntervalSince(run.first.capturedAt)
        switch (run.reset, sample.resetsAt) {
        case let (current?, reset?) where abs(reset.timeIntervalSince(current)) > tolerance:
            // An unused window slides its reset forward until first use, so a moved reset
            // alone does not prove a new window.
            return sample.usedPercent < run.peak.usedPercent
                || sample.capturedAt >= current || elapsed >= window
        case let (current?, nil) where sample.capturedAt >= current:
            return true
        case let (nil, reset?) where run.first.capturedAt < reset.addingTimeInterval(-window - tolerance):
            return true
        case (nil, nil) where elapsed >= window:
            return true
        default:
            // Usage was reset early while the scheduled reset stayed the same. Two Macs can
            // briefly disagree, so a drop that recovers within two hours is not a reset.
            let floor = run.peak.usedPercent - 5
            guard sample.usedPercent < floor else { return false }
            let limit = sample.capturedAt.addingTimeInterval(self.disagreementWindow)
            return !samples[(index + 1)...].prefix { $0.capturedAt <= limit }
                .contains { other in
                    guard other.usedPercent >= floor else { return false }
                    guard let reset = sample.resetsAt, let otherReset = other.resetsAt else {
                        return sample.resetsAt == other.resetsAt
                    }
                    return abs(otherReset.timeIntervalSince(reset)) <= tolerance
                }
        }
    }
}
