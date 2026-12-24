import Foundation

public enum SyncRateWindowPeriod: String, Codable, Sendable, Equatable {
    case session
    case daily
    case weekly
    case monthly
    case lifetime
}

/// Original observed quota behind an effective availability projection. Optional JSON
/// metadata keeps old mobile consumers safe while newer clients can explain the blocker.
public struct SyncBlockingQuota: Codable, Sendable, Equatable {
    public let windowID: String
    public let rawUsedPercent: Double
    public let rawResetsAt: Date?
    public let rawResetDescription: String?
    public let rawNextRegenPercent: Double?

    public init(
        windowID: String,
        rawUsedPercent: Double,
        rawResetsAt: Date?,
        rawResetDescription: String?,
        rawNextRegenPercent: Double?)
    {
        self.windowID = windowID
        self.rawUsedPercent = rawUsedPercent
        self.rawResetsAt = rawResetsAt
        self.rawResetDescription = rawResetDescription
        self.rawNextRegenPercent = rawNextRegenPercent
    }
}

/// A single rate-limit window snapshot for iCloud sync.
public struct SyncRateWindow: Codable, Sendable, Equatable {
    public let id: String?
    public let label: String?
    public let usedPercent: Double
    public let usageKnown: Bool
    public let windowMinutes: Int?
    /// Optional period semantics for quotas whose reset duration is not enough
    /// to distinguish calendar budgets from session limits.
    public let period: SyncRateWindowPeriod?
    public let resetsAt: Date?
    public let resetDescription: String?
    public let nextRegenPercent: Double?
    public let isSyntheticPlaceholder: Bool
    public let blockingQuota: SyncBlockingQuota?
    /// Mac 0.72+: the reset description states a balance ("X / Y credits left") that the Mac
    /// card shows next to the reset time. Nil from older Macs and for real reset text.
    public let balanceDescription: String?
    /// Original allowance metadata for reader-local monthly daily targets (Mac 0.82+).
    public let quotaLimit: Double?
    public let quotaUnit: String?
    /// Mac 0.88+: an exhausted weekly limit disables this shorter allowance. Its usage is unknown, not zero.
    public let isBlockedByWeeklyLimit: Bool?

    public var remainingPercent: Double {
        max(0, 100 - self.usedPercent)
    }

    public init(
        id: String? = nil,
        label: String? = nil,
        usedPercent: Double,
        usageKnown: Bool = true,
        windowMinutes: Int?,
        period: SyncRateWindowPeriod? = nil,
        resetsAt: Date?,
        resetDescription: String?,
        nextRegenPercent: Double? = nil,
        isSyntheticPlaceholder: Bool = false,
        blockingQuota: SyncBlockingQuota? = nil,
        balanceDescription: String? = nil,
        quotaLimit: Double? = nil,
        quotaUnit: String? = nil,
        isBlockedByWeeklyLimit: Bool? = nil)
    {
        self.id = id
        self.label = label
        self.usedPercent = usedPercent
        self.usageKnown = usageKnown
        self.windowMinutes = windowMinutes
        self.period = period
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
        self.nextRegenPercent = nextRegenPercent
        self.isSyntheticPlaceholder = isSyntheticPlaceholder
        self.blockingQuota = blockingQuota
        self.balanceDescription = balanceDescription
        self.quotaLimit = quotaLimit.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.quotaUnit = quotaUnit
        self.isBlockedByWeeklyLimit = isBlockedByWeeklyLimit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id)
        self.label = try container.decodeIfPresent(String.self, forKey: .label)
        self.usedPercent = try container.decode(Double.self, forKey: .usedPercent)
        self.usageKnown = try container.decodeIfPresent(Bool.self, forKey: .usageKnown) ?? true
        self.windowMinutes = try container.decodeIfPresent(Int.self, forKey: .windowMinutes)
        let rawPeriod = try container.decodeIfPresent(String.self, forKey: .period)
        self.period = rawPeriod.flatMap(SyncRateWindowPeriod.init(rawValue:))
        self.resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        self.resetDescription = try container.decodeIfPresent(String.self, forKey: .resetDescription)
        self.nextRegenPercent = try container.decodeIfPresent(Double.self, forKey: .nextRegenPercent)
        self.isSyntheticPlaceholder =
            try container.decodeIfPresent(Bool.self, forKey: .isSyntheticPlaceholder) ?? false
        self.blockingQuota = try container.decodeIfPresent(SyncBlockingQuota.self, forKey: .blockingQuota)
        self.balanceDescription = try? container.decodeIfPresent(String.self, forKey: .balanceDescription)
        self.quotaLimit = (try? container.decodeIfPresent(Double.self, forKey: .quotaLimit))
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.quotaUnit = try? container.decodeIfPresent(String.self, forKey: .quotaUnit)
        self.isBlockedByWeeklyLimit = try? container.decodeIfPresent(Bool.self, forKey: .isBlockedByWeeklyLimit)
    }
}

/// A single day's cost/token data point for iCloud sync.
public struct SyncCostBreakdown: Codable, Sendable, Equatable {
    public let label: String
    public let costUSD: Double
    /// `true` when the cost was computed from a fallback pricing row
    /// (model name not in the local pricing table). `nil` for payloads
    /// from Mac builds before 0.23 — iOS treats nil as `false` (not
    /// estimated) so old data renders cleanly. See
    /// `Research/018-model-fallback-pricing.md` §6.
    public let isEstimated: Bool?
    /// Codex standard (non-priority) spend within this model/day, split out
    /// from `costUSD` (upstream v0.29.0 #1070). Optional — `nil` for
    /// non-Codex providers and for Mac builds before 0.29.0 that didn't
    /// split standard vs fast. Synthesized `Codable` decodes a missing key
    /// as `nil`, so old payloads stay wire-compatible. iOS renders the
    /// "Std / Fast" sub-line only when at least one split field is present.
    public let standardCostUSD: Double?
    /// Codex fast / priority-tier spend within this model/day.
    public let priorityCostUSD: Double?
    /// Codex standard-tier tokens for this model/day.
    public let standardTokens: Int?
    /// Codex fast / priority-tier tokens for this model/day.
    public let priorityTokens: Int?

    public init(
        label: String,
        costUSD: Double,
        isEstimated: Bool? = nil,
        standardCostUSD: Double? = nil,
        priorityCostUSD: Double? = nil,
        standardTokens: Int? = nil,
        priorityTokens: Int? = nil)
    {
        self.label = label
        self.costUSD = costUSD
        self.isEstimated = isEstimated
        self.standardCostUSD = standardCostUSD
        self.priorityCostUSD = priorityCostUSD
        self.standardTokens = standardTokens
        self.priorityTokens = priorityTokens
    }
}

/// A single day's cost/token data point for iCloud sync.
public struct SyncDailyPoint: Codable, Sendable, Equatable {
    public let dayKey: String
    public let costUSD: Double
    public let totalTokens: Int
    public let requestCount: Int?
    public let tokenCountIsKnown: Bool?
    public let modelBreakdowns: [SyncCostBreakdown]
    /// Observed model names, including token-only usage without a known price.
    public let modelsUsed: [String]?
    public let serviceBreakdowns: [SyncCostBreakdown]
    /// Day-level OR aggregate of `modelBreakdowns[*].isEstimated`. `nil`
    /// for payloads from Mac builds before 0.23 — iOS treats nil as
    /// `false` (not estimated). See `Research/018-model-fallback-pricing.md` §6.
    public let isEstimated: Bool?
    /// `true` when `costUSD == 0` is an authoritative zero; `false` when zero
    /// is only the wire placeholder for token usage whose cost is unknown.
    /// `nil` preserves the display behavior of payloads written before v0.54.
    public let costIsKnown: Bool?

    public init(
        dayKey: String,
        costUSD: Double,
        totalTokens: Int,
        modelBreakdowns: [SyncCostBreakdown] = [],
        serviceBreakdowns: [SyncCostBreakdown] = [],
        isEstimated: Bool? = nil,
        costIsKnown: Bool? = nil,
        requestCount: Int? = nil,
        tokenCountIsKnown: Bool? = nil,
        modelsUsed: [String]? = nil)
    {
        self.dayKey = dayKey
        self.costUSD = costUSD
        self.totalTokens = totalTokens
        self.requestCount = requestCount
        self.tokenCountIsKnown = tokenCountIsKnown
        self.modelBreakdowns = modelBreakdowns
        self.modelsUsed = modelsUsed
        self.serviceBreakdowns = serviceBreakdowns
        self.isEstimated = isEstimated
        self.costIsKnown = costIsKnown
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.dayKey = try container.decode(String.self, forKey: .dayKey)
        self.costUSD = try container.decode(Double.self, forKey: .costUSD)
        self.totalTokens = try container.decode(Int.self, forKey: .totalTokens)
        self.requestCount = try container.decodeIfPresent(Int.self, forKey: .requestCount)
        self.tokenCountIsKnown = try container.decodeIfPresent(Bool.self, forKey: .tokenCountIsKnown)
        self.modelsUsed = try container.decodeIfPresent([String].self, forKey: .modelsUsed)
        // `?? []` backward-compat fallback: Mac builds prior to 0.18 didn't
        // write `modelBreakdowns` / `serviceBreakdowns`. Those old payloads
        // must still decode — an iPhone reading them treats the day as "no
        // breakdown data" (empty arrays) rather than throwing. Removing the
        // fallback would crash the entire `SyncCostSummary.daily` decode and
        // lose every pre-0.18 user's history from the iPhone view.
        self.modelBreakdowns =
            try container.decodeIfPresent([SyncCostBreakdown].self, forKey: .modelBreakdowns) ?? []
        self.serviceBreakdowns =
            try container.decodeIfPresent([SyncCostBreakdown].self, forKey: .serviceBreakdowns) ?? []
        self.isEstimated = try container.decodeIfPresent(Bool.self, forKey: .isEstimated)
        self.costIsKnown = try container.decodeIfPresent(Bool.self, forKey: .costIsKnown)
    }
}

/// Display-safe provenance for a synced cost total. This mirrors the Mac
/// accounting model without exposing local paths, session IDs, or credentials.
public enum SyncCostProvenance: String, Codable, Sendable, Equatable {
    case listPriceEstimate
    case vendorMetered
    case mixed
    case sourceRecorded
    case unknown

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: rawValue) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }
}

/// Request/row coverage for the synced cost window. Optional on
/// `SyncCostSummary` so payloads from Macs before 0.53 decode unchanged.
public struct SyncCostCoverage: Codable, Sendable, Equatable {
    public let priced: Int
    public let unpriced: Int
    public let unmetered: Int
    public let estimated: Int

    public init(priced: Int, unpriced: Int, unmetered: Int, estimated: Int) {
        self.priced = max(0, priced)
        // Negative gap counters are malformed wire data. Normalizing them to
        // zero would erase the only evidence that a compact cost total may be
        // partial, so retain a conservative one-row gap sentinel instead.
        self.unpriced = unpriced < 0 ? 1 : unpriced
        self.unmetered = unmetered < 0 ? 1 : unmetered
        self.estimated = max(0, estimated)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            priced: container.decodeIfPresent(Int.self, forKey: .priced) ?? 0,
            unpriced: container.decodeIfPresent(Int.self, forKey: .unpriced) ?? 0,
            unmetered: container.decodeIfPresent(Int.self, forKey: .unmetered) ?? 0,
            estimated: container.decodeIfPresent(Int.self, forKey: .estimated) ?? 0)
    }

    public var total: Int {
        SyncCounterMath.saturatingSum([self.priced, self.unpriced, self.unmetered, self.estimated])
    }

    public var pricedOrEstimated: Int {
        SyncCounterMath.saturatingSum([self.priced, self.estimated])
    }
}

/// Token-class mix for the synced cost window. `nil` per field means the Mac
/// source did not establish that class; it must not be rendered as zero.
public struct SyncCostTokenMix: Codable, Sendable, Equatable {
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let cacheReadTokens: Int?
    public let cacheCreationTokens: Int?
    public let reasoningTokens: Int?

    public init(
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        cacheReadTokens: Int? = nil,
        cacheCreationTokens: Int? = nil,
        reasoningTokens: Int? = nil)
    {
        self.inputTokens = Self.nonnegative(inputTokens)
        self.outputTokens = Self.nonnegative(outputTokens)
        self.cacheReadTokens = Self.nonnegative(cacheReadTokens)
        self.cacheCreationTokens = Self.nonnegative(cacheCreationTokens)
        self.reasoningTokens = Self.nonnegative(reasoningTokens)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            inputTokens: container.decodeIfPresent(Int.self, forKey: .inputTokens),
            outputTokens: container.decodeIfPresent(Int.self, forKey: .outputTokens),
            cacheReadTokens: container.decodeIfPresent(Int.self, forKey: .cacheReadTokens),
            cacheCreationTokens: container.decodeIfPresent(Int.self, forKey: .cacheCreationTokens),
            reasoningTokens: container.decodeIfPresent(Int.self, forKey: .reasoningTokens))
    }

    public var hasAnyValue: Bool {
        self.inputTokens != nil || self.outputTokens != nil || self.cacheReadTokens != nil
            || self.cacheCreationTokens != nil || self.reasoningTokens != nil
    }

    private static func nonnegative(_ value: Int?) -> Int? {
        guard let value, value >= 0 else { return nil }
        return value
    }
}

/// Current reporting-period history carried alongside the legacy rolling
/// fields. Older iOS releases ignore this additive object; the encoded legacy
/// cost fields remain empty for non-rolling periods so they cannot add an
/// all-time total to a month-to-date total as if the windows matched.
public struct SyncCostPeriodSummary: Codable, Sendable, Equatable {
    public let costUSD: Double?
    public let tokens: Int?
    public let requests: Int?
    public let daily: [SyncDailyPoint]
    public let historyDays: Int?
    public let isEstimated: Bool?
    public let meteredCostUSD: Double?
    public let costProvenance: SyncCostProvenance?
    public let coverage: SyncCostCoverage?
    public let tokenMix: SyncCostTokenMix?
    public let historyCoverageIsEstablished: Bool?
    /// Whether multiple source summaries were shown to describe comparable
    /// windows. This remains separate from the legacy compatibility marker on
    /// `SyncCostSummary`, which old iOS readers use to warn about fields they
    /// cannot interpret.
    public let historyWindowIsComparable: Bool?

    public init(
        costUSD: Double?,
        tokens: Int?,
        requests: Int? = nil,
        daily: [SyncDailyPoint],
        historyDays: Int?,
        isEstimated: Bool? = nil,
        meteredCostUSD: Double? = nil,
        costProvenance: SyncCostProvenance? = nil,
        coverage: SyncCostCoverage? = nil,
        tokenMix: SyncCostTokenMix? = nil,
        historyCoverageIsEstablished: Bool? = nil,
        historyWindowIsComparable: Bool? = nil)
    {
        self.costUSD = costUSD
        self.tokens = tokens
        self.requests = requests
        self.daily = daily
        self.historyDays = historyDays
        self.isEstimated = isEstimated
        self.meteredCostUSD = meteredCostUSD
        self.costProvenance = costProvenance
        self.coverage = coverage
        self.tokenMix = tokenMix
        self.historyCoverageIsEstablished = historyCoverageIsEstablished
        self.historyWindowIsComparable = historyWindowIsComparable
    }
}

/// Aggregated cost/token summary for iCloud sync.
public struct SyncCostSummary: Codable, Sendable, Equatable {
    public let sessionCostUSD: Double?
    public let sessionTokens: Int?
    public let last30DaysCostUSD: Double?
    public let last30DaysTokens: Int?
    public let daily: [SyncDailyPoint]
    /// Summary-level OR aggregate of `daily[*].isEstimated`. `nil` for
    /// payloads from Mac builds before 0.23 — iOS treats nil as `false`
    /// (not estimated). See `Research/018-model-fallback-pricing.md` §6.
    public let isEstimated: Bool?
    /// Number of days the Mac's cost-history window covers (user-configurable
    /// 1–365, default 30). Drives the iOS cost-summary label so it reads
    /// "Last N days" instead of a hardcoded "30 Days" when the value may be a
    /// 7- or 365-day total (gap F). Optional — nil for pre-0.29 payloads; iOS
    /// treats nil as 30 (the historical default).
    public let historyDays: Int?
    /// The producer's selected cost window (`rolling:<days>`, `month-to-date`,
    /// or `all`). Optional so older Mac payloads keep the historical rolling
    /// window interpretation. This lives inside the existing opaque payload.
    public let reportingPeriod: String?
    /// iOS 1.10.0 / Mac 0.31.0 (025) — upstream #1163: request counts +
    /// currency for the shared cost cards. Optional; nil for pre-0.31
    /// payloads. iOS shows "N requests" + the right currency symbol.
    public let sessionRequests: Int?
    public let last30DaysRequests: Int?
    public let currencyCode: String?
    /// Provider-metered spend for the same history window, when the provider
    /// exposes it separately from API list-price estimates.
    public let meteredCostUSD: Double?
    /// How the window's cost was produced. Optional for pre-0.53 payloads.
    public let costProvenance: SyncCostProvenance?
    /// Row coverage for the cost total. Optional for pre-0.53 payloads.
    public let coverage: SyncCostCoverage?
    /// Input/output/cache/reasoning token mix. Optional for pre-0.53 payloads.
    public let tokenMix: SyncCostTokenMix?
    /// Timestamp of the independent cost snapshot that produced the summary.
    /// This intentionally differs from `ProviderUsageSnapshot.lastUpdated`,
    /// which belongs to the provider-usage refresh and can advance while a
    /// cached or still-scanning cost snapshot remains older.
    public let sourceUpdatedAt: Date?
    /// Producer-local calendar day containing `sourceUpdatedAt`.
    ///
    /// Carrying the day explicitly prevents an iPhone in another time zone
    /// from re-bucketing a Mac's cost snapshot onto a different day. Optional
    /// for older payloads, which retain the historical timestamp fallback.
    public let sourceDayKey: String?
    /// Producer-local calendar day represented by the session fallback fields.
    /// This can differ from `sourceDayKey` when a newer dashboard refresh adds
    /// dated service rows while the local token session remains older.
    public let sessionDayKey: String?
    /// IANA time-zone identifier used by the Mac to bucket `daily` rows and
    /// derive the producer day keys above. Carrying this explicitly keeps an
    /// iPhone from interpreting a UTC-pinned (or otherwise user-pinned) cost
    /// day using its own current time zone. Optional for legacy payloads.
    public let bucketTimeZoneIdentifier: String?
    /// Whether `sessionCostUSD` is authoritative for the local calendar day
    /// named by `sessionDayKey`. `false` rejects synthesized zeroes from
    /// incomplete scans; `nil` preserves legacy payload behavior.
    public let sessionCostIsKnown: Bool?
    /// `false` means the Mac is still scanning the configured history window.
    /// Optional for pre-0.53 payloads, where iOS preserves the old display.
    public let historyCoverageIsEstablished: Bool?
    /// `false` means a multi-Mac merge combined different historical window
    /// lengths. This qualifies window totals without making a fully scanned
    /// current-day row look incomplete. Single writers and older payloads use
    /// nil because no cross-writer comparison was performed.
    public let historyWindowIsComparable: Bool?
    /// Modern period-specific data for iOS releases that understand All and
    /// Month-to-date windows. Encoded legacy fields stay empty for these
    /// periods, while the in-memory Mac summary retains its complete values.
    public let reportingPeriodSummary: SyncCostPeriodSummary?

    public init(
        sessionCostUSD: Double?,
        sessionTokens: Int?,
        last30DaysCostUSD: Double?,
        last30DaysTokens: Int?,
        daily: [SyncDailyPoint],
        isEstimated: Bool? = nil,
        historyDays: Int? = nil,
        reportingPeriod: String? = nil,
        sessionRequests: Int? = nil,
        last30DaysRequests: Int? = nil,
        currencyCode: String? = nil,
        meteredCostUSD: Double? = nil,
        costProvenance: SyncCostProvenance? = nil,
        coverage: SyncCostCoverage? = nil,
        tokenMix: SyncCostTokenMix? = nil,
        sourceUpdatedAt: Date? = nil,
        sourceDayKey: String? = nil,
        sessionDayKey: String? = nil,
        bucketTimeZoneIdentifier: String? = nil,
        sessionCostIsKnown: Bool? = nil,
        historyCoverageIsEstablished: Bool? = nil,
        historyWindowIsComparable: Bool? = nil,
        reportingPeriodSummary: SyncCostPeriodSummary? = nil)
    {
        self.sessionCostUSD = sessionCostUSD
        self.sessionTokens = sessionTokens
        // Keep the full summary available to Mac views and local logic. The
        // encoder projects non-rolling periods into a legacy-safe wire shape.
        self.last30DaysCostUSD = last30DaysCostUSD
        self.last30DaysTokens = last30DaysTokens
        self.daily = daily
        self.isEstimated = isEstimated
        self.historyDays = historyDays
        self.reportingPeriod = reportingPeriod
        self.sessionRequests = sessionRequests
        self.last30DaysRequests = last30DaysRequests
        self.currencyCode = currencyCode
        self.meteredCostUSD = meteredCostUSD
        self.costProvenance = costProvenance
        self.coverage = coverage
        self.tokenMix = tokenMix
        self.sourceUpdatedAt = sourceUpdatedAt
        self.sourceDayKey = sourceDayKey
        self.sessionDayKey = sessionDayKey
        self.bucketTimeZoneIdentifier = bucketTimeZoneIdentifier
        self.sessionCostIsKnown = sessionCostIsKnown
        // Keep scan status intact for old readers: it can qualify Today as a
        // lower bound even when the legacy rolling-history fields are hidden.
        self.historyCoverageIsEstablished = historyCoverageIsEstablished
        self.historyWindowIsComparable = historyWindowIsComparable
        self.reportingPeriodSummary = reportingPeriodSummary
    }

    /// Optional opaque-payload envelope: old readers cannot mistake native
    /// session spend for USD; current readers restore the original amount and
    /// its known/unknown status without currency conversion.
    private struct NativeCurrencySession: Codable {
        let cost: Double?
        let costIsKnown: Bool?
    }

    private enum CodingKeys: String, CodingKey {
        case sessionCostUSD
        case sessionTokens
        case last30DaysCostUSD
        case last30DaysTokens
        case daily
        case isEstimated
        case historyDays
        case reportingPeriod
        case sessionRequests
        case last30DaysRequests
        case currencyCode
        case meteredCostUSD
        case costProvenance
        case coverage
        case tokenMix
        case sourceUpdatedAt
        case sourceDayKey
        case sessionDayKey
        case bucketTimeZoneIdentifier
        case sessionCostIsKnown
        case historyCoverageIsEstablished
        case historyWindowIsComparable
        case reportingPeriodSummary
        case nativeCurrencySession
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.currencyCode = try container.decodeIfPresent(String.self, forKey: .currencyCode)
        let nativeSession = try container.decodeIfPresent(NativeCurrencySession.self, forKey: .nativeCurrencySession)
        let isNativeCurrency = self.currencyCode.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != "USD"
        } ?? false
        if isNativeCurrency, let nativeSession {
            self.sessionCostUSD = nativeSession.cost
            self.sessionCostIsKnown = nativeSession.costIsKnown
        } else {
            self.sessionCostUSD = try container.decodeIfPresent(Double.self, forKey: .sessionCostUSD)
            self.sessionCostIsKnown = try container.decodeIfPresent(Bool.self, forKey: .sessionCostIsKnown)
        }
        self.sessionTokens = try container.decodeIfPresent(Int.self, forKey: .sessionTokens)
        self.last30DaysCostUSD = try container.decodeIfPresent(Double.self, forKey: .last30DaysCostUSD)
        self.last30DaysTokens = try container.decodeIfPresent(Int.self, forKey: .last30DaysTokens)
        self.daily = try container.decode([SyncDailyPoint].self, forKey: .daily)
        self.isEstimated = try container.decodeIfPresent(Bool.self, forKey: .isEstimated)
        self.historyDays = try container.decodeIfPresent(Int.self, forKey: .historyDays)
        self.reportingPeriod = try container.decodeIfPresent(String.self, forKey: .reportingPeriod)
        self.sessionRequests = try container.decodeIfPresent(Int.self, forKey: .sessionRequests)
        self.last30DaysRequests = try container.decodeIfPresent(Int.self, forKey: .last30DaysRequests)
        self.meteredCostUSD = try container.decodeIfPresent(Double.self, forKey: .meteredCostUSD)
        self.costProvenance = try container.decodeIfPresent(SyncCostProvenance.self, forKey: .costProvenance)
        self.coverage = try container.decodeIfPresent(SyncCostCoverage.self, forKey: .coverage)
        self.tokenMix = try container.decodeIfPresent(SyncCostTokenMix.self, forKey: .tokenMix)
        self.sourceUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .sourceUpdatedAt)
        self.sourceDayKey = try container.decodeIfPresent(String.self, forKey: .sourceDayKey)
        self.sessionDayKey = try container.decodeIfPresent(String.self, forKey: .sessionDayKey)
        self.bucketTimeZoneIdentifier = try container.decodeIfPresent(String.self, forKey: .bucketTimeZoneIdentifier)
        self.historyCoverageIsEstablished = try container.decodeIfPresent(
            Bool.self,
            forKey: .historyCoverageIsEstablished)
        self.historyWindowIsComparable = try container.decodeIfPresent(Bool.self, forKey: .historyWindowIsComparable)
        self.reportingPeriodSummary = try container.decodeIfPresent(
            SyncCostPeriodSummary.self,
            forKey: .reportingPeriodSummary)
    }

    public func encode(to encoder: Encoder) throws {
        let nativeCurrencyCannotEnterLegacyUSDTotals = self.currencyCode.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != "USD"
        } ?? false
        let wireHistory = self.reportingPeriodSummary ?? (nativeCurrencyCannotEnterLegacyUSDTotals
            ? SyncCostPeriodSummary(
                costUSD: self.last30DaysCostUSD,
                tokens: self.last30DaysTokens,
                requests: self.last30DaysRequests,
                daily: self.daily,
                historyDays: self.historyDays,
                isEstimated: self.isEstimated,
                meteredCostUSD: self.meteredCostUSD,
                costProvenance: self.costProvenance,
                coverage: self.coverage,
                tokenMix: self.tokenMix,
                historyCoverageIsEstablished: self.historyCoverageIsEstablished,
                historyWindowIsComparable: self.historyWindowIsComparable)
            : nil)
        let suppressLegacyHistory = wireHistory != nil &&
            (!Self.hasLegacyRollingHistoryShape(self.reportingPeriod) || nativeCurrencyCannotEnterLegacyUSDTotals)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(
            nativeCurrencyCannotEnterLegacyUSDTotals ? nil : self.sessionCostUSD,
            forKey: .sessionCostUSD)
        if nativeCurrencyCannotEnterLegacyUSDTotals {
            try container.encode(
                NativeCurrencySession(cost: self.sessionCostUSD, costIsKnown: self.sessionCostIsKnown),
                forKey: .nativeCurrencySession)
        }
        try container.encodeIfPresent(self.sessionTokens, forKey: .sessionTokens)
        try container.encodeIfPresent(
            suppressLegacyHistory ? nil : self.last30DaysCostUSD,
            forKey: .last30DaysCostUSD)
        try container.encodeIfPresent(
            suppressLegacyHistory ? nil : self.last30DaysTokens,
            forKey: .last30DaysTokens)
        try container.encode(suppressLegacyHistory ? [] : self.daily, forKey: .daily)
        try container.encodeIfPresent(suppressLegacyHistory ? nil : self.isEstimated, forKey: .isEstimated)
        try container.encodeIfPresent(suppressLegacyHistory ? nil : self.historyDays, forKey: .historyDays)
        try container.encodeIfPresent(self.reportingPeriod, forKey: .reportingPeriod)
        try container.encodeIfPresent(self.sessionRequests, forKey: .sessionRequests)
        try container.encodeIfPresent(
            suppressLegacyHistory ? nil : self.last30DaysRequests,
            forKey: .last30DaysRequests)
        try container.encodeIfPresent(self.currencyCode, forKey: .currencyCode)
        try container.encodeIfPresent(suppressLegacyHistory ? nil : self.meteredCostUSD, forKey: .meteredCostUSD)
        try container.encodeIfPresent(suppressLegacyHistory ? nil : self.costProvenance, forKey: .costProvenance)
        try container.encodeIfPresent(suppressLegacyHistory ? nil : self.coverage, forKey: .coverage)
        try container.encodeIfPresent(suppressLegacyHistory ? nil : self.tokenMix, forKey: .tokenMix)
        try container.encodeIfPresent(self.sourceUpdatedAt, forKey: .sourceUpdatedAt)
        try container.encodeIfPresent(self.sourceDayKey, forKey: .sourceDayKey)
        try container.encodeIfPresent(self.sessionDayKey, forKey: .sessionDayKey)
        try container.encodeIfPresent(self.bucketTimeZoneIdentifier, forKey: .bucketTimeZoneIdentifier)
        try container.encodeIfPresent(
            nativeCurrencyCannotEnterLegacyUSDTotals ? false : self.sessionCostIsKnown,
            forKey: .sessionCostIsKnown)
        try container.encodeIfPresent(self.historyCoverageIsEstablished, forKey: .historyCoverageIsEstablished)
        try container.encodeIfPresent(
            suppressLegacyHistory ? false : self.historyWindowIsComparable,
            forKey: .historyWindowIsComparable)
        try container.encodeIfPresent(wireHistory, forKey: .reportingPeriodSummary)
    }

    private static func hasLegacyRollingHistoryShape(_ reportingPeriod: String?) -> Bool {
        guard let reportingPeriod, reportingPeriod.hasPrefix("rolling:"),
              let days = Int(reportingPeriod.dropFirst("rolling:".count))
        else {
            return false
        }
        return (1...365).contains(days)
    }

    /// Current reporting-window value. On 2.3+ this prefers the explicit
    /// period summary; legacy rolling writers continue to use the old fields.
    public var reportingPeriodCostUSD: Double? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.last30DaysCostUSD
        }
        return reportingPeriodSummary.costUSD
    }

    public var reportingPeriodTokens: Int? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.last30DaysTokens
        }
        return reportingPeriodSummary.tokens
    }

    public var reportingPeriodRequests: Int? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.last30DaysRequests
        }
        return reportingPeriodSummary.requests
    }

    public var reportingPeriodDaily: [SyncDailyPoint] {
        self.reportingPeriodSummary?.daily ?? self.daily
    }

    public var reportingPeriodHistoryDays: Int? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.historyDays
        }
        return reportingPeriodSummary.historyDays
    }

    public var reportingPeriodIsEstimated: Bool? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.isEstimated
        }
        return reportingPeriodSummary.isEstimated
    }

    public var reportingPeriodMeteredCostUSD: Double? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.meteredCostUSD
        }
        return reportingPeriodSummary.meteredCostUSD
    }

    public var reportingPeriodCostProvenance: SyncCostProvenance? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.costProvenance
        }
        return reportingPeriodSummary.costProvenance
    }

    public var reportingPeriodCoverage: SyncCostCoverage? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.coverage
        }
        return reportingPeriodSummary.coverage
    }

    public var reportingPeriodTokenMix: SyncCostTokenMix? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.tokenMix
        }
        return reportingPeriodSummary.tokenMix
    }

    public var reportingPeriodHistoryCoverageIsEstablished: Bool? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.historyCoverageIsEstablished
        }
        return reportingPeriodSummary.historyCoverageIsEstablished
    }

    public var reportingPeriodHistoryWindowIsComparable: Bool? {
        guard let reportingPeriodSummary = self.reportingPeriodSummary else {
            return self.historyWindowIsComparable
        }
        return reportingPeriodSummary.historyWindowIsComparable
    }

    /// True when a modern writer explicitly reports that the history-window
    /// amount is only a lower bound. Legacy payloads keep their historical
    /// behavior because all of these additive fields decode as `nil`.
    public var hasIncompleteHistoricalCostCoverage: Bool {
        self.hasIncompleteHistoricalCostCoverage(at: Date())
    }

    /// Reference-date form used by widgets, previews, tests, and any consumer
    /// that already captured a single evaluation instant. Reusing that instant
    /// keeps Today and history freshness on the same producer calendar day.
    public func hasIncompleteHistoricalCostCoverage(at referenceDate: Date) -> Bool {
        let currentDayKey = self.costDayKey(for: referenceDate)
        return self.reportingPeriodHistoryCoverageIsEstablished == false ||
            self.reportingPeriodHistoryWindowIsComparable == false ||
            self.hasInvalidBucketTimeZoneIdentifier ||
            self.sourceDayKey.map { $0 != currentDayKey } == true ||
            (self.sourceDayKey == nil && self.sourceUpdatedAt.map {
                self.costDayKey(for: $0) != currentDayKey
            } == true) ||
            self.reportingPeriodDaily.contains(where: { $0.costIsKnown == false }) ||
            (self.reportingPeriodCoverage.map { $0.unpriced > 0 || $0.unmetered > 0 } ?? false)
    }

    /// Compact surfaces have no room for a coverage qualifier, so they must
    /// suppress partial history totals instead of presenting them as complete.
    public var completeHistoryCostUSD: Double? {
        self.completeHistoryCostUSD(at: Date())
    }

    /// Reference-date form paired with
    /// `hasIncompleteHistoricalCostCoverage(at:)`.
    public func completeHistoryCostUSD(at referenceDate: Date) -> Double? {
        self.hasIncompleteHistoricalCostCoverage(at: referenceDate) ? nil : self.reportingPeriodCostUSD
    }

    /// A cost value that is safe to place under a fixed "30 Days" label.
    /// Period-aware writers may report all-time or month-to-date totals in
    /// `reportingPeriodCostUSD`; those values must not be projected as a
    /// rolling 30-day amount. Legacy payloads without a reporting-period
    /// summary retain their historical `last30DaysCostUSD` semantics.
    public func completeThirtyDayHistoryCostUSD(at referenceDate: Date) -> Double? {
        let isThirtyDayPeriod = self.reportingPeriod == "rolling:30" ||
            (self.reportingPeriod == nil && self.reportingPeriodSummary == nil)
        guard isThirtyDayPeriod else { return nil }
        return self.completeHistoryCostUSD(at: referenceDate)
    }

    /// Formats a timestamp in the producer's configured cost-bucket calendar.
    /// Legacy payloads have no identifier and retain the historical reader-
    /// local behavior. An invalid non-nil identifier is treated as incomplete
    /// by `hasIncompleteHistoricalCostCoverage` and only falls back here so
    /// rendering remains deterministic instead of crashing.
    public func costDayKey(for date: Date) -> String {
        Self.dayKey(for: date, timeZone: self.bucketTimeZone)
    }

    public var hasInvalidBucketTimeZoneIdentifier: Bool {
        guard let identifier = self.bucketTimeZoneIdentifier else { return false }
        return TimeZone(identifier: identifier) == nil
    }

    private var bucketTimeZone: TimeZone {
        self.bucketTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current
    }

    private static func dayKey(for date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

/// Provider budget/spend snapshot for iCloud sync.
public struct SyncBudgetSnapshot: Codable, Sendable, Equatable {
    public let usedAmount: Double
    public let limitAmount: Double
    public let currencyCode: String
    public let period: String?
    public let resetsAt: Date?
    /// Budget measurement time, independent of usage-window or purchased-balance refreshes.
    public let observedAt: Date?

    public init(
        usedAmount: Double,
        limitAmount: Double,
        currencyCode: String,
        period: String?,
        resetsAt: Date?,
        observedAt: Date? = nil)
    {
        self.usedAmount = usedAmount
        self.limitAmount = limitAmount
        self.currencyCode = currencyCode
        self.period = period
        self.resetsAt = resetsAt
        self.observedAt = observedAt
    }
}

/// A single data point in the subscription utilization history.
public struct SyncUtilizationEntry: Codable, Sendable, Equatable {
    public let capturedAt: Date
    public let usedPercent: Double
    public let resetsAt: Date?

    public init(capturedAt: Date, usedPercent: Double, resetsAt: Date?) {
        self.capturedAt = capturedAt
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

/// A named series of utilization history entries (e.g. "session", "weekly", "opus").
public struct SyncUtilizationSeries: Codable, Sendable, Equatable {
    public let name: String
    public let windowMinutes: Int
    public let entries: [SyncUtilizationEntry]

    public init(name: String, windowMinutes: Int, entries: [SyncUtilizationEntry]) {
        self.name = name
        self.windowMinutes = windowMinutes
        self.entries = entries
    }
}

/// Perplexity-specific credit breakdown for iOS detail rendering.
///
/// Perplexity's backend exposes three distinct credit pools that the generic
/// `SyncRateWindow` list can't faithfully represent:
///   - `recurring` — monthly Pro/Max plan entitlement
///   - `promo`     — bonus / time-limited credits (may expire)
///   - `purchased` — on-demand top-ups (no expiration)
///
/// All fields Optional so a free-tier account (no recurring), an old Mac
/// payload (pre-0.20.3, key absent entirely), and future pool additions all
/// degrade silently. Amounts are in **cents** — the raw unit upstream
/// `PerplexityUsageSnapshot` uses — iOS formats for display.
public struct SyncPerplexityCreditSummary: Codable, Sendable, Equatable {
    public let recurringTotalCents: Double?
    public let recurringUsedCents: Double?
    public let promoTotalCents: Double?
    public let promoUsedCents: Double?
    public let promoExpiresAt: Date?
    public let purchasedTotalCents: Double?
    public let purchasedUsedCents: Double?
    /// Next recurring renewal (nil on free tier or when Mac hasn't parsed it).
    public let renewalAt: Date?
    /// `"Pro"` / `"Max"` / `nil` — inferred upstream from recurring quota.
    public let planName: String?
    /// Passthrough of `response.balance_cents`; rarely displayed, kept for parity.
    public let balanceCents: Double?

    public init(
        recurringTotalCents: Double? = nil,
        recurringUsedCents: Double? = nil,
        promoTotalCents: Double? = nil,
        promoUsedCents: Double? = nil,
        promoExpiresAt: Date? = nil,
        purchasedTotalCents: Double? = nil,
        purchasedUsedCents: Double? = nil,
        renewalAt: Date? = nil,
        planName: String? = nil,
        balanceCents: Double? = nil)
    {
        self.recurringTotalCents = recurringTotalCents
        self.recurringUsedCents = recurringUsedCents
        self.promoTotalCents = promoTotalCents
        self.promoUsedCents = promoUsedCents
        self.promoExpiresAt = promoExpiresAt
        self.purchasedTotalCents = purchasedTotalCents
        self.purchasedUsedCents = purchasedUsedCents
        self.renewalAt = renewalAt
        self.planName = planName
        self.balanceCents = balanceCents
    }
}

/// Shared-owned mirror of CodexBarCore's provider detail wire. Keeping this
/// model in Shared lets iOS decode first-party and custom-plugin details
/// without linking the Mac provider runtime.
public struct SyncProviderDetailSection: Codable, Sendable, Equatable {
    public static let maximumSectionsPerSnapshot = 8
    public static let maximumRowsPerSection = 24
    public static let maximumPointsPerChart = 120
    public static let maximumStringLength = 120

    public struct Row: Codable, Sendable, Equatable {
        public enum Severity: String, Codable, Sendable {
            case normal, warning, critical
        }

        /// Numeric ratio behind a row (Mac 0.72+). Invalid values are dropped on decode so
        /// an otherwise valid row still reaches older and newer readers.
        public struct Progress: Codable, Sendable, Equatable {
            public let used: Double
            public let total: Double
            /// Expected consumption in the same units, optional for old readers and unknown pace.
            public let expectedUsed: Double?

            public init?(used: Double, total: Double, expectedUsed: Double? = nil) {
                guard used.isFinite, total.isFinite, total > 0 else { return nil }
                self.used = used
                self.total = total
                self.expectedUsed = expectedUsed.flatMap {
                    $0.isFinite && (0...total).contains($0) ? $0 : nil
                }
            }

            private enum CodingKeys: String, CodingKey {
                case used
                case total
                case expectedUsed
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                let used = try container.decode(Double.self, forKey: .used)
                let total = try container.decode(Double.self, forKey: .total)
                let expectedUsed = try? container.decodeIfPresent(Double.self, forKey: .expectedUsed)
                guard let progress = Self(used: used, total: total, expectedUsed: expectedUsed) else {
                    throw SyncProviderDetailValidationError("row.progress must be finite with a positive total")
                }
                self = progress
            }
        }

        /// Optional stable identifier for rows a reader must find again (Mac 0.72+).
        public let id: String?
        public let label: String
        public let value: String
        public let secondaryValue: String?
        public let severity: Severity?
        public let progress: Progress?
        /// Numeric usage behind the row when known (Mac 0.72+), independent of `progress`.
        public let usageValue: Double?
        public let expiresAt: Date?

        public init(
            id: String? = nil,
            label: String,
            value: String,
            secondaryValue: String? = nil,
            progress: Progress? = nil,
            severity: Severity? = nil,
            usageValue: Double? = nil,
            expiresAt: Date? = nil)
        {
            self.id = id
            self.label = label
            self.value = value
            self.secondaryValue = secondaryValue
            self.severity = severity
            self.progress = progress
            self.usageValue = usageValue.flatMap { $0.isFinite ? $0 : nil }
            self.expiresAt = expiresAt.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil }
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case label
            case value
            case secondaryValue
            case severity
            case progress
            case usageValue
            case expiresAt
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.label = try SyncProviderDetailSection.requiredString(
                container.decode(String.self, forKey: .label),
                path: "row.label")
            self.value = try SyncProviderDetailSection.requiredString(
                container.decode(String.self, forKey: .value),
                path: "row.value")
            self.secondaryValue = try SyncProviderDetailSection.optionalString(
                container.decodeIfPresent(String.self, forKey: .secondaryValue),
                path: "row.secondaryValue")
            // Additive metadata must never make a readable row undecodable.
            self.id = (try? container.decodeIfPresent(String.self, forKey: .id)).flatMap {
                try? SyncProviderDetailSection.optionalString($0, path: "row.id")
            }
            self.severity = (try? container.decodeIfPresent(String.self, forKey: .severity))
                .flatMap(Severity.init(rawValue:))
            self.progress = try? container.decodeIfPresent(Progress.self, forKey: .progress)
            self.usageValue = (try? container.decodeIfPresent(Double.self, forKey: .usageValue))
                .flatMap { $0.isFinite ? $0 : nil }
            self.expiresAt = (try? container.decodeIfPresent(Date.self, forKey: .expiresAt))
                .flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil }
        }
    }

    public struct Chart: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable, Equatable {
            case bars
            case line
        }

        public struct Point: Codable, Sendable, Equatable {
            public let label: String
            public let value: Double

            public init(label: String, value: Double) {
                self.label = label
                self.value = value
            }

            private enum CodingKeys: String, CodingKey {
                case label
                case value
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                self.label = try SyncProviderDetailSection.requiredString(
                    container.decode(String.self, forKey: .label),
                    path: "chart.point.label")
                let value = try container.decode(Double.self, forKey: .value)
                guard value.isFinite else {
                    throw SyncProviderDetailValidationError("chart.point.value must be finite")
                }
                self.value = value
            }
        }

        public let kind: Kind
        public let title: String?
        public let unit: String?
        public let points: [Point]

        public init(kind: Kind, title: String? = nil, unit: String? = nil, points: [Point]) {
            self.kind = kind
            self.title = title
            self.unit = unit
            self.points = points
        }

        private enum CodingKeys: String, CodingKey {
            case kind
            case title
            case unit
            case points
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.points) else {
                throw SyncProviderDetailValidationError("chart.points is required")
            }
            self.kind = try container.decode(Kind.self, forKey: .kind)
            self.title = try SyncProviderDetailSection.optionalString(
                container.decodeIfPresent(String.self, forKey: .title),
                path: "chart.title")
            self.unit = try SyncProviderDetailSection.optionalString(
                container.decodeIfPresent(String.self, forKey: .unit),
                path: "chart.unit")
            self.points = try container.decodeLossyBoundedArray(
                Point.self,
                forKey: .points,
                maximumCount: SyncProviderDetailSection.maximumPointsPerChart)
        }
    }

    public let title: String?
    public let rows: [Row]
    public let chart: Chart?

    public init(title: String? = nil, rows: [Row] = [], chart: Chart? = nil) {
        self.title = title
        self.rows = rows
        self.chart = chart
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case rows
        case chart
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.rows) else {
            throw SyncProviderDetailValidationError("section.rows is required")
        }
        self.title = try Self.optionalString(
            container.decodeIfPresent(String.self, forKey: .title),
            path: "section.title")
        self.rows = try container.decodeLossyBoundedArray(
            Row.self,
            forKey: .rows,
            maximumCount: Self.maximumRowsPerSection)

        if container.contains(.chart), try !container.decodeNil(forKey: .chart) {
            self.chart = try? container.decode(Chart.self, forKey: .chart)
        } else {
            self.chart = nil
        }
    }

    private static func requiredString(_ rawValue: String, path: String) throws -> String {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw SyncProviderDetailValidationError("\(path) must not be empty")
        }
        guard value.count <= Self.maximumStringLength else {
            throw SyncProviderDetailValidationError(
                "\(path) exceeds \(Self.maximumStringLength) characters")
        }
        return value
    }

    private static func optionalString(_ rawValue: String?, path: String) throws -> String? {
        guard let rawValue else { return nil }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= Self.maximumStringLength else {
            throw SyncProviderDetailValidationError(
                "\(path) exceeds \(Self.maximumStringLength) characters")
        }
        return value.isEmpty ? nil : value
    }
}

private struct SyncProviderDetailValidationError: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// Decodes one unkeyed element without propagating that element's failure to
/// its siblings. The outer unkeyed container still advances exactly once.
private struct LossyDecodedElement<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) {
        self.value = try? Value(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// Reads at most `maximumCount` raw entries and drops malformed entries
    /// inside that bounded prefix. Capping raw entries (rather than only valid
    /// results) also bounds work for adversarial CloudKit payloads.
    fileprivate func decodeLossyBoundedArray<Value: Decodable>(
        _ type: Value.Type,
        forKey key: Key,
        maximumCount: Int) throws -> [Value]
    {
        guard self.contains(key), try !self.decodeNil(forKey: key) else { return [] }
        var container = try self.nestedUnkeyedContainer(forKey: key)
        var values: [Value] = []
        var inspectedCount = 0
        while !container.isAtEnd, inspectedCount < maximumCount {
            let decoded = try container.decode(LossyDecodedElement<Value>.self)
            if let value = decoded.value {
                values.append(value)
            }
            inspectedCount += 1
        }
        return values
    }
}

/// iPhone-local explanation of a merged provider card: which Mac supplied the shown observation and
/// which Macs reported newer refresh failures. Computed by the iOS merger; Macs never publish it.
/// Non-error explanations a Mac publishes in `statusMessage`. The iPhone recognizes these exact
/// strings and shows a localized sentence instead of the English wire text.
public enum SyncStatusNote {
    public static let limitsUnavailable = "Usage limits are not available for this account on this Mac."
}

public struct SyncProviderSourceReport: Codable, Sendable, Equatable {
    public struct Failure: Codable, Sendable, Equatable {
        public let deviceID: String
        public let deviceName: String
        public let reportedAt: Date
        public let message: String?
        /// When the failing Mac last synced at all; a Mac that stopped syncing is no longer reported.
        public let deviceSyncedAt: Date?
        /// False for a Mac that explained why it has no data without failing; nil means an error.
        public let isError: Bool?

        public init(
            deviceID: String,
            deviceName: String,
            reportedAt: Date,
            message: String?,
            deviceSyncedAt: Date? = nil,
            isError: Bool? = nil)
        {
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.reportedAt = reportedAt
            self.message = message
            self.deviceSyncedAt = deviceSyncedAt
            self.isError = isError
        }
    }

    /// Nil when no Mac has an observation for this account (every contribution failed).
    public let sourceDeviceID: String?
    public let sourceDeviceName: String?
    public let sourceCapturedAt: Date?
    /// Failures reported after the shown observation was captured (all failures when none exists), newest first.
    public let failures: [Failure]
    /// Number of distinct Macs that contributed an entry to this card.
    public let deviceCount: Int
    /// Identities of identity-less failures folded into this card, so local cost history recorded
    /// under them still belongs to this card.
    public let absorbedAccountIdentities: [String]

    public var allFailed: Bool {
        self.sourceDeviceID == nil
    }

    public init(
        sourceDeviceID: String?,
        sourceDeviceName: String?,
        sourceCapturedAt: Date?,
        failures: [Failure],
        deviceCount: Int,
        absorbedAccountIdentities: [String] = [])
    {
        self.sourceDeviceID = sourceDeviceID
        self.sourceDeviceName = sourceDeviceName
        self.sourceCapturedAt = sourceCapturedAt
        self.failures = failures
        self.deviceCount = deviceCount
        self.absorbedAccountIdentities = absorbedAccountIdentities
    }
}

/// A single provider's usage snapshot for iCloud sync.
public struct ProviderUsageSnapshot: Codable, Sendable, Equatable {
    /// Stable pseudo-account used only to transport provider-level OpenRouter
    /// Management Activity spend. It must not inherit the currently selected
    /// ordinary API-key account.
    public static let openRouterManagementCostRecordKey = "management-activity"

    public let providerID: String
    public var providerName: String

    /// Names an older Mac release used for a provider that upstream has since renamed,
    /// keyed by provider ID. Only these exact names are replaced; current names pass through.
    private static let legacyProviderNames: [String: (old: String, current: String)] = [
        "cursor": (old: "Cursor", current: "Grok Build"),
    ]

    /// Shows a renamed provider under its current name when an older Mac (or a saved widget
    /// selection) still uses the old one. A decoration after the base name (" (…)" or " · …")
    /// is kept. The wire payload and provider ID stay unchanged.
    public static func currentProviderName(providerID: String?, providerName: String) -> String {
        guard let providerID, let alias = self.legacyProviderNames[providerID] else { return providerName }
        let rest = providerName.dropFirst(alias.old.count)
        guard providerName.hasPrefix(alias.old), rest.isEmpty || rest.hasPrefix(" (") || rest.hasPrefix(" · ")
        else { return providerName }
        return alias.current + rest
    }

    public let primary: SyncRateWindow?
    public let secondary: SyncRateWindow?
    /// Dynamic list of all rate windows (replaces primary/secondary when present).
    public let rateWindows: [SyncRateWindow]
    public let accountEmail: String?
    public let loginMethod: String?
    /// Optional provider workspace/organization label. Added in iOS 1.20.0;
    /// old payloads decode as nil and old clients ignore the key.
    public let accountOrganization: String?
    public let statusMessage: String?
    public let isError: Bool
    public let lastUpdated: Date
    public let costSummary: SyncCostSummary?
    /// Authoritative tombstone for a previously published cost summary on
    /// this exact device/provider/account envelope. This is used when a
    /// machine-wide cost source moves between token accounts: new clients
    /// delete the old account's ledger rows, while old clients ignore this
    /// additive optional key.
    public let costSummaryCleared: Bool?
    public let budget: SyncBudgetSnapshot?
    /// Optional subscription lifecycle metadata surfaced by providers such as
    /// MiniMax. Additive only: old Mac payloads decode as nil, old iOS clients
    /// ignore the keys, and cross-version merges use latestNonNil semantics.
    public let subscriptionExpiresAt: Date?
    public let subscriptionRenewsAt: Date?
    /// Calendar-date-only subscription lifecycle (`yyyy-MM-dd`, no time zone), e.g. Claude billing dates.
    /// Mac 0.74.1.1+ publishes a date-only value here instead of the instant fields, so every reader
    /// shows the same day in any time zone; older iOS clients ignore these keys. Malformed values decode as nil.
    public let subscriptionExpiresOn: String?
    public let subscriptionRenewsOn: String?
    /// Subscription utilization history (session/weekly/opus) for chart display.
    public let utilizationHistory: [SyncUtilizationSeries]?
    /// Perplexity-specific structured credit breakdown. Populated only when
    /// `providerID == "perplexity"` and Mac ≥ 0.20.3. Nil for all other
    /// providers and for older Mac clients — iOS falls back to the generic
    /// `rateWindows` rendering in that case.
    public let perplexityCredits: SyncPerplexityCreditSummary?
    /// Generic first-party or plugin-defined detail sections from Mac v0.48+.
    public let details: [SyncProviderDetailSection]
    public let providerIconMonogram: String?
    public let providerIconTintHex: String?
    /// iPhone-local merge explanation; never published by a Mac and nil on per-device snapshots.
    /// Decoded tolerantly so a locally encoded merged snapshot round-trips; the merger recomputes it.
    public var sourceReport: SyncProviderSourceReport?

    /// Mac-side stable identifiers for the logical account this snapshot
    /// represents. iOS uses these as grouping evidence: any two snapshots
    /// that share at least one identifier in this list merge into one card.
    ///
    /// Format: `{providerID}:{scheme}:{value}` — e.g.
    /// `"codex:account:org-abc123"`, `"codex:email:user@example.com"`,
    /// `"claude:oauth-sub:xyz789"`. The `providerID` prefix prevents
    /// cross-provider false merges. The `scheme` is informational —
    /// iOS doesn't parse it, only compares strings.
    ///
    /// **Mac rule (additive only):** new schemes are appended to the
    /// list while legacy schemes stay in place for ≥3 minor releases.
    /// Removing an identifier scheme requires a documented deprecation
    /// cycle. See `Research/019-account-identity-multi-version-merge.md`
    /// §6.
    ///
    /// **`nil`** (decode default for old Mac payloads, e.g. ≤ 0.20.3) →
    /// iOS falls back to the legacy provider/email identity rules. A nil
    /// email therefore shares the provider's legacy anonymous bucket across
    /// Macs. New accountless providers that must remain device-scoped (for
    /// example Wayfinder) must emit an explicit device identity.
    ///
    /// **`[]`** (empty array) → treated identically to nil. Mac wrote
    /// the field but couldn't compute any identifier (transient signin
    /// state). Avoids grouping all anonymous snapshots together.
    public let accountIdentities: [String]?

    /// iOS 1.6.0 / Mac 0.25.2 — per-provider quota warning configuration
    /// resolved by Mac's settings layer (`SettingsStore.quotaWarningEnabled`
    /// + `resolvedQuotaWarningThresholds`). iOS reads this to render
    /// warning marker ticks on the usage bar (UsageCardView).
    ///
    /// `nil` when the snapshot came from a Mac pre-0.25.2 (field didn't
    /// exist) or when the providerID didn't resolve to a known
    /// `UsageProvider` case on Mac side (mock fallbacks, future
    /// providers). iOS falls back to `SyncQuotaWarningConfig.macDefaults`
    /// `[50, 20]` for visual rendering. See Research/020 §R7.4.
    ///
    /// Wire-compatible: optional + `decodeIfPresent`. Pre-1.6.0 iOS
    /// ignores the new field; old Mac doesn't emit it.
    public let quotaWarnings: SyncQuotaWarningConfig?

    // MARK: - iOS 1.7.0 / Mac 0.26.2 — v0.26 envelope extensions

    //
    // All six fields are optional + `decodeIfPresent` so pre-1.7.0 iOS
    // clients (and the inverse — Mac builds that don't have the upstream
    // data yet) keep decoding payloads without errors. The wire schema
    // version is intentionally NOT bumped (`providerPayloadVersion`
    // stays at 1) because additive optional fields don't require a
    // forced rewrite cycle. See `Research/020-multi-account-comprehensive.md`
    // §wire-extension protocol and `Shared/iCloud/CloudConstants.swift`.

    /// OpenAI Admin API usage dashboard (Today / 7d / 30d summaries +
    /// 30-day daily breakdown + top models / line items). Populated
    /// only on the `openai` provider snapshot when Mac has Admin API
    /// access. iOS surfaces this as the "OpenAI API Dashboard" section.
    public let openAIAPIDashboard: SyncOpenAIAPIDashboard?

    /// z.ai per-model hourly token usage. Populated only on the `zai`
    /// provider snapshot when Mac has at least one model_usage data
    /// point in the active window. iOS renders this as a stacked
    /// hourly bar chart.
    public let zaiHourlyUsage: SyncZaiHourlyUsage?

    /// Kiro plan + credit + bonus balance. Populated only on the
    /// `kiro` provider snapshot. iOS renders this as a Perplexity-style
    /// dedicated credits card with plan tag + bonus countdown.
    public let kiroCredits: SyncKiroCredits?

    /// AWS Bedrock monthly spend + budget. Populated only on the
    /// `bedrock` provider snapshot (NEW provider in v0.26.0). iOS
    /// renders this as a cost-forward card with budget progress + region.
    public let bedrockCost: SyncBedrockCost?

    /// Moonshot / Kimi API account balance. Populated only on the
    /// `moonshot` provider snapshot (NEW provider in v0.26.0). iOS
    /// renders this as a simple balance + region card.
    public let moonshotBalance: SyncMoonshotBalance?

    /// OAuth multi-account list + active index. Populated today only
    /// on the `antigravity` provider snapshot when more than one Google
    /// account is wired. iOS renders this as an account switcher
    /// affordance below the usage card.
    public let antigravityAccounts: SyncMultiAccountList?

    // MARK: - iOS 1.8.0 / Mac 0.27.0 — v0.27 envelope extensions

    //
    // All five fields are optional + `decodeIfPresent` so pre-1.8.0
    // iOS clients keep decoding payloads without errors. Wire schema
    // version is intentionally NOT bumped — additive optional fields
    // do not require a forced rewrite cycle.

    /// Grok (xAI) monthly billing summary. Populated only on the
    /// `grok` provider snapshot when Mac has Grok CLI billing or
    /// grok.com web-billing access. iOS renders this as a dedicated
    /// monthly cost card with planTier badge.
    public let grokBilling: SyncGrokBilling?

    /// ElevenLabs character credits + voice slot state. Populated
    /// only on the `elevenlabs` provider snapshot. iOS renders this
    /// as a character-credits primary row plus optional voice-slot
    /// secondary rows when slot data is present.
    public let elevenLabsCredits: SyncElevenLabsCredits?

    /// Deepgram speech / agent / TTS usage breakdown for the active
    /// project. Populated only on the `deepgram` provider snapshot.
    /// iOS renders the speech+agent split, request count, and
    /// optional TTS character count.
    public let deepgramUsage: SyncDeepgramUsage?

    /// GroqCloud Enterprise Prometheus rate metrics (requests / min,
    /// tokens / min, cache hit %). Populated only on the `groq`
    /// provider snapshot when Mac has an Enterprise key. iOS
    /// renders these as live-rate badges; for non-Enterprise keys
    /// the field stays nil and iOS falls back to the generic card.
    public let groqMetrics: SyncGroqMetrics?

    /// LLM Proxy meta-provider aggregate: provider / credential
    /// counts, lowest remaining quota %, and top-3 upstream
    /// breakdown. Populated only on the `llmproxy` provider
    /// snapshot. iOS renders the per-upstream breakdown as a
    /// stacked list under the primary "X% used" badge.
    public let llmProxyStats: SyncLLMProxyStats?

    // MARK: - iOS 1.8.0 build 134 / Mac 0.27.0 — existing-provider extensions

    //
    // Added after the initial 1.8.0 ship to bring v0.27.0 parity for
    // Anthropic Admin API, Enterprise spend-limit, MiniMax 30-day
    // billing, OpenCode Zen balance, and Codex workspace + weekly
    // pace. Wire schema not bumped — additive optionals only.

    /// Anthropic Admin API per-org usage. Populated only on the
    /// `claude` provider snapshot when Mac has an Admin API key.
    /// iOS surfaces this as the "Admin API" section on the Claude
    /// detail page (mirrors the OpenAI Admin API Dashboard layout).
    public let claudeAdminUsage: SyncClaudeAdminUsage?

    /// Anthropic OAuth `extra_usage` spend-limit metric (Enterprise
    /// and Team-with-extra-usage plans). Populated only on the
    /// `claude` provider snapshot. iOS renders this as a dedicated
    /// "Extra usage" row beneath the session / weekly bars.
    public let claudeExtraUsage: SyncClaudeExtraUsage?

    /// OpenCode Go Zen workspace pay-as-you-go balance. Populated
    /// only on the `opencodego` provider snapshot when the user has a
    /// Zen-enabled workspace and Mac scraped a balance. iOS shows
    /// this as a fourth balance row beneath rolling / weekly /
    /// monthly bars.
    public let openCodeGoZenBalance: SyncOpenCodeGoZenBalance?

    /// MiniMax 30-day billing history. Populated only on the
    /// `minimax` provider snapshot when Mac has an API key. iOS
    /// shows a 30-day token chart plus top-3 method/model breakdowns.
    public let minimaxBilling: SyncMiniMaxBillingHistory?

    /// Codex workspace context + weekly pace. Populated only on the
    /// `codex` provider snapshot when the OpenAI dashboard exposed
    /// workspace data. iOS shows the workspace name as a caption
    /// and the pace as a directional badge.
    public let codexWorkspace: SyncCodexWorkspaceContext?

    // MARK: - iOS 1.9.0 / Mac 0.29.0 — parity-gap envelope extensions

    // Additive optionals (decodeIfPresent); no wire-schema bump.

    /// OpenRouter balance + credits + per-key usage windows (gap D).
    /// Populated only on the `openrouter` provider snapshot.
    public let openRouterStats: SyncOpenRouterStats?

    /// Azure OpenAI deployment identity (gap E). Populated only on the
    /// `azureopenai` provider snapshot.
    public let azureOpenAIInfo: SyncAzureOpenAIInfo?

    /// Alibaba Token Plan (Bailian) structured credit quota (gap G).
    /// Populated only on the `alibabatokenplan` provider snapshot.
    public let alibabaTokenPlan: SyncAlibabaTokenPlan?

    // MARK: - iOS 1.10.0 / Mac 0.31.0 — v0.30/v0.31 sync (025)

    // Additive optional (decodeIfPresent); no wire-schema bump.

    /// DeepSeek web-session usage + cost summary + balance (upstream v0.30.0
    /// #1166). Populated only on the `deepseek` provider snapshot. iOS renders
    /// the dedicated DeepSeekUsageCard; nil → falls back to generic rendering.
    public let deepSeekUsage: SyncDeepSeekUsage?

    // MARK: - iOS 1.15.0 / Mac 0.37.2.1 — v0.37 sync (033)

    // Additive optionals (decodeIfPresent); no wire-schema bump.

    /// Codex manual rate-limit reset credits (upstream v0.37.0). Populated only
    /// on the `codex` provider snapshot when Mac has fetched reset-credit state.
    public let codexResetCredits: SyncCodexResetCredits?

    /// Raw upstream `UsageDataConfidence` value (e.g. "exact", "estimated",
    /// "percentOnly"). `nil` means legacy/unknown; future values are preserved as
    /// strings so iOS does not reject newer Mac payloads.
    public let usageDataConfidence: String?

    // MARK: - iOS 1.17.0 / Mac 0.39.0.1 — v0.39 sync

    // Additive optional (decodeIfPresent); no wire-schema bump.

    /// CrossModel wallet balance plus day/week/month usage windows. Populated
    /// only on the `crossmodel` provider snapshot. CrossModel has no generic
    /// rate window, so iOS needs this typed payload to render anything useful.
    public let crossModelUsage: SyncCrossModelUsage?

    // MARK: - iOS 1.19.0 / Mac 0.45.2.1 — v0.42-v0.45 sync

    /// Wayfinder has routing/savings telemetry but deliberately has no quota
    /// or billing window. This optional payload prevents that useful state
    /// from collapsing into an empty generic provider card on iOS.
    public let wayfinderUsage: SyncWayfinderUsage?

    /// sub2api wallet/account mode plus today and cumulative request totals.
    /// Rate windows continue to travel through `rateWindows`.
    public let sub2APIUsage: SyncSub2APIUsage?

    /// Prepaid balance or uncapped spend for providers whose upstream
    /// `ProviderCostSnapshot` has no positive limit. This must stay separate
    /// from `budget`, because a zero limit is not a budget ceiling.
    public let providerAmount: SyncProviderAmount?

    /// Opaque, non-secret, delimiter-safe key for record/card identity when a
    /// human-editable account label is not a stable identifier. Token-account
    /// writers use their persisted UUID; readers fall back to accountEmail for
    /// payloads written before iOS 1.19 / Mac 0.45.2.1.
    public let accountRecordKey: String?

    // MARK: - iOS 1.20.0 / Mac 0.47.0.1 — v0.46-v0.47 sync

    /// ZoomMate credit status and optional 30-day history.
    public let zoomMateCredits: SyncZoomMateCredits?

    // MARK: - iOS 2.10.0 / Mac 0.76.0.2 — reset-credit inventory (077)

    /// Claude and Grok redeemable resets with their expiry times. Codex keeps
    /// using `codexResetCredits`. Missing means unknown; see `SyncResetCreditInventory`.
    public let resetCreditInventory: SyncResetCreditInventory?

    /// All real rate windows. Prefers `rateWindows` if non-empty, otherwise
    /// falls back to primary/secondary. Mac-generated layout placeholders
    /// are intentionally omitted from iOS quota cards.
    public var allRateWindows: [SyncRateWindow] {
        if !self.rateWindows.isEmpty {
            return self.rateWindows.filter { !$0.isSyntheticPlaceholder }
        }
        return [self.primary, self.secondary]
            .compactMap(\.self)
            .filter { !$0.isSyntheticPlaceholder }
    }

    /// Whether the snapshot carries data that can render a meaningful card.
    ///
    /// Mac and iOS both use this as the canonical inverse of their CloudKit
    /// "ghost" filter. Keep every typed usage payload here: providers such as
    /// Wayfinder deliberately have no quota window, so checking only the
    /// generic rate/cost fields would silently discard valid provider data.
    /// Accepts only a real Gregorian `yyyy-MM-dd` calendar day.
    public static func validCalendarDay(_ value: String?) -> String? {
        guard let value, value.count == 10, calendarDayDate(value) != nil else { return nil }
        return value
    }

    /// Noon UTC of a `yyyy-MM-dd` day, for formatting it in the UTC calendar without time zone drift.
    public static func calendarDayDate(_ value: String) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let utc = TimeZone(secondsFromGMT: 0)
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(
                  year: year,
                  month: month,
                  day: day)
        else { return nil }
        return date
    }

    public var hasUsableSignal: Bool {
        self.primary != nil
            || self.secondary != nil
            || !self.rateWindows.isEmpty
            || self.costSummary != nil
            || self.costSummaryCleared == true
            || self.budget != nil
            || self.subscriptionExpiresAt != nil
            || self.subscriptionRenewsAt != nil
            || self.subscriptionExpiresOn != nil
            || self.subscriptionRenewsOn != nil
            || self.utilizationHistory?.isEmpty == false
            || self.perplexityCredits != nil
            || !self.details.isEmpty
            || self.openAIAPIDashboard != nil
            || self.zaiHourlyUsage != nil
            || self.kiroCredits != nil
            || self.bedrockCost != nil
            || self.moonshotBalance != nil
            || self.antigravityAccounts != nil
            || self.grokBilling != nil
            || self.elevenLabsCredits != nil
            || self.deepgramUsage != nil
            || self.groqMetrics != nil
            || self.llmProxyStats != nil
            || self.claudeAdminUsage != nil
            || self.claudeExtraUsage != nil
            || self.openCodeGoZenBalance != nil
            || self.minimaxBilling != nil
            || self.codexWorkspace != nil
            || self.openRouterStats != nil
            || self.azureOpenAIInfo != nil
            || self.alibabaTokenPlan != nil
            || self.deepSeekUsage != nil
            || self.codexResetCredits != nil
            || self.crossModelUsage != nil
            || self.wayfinderUsage != nil
            || self.sub2APIUsage != nil
            || self.providerAmount != nil
            || self.zoomMateCredits != nil
            || self.resetCreditInventory != nil
            || self.isError
            || self.statusMessage != nil
    }

    /// The cost dashboard consumes this envelope, but the Usage tab suppresses
    /// it so users do not see a duplicate, cost-only OpenRouter account card.
    public var isProviderLevelCostEnvelope: Bool {
        // Provider-specific by design: these records own device/provider costs, not another quota account.
        (self.providerID == "openrouter"
            && self.accountRecordKey == Self.openRouterManagementCostRecordKey)
            || (self.providerID == "claude"
                && self.accountRecordKey?.hasPrefix("claude-local-cost:") == true)
    }

    public init(
        providerID: String,
        providerName: String,
        primary: SyncRateWindow?,
        secondary: SyncRateWindow?,
        accountEmail: String?,
        loginMethod: String?,
        statusMessage: String?,
        isError: Bool,
        lastUpdated: Date,
        costSummary: SyncCostSummary? = nil,
        costSummaryCleared: Bool? = nil,
        budget: SyncBudgetSnapshot? = nil,
        subscriptionExpiresAt: Date? = nil,
        subscriptionRenewsAt: Date? = nil,
        subscriptionExpiresOn: String? = nil,
        subscriptionRenewsOn: String? = nil,
        rateWindows: [SyncRateWindow] = [],
        utilizationHistory: [SyncUtilizationSeries]? = nil,
        perplexityCredits: SyncPerplexityCreditSummary? = nil,
        accountIdentities: [String]? = nil,
        quotaWarnings: SyncQuotaWarningConfig? = nil,
        openAIAPIDashboard: SyncOpenAIAPIDashboard? = nil,
        zaiHourlyUsage: SyncZaiHourlyUsage? = nil,
        kiroCredits: SyncKiroCredits? = nil,
        bedrockCost: SyncBedrockCost? = nil,
        moonshotBalance: SyncMoonshotBalance? = nil,
        antigravityAccounts: SyncMultiAccountList? = nil,
        grokBilling: SyncGrokBilling? = nil,
        elevenLabsCredits: SyncElevenLabsCredits? = nil,
        deepgramUsage: SyncDeepgramUsage? = nil,
        groqMetrics: SyncGroqMetrics? = nil,
        llmProxyStats: SyncLLMProxyStats? = nil,
        claudeAdminUsage: SyncClaudeAdminUsage? = nil,
        claudeExtraUsage: SyncClaudeExtraUsage? = nil,
        openCodeGoZenBalance: SyncOpenCodeGoZenBalance? = nil,
        minimaxBilling: SyncMiniMaxBillingHistory? = nil,
        codexWorkspace: SyncCodexWorkspaceContext? = nil,
        openRouterStats: SyncOpenRouterStats? = nil,
        azureOpenAIInfo: SyncAzureOpenAIInfo? = nil,
        alibabaTokenPlan: SyncAlibabaTokenPlan? = nil,
        deepSeekUsage: SyncDeepSeekUsage? = nil,
        codexResetCredits: SyncCodexResetCredits? = nil,
        usageDataConfidence: String? = nil,
        crossModelUsage: SyncCrossModelUsage? = nil,
        wayfinderUsage: SyncWayfinderUsage? = nil,
        sub2APIUsage: SyncSub2APIUsage? = nil,
        providerAmount: SyncProviderAmount? = nil,
        accountRecordKey: String? = nil,
        accountOrganization: String? = nil,
        zoomMateCredits: SyncZoomMateCredits? = nil,
        resetCreditInventory: SyncResetCreditInventory? = nil,
        details: [SyncProviderDetailSection] = [],
        providerIconMonogram: String? = nil,
        providerIconTintHex: String? = nil)
    {
        self.providerID = providerID
        self.providerName = providerName
        self.primary = primary
        self.secondary = secondary
        self.rateWindows = rateWindows
        self.accountEmail = accountEmail
        self.loginMethod = loginMethod
        self.accountOrganization = accountOrganization
        self.statusMessage = statusMessage
        self.isError = isError
        self.lastUpdated = lastUpdated
        self.costSummary = costSummary
        self.costSummaryCleared = costSummaryCleared
        self.budget = budget
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.subscriptionRenewsAt = subscriptionRenewsAt
        self.subscriptionExpiresOn = Self.validCalendarDay(subscriptionExpiresOn)
        self.subscriptionRenewsOn = Self.validCalendarDay(subscriptionRenewsOn)
        self.utilizationHistory = utilizationHistory
        self.perplexityCredits = perplexityCredits
        self.accountIdentities = accountIdentities
        self.quotaWarnings = quotaWarnings
        self.openAIAPIDashboard = openAIAPIDashboard
        self.zaiHourlyUsage = zaiHourlyUsage
        self.kiroCredits = kiroCredits
        self.bedrockCost = bedrockCost
        self.moonshotBalance = moonshotBalance
        self.antigravityAccounts = antigravityAccounts
        self.grokBilling = grokBilling
        self.elevenLabsCredits = elevenLabsCredits
        self.deepgramUsage = deepgramUsage
        self.groqMetrics = groqMetrics
        self.llmProxyStats = llmProxyStats
        self.claudeAdminUsage = claudeAdminUsage
        self.claudeExtraUsage = claudeExtraUsage
        self.openCodeGoZenBalance = openCodeGoZenBalance
        self.minimaxBilling = minimaxBilling
        self.codexWorkspace = codexWorkspace
        self.openRouterStats = openRouterStats
        self.azureOpenAIInfo = azureOpenAIInfo
        self.alibabaTokenPlan = alibabaTokenPlan
        self.deepSeekUsage = deepSeekUsage
        self.codexResetCredits = codexResetCredits
        self.usageDataConfidence = usageDataConfidence
        self.crossModelUsage = crossModelUsage
        self.wayfinderUsage = wayfinderUsage
        self.sub2APIUsage = sub2APIUsage
        self.providerAmount = providerAmount
        self.accountRecordKey = accountRecordKey
        self.zoomMateCredits = zoomMateCredits
        self.resetCreditInventory = resetCreditInventory
        self.details = details
        self.providerIconMonogram = providerIconMonogram
        self.providerIconTintHex = providerIconTintHex
    }

    /// Returns a copy with `quotaWarnings` swapped out. Used by Mac
    /// SyncCoordinator post-hoc to inject per-provider config (resolved
    /// from `SettingsStore`) before encoding the wire envelope, without
    /// requiring each provider fetcher to know about the settings layer.
    public func with(quotaWarnings: SyncQuotaWarningConfig?) -> ProviderUsageSnapshot {
        self.copy(quotaWarnings: quotaWarnings, utilizationHistory: self.utilizationHistory)
    }

    /// Returns a copy with `utilizationHistory` swapped out.
    public func with(utilizationHistory: [SyncUtilizationSeries]?) -> ProviderUsageSnapshot {
        self.copy(quotaWarnings: self.quotaWarnings, utilizationHistory: utilizationHistory)
    }

    private func copy(
        quotaWarnings: SyncQuotaWarningConfig?,
        utilizationHistory: [SyncUtilizationSeries]?) -> ProviderUsageSnapshot
    {
        ProviderUsageSnapshot(
            providerID: self.providerID,
            providerName: self.providerName,
            primary: self.primary,
            secondary: self.secondary,
            accountEmail: self.accountEmail,
            loginMethod: self.loginMethod,
            statusMessage: self.statusMessage,
            isError: self.isError,
            lastUpdated: self.lastUpdated,
            costSummary: self.costSummary,
            costSummaryCleared: self.costSummaryCleared,
            budget: self.budget,
            subscriptionExpiresAt: self.subscriptionExpiresAt,
            subscriptionRenewsAt: self.subscriptionRenewsAt,
            subscriptionExpiresOn: self.subscriptionExpiresOn,
            subscriptionRenewsOn: self.subscriptionRenewsOn,
            rateWindows: self.rateWindows,
            utilizationHistory: utilizationHistory,
            perplexityCredits: self.perplexityCredits,
            accountIdentities: self.accountIdentities,
            quotaWarnings: quotaWarnings,
            openAIAPIDashboard: self.openAIAPIDashboard,
            zaiHourlyUsage: self.zaiHourlyUsage,
            kiroCredits: self.kiroCredits,
            bedrockCost: self.bedrockCost,
            moonshotBalance: self.moonshotBalance,
            antigravityAccounts: self.antigravityAccounts,
            grokBilling: self.grokBilling,
            elevenLabsCredits: self.elevenLabsCredits,
            deepgramUsage: self.deepgramUsage,
            groqMetrics: self.groqMetrics,
            llmProxyStats: self.llmProxyStats,
            claudeAdminUsage: self.claudeAdminUsage,
            claudeExtraUsage: self.claudeExtraUsage,
            openCodeGoZenBalance: self.openCodeGoZenBalance,
            minimaxBilling: self.minimaxBilling,
            codexWorkspace: self.codexWorkspace,
            openRouterStats: self.openRouterStats,
            azureOpenAIInfo: self.azureOpenAIInfo,
            alibabaTokenPlan: self.alibabaTokenPlan,
            deepSeekUsage: self.deepSeekUsage,
            codexResetCredits: self.codexResetCredits,
            usageDataConfidence: self.usageDataConfidence,
            crossModelUsage: self.crossModelUsage,
            wayfinderUsage: self.wayfinderUsage,
            sub2APIUsage: self.sub2APIUsage,
            providerAmount: self.providerAmount,
            accountRecordKey: self.accountRecordKey,
            accountOrganization: self.accountOrganization,
            zoomMateCredits: self.zoomMateCredits,
            resetCreditInventory: self.resetCreditInventory,
            details: self.details,
            providerIconMonogram: self.providerIconMonogram,
            providerIconTintHex: self.providerIconTintHex)
    }

    /// Backward-compatible decoder: old payloads without
    /// `rateWindows`/`costSummary`/`budget`/`perplexityCredits`/`accountIdentities`/`quotaWarnings` still decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.providerID = try container.decode(String.self, forKey: .providerID)
        self.providerName = try container.decode(String.self, forKey: .providerName)
        self.primary = try container.decodeIfPresent(SyncRateWindow.self, forKey: .primary)
        self.secondary = try container.decodeIfPresent(SyncRateWindow.self, forKey: .secondary)
        self.rateWindows = try container.decodeIfPresent([SyncRateWindow].self, forKey: .rateWindows) ?? []
        self.accountEmail = try container.decodeIfPresent(String.self, forKey: .accountEmail)
        self.loginMethod = try container.decodeIfPresent(String.self, forKey: .loginMethod)
        self.accountOrganization = try container.decodeIfPresent(String.self, forKey: .accountOrganization)
        self.statusMessage = try container.decodeIfPresent(String.self, forKey: .statusMessage)
        self.isError = try container.decode(Bool.self, forKey: .isError)
        self.lastUpdated = try container.decode(Date.self, forKey: .lastUpdated)
        self.costSummary = try container.decodeIfPresent(SyncCostSummary.self, forKey: .costSummary)
        self.costSummaryCleared = try container.decodeIfPresent(Bool.self, forKey: .costSummaryCleared)
        self.budget = try container.decodeIfPresent(SyncBudgetSnapshot.self, forKey: .budget)
        self.subscriptionExpiresAt = try container.decodeIfPresent(Date.self, forKey: .subscriptionExpiresAt)
        self.subscriptionRenewsAt = try container.decodeIfPresent(Date.self, forKey: .subscriptionRenewsAt)
        self.subscriptionExpiresOn = Self.validCalendarDay(
            try? container.decodeIfPresent(String.self, forKey: .subscriptionExpiresOn))
        self.subscriptionRenewsOn = Self.validCalendarDay(
            try? container.decodeIfPresent(String.self, forKey: .subscriptionRenewsOn))
        self.utilizationHistory = try container.decodeIfPresent(
            [SyncUtilizationSeries].self,
            forKey: .utilizationHistory)
        self.perplexityCredits = try container.decodeIfPresent(
            SyncPerplexityCreditSummary.self,
            forKey: .perplexityCredits)
        self.accountIdentities = try container.decodeIfPresent([String].self, forKey: .accountIdentities)
        self.quotaWarnings = try container.decodeIfPresent(SyncQuotaWarningConfig.self, forKey: .quotaWarnings)
        // iOS 1.7.0 / Mac 0.26.2 — v0.26 envelope extensions. All
        // `decodeIfPresent` so old Mac payloads (without these keys)
        // decode cleanly into `nil`.
        self.openAIAPIDashboard = try container.decodeIfPresent(
            SyncOpenAIAPIDashboard.self,
            forKey: .openAIAPIDashboard)
        self.zaiHourlyUsage = try container.decodeIfPresent(SyncZaiHourlyUsage.self, forKey: .zaiHourlyUsage)
        self.kiroCredits = try container.decodeIfPresent(SyncKiroCredits.self, forKey: .kiroCredits)
        self.bedrockCost = try container.decodeIfPresent(SyncBedrockCost.self, forKey: .bedrockCost)
        self.moonshotBalance = try container.decodeIfPresent(SyncMoonshotBalance.self, forKey: .moonshotBalance)
        self.antigravityAccounts = try container.decodeIfPresent(
            SyncMultiAccountList.self,
            forKey: .antigravityAccounts)
        // iOS 1.8.0 / Mac 0.27.0 — v0.27 envelope extensions.
        self.grokBilling = try container.decodeIfPresent(SyncGrokBilling.self, forKey: .grokBilling)
        self.elevenLabsCredits = try container.decodeIfPresent(SyncElevenLabsCredits.self, forKey: .elevenLabsCredits)
        self.deepgramUsage = try container.decodeIfPresent(SyncDeepgramUsage.self, forKey: .deepgramUsage)
        self.groqMetrics = try container.decodeIfPresent(SyncGroqMetrics.self, forKey: .groqMetrics)
        self.llmProxyStats = try container.decodeIfPresent(SyncLLMProxyStats.self, forKey: .llmProxyStats)
        // iOS 1.8.0 build 134 — existing-provider extensions.
        self.claudeAdminUsage = try container.decodeIfPresent(SyncClaudeAdminUsage.self, forKey: .claudeAdminUsage)
        self.claudeExtraUsage = try container.decodeIfPresent(SyncClaudeExtraUsage.self, forKey: .claudeExtraUsage)
        self.openCodeGoZenBalance = try container.decodeIfPresent(
            SyncOpenCodeGoZenBalance.self,
            forKey: .openCodeGoZenBalance)
        self.minimaxBilling = try container.decodeIfPresent(SyncMiniMaxBillingHistory.self, forKey: .minimaxBilling)
        self.codexWorkspace = try container.decodeIfPresent(SyncCodexWorkspaceContext.self, forKey: .codexWorkspace)
        // iOS 1.9.0 / Mac 0.29.0 — parity-gap extensions.
        self.openRouterStats = try container.decodeIfPresent(SyncOpenRouterStats.self, forKey: .openRouterStats)
        self.azureOpenAIInfo = try container.decodeIfPresent(SyncAzureOpenAIInfo.self, forKey: .azureOpenAIInfo)
        self.alibabaTokenPlan = try container.decodeIfPresent(SyncAlibabaTokenPlan.self, forKey: .alibabaTokenPlan)
        self.deepSeekUsage = try container.decodeIfPresent(SyncDeepSeekUsage.self, forKey: .deepSeekUsage)
        // iOS 1.15.0 / Mac 0.37.2.1 — v0.37 envelope extensions.
        self.codexResetCredits = try container.decodeIfPresent(SyncCodexResetCredits.self, forKey: .codexResetCredits)
        self.usageDataConfidence = try container.decodeIfPresent(String.self, forKey: .usageDataConfidence)
        // iOS 1.17.0 / Mac 0.39.0.1 — v0.39 CrossModel wallet/usage payload.
        self.crossModelUsage = try container.decodeIfPresent(SyncCrossModelUsage.self, forKey: .crossModelUsage)
        // iOS 1.19.0 / Mac 0.45.2.1 — Wayfinder routing/savings payload.
        self.wayfinderUsage = try container.decodeIfPresent(SyncWayfinderUsage.self, forKey: .wayfinderUsage)
        self.sub2APIUsage = try container.decodeIfPresent(SyncSub2APIUsage.self, forKey: .sub2APIUsage)
        self.providerAmount = try container.decodeIfPresent(SyncProviderAmount.self, forKey: .providerAmount)
        self.accountRecordKey = try container.decodeIfPresent(String.self, forKey: .accountRecordKey)
        self.zoomMateCredits = try container.decodeIfPresent(SyncZoomMateCredits.self, forKey: .zoomMateCredits)
        // iOS 2.10.0 / Mac 0.76.0.2 — lossy: a malformed inventory reads as unknown, never as a decode failure.
        self.resetCreditInventory = (try? container.decodeIfPresent(
            SyncResetCreditInventory.self,
            forKey: .resetCreditInventory)) ?? nil
        self.details = try container.decodeLossyBoundedArray(
            SyncProviderDetailSection.self,
            forKey: .details,
            maximumCount: SyncProviderDetailSection.maximumSectionsPerSnapshot)
        self.providerIconMonogram = try container.decodeIfPresent(String.self, forKey: .providerIconMonogram)
        self.providerIconTintHex = try container.decodeIfPresent(String.self, forKey: .providerIconTintHex)
        self.sourceReport = try? container.decodeIfPresent(SyncProviderSourceReport.self, forKey: .sourceReport)
    }
}

/// Reader-local provenance for one selected quota observation. Alias reduction
/// must retain the original writer, including an explicitly unknown version.
/// This is not Mac wire data; the reader caches it beside raw per-writer records.
public struct SyncProviderQuotaSource: Codable, Sendable, Equatable {
    public let appVersion: String?
    public let publicationTimestamp: Date
    public let deviceID: String
    /// Independent of the provider's freshest plan/account metadata timestamp.
    public let capturedAt: Date?
    /// Error state of the quota observation, independent of newer metadata errors.
    public let isError: Bool?

    public init(
        appVersion: String?,
        publicationTimestamp: Date,
        deviceID: String,
        capturedAt: Date? = nil,
        isError: Bool? = nil)
    {
        self.appVersion = appVersion
        self.publicationTimestamp = publicationTimestamp
        self.deviceID = deviceID
        self.capturedAt = capturedAt
        self.isError = isError
    }
}

/// Full sync payload pushed from Mac to iOS via iCloud.
public struct SyncedUsageSnapshot: Codable, Sendable, Equatable {
    public let providers: [ProviderUsageSnapshot]
    public let syncTimestamp: Date
    public let deviceName: String
    /// Stable UUID identifying the source Mac. Used as CloudKit record name.
    public let deviceID: String?
    /// Mac app version (e.g. "0.18.0-beta.3")
    public let appVersion: String?
    /// Mobile version (e.g. "1.0.0")
    public let mobileVersion: String?
    /// When false, iOS should suppress push notifications for this snapshot.
    public let notificationPushEnabled: Bool?
    /// In-memory publication time for each per-provider CloudKit envelope.
    ///
    /// This metadata is reconstructed from existing `ProviderUsageEnvelope`
    /// records and deliberately is not encoded into the legacy snapshot wire
    /// payload. Older payload readers therefore remain byte-compatible while
    /// new iOS readers can keep unchanged provider records from appearing as
    /// fresh when a sibling provider publishes a newer delta.
    public let providerPublicationTimestamps: [String: Date]
    /// Reader-local quota provenance carried through alias and cross-device merges.
    /// Kept out of snapshot Codable and cached separately. Never persist a
    /// derived alias snapshot in place of its original per-writer records.
    public let providerQuotaSources: [String: SyncProviderQuotaSource]

    private enum CodingKeys: String, CodingKey {
        case providers, syncTimestamp, deviceName, deviceID, appVersion
        case mobileVersion, notificationPushEnabled
        /// Legacy key for backward compatibility with older synced data.
        ///
        /// **DO NOT REMOVE.** Mac builds 0.17.x–0.19.x wrote this field name
        /// (`syncVersion`) instead of `mobileVersion`. If an iPhone reads an
        /// old-payload Mac snapshot with this key stripped from the decoder,
        /// the mobileVersion field decodes as nil, which downstream
        /// `latestNonNil` + highest-semver logic in `mergeSnapshots` turns
        /// into "no mobile version synced from any Mac" — a user-visible
        /// regression in Settings → About. Retained for at least until every
        /// live user has upgraded their Mac past 0.20.x.
        case syncVersion
    }

    public init(
        providers: [ProviderUsageSnapshot],
        syncTimestamp: Date,
        deviceName: String,
        deviceID: String? = nil,
        appVersion: String? = nil,
        mobileVersion: String? = nil,
        notificationPushEnabled: Bool? = nil,
        providerPublicationTimestamps: [String: Date] = [:],
        providerQuotaSources: [String: SyncProviderQuotaSource] = [:])
    {
        self.providers = providers
        self.syncTimestamp = syncTimestamp
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.appVersion = appVersion
        self.mobileVersion = mobileVersion
        self.notificationPushEnabled = notificationPushEnabled
        self.providerPublicationTimestamps = providerPublicationTimestamps
        self.providerQuotaSources = providerQuotaSources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.providers = try container.decode([ProviderUsageSnapshot].self, forKey: .providers)
        self.syncTimestamp = try container.decode(Date.self, forKey: .syncTimestamp)
        self.deviceName = try container.decode(String.self, forKey: .deviceName)
        self.deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        self.appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
        // Read from "mobileVersion" first; fall back to legacy "syncVersion" key.
        // See `CodingKeys.syncVersion` docstring — retained for decoding
        // payloads written by Mac 0.17.x–0.19.x. Encoder writes only
        // `mobileVersion`, so newer payloads skip the fallback entirely.
        self.mobileVersion = try container.decodeIfPresent(String.self, forKey: .mobileVersion)
            ?? container.decodeIfPresent(String.self, forKey: .syncVersion)
        self.notificationPushEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationPushEnabled)
        self.providerPublicationTimestamps = [:]
        self.providerQuotaSources = [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.providers, forKey: .providers)
        try container.encode(self.syncTimestamp, forKey: .syncTimestamp)
        try container.encode(self.deviceName, forKey: .deviceName)
        try container.encodeIfPresent(self.deviceID, forKey: .deviceID)
        try container.encodeIfPresent(self.appVersion, forKey: .appVersion)
        try container.encodeIfPresent(self.mobileVersion, forKey: .mobileVersion)
        try container.encodeIfPresent(self.notificationPushEnabled, forKey: .notificationPushEnabled)
    }

    public static func providerPublicationKey(for provider: ProviderUsageSnapshot) -> String {
        "\(provider.providerID)|\(provider.accountRecordKey ?? provider.accountEmail ?? "_")"
    }

    public func publicationTimestamp(for provider: ProviderUsageSnapshot) -> Date {
        self.providerPublicationTimestamps[Self.providerPublicationKey(for: provider)]
            ?? provider.lastUpdated
    }
}

/// Arithmetic for counters decoded from the sync payload. A corrupt or future
/// writer must not be able to crash readers by overflowing an `Int` aggregate.
public enum SyncCounterMath {
    public static func saturatingSum(_ values: some Sequence<Int>) -> Int {
        values.reduce(0) { partial, value in
            let (sum, overflow) = partial.addingReportingOverflow(value)
            return overflow ? Int.max : sum
        }
    }
}
