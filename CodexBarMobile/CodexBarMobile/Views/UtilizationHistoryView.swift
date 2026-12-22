import Charts
import CodexBarSync
import SwiftUI

/// Displays subscription utilization history as a capsule bar chart (V4 style).
///
/// Layout rules (matching Cost daily chart behavior):
/// - Fixed visible window of 30 bar positions
/// - Data right-aligned: sparse data shows on the right, left is empty
/// - When data > 30: horizontal scrolling enabled, default to rightmost
/// - Each bar = one observed quota window, ending at its actual reset
struct UtilizationHistoryView: View {
    let series: [SyncUtilizationSeries]
    let tintColor: Color

    /// By name, so a refresh that adds or removes a lane cannot switch the selection to another one.
    @State private var selectedSeriesName: String?
    @State private var selectedIndex: Int?

    /// Cache (rawPoints, displayPoints, hasData) keyed on `identityKey`. Invalidated via
    /// synchronous check in body + `.onChange(initial: true)` — see body for rationale.
    @State private var cachedKey: String = ""
    @State private var cachedRawPoints: [DisplayPoint] = []
    @State private var cachedDisplayPoints: [DisplayPoint] = []
    @State private var cachedHasData = false

    init(series: [SyncUtilizationSeries], tintColor: Color) {
        self.series = Self.liveSeries(series)
        self.tintColor = tintColor
    }

    private var selectedSeriesIndex: Int {
        self.series.firstIndex { $0.name == self.selectedSeriesName } ?? 0
    }

    private var activeSeries: SyncUtilizationSeries? {
        self.series.isEmpty ? nil : self.series[self.selectedSeriesIndex]
    }

    private let trackColor = Color.primary.opacity(0.06)
    /// Bar width in points. Chosen with `windowSize` so the chart's visible
    /// area fits ~30 bars + inter-bar padding on a 390pt iPhone screen.
    /// Changing this without `windowSize` re-tuning can make labels overlap
    /// or leave excessive empty padding.
    private let barWidth: CGFloat = 10
    /// Fixed visible window size — matches Cost chart's ~30 bars per screen.
    /// Also constrains `dateFormat` below to `"M/d"` compact format so labels
    /// fit beneath narrow bars.
    private let windowSize = 30

    /// Identity key for the active series. Cheap O(1) — fixed number of string
    /// interpolations regardless of entry count. This property is the `.task(id:)` key
    /// and gets recomputed on every render, including during chart hover/drag where
    /// `selectedIndex` state changes every frame. O(entry-count) serialization in this
    /// hot path would negate the caching win.
    ///
    /// Correctness relies on the same data-flow guarantee as
    /// `UtilizationAggregateView.identityKey` — see that method's comment. Summary:
    /// upstream always bumps the owning provider's `lastUpdated` when utilization
    /// changes, and the latest-captured timestamp on the active series also bumps
    /// when new entries arrive. Together they give sufficient invalidation without
    /// touching every entry.
    static func identityKey(series: [SyncUtilizationSeries], selectedSeriesIndex: Int) -> String {
        let idx = max(0, min(selectedSeriesIndex, series.count - 1))
        guard idx >= 0, idx < series.count else {
            return "empty"
        }
        let active = series[idx]
        let latestCaptured = active.entries.last?.capturedAt.timeIntervalSince1970 ?? 0
        let latestReset = active.entries.last?.resetsAt?.timeIntervalSince1970 ?? -1
        return "\(idx)|\(active.name)|\(active.windowMinutes)|c=\(active.entries.count)|lc=\(latestCaptured)|lr=\(latestReset)"
    }

    private var identityKey: String {
        Self.identityKey(series: self.series, selectedSeriesIndex: self.selectedSeriesIndex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Subscription Utilization")
                    .font(.headline)
                if self.series.count == 1, let only = self.series.first {
                    Spacer()
                    Text(Self.seriesDisplayName(only))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if self.series.count > 1 {
                Picker("Series", selection: Binding(
                    get: { self.selectedSeriesIndex },
                    set: { self.selectedSeriesName = self.series[$0].name }))
                {
                    ForEach(Array(self.series.enumerated()), id: \.offset) { index, s in
                        Text(Self.seriesDisplayName(s)).tag(index)
                    }
                }
                .pickerStyle(.segmented)
            }

            self.resolvedContent()
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: self.activeSeries?.name) { _, _ in
            self.selectedIndex = nil
        }
        .onChange(of: self.identityKey, initial: true) { _, newKey in
            guard self.cachedKey != newKey else { return }
            self.cachedKey = newKey
            guard let active = self.activeSeries else {
                self.cachedRawPoints = []
                self.cachedDisplayPoints = []
                self.cachedHasData = false
                return
            }
            let raw = Self.buildPeriodPoints(from: active)
            if raw.isEmpty {
                self.cachedRawPoints = []
                self.cachedDisplayPoints = []
                self.cachedHasData = false
            } else {
                self.cachedRawPoints = raw
                self.cachedDisplayPoints = Self.rightAlignPoints(raw, windowSize: self.windowSize)
                self.cachedHasData = true
            }
        }
    }

    /// Resolves cached points synchronously on cache miss. Keeps the chart populated on
    /// the very first frame — fixes the right-edge clip regression that appeared when
    /// `.task(id:)` left cached arrays empty during first render and `ScrollableIfNeeded`
    /// locked in the wrong `dataCount`.
    private func resolvedPoints() -> (raw: [DisplayPoint], display: [DisplayPoint], hasData: Bool) {
        if self.cachedKey == self.identityKey {
            return (self.cachedRawPoints, self.cachedDisplayPoints, self.cachedHasData)
        }
        guard let active = self.activeSeries else { return ([], [], false) }
        let computed = Self.buildPeriodPoints(from: active)
        if computed.isEmpty { return ([], [], false) }
        let display = Self.rightAlignPoints(computed, windowSize: self.windowSize)
        return (computed, display, true)
    }

    @ViewBuilder
    private func resolvedContent() -> some View {
        let resolved = self.resolvedPoints()
        if resolved.hasData {
            self.capsuleChart(resolved.display, dataCount: resolved.raw.count)
                // Lanes have different lengths; a kept scroll offset would land mid-history.
                .id(self.activeSeries?.name)
                .frame(height: 140)
            self.detailLine(resolved.display)
                .frame(height: 16)
        } else {
            self.emptyState
        }
    }

    private var emptyState: some View {
        Text("No utilization data yet. Keep CodexBar running on your Mac to start recording.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 20)
    }

    // MARK: - Data Processing

    struct DisplayPoint: Identifiable {
        let id: Int
        let date: Date?
        let usedPercent: Double
        let isObserved: Bool
        /// True for padding slots (no data, just spacing)
        let isPadding: Bool
    }

    /// Drops lanes the provider no longer reports. Their last samples are weeks old, so showing
    /// them, by default even, reads as current usage. A day tolerates a sleeping Mac's partial refresh.
    static func liveSeries(_ series: [SyncUtilizationSeries]) -> [SyncUtilizationSeries] {
        // Runs on every parent render, so read the last sample instead of scanning; entries are in capture order.
        let latest = series.map { $0.entries.last?.capturedAt ?? .distantPast }
        guard let newest = latest.max(), newest > .distantPast else { return [] }
        return zip(series, latest).filter { newest.timeIntervalSince($1) <= 24 * 60 * 60 }.map(\.0)
    }

    /// One point per observed quota window, dated by its actual reset, plus empty
    /// points for whole windows without any sample.
    static func buildPeriodPoints(from series: SyncUtilizationSeries) -> [DisplayPoint] {
        let window = Double(series.windowMinutes) * 60
        let limit = SyncUtilizationSeries.maxCycles
        var points: [(date: Date, used: Double?)] = []
        var previousEnd: Date?
        for cycle in series.cycles.suffix(limit) {
            if let previousEnd {
                // Bound the gap before converting: a corrupt timestamp must not allocate billions.
                let missing = min(cycle.start.timeIntervalSince(previousEnd) / window, Double(limit))
                for offset in 0..<max(0, Int(missing)) {
                    points.append((previousEnd.addingTimeInterval(Double(offset + 1) * window), nil))
                }
            }
            points.append((cycle.end, cycle.usedPercent))
            previousEnd = cycle.end
        }
        return points.suffix(limit).enumerated().map { index, point in
            DisplayPoint(
                id: index, date: point.date, usedPercent: point.used ?? 0,
                isObserved: point.used != nil, isPadding: false)
        }
    }

    /// Right-aligns data: if fewer than windowSize points, pad left with empty slots.
    /// Result always has at least windowSize items (or more for scrollable).
    private static func rightAlignPoints(_ data: [DisplayPoint], windowSize: Int) -> [DisplayPoint] {
        if data.count >= windowSize {
            return data // Enough data, scrolling handles the rest
        }

        // Pad left with empty slots
        let paddingCount = windowSize - data.count
        var result: [DisplayPoint] = []

        for i in 0..<paddingCount {
            result.append(DisplayPoint(
                id: i, date: nil,
                usedPercent: 0, isObserved: false, isPadding: true))
        }

        for (offset, point) in data.enumerated() {
            result.append(DisplayPoint(
                id: paddingCount + offset, date: point.date,
                usedPercent: point.usedPercent,
                isObserved: point.isObserved, isPadding: false))
        }

        return result
    }

    // MARK: - Chart

    private func capsuleChart(_ points: [DisplayPoint], dataCount: Int) -> some View {
        Chart {
            ForEach(points) { point in
                // A window without samples stays blank; a bare track means 0% was observed.
                if point.isObserved {
                    // Track
                    BarMark(
                        x: .value("I", point.id),
                        yStart: .value("S", 0),
                        yEnd: .value("E", 100),
                        width: .fixed(self.barWidth))
                        .foregroundStyle(self.trackColor)
                        .cornerRadius(5)

                    // Fill
                    BarMark(
                        x: .value("I", point.id),
                        yStart: .value("S", 0),
                        yEnd: .value("E", point.usedPercent),
                        width: .fixed(self.barWidth))
                        .foregroundStyle(self.tintColor)
                        .cornerRadius(5)
                }
            }

            if let si = self.selectedIndex, si >= 0, si < points.count, !points[si].isPadding {
                RuleMark(x: .value("S", si))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartYScale(domain: 0...100)
        .chartYAxis(.hidden)
        // Widen the trailing edge by 1 slot so the rightmost bar + label get
        // fully painted when the chart is scrolled to the right edge (fixed-width
        // BarMarks clip at the chartXVisibleDomain boundary otherwise).
        .chartXScale(domain: 0...max(points.count, self.windowSize))
        .chartXAxis {
            // `desiredCount: 4` → ~4 date labels across 30 bars. Lower
            // (2-3) feels sparse on a 10pt-bar chart; higher (5+) crowds
            // the `"M/d"` labels into each other at the narrow card width.
            // Paired with the compact-format axisLabel below.
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(.clear)
                AxisTick().foregroundStyle(.clear)
                AxisValueLabel {
                    if let idx = value.as(Int.self), idx >= 0, idx < points.count,
                       let date = points[idx].date
                    {
                        Text(Self.axisLabel(for: date))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .modifier(ScrollableIfNeeded(
            dataCount: dataCount,
            windowSize: self.windowSize,
            totalPoints: points.count))
        .chartXSelection(value: self.$selectedIndex)
    }

    // MARK: - Detail Line

    @ViewBuilder
    private func detailLine(_ points: [DisplayPoint]) -> some View {
        if let si = self.selectedIndex, si >= 0, si < points.count, !points[si].isPadding {
            let point = points[si]
            HStack {
                if let date = point.date {
                    Text(Self.fullDateLabel(date))
                }
                Spacer()
                Text(point.isObserved
                    ? String(format: String(localized: "%.0f%% used"), point.usedPercent)
                    : String(localized: "No data"))
                    .fontWeight(.medium)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            let observed = points.filter(\.isObserved)
            let avg = observed.reduce(0.0) { $0 + $1.usedPercent } / Double(max(observed.count, 1))
            HStack {
                Text(String(format: String(localized: "%d data points"), observed.count))
                Spacer()
                Text(String(format: String(localized: "Avg") + " %.0f%%", avg))
                    .fontWeight(.medium)
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Helpers

    private static func seriesDisplayName(_ series: SyncUtilizationSeries) -> String {
        switch series.name {
        case "session": String(localized: "Session")
        case "weekly": String(localized: "Weekly")
        case "opus": String(localized: "Opus")
        case "monthly": String(localized: "Monthly")
        default: series.name.capitalized
        }
    }

    private static func axisLabel(for date: Date) -> String {
        // **Intentionally locale-free compact numeric format.**
        // Bars are 10pt wide; labels need to read as `"4/23"` in every
        // interface language. `setLocalizedDateFormatFromTemplate("Md")`
        // yields `"4月23日"` in Simplified Chinese — three CJK glyphs —
        // which overflows the narrow bar spacing. Do NOT "localize" this
        // without first solving the layout constraint. See Build 84
        // revert in CHANGELOG for full context.
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }

    private static func fullDateLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - Conditional Scroll Modifier

private struct ScrollableIfNeeded: ViewModifier {
    let dataCount: Int
    let windowSize: Int
    let totalPoints: Int
    @State private var firstVisible: Int
    @State private var width: CGFloat = 0

    init(dataCount: Int, windowSize: Int, totalPoints: Int) {
        self.dataCount = dataCount
        self.windowSize = windowSize
        self.totalPoints = totalPoints
        self._firstVisible = State(initialValue: totalPoints - windowSize)
    }

    func body(content: Content) -> some View {
        // Observed outside the branch: history can grow past one screen while the page is open.
        self.chart(content)
            .onChange(of: self.totalPoints) { old, new in
                // Follow the latest bar, unless the user scrolled back. One bar of slack for rounding.
                guard self.firstVisible >= old - self.windowSize - 1 else { return }
                self.firstVisible = new - self.windowSize
            }
    }

    @ViewBuilder
    private func chart(_ content: Content) -> some View {
        if self.dataCount > self.windowSize {
            content
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: self.windowSize)
                .chartScrollPosition(x: self.$firstVisible)
                // Charts keeps its offset in points, so a width change (iPhone Duo resizes after the
                // first layout) would land months before the latest bar. Rebuild at the new width.
                .id(self.width)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { self.width = $0 }
        } else {
            content
        }
    }
}
