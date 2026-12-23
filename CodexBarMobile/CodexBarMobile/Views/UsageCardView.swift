import CodexBarSync
import SwiftUI

struct UsageCardView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let label: String
    let window: SyncRateWindow
    var providerID: String?
    var tintColor: Color = .blue
    var percentageAccessibilityIdentifier: String?
    /// Quota warning thresholds expressed as **remaining percent**, as
    /// resolved by Mac's `SettingsStore` per (provider, window). `nil`
    /// → fall back to `SyncQuotaWarningConfig.macDefaults` so a sync
    /// gap with an old Mac doesn't leave the bar marker-less. `[]`
    /// → user explicitly cleared all thresholds; render no markers.
    /// See Research/020 §R7.4 for the 16-cell device matrix proof.
    var quotaWarningThresholds: [Int]?
    /// Whether to render warning markers at all. Mirrors Mac's per
    /// (provider, window) enable flag.
    var quotaWarningsEnabled: Bool = true
    /// The Mac marks this provider's quota as estimated (local ratios, not account quota);
    /// like the Mac menu bar (upstream v0.74 #4410) the percentage gets a "~" prefix.
    var isEstimated: Bool = false
    @AppStorage(MobileSettingsKeys.showRemainingUsage) private var showRemainingUsage =
        UserDefaults.standard.string(forKey: MobileSettingsKeys.usagePercentDisplayMode) == UsagePercentDisplayMode
            .remaining.rawValue
    /// Global "hide warning markers" toggle (iOS 1.7.0, mirrors upstream
    /// PR #918). The quota-warning notification is unaffected — only the
    /// tick-mark on the usage bar is hidden when true.
    @AppStorage(MobileSettingsKeys.hideQuotaWarningMarkers) private var hideQuotaWarningMarkers = false

    private var quotaTitle: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(self.label).font(.subheadline.weight(.semibold))
            if self.shouldShowWarningIcon {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(self.usageColor)
                    .accessibilityLabel(Text("Quota warning"))
                    .accessibilityIdentifier("usage.warning.icon")
            }
        }
    }

    private var quotaPercentage: some View {
        self.percentageLabel
            .modifier(PercentageAccessibilityIdentifierModifier(identifier: self.percentageAccessibilityIdentifier))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row
            if self.dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    self.quotaTitle
                    self.quotaPercentage
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    self.quotaTitle
                    Spacer()
                    self.quotaPercentage
                }
            }

            // Progress bar with threshold marker overlay
            // `scaleEffect(y: 2)` makes SwiftUI's 1pt-tall native ProgressView
            // render as ~2pt — large enough to be visible and satisfy a
            // minimum-touch-target hint on iOS but still compact enough to
            // fit inside the card's 12pt vertical spacing. Removing this
            // makes the bar near-invisible on Retina displays.
            ProgressView(value: self.window.usageKnown
                ? self.displayMode.progressFraction(for: self.window)
                : 0)
                .tint(self.usageColor)
                .opacity(self.window.usageKnown ? 1 : 0.35)
                .scaleEffect(y: 2, anchor: .center)
                .overlay(alignment: .leading) {
                    if self.window.usageKnown,
                       self.quotaWarningsEnabled,
                       !self.hideQuotaWarningMarkers,
                       !self.markerUsedPercents.isEmpty
                    {
                        GeometryReader { geo in
                            ForEach(self.markerUsedPercents, id: \.self) { usedPercent in
                                Rectangle()
                                    .fill(Color.secondary)
                                    .frame(width: 1.5, height: 8)
                                    .offset(
                                        x: geo.size.width * CGFloat(usedPercent) / 100.0 - 0.75,
                                        y: -3)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }

            if self.presentation.isBlocked {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Monthly quota exhausted"))
                        .font(.caption.bold()).foregroundStyle(.red)
                    if let raw = self.presentation.rawUsedPercent {
                        Text(String(localized: "Observed window use") + ": " + raw.formatted(
                            .number.precision(.fractionLength(0...1))) + "%")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        if self.presentation.hasExpiredObservation(at: context.date) {
                            Text(String(localized: "Waiting for an updated Mac snapshot."))
                                .font(.caption).foregroundStyle(.secondary)
                        } else if let reset = self.presentation.resetDate {
                            self.resetDateRow(reset, prefix: String(localized: "Monthly quota resets"))
                        } else {
                            Text(String(localized: "Reset time unavailable"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.accessibilityIdentifier("usage.monthly-blocked")
            }

            // Newer Macs flag descriptions that state a balance rather than a reset, so they
            // stay visible next to the reset countdown as on the Mac card.
            if !self.presentation.isBlocked, self.presentation.resetDate != nil,
               let balance = self.window.balanceDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
               !balance.isEmpty
            {
                HStack(spacing: 6) {
                    Image(systemName: "creditcard")
                        .font(.caption)
                        .accessibilityHidden(true)
                    Text(ProviderDetailLocalization.localizedValue(
                        balance,
                        providerID: self.providerID ?? "",
                        locale: self.locale))
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("usage.balance-description")
            }

            TimelineView(.periodic(from: .now, by: 60)) { context in
                if let target = DailyAllowanceTarget(window: self.window, now: context.date) {
                    Text(target.text(locale: self.locale))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("usage.daily-target")
                }
            }

            // A blocked lane's reset belongs to the monthly availability pool, and a lane disabled by its
            // weekly limit does not return at its own reset. The Mac hides that time too.
            let showsReset = !self.presentation.isBlocked && self.window.isBlockedByWeeklyLimit != true
            if showsReset, let resetsAt = self.presentation.resetDate {
                self.resetDateRow(resetsAt, prefix: String(localized: "Resets"))
            } else if showsReset, let description = self.window.resetDescription {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption)
                    Text(ProviderDetailLocalization.localizedValue(
                        description,
                        providerID: self.providerID ?? "",
                        locale: self.locale))
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }

    private func resetDateRow(_ date: Date, prefix: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                self.resetCountdown(date, prefix: prefix)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                self.absoluteResetTime(date)
            }
            VStack(alignment: .leading, spacing: 4) {
                self.resetCountdown(date, prefix: prefix)
                HStack {
                    Spacer(minLength: 0)
                    self.absoluteResetTime(date)
                }
            }
        }
        .foregroundStyle(.secondary)
    }

    private func resetCountdown(_ date: Date, prefix: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
                .accessibilityHidden(true)
            Text(verbatim: prefix + " " + date.formatted(.relative(presentation: .named).locale(self.locale)))
        }
        .font(.caption)
    }

    private func absoluteResetTime(_ date: Date) -> some View {
        Text(verbatim: QuotaResetDateText.compact(date))
            .font(.caption2.monospacedDigit())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(String(
                format: String(localized: "Resets at %@"),
                date.formatted(.dateTime.year().month(.wide).day().hour().minute().locale(self.locale))))
            .accessibilityIdentifier("usage.reset.absolute")
    }

    private var estimatePrefix: String {
        self.isEstimated ? "~" : ""
    }

    @ViewBuilder
    private var percentageLabel: some View {
        if self.window.usageKnown, self.window.usedPercent.isFinite {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(self.estimatePrefix + self.displayMode.percentageValueText(for: self.window))
                        .font(.title2.monospacedDigit())
                        .fontWeight(.bold)

                    Text(self.displayMode.percentSuffix)
                        .font(.title3)
                        .fontWeight(.bold)
                }
                .foregroundColor(self.usageColor)
                .fixedSize(horizontal: true, vertical: false)

                Text(self.estimatePrefix + self.displayMode.percentageText(for: self.window))
                    .font(.title3.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(self.usageColor)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .layoutPriority(1)
        } else {
            Text(self.window.isBlockedByWeeklyLimit == true
                ? String(localized: "Weekly limit reached")
                : String(localized: "Usage unavailable"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var presentation: UsageWindowPresentation {
        UsageWindowPresentation(window: self.window)
    }

    private var displayMode: UsagePercentDisplayMode {
        self.showRemainingUsage ? .remaining : .used
    }

    /// Marker x-positions on the bar, in **used percent** units (0…100).
    /// Mac's `QuotaWarningConfig` stores **remaining percent** (e.g.
    /// `[50, 20]` = "warn at 50% remaining" + "warn at 20% remaining"),
    /// which on a used-percent bar maps to positions `100 - threshold`
    /// (= 50% and 80% used). Defensive clamp + dedupe + sort lets us
    /// render even if the wire payload contains out-of-range values
    /// from a future Mac config schema.
    private var markerUsedPercents: [Int] {
        let raw: [Int] = if let configured = self.quotaWarningThresholds {
            configured
        } else {
            SyncQuotaWarningConfig.macDefaults
        }
        let mapped = raw
            .map { 100 - max(0, min(100, $0)) }
            .filter { $0 > 0 && $0 < 100 }
        return Array(Set(mapped)).sorted()
    }

    /// True once the user crosses the most critical warning threshold —
    /// matches Mac's notification firing semantics where the lowest
    /// remaining-percent threshold is the highest used-percent position.
    private var shouldShowWarningIcon: Bool {
        guard self.window.usageKnown else { return false }
        guard self.quotaWarningsEnabled else { return false }
        guard let maxMarker = self.markerUsedPercents.max() else { return false }
        return self.window.usedPercent.isFinite && self.window.usedPercent.rounded() >= Double(maxMarker)
    }

    private var usageColor: Color {
        // 70% (orange warning) / 90% (red critical) thresholds chosen to
        // match the industry-standard quota-warning bands users see on
        // AWS / Azure / GCP dashboards and Apple's built-in Storage UI.
        // These are also the same thresholds used by `BudgetProgressView`;
        // keeping them in sync means every quota-like display across the
        // app turns the same color at the same percentage, so "orange"
        // always reads as "getting close" and "red" as "critical".
        // Changing here requires changing BudgetProgressView symmetrically.
        if self.window.usedPercent >= 90 {
            .red
        } else if self.window.usedPercent >= 70 {
            .orange
        } else {
            self.tintColor
        }
    }
}

private struct PercentageAccessibilityIdentifierModifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

// MARK: - Previews

#Preview("Low Usage") {
    UsageCardView(
        label: "Session (5h)",
        window: SyncRateWindow(
            usedPercent: 25,
            windowMinutes: 300,
            resetsAt: Date().addingTimeInterval(3600 * 3),
            resetDescription: nil),
        tintColor: Color(red: 0.82, green: 0.55, blue: 0.28),
        quotaWarningThresholds: [50, 20])
        .padding()
}

#Preview("High Usage") {
    UsageCardView(
        label: "Weekly",
        window: SyncRateWindow(
            usedPercent: 92,
            windowMinutes: 10080,
            resetsAt: Date().addingTimeInterval(3600 * 24),
            resetDescription: nil),
        tintColor: .purple,
        quotaWarningThresholds: [50, 20])
        .padding()
}

#Preview("Custom Thresholds") {
    UsageCardView(
        label: "Session (5h)",
        window: SyncRateWindow(
            usedPercent: 65,
            windowMinutes: 300,
            resetsAt: Date().addingTimeInterval(3600 * 3),
            resetDescription: nil),
        tintColor: .indigo,
        quotaWarningThresholds: [70, 40, 10])
        .padding()
}
