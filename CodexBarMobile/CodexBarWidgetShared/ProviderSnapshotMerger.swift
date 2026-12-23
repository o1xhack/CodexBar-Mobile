import CodexBarSync
import Foundation

/// Shared provider merge engine for every iOS surface that renders synced usage.
///
/// This intentionally lives outside `CloudSyncReader`: the reader owns CloudKit
/// fetch/persistence, while this type owns the pure snapshot reduction. Widgets,
/// app screens, tests, and future previews must call this same code path so
/// multi-device local cost totals cannot drift between surfaces.
enum ProviderSnapshotMerger {
    typealias ProviderFilter = (SyncedUsageSnapshot) -> [ProviderUsageSnapshot]

    /// Providers whose cost data comes from LOCAL files (per-machine CLI history).
    /// Cost data from these providers must be SUMMED across devices, not deduplicated.
    /// All other providers read cost from account-level web APIs, so the latest
    /// non-nil account-level value is the safe merge.
    private static let localCostProviders: Set<String> = ["claude", "codex", "grok", "muse", "opencodego", "vertexai"]

    static func usesLocalCostMerge(providerID: String) -> Bool {
        self.localCostProviders.contains(providerID)
    }

    /// Legacy cost payloads use USD. Explicit native currencies remain on the
    /// provider detail surface and must never enter USD-only aggregates.
    static func supportsUSDAggregation(_ summary: SyncCostSummary?) -> Bool {
        guard let currency = summary?.currencyCode else { return true }
        return currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "USD"
    }

    static func monthToDateWindowsAreComparable(_ summaries: [SyncCostSummary]) -> Bool {
        guard summaries.count > 1 else { return true }
        // MTD totals are comparable only when the producer calendars start
        // the same month at the same instant. Unknown legacy boundaries are
        // not evidence that two independent monthly totals can be combined.
        let monthStarts = summaries.compactMap { summary -> Date? in
            guard let identifier = summary.bucketTimeZoneIdentifier,
                  let timeZone = TimeZone(identifier: identifier)
            else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.isLenient = false
            let sourceDay = summary.sourceDayKey ?? summary.sourceUpdatedAt.map { formatter.string(from: $0) }
            guard let sourceDay, let date = formatter.date(from: sourceDay),
                  formatter.string(from: date) == sourceDay
            else { return nil }
            return calendar.dateInterval(of: .month, for: date)?.start
        }
        return monthStarts.count == summaries.count && Set(monthStarts).count == 1
    }

    /// Adapter quota clears only disown that account's cost. At startup the scanner may
    /// still be unknown while those quotas refresh; only a machine-level claim can withdraw
    /// the independent owner's retained history.
    static func hasMachineCostClaim(_ provider: ProviderUsageSnapshot) -> Bool {
        if provider.providerID == "claude", provider.accountRecordKey?.hasPrefix("adapter:") == true,
           provider.costSummary == nil
        {
            return false
        }
        return provider.costSummary != nil || provider.costSummaryCleared == true
    }

    /// Resolve a machine's cost publication before flattening devices. New independent owners
    /// coexist with legacy quota owners during the producer's two-success cleanup window.
    /// A later legacy publication also permits switching the adapter off without stale costs.
    static func effectiveCostSnapshot(_ snapshot: SyncedUsageSnapshot) -> SyncedUsageSnapshot {
        let providers = snapshot.providers
        let claims = providers.filter {
            $0.providerID == "claude" && Self.hasMachineCostClaim($0)
        }
        // Legacy-only sources keep their existing semantics. Once an independent owner appears,
        // every explicit cost publication participates, including a legacy clear when disabling it.
        guard claims.contains(where: \.isProviderLevelCostEnvelope),
              let winner = claims.max(by: { lhs, rhs in
                  let left = snapshot.publicationTimestamp(for: lhs)
                  let right = snapshot.publicationTimestamp(for: rhs)
                  if left != right { return left < right }
                  if lhs.isProviderLevelCostEnvelope != rhs.isProviderLevelCostEnvelope {
                      return !lhs.isProviderLevelCostEnvelope
                  }
                  return SyncedUsageSnapshot.providerPublicationKey(for: lhs)
                      < SyncedUsageSnapshot.providerPublicationKey(for: rhs)
              })
        else { return snapshot }
        let winnerKey = SyncedUsageSnapshot.providerPublicationKey(for: winner)
        let effective = providers.map { provider in
            guard provider.providerID == "claude",
                  Self.hasMachineCostClaim(provider)
            else { return provider }
            // Never turn ordinary unknown rows into claims: their newer observation timestamp
            // could otherwise supersede the actual owner during the next normalization.
            let keepsCost = SyncedUsageSnapshot.providerPublicationKey(for: provider) == winnerKey
                && winner.costSummaryCleared != true
            return keepsCost ? provider : provider.withCostWithdrawn()
        }
        return SyncedUsageSnapshot(
            providers: effective, syncTimestamp: snapshot.syncTimestamp, deviceName: snapshot.deviceName,
            deviceID: snapshot.deviceID, appVersion: snapshot.appVersion, mobileVersion: snapshot.mobileVersion,
            notificationPushEnabled: snapshot.notificationPushEnabled,
            providerPublicationTimestamps: snapshot.providerPublicationTimestamps,
            providerQuotaSources: snapshot.providerQuotaSources)
    }

    static func withCurrentProviderName(_ provider: ProviderUsageSnapshot) -> ProviderUsageSnapshot {
        var renamed = provider
        renamed.providerName = ProviderUsageSnapshot.currentProviderName(
            providerID: provider.providerID, providerName: provider.providerName)
        return renamed
    }

    /// Antigravity Macs from v0.87 publish an anonymous device record and retire the email
    /// record. Within one device's providers, an email record older than the newest anonymous
    /// record is retired, so one the Mac failed to delete can never hide the live quota.
    /// Every iPhone entry point (app cache, widget fetch) applies this before merging.
    static func withoutRetiredAntigravityRecords(_ providers: [ProviderUsageSnapshot]) -> [ProviderUsageSnapshot] {
        let hasEmail = { (provider: ProviderUsageSnapshot) in !(provider.accountEmail ?? "").isEmpty }
        // Mac mock data keeps its own synthetic records; only real records retire each other.
        let isReal = { (provider: ProviderUsageSnapshot) in
            provider.providerID == "antigravity" && !MockProviderDetector.isMock(provider)
        }
        // Only a v0.87 device-keyed record that carries a known quota retires an older record;
        // an offline fallback (counts only) must not hide the last known quota.
        let successors = providers.filter(isReal).filter { provider in
            provider.accountRecordKey?.hasPrefix("device-") == true
                && (provider.rateWindows + [provider.primary, provider.secondary].compactMap(\.self))
                .contains { $0.usageKnown && !$0.isSyntheticPlaceholder }
        }
        let newestAnonymous = successors.filter { !hasEmail($0) }.map(\.lastUpdated).max()
        // A pre-v0.87 Mac's unkeyed anonymous record is retired by its device-keyed successor.
        let newestDeviceKeyed = successors.map(\.lastUpdated).max()
        return providers.filter { provider in
            guard isReal(provider) else { return true }
            if hasEmail(provider), let newestAnonymous { return provider.lastUpdated >= newestAnonymous }
            if provider.accountRecordKey == nil, let newestDeviceKeyed {
                return provider.lastUpdated >= newestDeviceKeyed
            }
            return true
        }
    }

    static func mergeSnapshots(
        _ snapshots: [SyncedUsageSnapshot],
        linkages: [ProviderAccountLinkage] = [],
        sumLocalCostsAcrossDevices: Bool = true,
        providerFilter: ProviderFilter? = nil,
        prefersObservationsOverFailures: Bool = true) -> SyncedUsageSnapshot?
    {
        guard !snapshots.isEmpty else { return nil }

        let providersForSnapshot = providerFilter ?? { $0.providers }
        var allProviders: [ProviderUsageSnapshot] = []
        var sourceAppVersions: [String?] = []
        var sourceQuotaSources: [SyncProviderQuotaSource] = []
        var sourceDeviceIDs: [String] = []
        var sourceSyncTimestamps: [Date] = []
        var sourceHistoryTimestamps: [Date] = []
        var sourceDeviceNames: [String] = []
        var sourceDeviceSyncTimestamps: [Date] = []
        for sourceSnapshot in snapshots {
            let snapshot = Self.effectiveCostSnapshot(sourceSnapshot)
            let providers = Self.withoutRetiredAntigravityRecords(providersForSnapshot(snapshot))
                .map(Self.withCurrentProviderName)
            allProviders.append(contentsOf: providers)
            sourceAppVersions.append(contentsOf: repeatElement(snapshot.appVersion, count: providers.count))
            let deviceID = snapshot.deviceID ?? "legacy:\(snapshot.deviceName)"
            sourceDeviceIDs.append(contentsOf: repeatElement(deviceID, count: providers.count))
            sourceDeviceNames.append(contentsOf: repeatElement(snapshot.deviceName, count: providers.count))
            sourceDeviceSyncTimestamps.append(contentsOf: repeatElement(snapshot.syncTimestamp, count: providers.count))
            sourceSyncTimestamps.append(contentsOf: providers.map { snapshot.publicationTimestamp(for: $0) })
            sourceQuotaSources.append(contentsOf: providers.map { provider in
                snapshot.providerQuotaSources[SyncedUsageSnapshot.providerPublicationKey(for: provider)]
                    ?? SyncProviderQuotaSource(
                        appVersion: snapshot.appVersion,
                        publicationTimestamp: snapshot.publicationTimestamp(for: provider),
                        deviceID: deviceID,
                        capturedAt: provider.lastUpdated,
                        isError: provider.isError)
            })
            sourceHistoryTimestamps.append(contentsOf: providers.map {
                // Legacy writers lack per-provider publication metadata. Their
                // enclosing sync publication still bounds stored observations.
                snapshot.providerPublicationTimestamps[SyncedUsageSnapshot.providerPublicationKey(for: $0)]
                    ?? snapshot.syncTimestamp
            })
        }

        let effectiveIdentifiers: [[String]] = allProviders.map(Self.effectiveIdentifiers(for:))

        var uf = MergeUnionFind(count: allProviders.count)
        var firstSeenByIdentifier: [String: Int] = [:]
        for (idx, ids) in effectiveIdentifiers.enumerated() {
            for id in ids {
                if let prior = firstSeenByIdentifier[id] {
                    uf.union(prior, idx)
                } else {
                    firstSeenByIdentifier[id] = idx
                }
            }
        }

        let (mergeLinkages, unmergeLinkages) = Self.partitionLinkages(linkages)
        let suppressedLinkageEdges = Self.suppressedEdges(unmergeLinkages: unmergeLinkages)
        for linkage in mergeLinkages {
            let candidateIndices = Self.indices(
                forProviderID: linkage.providerID,
                in: allProviders)
            guard !candidateIndices.isEmpty else { continue }
            if Self.isLinkageSuppressed(linkage, by: suppressedLinkageEdges) {
                continue
            }

            var matching: [Int] = []
            for candidate in candidateIndices {
                let ids = effectiveIdentifiers[candidate]
                if ids.contains(where: { linkage.linkedIdentifiers.contains($0) }) {
                    matching.append(candidate)
                }
            }
            guard matching.count >= 2 else { continue }
            let anchor = matching[0]
            for other in matching.dropFirst() {
                uf.union(anchor, other)
            }
        }

        var groupedIndices: [Int: [Int]] = [:]
        for idx in 0..<allProviders.count {
            let root = uf.find(idx)
            groupedIndices[root, default: []].append(idx)
        }

        // Merging two Macs: a failure without any observation must not replace or sit beside the
        // account another Mac observed. An identity-less failure is absorbed into the provider's
        // only observed account, so its local costs still merge while its error stays explainable.
        // Ambiguous multi-account cases, user-unmerged pairs and a failure from a Mac that already
        // contributes to the account (one Mac's local costs must not count twice) keep the separate
        // failure entry. Alias collapse of one
        // physical Mac passes `false` so that Mac's newest state still wins over its retired ID.
        var absorbedIndices = Set<Int>()
        var absorbedIdentitiesByRoot: [Int: Set<String>] = [:]
        if prefersObservationsOverFailures {
            var rootsByProvider: [String: [Int]] = [:]
            for (root, indices) in groupedIndices {
                rootsByProvider[allProviders[indices[0]].providerID, default: []].append(root)
            }
            for (providerID, roots) in rootsByProvider {
                let observedRoots = roots.filter { root in
                    groupedIndices[root, default: []].contains { Self.isPresentableObservation(allProviders[$0]) }
                }
                guard observedRoots.count == 1, let target = observedRoots.first else { continue }
                let legacyIdentifier = "\(providerID):legacy-no-identity"
                let targetIdentifiers = Set(groupedIndices[target, default: []].flatMap { effectiveIdentifiers[$0] })
                let targetDeviceIDs = Set(groupedIndices[target, default: []].map { sourceDeviceIDs[$0] })
                // The user explicitly separated the identity-less entry from this account.
                let userSeparated = unmergeLinkages.contains { linkage in
                    linkage.providerID == providerID
                        && linkage.linkedIdentifiers.contains(legacyIdentifier)
                        && !targetIdentifiers.isDisjoint(with: linkage.linkedIdentifiers)
                }
                guard !userSeparated else { continue }
                for root in roots where root != target {
                    let members = groupedIndices[root, default: []]
                    guard members.allSatisfy({
                        Self.isFailureOnly(allProviders[$0]) && effectiveIdentifiers[$0] == [legacyIdentifier]
                            && !targetDeviceIDs.contains(sourceDeviceIDs[$0])
                    }) else { continue }
                    groupedIndices[target, default: []].append(contentsOf: members)
                    groupedIndices[root] = nil
                    absorbedIndices.formUnion(members)
                    absorbedIdentitiesByRoot[target, default: []]
                        .formUnion(members.flatMap { effectiveIdentifiers[$0] })
                }
            }
        }

        var mergedProviders: [(
            provider: ProviderUsageSnapshot, sortIdentity: String,
            publicationTimestamp: Date, quotaSource: SyncProviderQuotaSource)] = []
        for (root, unsortedIndices) in groupedIndices {
            let indices = unsortedIndices.sorted()
            let group = indices.map { allProviders[$0] }
            let sortIdentity = Set(indices.filter { !absorbedIndices.contains($0) }
                .flatMap { effectiveIdentifiers[$0] })
                .sorted()
                .joined(separator: "|")
            var provider: ProviderUsageSnapshot
            let publication: Date
            let quotaSource: SyncProviderQuotaSource
            let sourcePosition: Int
            if group.count == 1 {
                let index = indices[0]
                provider = group[0]
                publication = sourceSyncTimestamps[index]
                quotaSource = sourceQuotaSources[index]
                sourcePosition = 0
            } else {
                let quotaSources = indices.map { sourceQuotaSources[$0] }
                let merged = self.mergeProviderEntries(
                    group,
                    sourceWriters: (appVersions: indices.map { sourceAppVersions[$0] }, quotaSources: quotaSources),
                    sourceDeviceIDs: indices.map { sourceDeviceIDs[$0] },
                    sourceSyncTimestamps: indices.map { sourceSyncTimestamps[$0] },
                    sourceHistoryTimestamps: indices.map { sourceHistoryTimestamps[$0] },
                    sumLocalCosts: sumLocalCostsAcrossDevices,
                    prefersObservations: prefersObservationsOverFailures)
                provider = merged.provider
                quotaSource = quotaSources[merged.quotaSourceIndex]
                // Provider metadata/history publication stays independent of the
                // selected quota's original publication carried in quotaSource.
                publication = indices.map { sourceSyncTimestamps[$0] }.max() ?? sourceSyncTimestamps[indices[0]]
                sourcePosition = merged.quotaSourceIndex
            }
            if prefersObservationsOverFailures {
                provider.sourceReport = Self.sourceReport(
                    group: group,
                    sourcePosition: Self.isFailureOnly(group[sourcePosition]) ? nil : sourcePosition,
                    sourceCapturedAt: quotaSource.capturedAt ?? group[sourcePosition].lastUpdated,
                    deviceIDs: indices.map { sourceDeviceIDs[$0] },
                    deviceNames: indices.map { sourceDeviceNames[$0] },
                    reportedAt: indices.map { sourceHistoryTimestamps[$0] },
                    deviceSyncedAt: indices.map { sourceDeviceSyncTimestamps[$0] },
                    absorbedAccountIdentities: absorbedIdentitiesByRoot[root, default: []].sorted())
            }
            mergedProviders.append((provider, sortIdentity, publication, quotaSource))
        }

        mergedProviders.sort { lhs, rhs in
            if lhs.provider.providerName != rhs.provider.providerName {
                return lhs.provider.providerName < rhs.provider.providerName
            }
            if lhs.provider.providerID != rhs.provider.providerID {
                return lhs.provider.providerID < rhs.provider.providerID
            }
            return lhs.sortIdentity < rhs.sortIdentity
        }

        let latestTimestamp = snapshots.map(\.syncTimestamp).max() ?? Date()
        let deviceNames = snapshots.map(\.deviceName).sorted()
        let combinedDeviceName = deviceNames.count == 1
            ? deviceNames[0]
            : deviceNames.joined(separator: ", ")

        let pushEnabled: Bool? = {
            if snapshots.contains(where: { $0.notificationPushEnabled == false }) {
                return false
            }
            if snapshots.contains(where: { $0.notificationPushEnabled == true }) {
                return true
            }
            return nil
        }()

        let appVersion = snapshots.compactMap(\.appVersion).max(by: Self.semverLessThan)
        let mobileVersion = snapshots.compactMap(\.mobileVersion).max(by: Self.semverLessThan)
        let providerPublicationTimestamps = Dictionary(
            mergedProviders.map {
                (SyncedUsageSnapshot.providerPublicationKey(for: $0.provider), $0.publicationTimestamp)
            },
            uniquingKeysWith: max)

        return SyncedUsageSnapshot(
            providers: mergedProviders.map(\.provider),
            syncTimestamp: latestTimestamp,
            deviceName: combinedDeviceName,
            deviceID: nil,
            appVersion: appVersion,
            mobileVersion: mobileVersion,
            notificationPushEnabled: pushEnabled,
            providerPublicationTimestamps: providerPublicationTimestamps,
            providerQuotaSources: Dictionary(
                mergedProviders.filter { $0.provider.providerID == "kimi" }.map {
                    (SyncedUsageSnapshot.providerPublicationKey(for: $0.provider), $0.quotaSource)
                },
                uniquingKeysWith: { first, _ in first }))
    }

    /// An entry with no observation at all (no quota lanes, details, balances or account): a Mac that
    /// failed to refresh, or a refresh that ended with neither data nor an error (for example a Claude
    /// subscription notice). It says nothing about the account, so it must never replace another
    /// Mac's real observation of it. The name predates the no-error case.
    static func isFailureOnly(_ provider: ProviderUsageSnapshot) -> Bool {
        // Every field a Mac derives from a fetched usage snapshot must be empty. Shared local data
        // (costs, utilization history, icon, cached workspace/account lists) does not count.
        let snapshotDerived: [Any?] = [
            provider.primary, provider.secondary, provider.providerAmount, provider.budget,
            provider.accountOrganization, provider.subscriptionExpiresAt, provider.subscriptionRenewsAt,
            provider.subscriptionExpiresOn, provider.subscriptionRenewsOn,
            provider.perplexityCredits, provider.openAIAPIDashboard, provider.zaiHourlyUsage,
            provider.kiroCredits, provider.bedrockCost, provider.moonshotBalance, provider.grokBilling,
            provider.elevenLabsCredits, provider.deepgramUsage, provider.groqMetrics, provider.llmProxyStats,
            provider.claudeAdminUsage, provider.claudeExtraUsage, provider.openCodeGoZenBalance,
            provider.minimaxBilling, provider.openRouterStats, provider.azureOpenAIInfo,
            provider.alibabaTokenPlan, provider.deepSeekUsage, provider.codexResetCredits,
            provider.crossModelUsage, provider.wayfinderUsage, provider.sub2APIUsage, provider.zoomMateCredits,
        ]
        return provider.rateWindows.isEmpty
            && provider.details.isEmpty
            && (provider.accountEmail?.isEmpty ?? true)
            && (provider.loginMethod?.isEmpty ?? true)
            && snapshotDerived.allSatisfy { $0 == nil }
    }

    /// A real account observation that may absorb another Mac's identity-less failure. Provider-level
    /// cost envelopes and debug mocks are not accounts and must not hide a real provider's error.
    static func isPresentableObservation(_ provider: ProviderUsageSnapshot) -> Bool {
        guard !self.isFailureOnly(provider), !provider.isProviderLevelCostEnvelope else { return false }
        if provider.providerID.hasPrefix("_mock_") { return false }
        if let email = provider.accountEmail, email.hasSuffix(".test") { return false }
        return true
    }

    /// Which Mac supplied the shown observation and which other entries currently report a failure.
    /// Each entry is its Mac's latest state, so a failure stays listed until that Mac succeeds;
    /// comparing timestamps would make the notice flicker as the Macs refresh in turn.
    /// `sourceCapturedAt` is the shown quota's capture time (Kimi may take quota from another entry).
    static func sourceReport(
        group: [ProviderUsageSnapshot],
        sourcePosition: Int?,
        sourceCapturedAt shownCapturedAt: Date,
        deviceIDs: [String],
        deviceNames: [String],
        reportedAt: [Date],
        deviceSyncedAt: [Date]? = nil,
        absorbedAccountIdentities: [String] = []) -> SyncProviderSourceReport
    {
        let sourceCapturedAt = sourcePosition.map { _ in shownCapturedAt }
        let failures = group.indices.compactMap { position -> SyncProviderSourceReport.Failure? in
            // Errors, and Macs that explain why they have no data, are worth telling the user about.
            let explainsMissingData = Self.isFailureOnly(group[position])
                && !(group[position].statusMessage?.isEmpty ?? true)
            guard position != sourcePosition, group[position].isError || explainsMissingData else { return nil }
            return SyncProviderSourceReport.Failure(
                deviceID: deviceIDs[position],
                deviceName: deviceNames[position],
                reportedAt: reportedAt[position],
                message: group[position].statusMessage,
                deviceSyncedAt: deviceSyncedAt?[position],
                isError: group[position].isError)
        }
        .sorted { $0.reportedAt == $1.reportedAt ? $0.deviceID > $1.deviceID : $0.reportedAt > $1.reportedAt }
        return SyncProviderSourceReport(
            sourceDeviceID: sourcePosition.map { deviceIDs[$0] },
            sourceDeviceName: sourcePosition.map { deviceNames[$0] },
            sourceCapturedAt: sourceCapturedAt,
            failures: failures,
            deviceCount: Set(deviceIDs).count,
            absorbedAccountIdentities: absorbedAccountIdentities)
    }

    static func effectiveIdentifiers(for provider: ProviderUsageSnapshot) -> [String] {
        if let explicit = provider.accountIdentities, !explicit.isEmpty {
            // Real account/org/email identities merge the same account across
            // Macs. A per-install token UUID remains available for record,
            // cache and card uniqueness but must not split that stable group.
            // When the Mac only had an editable label fallback it emits no
            // email identity, so the record identity becomes authoritative.
            let recordPrefix = "\(provider.providerID):record:"
            let stable = explicit.filter { !$0.hasPrefix(recordPrefix) }
            return stable.isEmpty ? explicit : stable
        }
        if let accountRecordKey = provider.accountRecordKey, !accountRecordKey.isEmpty {
            return ["\(provider.providerID):record:\(accountRecordKey)"]
        }
        if let normalized = AccountIdentityNormalize.normalize(provider.accountEmail) {
            return ["\(provider.providerID):email:\(normalized)"]
        }
        return ["\(provider.providerID):legacy-no-identity"]
    }

    static func semverLessThan(_ lhs: String, _ rhs: String) -> Bool {
        let lhsParts = lhs.split(separator: ".").map(String.init)
        let rhsParts = rhs.split(separator: ".").map(String.init)
        let count = max(lhsParts.count, rhsParts.count)
        for i in 0..<count {
            let l = i < lhsParts.count ? lhsParts[i] : "0"
            let r = i < rhsParts.count ? rhsParts[i] : "0"
            if let li = Int(l), let ri = Int(r) {
                if li != ri { return li < ri }
            } else if l != r {
                return l < r
            }
        }
        return false
    }

    static func partitionLinkages(
        _ linkages: [ProviderAccountLinkage]) -> (merges: [ProviderAccountLinkage], unmerges: [
        ProviderAccountLinkage
    ]) {
        var merges: [ProviderAccountLinkage] = []
        var unmerges: [ProviderAccountLinkage] = []
        for linkage in linkages {
            if linkage.unmerge {
                unmerges.append(linkage)
            } else {
                merges.append(linkage)
            }
        }
        return (merges, unmerges)
    }

    static func suppressedEdges(
        unmergeLinkages: [ProviderAccountLinkage]) -> Set<String>
    {
        var keys = Set<String>()
        for record in unmergeLinkages {
            keys.insert(Self.linkageKey(record))
        }
        return keys
    }

    static func isLinkageSuppressed(
        _ linkage: ProviderAccountLinkage,
        by suppressedKeys: Set<String>) -> Bool
    {
        suppressedKeys.contains(self.linkageKey(linkage))
    }

    static func indices(
        forProviderID providerID: String,
        in allProviders: [ProviderUsageSnapshot]) -> [Int]
    {
        var indices: [Int] = []
        for (idx, provider) in allProviders.enumerated()
            where provider.providerID == providerID
        {
            indices.append(idx)
        }
        return indices
    }

    private static func linkageKey(_ linkage: ProviderAccountLinkage) -> String {
        let sorted = linkage.linkedIdentifiers.sorted()
        return "\(linkage.providerID)|\(sorted.joined(separator: ","))"
    }

    private static func latestNonNil<T>(
        _ entries: [ProviderUsageSnapshot],
        sourceDeviceIDs: [String],
        _ keyPath: KeyPath<ProviderUsageSnapshot, T?>) -> T?
    {
        precondition(entries.count == sourceDeviceIDs.count)
        return entries.indices
            .sorted { lhs, rhs in
                if entries[lhs].lastUpdated != entries[rhs].lastUpdated {
                    return entries[lhs].lastUpdated > entries[rhs].lastUpdated
                }
                return sourceDeviceIDs[lhs] > sourceDeviceIDs[rhs]
            }
            .first(where: { entries[$0][keyPath: keyPath] != nil })
            .flatMap { entries[$0][keyPath: keyPath] }
    }

    /// Codex reset credits are read separately from quota; the newest credit read wins (Research 077), so a Mac
    /// whose quota refreshed later but whose credit list is older cannot bring back a used credit.
    private static func latestCodexResetCredits(
        _ entries: [ProviderUsageSnapshot],
        sourceDeviceIDs: [String]) -> SyncCodexResetCredits?
    {
        precondition(entries.count == sourceDeviceIDs.count)
        return entries.indices.filter { entries[$0].codexResetCredits != nil }
            .max { lhs, rhs in
                let left = entries[lhs].codexResetCredits?.updatedAt ?? .distantPast
                let right = entries[rhs].codexResetCredits?.updatedAt ?? .distantPast
                if left != right { return left < right }
                if entries[lhs].lastUpdated != entries[rhs].lastUpdated {
                    return entries[lhs].lastUpdated < entries[rhs].lastUpdated
                }
                return sourceDeviceIDs[lhs] < sourceDeviceIDs[rhs]
            }
            .flatMap { entries[$0].codexResetCredits }
    }

    /// Reset inventories age independently of quota refreshes; an empty inventory is an authoritative
    /// observation, so the newest observation wins even when it lists nothing.
    private static func latestResetCreditInventory(
        _ entries: [ProviderUsageSnapshot],
        sourceDeviceIDs: [String]) -> SyncResetCreditInventory?
    {
        precondition(entries.count == sourceDeviceIDs.count)
        return entries.indices.filter { entries[$0].resetCreditInventory != nil }
            .max { lhs, rhs in
                let left = entries[lhs].resetCreditInventory?.updatedAt ?? .distantPast
                let right = entries[rhs].resetCreditInventory?.updatedAt ?? .distantPast
                if left != right { return left < right }
                return sourceDeviceIDs[lhs] < sourceDeviceIDs[rhs]
            }
            .flatMap { entries[$0].resetCreditInventory }
    }

    /// Balance observations age independently of quota refreshes; zero is an authoritative observation.
    private static func latestProviderAmount(
        _ entries: [ProviderUsageSnapshot],
        sourceDeviceIDs: [String]) -> SyncProviderAmount?
    {
        precondition(entries.count == sourceDeviceIDs.count)
        return entries.indices.filter { entries[$0].providerAmount != nil }
            .sorted { lhs, rhs in
                let left = entries[lhs].providerAmount?.observedAt ?? entries[lhs].lastUpdated
                let right = entries[rhs].providerAmount?.observedAt ?? entries[rhs].lastUpdated
                return left == right ? sourceDeviceIDs[lhs] > sourceDeviceIDs[rhs] : left > right
            }
            .first.flatMap { entries[$0].providerAmount }
    }

    /// Budget observations age independently of quota refreshes.
    private static func latestBudget(
        _ entries: [ProviderUsageSnapshot],
        sourceDeviceIDs: [String]) -> SyncBudgetSnapshot?
    {
        precondition(entries.count == sourceDeviceIDs.count)
        return entries.indices.filter { entries[$0].budget != nil }
            .sorted { lhs, rhs in
                let left = entries[lhs].budget?.observedAt ?? entries[lhs].lastUpdated
                let right = entries[rhs].budget?.observedAt ?? entries[rhs].lastUpdated
                return left == right ? sourceDeviceIDs[lhs] > sourceDeviceIDs[rhs] : left > right
            }
            .first.flatMap { entries[$0].budget }
    }

    /// A pre-v0.41 Mac reports both Claude Max tiers as a generic label. During
    /// a rolling upgrade, keep the specific label from a v0.41+ Mac only when
    /// the freshest generic writer is provably old. A current or unknown-version
    /// generic value remains authoritative so a real plan change cannot go stale.
    private static func mergedLoginMethod(
        _ entries: [ProviderUsageSnapshot],
        sourceAppVersions: [String?],
        sourceDeviceIDs: [String]) -> String?
    {
        precondition(entries.count == sourceDeviceIDs.count)
        let newestNonNilIndex = entries.indices
            .sorted { lhs, rhs in
                if entries[lhs].lastUpdated != entries[rhs].lastUpdated {
                    return entries[lhs].lastUpdated > entries[rhs].lastUpdated
                }
                return sourceDeviceIDs[lhs] > sourceDeviceIDs[rhs]
            }
            .first(where: { entries[$0].loginMethod != nil })
        guard let newestNonNilIndex else { return nil }

        let latest = entries[newestNonNilIndex].loginMethod
        guard entries[newestNonNilIndex].providerID == "claude",
              latest == "Claude Max" || latest == "Max",
              let sourceVersion = sourceAppVersions[newestNonNilIndex],
              Self.semverLessThan(sourceVersion, "0.41.0")
        else {
            return latest
        }

        let specificMaxLabels: Set = ["Claude Max 5x", "Claude Max 20x"]
        return entries.indices
            .sorted { lhs, rhs in
                if entries[lhs].lastUpdated != entries[rhs].lastUpdated {
                    return entries[lhs].lastUpdated > entries[rhs].lastUpdated
                }
                return sourceDeviceIDs[lhs] > sourceDeviceIDs[rhs]
            }
            .compactMap { entries[$0].loginMethod }
            .first(where: specificMaxLabels.contains) ?? latest
    }

    /// Kimi, Claude, and Alibaba Token Plan added named lanes over several Mac
    /// releases. Preserve a lane supplied by any active writer while taking
    /// overlapping values from the freshest writer. Providers with fixed lane
    /// semantics then restore their canonical mobile order; Claude keeps
    /// freshest-writer order followed by missing lanes.
    private static func mergedRateWindows(
        _ entries: [ProviderUsageSnapshot],
        base: ProviderUsageSnapshot) -> [SyncRateWindow]
    {
        guard base.providerID == "kimi"
            || base.providerID == "claude"
            || base.providerID == "alibabatokenplan"
        else {
            return base.rateWindows
        }

        if base.providerID == "kimi", base.rateWindows.contains(where: { $0.blockingQuota != nil }) {
            // Availability and raw quota metadata belong to one observation.
            // Older writers must not append a lane suggesting access is available.
            return base.rateWindows
        }

        var merged = base.rateWindows
        var seenLabels = Set(merged.compactMap(Self.normalizedRateWindowLabel))
        for entry in entries.sorted(by: { $0.lastUpdated > $1.lastUpdated }) {
            for window in entry.rateWindows {
                guard let label = Self.normalizedRateWindowLabel(window),
                      seenLabels.insert(label).inserted
                else {
                    continue
                }
                merged.append(window)
            }
        }

        let preferredOrder: [String: Int]
        switch base.providerID {
        case "kimi":
            preferredOrder = [
                "weekly": 0,
                "rate limit": 1,
                "monthly": 2,
                "code 7-day": 3,
            ]
        case "alibabatokenplan":
            preferredOrder = [
                "5-hour": 0,
                "weekly": 1,
                "credits": 2,
            ]
        default:
            return merged
        }
        return merged.enumerated().sorted { lhs, rhs in
            let lhsRank = Self.normalizedRateWindowLabel(lhs.element)
                .flatMap { preferredOrder[$0] } ?? Int.max
            let rhsRank = Self.normalizedRateWindowLabel(rhs.element)
                .flatMap { preferredOrder[$0] } ?? Int.max
            return lhsRank == rhsRank ? lhs.offset < rhs.offset : lhsRank < rhsRank
        }.map(\.element)
    }

    /// A pre-v0.48 writer decodes the additive `details` field as an empty
    /// array, so it must not erase data from a newer Mac during a rolling
    /// upgrade. Conversely, an empty array emitted by a v0.48+ writer is an
    /// authoritative clear and must not revive stale detail cards.
    private static func mergedDetails(
        _ entries: [ProviderUsageSnapshot],
        sourceAppVersions: [String?],
        sourceDeviceIDs: [String]) -> [SyncProviderDetailSection]
    {
        precondition(entries.count == sourceAppVersions.count)
        precondition(entries.count == sourceDeviceIDs.count)

        let detailsCapableIndices = entries.indices.filter { index in
            if !entries[index].details.isEmpty {
                // Non-empty wire data proves capability even when legacy
                // records omitted or misreported the app version.
                return true
            }
            guard let sourceVersion = sourceAppVersions[index] else {
                return false
            }
            return !Self.semverLessThan(sourceVersion, "0.48.0")
        }

        return detailsCapableIndices.max { lhs, rhs in
            if entries[lhs].lastUpdated != entries[rhs].lastUpdated {
                return entries[lhs].lastUpdated < entries[rhs].lastUpdated
            }
            return sourceDeviceIDs[lhs] < sourceDeviceIDs[rhs]
        }.map { entries[$0].details } ?? []
    }

    private static func normalizedRateWindowLabel(_ window: SyncRateWindow) -> String? {
        guard let label = window.label?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty
        else {
            return nil
        }
        return label.lowercased()
    }

    /// Only a block-capable Kimi writer can authoritatively clear monthly exhaustion.
    /// Explicit metadata proves capability even when writer version is unavailable.
    private static func kimiQuotaBaseIndex(
        _ entries: [ProviderUsageSnapshot],
        sourceQuotaSources: [SyncProviderQuotaSource]) -> Int?
    {
        guard entries.first?.providerID == "kimi" else { return nil }
        let captures = entries.indices.map { sourceQuotaSources[$0].capturedAt ?? entries[$0].lastUpdated }
        let capable = entries.indices.filter { index in
            let entry = entries[index]
            if ([entry.primary, entry.secondary].compactMap(\.self) + entry.rateWindows)
                .contains(where: { $0.blockingQuota != nil })
            {
                return true
            }
            if Self.kimiMonthlyBlocker(entry, capturedAt: captures[index]) != nil { return true }
            let windows = [entry.primary, entry.secondary].compactMap(\.self) + entry.rateWindows
            guard !(sourceQuotaSources[index].isError ?? entry.isError),
                  windows.contains(where: {
                      $0.id == "kimi-monthly" && $0.usageKnown && !$0.isSyntheticPlaceholder &&
                          $0.usedPercent.isFinite && (0..<100).contains($0.usedPercent)
                  }),
                  let version = sourceQuotaSources[index].appVersion
            else { return false }
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 3,
                  parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && Int($0) != nil })
            else { return false }
            return !Self.semverLessThan(version, "0.70.0")
        }
        return capable.max { lhs, rhs in
            if captures[lhs] != captures[rhs] {
                return captures[lhs] < captures[rhs]
            }
            if sourceQuotaSources[lhs].publicationTimestamp != sourceQuotaSources[rhs].publicationTimestamp {
                return sourceQuotaSources[lhs].publicationTimestamp < sourceQuotaSources[rhs].publicationTimestamp
            }
            return sourceQuotaSources[lhs].deviceID < sourceQuotaSources[rhs].deviceID
        }
    }

    /// Legacy writers can prove exhaustion even though they cannot prove an authoritative clear.
    private static func kimiMonthlyBlocker(
        _ entry: ProviderUsageSnapshot,
        capturedAt: Date) -> SyncRateWindow?
    {
        ([entry.primary, entry.secondary].compactMap(\.self) + entry.rateWindows).first {
            $0.id == "kimi-monthly" && $0.usageKnown && !$0.isSyntheticPlaceholder &&
                $0.usedPercent.isFinite && $0.usedPercent >= 100 &&
                ($0.resetsAt.map { $0 > capturedAt } ?? true)
        }
    }

    /// Apply the same longer-pool availability semantics as the Mac to legacy raw observations.
    private static func kimiEffectiveWindow(
        _ window: SyncRateWindow,
        blocker: SyncRateWindow?,
        capturedAt: Date) -> SyncRateWindow
    {
        guard let blocker, window.usageKnown, !window.isSyntheticPlaceholder,
              window.blockingQuota == nil,
              (window.windowMinutes ?? 300) < (blocker.windowMinutes ?? 43200)
        else { return window }
        let ownExhausted = window.usedPercent >= 100 && (window.resetsAt.map { $0 > capturedAt } ?? true)
        let reset: Date? = if ownExhausted {
            if let ownReset = window.resetsAt, let monthlyReset = blocker.resetsAt {
                max(ownReset, monthlyReset)
            } else {
                nil
            }
        } else {
            blocker.resetsAt
        }
        return SyncRateWindow(
            id: window.id,
            label: window.label,
            usedPercent: 100,
            usageKnown: window.usageKnown,
            windowMinutes: window.windowMinutes,
            period: window.period,
            resetsAt: reset,
            resetDescription: !ownExhausted && reset == nil ? blocker.resetDescription : nil,
            nextRegenPercent: nil,
            isSyntheticPlaceholder: window.isSyntheticPlaceholder,
            blockingQuota: SyncBlockingQuota(
                windowID: "kimi-monthly",
                rawUsedPercent: window.usedPercent,
                rawResetsAt: window.resetsAt,
                rawResetDescription: window.resetDescription,
                rawNextRegenPercent: window.nextRegenPercent),
            balanceDescription: window.balanceDescription)
    }

    private static func mergeProviderEntries(
        _ entries: [ProviderUsageSnapshot],
        sourceWriters: (appVersions: [String?], quotaSources: [SyncProviderQuotaSource]),
        sourceDeviceIDs: [String],
        sourceSyncTimestamps: [Date],
        sourceHistoryTimestamps: [Date],
        sumLocalCosts: Bool = true,
        prefersObservations: Bool = true) -> (provider: ProviderUsageSnapshot, quotaSourceIndex: Int)
    {
        let sourceAppVersions = sourceWriters.appVersions
        let sourceQuotaSources = sourceWriters.quotaSources
        precondition(entries.count == sourceDeviceIDs.count)
        precondition(entries.count == sourceSyncTimestamps.count)
        precondition(entries.count == sourceQuotaSources.count)
        precondition(entries.count == sourceHistoryTimestamps.count)
        // Quota, status, account and details come only from real observations. A newer
        // failure-only entry from another Mac is not data; it stays visible per device instead.
        let observedIndices = prefersObservations
            ? entries.indices.filter { !Self.isFailureOnly(entries[$0]) } : Array(entries.indices)
        let presentationIndices = observedIndices.isEmpty ? Array(entries.indices) : observedIndices
        let presentationEntries = presentationIndices.map { entries[$0] }
        let presentationAppVersions = presentationIndices.map { sourceAppVersions[$0] }
        let presentationDeviceIDs = presentationIndices.map { sourceDeviceIDs[$0] }
        let baseIndex = presentationIndices.max { lhs, rhs in
            if entries[lhs].lastUpdated != entries[rhs].lastUpdated {
                return entries[lhs].lastUpdated < entries[rhs].lastUpdated
            }
            return sourceDeviceIDs[lhs] < sourceDeviceIDs[rhs]
        }!
        let kimiQuotaIndex = Self.kimiQuotaBaseIndex(
            entries,
            sourceQuotaSources: sourceQuotaSources)
        let base = entries[baseIndex]
        let quotaIndex = kimiQuotaIndex ?? baseIndex
        let quotaBase = entries[quotaIndex]
        let quotaCapturedAt = sourceQuotaSources[quotaIndex].capturedAt ?? quotaBase.lastUpdated
        let kimiBlocker = kimiQuotaIndex != nil
            ? Self.kimiMonthlyBlocker(quotaBase, capturedAt: quotaCapturedAt) : nil
        let isLocalCost = Self.usesLocalCostMerge(providerID: base.providerID)
        let costState: (summary: SyncCostSummary?, cleared: Bool?) = if isLocalCost, sumLocalCosts {
            if let summary = self.mergeCostSummaries(entries, sourceSyncTimestamps: sourceSyncTimestamps) {
                (summary, nil)
            } else {
                (nil, entries.contains(where: { $0.costSummaryCleared == true }) ? true : nil)
            }
        } else {
            Self.latestCostState(
                entries,
                sourceDeviceIDs: sourceDeviceIDs,
                sourceSyncTimestamps: sourceSyncTimestamps)
        }

        let mergedUtilization = Self.mergeUtilizationHistories(
            entries.indices.compactMap { index in
                entries[index].utilizationHistory.map {
                    (series: $0, publishedAt: sourceHistoryTimestamps[index], deviceID: sourceDeviceIDs[index])
                }
            })

        return (ProviderUsageSnapshot(
            providerID: base.providerID,
            providerName: base.providerName,
            primary: quotaBase.primary.map {
                Self.kimiEffectiveWindow($0, blocker: kimiBlocker, capturedAt: quotaCapturedAt)
            },
            secondary: quotaBase.secondary.map {
                Self.kimiEffectiveWindow($0, blocker: kimiBlocker, capturedAt: quotaCapturedAt)
            },
            accountEmail: base.accountEmail,
            loginMethod: Self.mergedLoginMethod(
                presentationEntries,
                sourceAppVersions: presentationAppVersions,
                sourceDeviceIDs: presentationDeviceIDs),
            statusMessage: base.statusMessage,
            isError: base.isError,
            lastUpdated: base.lastUpdated,
            costSummary: costState.summary,
            costSummaryCleared: costState.cleared,
            budget: Self.latestBudget(entries, sourceDeviceIDs: sourceDeviceIDs),
            subscriptionExpiresAt: Self.latestNonNil(
                entries, sourceDeviceIDs: sourceDeviceIDs, \.subscriptionExpiresAt),
            subscriptionRenewsAt: Self.latestNonNil(
                entries, sourceDeviceIDs: sourceDeviceIDs, \.subscriptionRenewsAt),
            subscriptionExpiresOn: Self.latestNonNil(
                entries, sourceDeviceIDs: sourceDeviceIDs, \.subscriptionExpiresOn),
            subscriptionRenewsOn: Self.latestNonNil(
                entries, sourceDeviceIDs: sourceDeviceIDs, \.subscriptionRenewsOn),
            rateWindows: kimiQuotaIndex != nil ? quotaBase.rateWindows.map {
                Self.kimiEffectiveWindow($0, blocker: kimiBlocker, capturedAt: quotaCapturedAt)
            } : Self.mergedRateWindows(presentationEntries, base: base),
            utilizationHistory: mergedUtilization,
            perplexityCredits: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.perplexityCredits),
            accountIdentities: Self.latestNonNil(
                presentationEntries, sourceDeviceIDs: presentationDeviceIDs, \.accountIdentities),
            quotaWarnings: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.quotaWarnings),
            openAIAPIDashboard: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.openAIAPIDashboard),
            zaiHourlyUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.zaiHourlyUsage),
            kiroCredits: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.kiroCredits),
            bedrockCost: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.bedrockCost),
            moonshotBalance: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.moonshotBalance),
            antigravityAccounts: Self.latestNonNil(
                presentationEntries, sourceDeviceIDs: presentationDeviceIDs, \.antigravityAccounts),
            grokBilling: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.monthlyGrokBilling),
            elevenLabsCredits: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.elevenLabsCredits),
            deepgramUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.deepgramUsage),
            groqMetrics: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.groqMetrics),
            llmProxyStats: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.llmProxyStats),
            claudeAdminUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.claudeAdminUsage),
            claudeExtraUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.claudeExtraUsage),
            openCodeGoZenBalance: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.openCodeGoZenBalance),
            minimaxBilling: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.minimaxBilling),
            codexWorkspace: Self.latestNonNil(
                presentationEntries, sourceDeviceIDs: presentationDeviceIDs, \.codexWorkspace),
            openRouterStats: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.openRouterStats),
            azureOpenAIInfo: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.azureOpenAIInfo),
            alibabaTokenPlan: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.alibabaTokenPlan),
            deepSeekUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.deepSeekUsage),
            codexResetCredits: Self.latestCodexResetCredits(entries, sourceDeviceIDs: sourceDeviceIDs),
            usageDataConfidence: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.usageDataConfidence),
            crossModelUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.crossModelUsage),
            wayfinderUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.wayfinderUsage),
            sub2APIUsage: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.sub2APIUsage),
            providerAmount: Self.latestProviderAmount(entries, sourceDeviceIDs: sourceDeviceIDs),
            accountRecordKey: Self.latestNonNil(
                presentationEntries, sourceDeviceIDs: presentationDeviceIDs, \.accountRecordKey),
            accountOrganization: Self.latestNonNil(
                presentationEntries, sourceDeviceIDs: presentationDeviceIDs, \.accountOrganization),
            zoomMateCredits: Self.latestNonNil(entries, sourceDeviceIDs: sourceDeviceIDs, \.zoomMateCredits),
            resetCreditInventory: Self.latestResetCreditInventory(entries, sourceDeviceIDs: sourceDeviceIDs),
            details: Self.mergedDetails(
                presentationEntries,
                sourceAppVersions: presentationAppVersions,
                sourceDeviceIDs: presentationDeviceIDs),
            providerIconMonogram: Self.latestNonNil(
                entries, sourceDeviceIDs: sourceDeviceIDs, \.providerIconMonogram),
            providerIconTintHex: Self.latestNonNil(
                entries, sourceDeviceIDs: sourceDeviceIDs, \.providerIconTintHex)), kimiQuotaIndex ?? baseIndex)
    }

    /// Select non-additive cost data by the cost source's own freshness.
    /// Provider `lastUpdated` describes the quota/usage card and can advance
    /// independently of billing data, so it must not decide which cost wins.
    private static func latestCostState(
        _ entries: [ProviderUsageSnapshot],
        sourceDeviceIDs: [String],
        sourceSyncTimestamps: [Date]) -> (summary: SyncCostSummary?, cleared: Bool?)
    {
        precondition(entries.count == sourceDeviceIDs.count)
        precondition(entries.count == sourceSyncTimestamps.count)
        let candidates = entries.indices.filter {
            entries[$0].costSummary != nil || entries[$0].costSummaryCleared == true
        }
        guard let winner = candidates.max(by: { lhs, rhs in
            let lhsFreshness = entries[lhs].costSummary?.sourceUpdatedAt
                ?? sourceSyncTimestamps[lhs]
            let rhsFreshness = entries[rhs].costSummary?.sourceUpdatedAt
                ?? sourceSyncTimestamps[rhs]
            if lhsFreshness != rhsFreshness {
                return lhsFreshness < rhsFreshness
            }
            if sourceSyncTimestamps[lhs] != sourceSyncTimestamps[rhs] {
                return sourceSyncTimestamps[lhs] < sourceSyncTimestamps[rhs]
            }
            return sourceDeviceIDs[lhs] < sourceDeviceIDs[rhs]
        })
        else { return (nil, nil) }
        // A contradictory entry fails closed: a clear tombstone is
        // authoritative over a simultaneously supplied legacy summary.
        guard entries[winner].costSummaryCleared != true else { return (nil, true) }
        return (entries[winner].costSummary, nil)
    }

    private static func mergeCostSummaries(
        _ providers: [ProviderUsageSnapshot],
        sourceSyncTimestamps: [Date]) -> SyncCostSummary?
    {
        precondition(providers.count == sourceSyncTimestamps.count)
        let sources = providers.indices.compactMap { index -> CostSummarySource? in
            let provider = providers[index]
            guard provider.costSummaryCleared != true, let summary = provider.costSummary else { return nil }
            return CostSummarySource(
                summary: summary,
                snapshotPublishedAt: sourceSyncTimestamps[index])
        }
        let summaries = sources.map(\.summary)
        guard !sources.isEmpty else { return nil }
        if summaries.count == 1 { return summaries[0] }

        let normalizedCurrencies = Set(summaries.map {
            $0.currencyCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? "USD"
        })
        guard normalizedCurrencies.count == 1 else {
            // A local-account merge cannot convert or add different currencies.
            // Keep an unavailable envelope so legacy ledger rows cannot become
            // a fallback USD subtotal after the native metadata disappears.
            return SyncCostSummary(
                sessionCostUSD: nil, sessionTokens: nil,
                last30DaysCostUSD: nil, last30DaysTokens: nil, daily: [],
                currencyCode: "XXX", historyCoverageIsEstablished: false,
                historyWindowIsComparable: false)
        }
        let explicitBucketTimeZones = summaries.compactMap(\.bucketTimeZoneIdentifier)
        let dayBucketsAreCompatible = summaries.allSatisfy { !$0.hasInvalidBucketTimeZoneIdentifier } &&
            (explicitBucketTimeZones.isEmpty ||
                (explicitBucketTimeZones.count == summaries.count && Set(explicitBucketTimeZones).count == 1))
        let mergedBucketTimeZoneIdentifier = dayBucketsAreCompatible
            ? explicitBucketTimeZones.first
            : nil

        var dailyByKey: [String: DailyCostAccumulator] = [:]

        for summary in summaries {
            for point in summary.reportingPeriodDaily {
                dailyByKey[point.dayKey, default: .init(dayKey: point.dayKey)].ingest(point)
            }
        }

        // A modern source that is incomplete or older than its publishing
        // envelope cannot silently contribute an assumed zero for a day
        // reported by a sibling Mac. Preserve that missing-source uncertainty
        // on the merged day so every downstream consumer sees the same
        // lower-bound status. A complete, current modern source may omit a
        // zero-usage day, while a legacy nil keeps its historical behavior.
        let mergedDayKeys = Array(dailyByKey.keys)
        for source in sources {
            let summary = source.summary
            let reportedDayKeys = Set(summary.reportingPeriodDaily.map(\.dayKey))
            // `SyncedUsageSnapshot.syncTimestamp` is the actual publication
            // time. The provider usage timestamp is refreshed independently
            // and can be older than cost, so it is not a valid window anchor.
            // The producer's source date defines where its scanned window
            // starts. A later CloudKit publication only extends the interval
            // whose missing rows remain uncertain; it must not shift the
            // already-scanned window forward.
            let sourceAnchorKey = summary.sourceDayKey
                ?? summary.sourceUpdatedAt.map(summary.costDayKey)
                ?? summary.costDayKey(for: source.snapshotPublishedAt)
            let coverageEndKey = max(
                summary.costDayKey(for: source.snapshotPublishedAt),
                sourceAnchorKey)
            let coverageStartKey = Self.logicalDayKey(
                byAdding: -(max(1, min(summary.reportingPeriodHistoryDays ?? 30, 365)) - 1),
                to: sourceAnchorKey) ?? sourceAnchorKey
            let sessionDayKey = summary.sessionDayKey
                ?? summary.sourceDayKey
                ?? summary.sourceUpdatedAt.map(summary.costDayKey)
            for dayKey in mergedDayKeys
                where dayKey >= coverageStartKey && dayKey <= coverageEndKey &&
                !reportedDayKeys.contains(dayKey)
            {
                // A non-nil session amount is the source's explicit Today
                // fallback. Fold it into the sibling's dated Today row so the
                // merged daily-preferred consumer retains both contributions.
                if dayKey == sessionDayKey,
                   summary.sessionCostIsKnown == true,
                   let sessionCost = summary.sessionCostUSD
                {
                    dailyByKey[dayKey]?.ingest(SyncDailyPoint(
                        dayKey: dayKey,
                        costUSD: sessionCost,
                        totalTokens: summary.sessionTokens ?? 0,
                        costIsKnown: true,
                        requestCount: summary.sessionRequests,
                        tokenCountIsKnown: summary.sessionTokens != nil))
                    continue
                }
                let scanIsIncomplete = summary.reportingPeriodHistoryCoverageIsEstablished == false
                let costSourceIsOlder = sessionDayKey.map { dayKey > $0 } ?? false
                if scanIsIncomplete || costSourceIsOlder {
                    dailyByKey[dayKey]?.ingestMissingIncompleteContribution()
                }
            }
        }

        let mergedDaily = dailyByKey.values
            .sorted { $0.dayKey < $1.dayKey }
            .map { $0.toDailyPoint(forceUnavailable: !dayBucketsAreCompatible) }

        let availableMergedDailyCost = mergedDaily.filter { $0.costIsKnown != false }
        let fallbackDailyCost = availableMergedDailyCost.isEmpty
            ? nil
            : availableMergedDailyCost.reduce(0) { $0 + $1.costUSD }
        let fallbackDailyTokens = mergedDaily.reduce(0) { $0 + $1.totalTokens }

        let windowCosts = summaries.compactMap { summary -> Double? in
            if let cost = summary.reportingPeriodCostUSD { return cost }
            let availableDaily = summary.reportingPeriodDaily.filter { $0.costIsKnown != false }
            return availableDaily.isEmpty ? nil : availableDaily.reduce(0) { $0 + $1.costUSD }
        }
        let windowTokens = summaries.compactMap { summary -> Int? in
            if let tokens = summary.reportingPeriodTokens { return tokens }
            return summary.reportingPeriodDaily.isEmpty
                ? nil
                : summary.reportingPeriodDaily.reduce(0) { $0 + $1.totalTokens }
        }
        let totalCost = windowCosts.isEmpty ? fallbackDailyCost : windowCosts.reduce(0, +)
        let totalTokens = windowTokens.isEmpty ? fallbackDailyTokens : windowTokens.reduce(0, +)

        let sessionFallback = Self.mergedSessionFallback(
            summaries,
            dayBucketsAreCompatible: dayBucketsAreCompatible)
        let windowRequests = summaries.compactMap(\.reportingPeriodRequests).reduce(0, +)
        // A missing period is a legacy rolling window. Normalize it from the
        // old day-count field so old and new rolling writers remain compatible.
        let normalizedHistoryDays = summaries.map {
            max(1, min($0.reportingPeriodHistoryDays ?? 30, 365))
        }
        let normalizedReportingPeriods = zip(summaries, normalizedHistoryDays).map { summary, days in
            summary.reportingPeriod ?? "rolling:\(days)"
        }
        let reportingPeriodsAreCompatible = Set(normalizedReportingPeriods).count == 1
        let isAllTimeWindow = normalizedReportingPeriods.first == "all"
        let monthBoundariesAreCompatible = normalizedReportingPeriods.first != "month-to-date" ||
            self.monthToDateWindowsAreComparable(summaries)
        let historyWindowsAreCompatible = reportingPeriodsAreCompatible && monthBoundariesAreCompatible &&
            (isAllTimeWindow || Set(normalizedHistoryDays).count == 1)
        // Preserve a fully legacy nil label. When rolling windows disagree,
        // report the widest normalized window; All Time writers can have
        // different history lengths while still describing the same period.
        let historyDays = Set(normalizedHistoryDays).count == 1
            ? summaries.compactMap(\.reportingPeriodHistoryDays).max()
            : normalizedHistoryDays.max()
        let reportingPeriod = reportingPeriodsAreCompatible
            ? summaries.compactMap(\.reportingPeriod).first
            : nil
        let historyTotalsAreComparable = historyWindowsAreCompatible && dayBucketsAreCompatible
        let currencyCode = summaries.allSatisfy { $0.currencyCode == nil }
            ? nil : normalizedCurrencies.first
        let hasCompleteProvenance = summaries.allSatisfy { $0.reportingPeriodCostProvenance != nil }
        let meteredCosts = summaries.compactMap(\.reportingPeriodMeteredCostUSD)
        let hasCompleteMeteredCost = meteredCosts.count == summaries.count
        let historyCoverageIsEstablished: Bool? = if !dayBucketsAreCompatible || summaries.contains(where: {
            $0.reportingPeriodHistoryCoverageIsEstablished == false
        }) {
            false
        } else if summaries.allSatisfy({ $0.reportingPeriodHistoryCoverageIsEstablished == true }) {
            true
        } else {
            nil
        }
        // The merged summary is only as fresh as its oldest dated source.
        // Keeping the minimum prevents a current sibling from hiding a stale
        // dashboard-only Mac. Producer day keys avoid re-bucketing those
        // sources in the iPhone's current time zone.
        let sourceUpdatedAt = summaries.compactMap(\.sourceUpdatedAt).min()
        let sourceDayKey = summaries.compactMap { summary in
            summary.sourceDayKey ?? summary.sourceUpdatedAt.map(summary.costDayKey)
        }.min()
        let reportingPeriodSummary: SyncCostPeriodSummary? = if summaries.contains(where: {
            $0.reportingPeriodSummary != nil
        }) {
            SyncCostPeriodSummary(
                costUSD: historyTotalsAreComparable ? totalCost : nil,
                tokens: historyTotalsAreComparable ? totalTokens : nil,
                requests: historyTotalsAreComparable && windowRequests > 0 ? windowRequests : nil,
                daily: mergedDaily,
                historyDays: historyDays,
                isEstimated: summaries.contains(where: { $0.reportingPeriodIsEstimated == true })
                    ? true
                    : nil,
                meteredCostUSD: !historyTotalsAreComparable || !hasCompleteProvenance || !hasCompleteMeteredCost
                    ? nil
                    : meteredCosts.reduce(0, +),
                costProvenance: Self.mergedCostProvenance(summaries),
                coverage: historyTotalsAreComparable ? Self.mergedCostCoverage(summaries) : nil,
                tokenMix: historyTotalsAreComparable ? Self.mergedCostTokenMix(summaries) : nil,
                historyCoverageIsEstablished: historyCoverageIsEstablished,
                historyWindowIsComparable: historyTotalsAreComparable)
        } else {
            nil
        }
        return SyncCostSummary(
            sessionCostUSD: sessionFallback.costUSD,
            sessionTokens: sessionFallback.tokens,
            last30DaysCostUSD: totalCost,
            last30DaysTokens: windowTokens.isEmpty && mergedDaily.isEmpty ? nil : totalTokens,
            daily: mergedDaily,
            isEstimated: summaries.contains(where: { $0.reportingPeriodIsEstimated == true }) ? true : nil,
            historyDays: historyDays,
            reportingPeriod: reportingPeriod,
            sessionRequests: sessionFallback.requests,
            last30DaysRequests: windowRequests > 0 ? windowRequests : nil,
            currencyCode: currencyCode,
            meteredCostUSD: !historyTotalsAreComparable || !hasCompleteProvenance || !hasCompleteMeteredCost
                ? nil
                : meteredCosts.reduce(0, +),
            costProvenance: Self.mergedCostProvenance(summaries),
            coverage: historyTotalsAreComparable ? Self.mergedCostCoverage(summaries) : nil,
            tokenMix: historyTotalsAreComparable ? Self.mergedCostTokenMix(summaries) : nil,
            sourceUpdatedAt: sourceUpdatedAt,
            sourceDayKey: sourceDayKey,
            sessionDayKey: sessionFallback.dayKey,
            bucketTimeZoneIdentifier: mergedBucketTimeZoneIdentifier,
            sessionCostIsKnown: sessionFallback.costIsKnown,
            historyCoverageIsEstablished: historyCoverageIsEstablished,
            historyWindowIsComparable: historyTotalsAreComparable,
            reportingPeriodSummary: reportingPeriodSummary)
    }

    /// Session fallback fields are local-day values, not timeless counters.
    /// Sum only sources from the newest represented cost day so an offline
    /// Mac's yesterday amount can never be relabelled as today's spend. Fully
    /// legacy inputs retain the pre-metadata behavior; a mixed dated/undated
    /// fleet is suppressed because its day alignment cannot be proven.
    private static func mergedSessionFallback(
        _ summaries: [SyncCostSummary],
        dayBucketsAreCompatible: Bool) -> (
        costUSD: Double?, tokens: Int?, requests: Int?, dayKey: String?, costIsKnown: Bool?)
    {
        let candidates = summaries.filter {
            $0.sessionCostUSD != nil || $0.sessionTokens != nil || $0.sessionRequests != nil
        }
        guard !candidates.isEmpty else { return (nil, nil, nil, nil, nil) }

        let dated = candidates.compactMap { summary -> (summary: SyncCostSummary, dayKey: String)? in
            guard let dayKey = summary.sessionDayKey
                ?? summary.sourceDayKey
                ?? summary.sourceUpdatedAt.map(summary.costDayKey)
            else { return nil }
            return (summary, dayKey)
        }
        let selected: [SyncCostSummary]
        let selectedDayKey: String?
        let allSourceDayKeys = summaries.compactMap { summary in
            summary.sourceDayKey
                ?? summary.sourceUpdatedAt.map(summary.costDayKey)
                ?? summary.reportingPeriodDaily.map(\.dayKey).max()
        }
        let hasUnalignedLegacySource = !allSourceDayKeys.isEmpty && allSourceDayKeys.count != summaries.count
        let hasOlderDatedSource: Bool
        if let newestDayKey = dated.map(\.dayKey).max() {
            selected = dated.filter { $0.dayKey == newestDayKey }.map(\.summary)
            selectedDayKey = newestDayKey
            // `sourceDayKey` can advance independently when a dashboard
            // refresh contributes cost rows while the token-backed session
            // remains on an older producer day. Both clocks must participate:
            // otherwise the older Mac's unresolved Today contribution can be
            // hidden behind equal, fresh source-day keys.
            hasOlderDatedSource = allSourceDayKeys.contains { $0 != newestDayKey } ||
                dated.contains { $0.dayKey != newestDayKey }
        } else {
            selected = candidates
            selectedDayKey = nil
            hasOlderDatedSource = false
        }

        let costs = selected.compactMap(\.sessionCostUSD)
        let tokens = selected.compactMap(\.sessionTokens)
        let requests = selected.compactMap(\.sessionRequests)
        let costIsKnown: Bool? = if !dayBucketsAreCompatible || hasUnalignedLegacySource ||
            hasOlderDatedSource || selected.contains(where: {
                $0.sessionCostIsKnown == false
            })
        {
            false
        } else if !costs.isEmpty, selected.allSatisfy({ $0.sessionCostIsKnown == true }) {
            true
        } else {
            nil
        }
        return (
            costs.isEmpty ? nil : costs.reduce(0, +),
            tokens.isEmpty ? nil : tokens.reduce(0, +),
            requests.isEmpty ? nil : requests.reduce(0, +),
            selectedDayKey,
            costIsKnown)
    }

    private static func mergedCostProvenance(_ summaries: [SyncCostSummary]) -> SyncCostProvenance? {
        let values = summaries.compactMap(\.reportingPeriodCostProvenance)
        guard !values.isEmpty, values.count == summaries.count else { return nil }
        if values.contains(.unknown) { return .unknown }
        if values.contains(.sourceRecorded) { return .sourceRecorded }
        if values.contains(.mixed) { return .mixed }
        return Set(values).count == 1 ? values.first : .mixed
    }

    private static func mergedCostCoverage(_ summaries: [SyncCostSummary]) -> SyncCostCoverage? {
        let values = summaries.compactMap(\.reportingPeriodCoverage)
        guard !values.isEmpty, values.count == summaries.count else { return nil }
        return SyncCostCoverage(
            priced: SyncCounterMath.saturatingSum(values.map(\.priced)),
            unpriced: SyncCounterMath.saturatingSum(values.map(\.unpriced)),
            unmetered: SyncCounterMath.saturatingSum(values.map(\.unmetered)),
            estimated: SyncCounterMath.saturatingSum(values.map(\.estimated)))
    }

    private static func mergedCostTokenMix(_ summaries: [SyncCostSummary]) -> SyncCostTokenMix? {
        // Do not manufacture a zero-valued mix when every source is idle.
        // At least one writer must have reported an actual token class.
        guard summaries.contains(where: { $0.reportingPeriodTokenMix?.hasAnyValue == true }) else { return nil }

        func sum(_ keyPath: KeyPath<SyncCostTokenMix, Int?>) -> Int? {
            let contributions = summaries.compactMap { summary -> Int? in
                if let value = summary.reportingPeriodTokenMix?[keyPath: keyPath] { return value }
                // A modern writer that established an empty token window is a
                // known-zero contribution, not missing legacy metadata.
                if summary.reportingPeriodHistoryCoverageIsEstablished == true,
                   summary.reportingPeriodTokens == 0
                {
                    return 0
                }
                return nil
            }
            guard contributions.count == summaries.count else { return nil }
            return SyncCounterMath.saturatingSum(contributions)
        }

        let result = SyncCostTokenMix(
            inputTokens: sum(\.inputTokens),
            outputTokens: sum(\.outputTokens),
            cacheReadTokens: sum(\.cacheReadTokens),
            cacheCreationTokens: sum(\.cacheCreationTokens),
            reasoningTokens: sum(\.reasoningTokens))
        return result.hasAnyValue ? result : nil
    }

    private struct CostSummarySource {
        let summary: SyncCostSummary
        let snapshotPublishedAt: Date
    }

    private static func logicalDayKey(byAdding days: Int, to dayKey: String) -> String? {
        let formatter = self.logicalDayFormatter()
        guard let date = formatter.date(from: dayKey),
              let shifted = formatter.calendar.date(byAdding: .day, value: days, to: date)
        else { return nil }
        return formatter.string(from: shifted)
    }

    private static func logicalDayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Day keys are logical producer dates. UTC makes day arithmetic stable
        // without reinterpreting them in the iPhone's current time zone.
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private struct DailyCostAccumulator {
        let dayKey: String
        var costUSD: Double = 0
        var totalTokens: Int = 0
        var requests: Int = 0
        var requestsUnknown = false
        var tokensUnknown = false
        var modelsUsed: Set<String> = []
        var modelBreakdowns: [String: CostBreakdownAccumulator] = [:]
        var serviceBreakdowns: [String: CostBreakdownAccumulator] = [:]
        var isEstimated = false
        var sawKnownCost = false
        var sawUnknownCost = false
        var sawUnavailableCost = false

        mutating func ingest(_ point: SyncDailyPoint) {
            self.modelsUsed.formUnion(point.modelsUsed ?? [])
            self.costUSD += point.costUSD
            let (tokens, tokenOverflow) = self.totalTokens.addingReportingOverflow(point.totalTokens)
            self.totalTokens = tokenOverflow ? self.totalTokens : tokens
            self.tokensUnknown = self.tokensUnknown || tokenOverflow || point.tokenCountIsKnown == false
            if let count = point.requestCount, count >= 0 {
                let (total, overflow) = self.requests.addingReportingOverflow(count)
                self.requests = overflow ? self.requests : total
                self.requestsUnknown = self.requestsUnknown || overflow
            } else {
                self.requestsUnknown = true
            }
            if point.isEstimated == true {
                self.isEstimated = true
            }
            switch point.costIsKnown {
            case true: self.sawKnownCost = true
            case false: self.sawUnavailableCost = true
            case nil: self.sawUnknownCost = true
            }
            for breakdown in point.modelBreakdowns {
                self.modelBreakdowns[breakdown.label, default: .init()].ingest(breakdown)
            }
            for breakdown in point.serviceBreakdowns {
                self.serviceBreakdowns[breakdown.label, default: .init()].ingest(breakdown)
            }
        }

        mutating func ingestMissingIncompleteContribution() {
            self.sawUnavailableCost = true
            self.requestsUnknown = true
            self.tokensUnknown = true
        }

        func toDailyPoint(forceUnavailable: Bool = false) -> SyncDailyPoint {
            SyncDailyPoint(
                dayKey: self.dayKey,
                costUSD: self.costUSD,
                totalTokens: self.totalTokens,
                modelBreakdowns: Self.sortedBreakdowns(self.modelBreakdowns),
                serviceBreakdowns: Self.sortedBreakdowns(self.serviceBreakdowns),
                isEstimated: self.isEstimated ? true : nil,
                costIsKnown: forceUnavailable ? false : self.mergedCostIsKnown,
                requestCount: forceUnavailable || self.requestsUnknown ? nil : self.requests,
                tokenCountIsKnown: !forceUnavailable && !self.tokensUnknown,
                modelsUsed: self.modelsUsed.isEmpty ? nil : self.modelsUsed.sorted())
        }

        private var mergedCostIsKnown: Bool? {
            if self.sawUnavailableCost { return false }
            if self.sawUnknownCost { return nil }
            return self.sawKnownCost ? true : nil
        }

        private static func sortedBreakdowns(
            _ values: [String: CostBreakdownAccumulator]) -> [SyncCostBreakdown]
        {
            values
                .map { label, accumulator in accumulator.toBreakdown(label: label) }
                .sorted { lhs, rhs in
                    if lhs.costUSD == rhs.costUSD {
                        return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
                    }
                    return lhs.costUSD > rhs.costUSD
                }
        }
    }

    private struct CostBreakdownAccumulator {
        var costUSD: Double = 0
        var isEstimated = false
        var standardCostUSD: Double = 0
        var priorityCostUSD: Double = 0
        var standardTokens: Int = 0
        var priorityTokens: Int = 0
        var hasStandardCost = false
        var hasPriorityCost = false
        var hasStandardTokens = false
        var hasPriorityTokens = false

        mutating func ingest(_ breakdown: SyncCostBreakdown) {
            self.costUSD += breakdown.costUSD
            if breakdown.isEstimated == true {
                self.isEstimated = true
            }
            if let value = breakdown.standardCostUSD {
                self.standardCostUSD += value
                self.hasStandardCost = true
            }
            if let value = breakdown.priorityCostUSD {
                self.priorityCostUSD += value
                self.hasPriorityCost = true
            }
            if let value = breakdown.standardTokens {
                self.standardTokens += value
                self.hasStandardTokens = true
            }
            if let value = breakdown.priorityTokens {
                self.priorityTokens += value
                self.hasPriorityTokens = true
            }
        }

        func toBreakdown(label: String) -> SyncCostBreakdown {
            SyncCostBreakdown(
                label: label,
                costUSD: self.costUSD,
                isEstimated: self.isEstimated ? true : nil,
                standardCostUSD: self.hasStandardCost ? self.standardCostUSD : nil,
                priorityCostUSD: self.hasPriorityCost ? self.priorityCostUSD : nil,
                standardTokens: self.hasStandardTokens ? self.standardTokens : nil,
                priorityTokens: self.hasPriorityTokens ? self.priorityTokens : nil)
        }
    }

    private struct PublishedUtilizationObservation {
        let entry: SyncUtilizationEntry
        let windowMinutes: Int
        let publishedAt: Date
        let deviceID: String
    }

    private static func mergeUtilizationHistories(
        _ histories: [(series: [SyncUtilizationSeries], publishedAt: Date, deviceID: String)])
        -> [SyncUtilizationSeries]?
    {
        var observationsByName: [String: [PublishedUtilizationObservation]] = [:]
        for history in histories where history.publishedAt.timeIntervalSince1970.isFinite {
            for series in history.series where series.windowMinutes > 0 {
                for entry in series.entries {
                    guard entry.capturedAt.timeIntervalSince1970.isFinite,
                          entry.capturedAt <= history.publishedAt,
                          entry.usedPercent.isFinite, (0...100).contains(entry.usedPercent),
                          entry.resetsAt?.timeIntervalSince1970.isFinite ?? true
                    else { continue }
                    observationsByName[series.name, default: []].append(PublishedUtilizationObservation(
                        entry: entry,
                        windowMinutes: series.windowMinutes,
                        publishedAt: history.publishedAt,
                        deviceID: history.deviceID))
                }
            }
        }

        var result: [SyncUtilizationSeries] = []
        for (name, observations) in observationsByName {
            // One real observation per capture timestamp. A later publication
            // wins conflicts; stable device identity breaks ties. This agrees
            // with the per-series/capture key used by local persistence.
            let sorted = observations.sorted { lhs, rhs in
                if lhs.entry.capturedAt != rhs.entry.capturedAt {
                    return lhs.entry.capturedAt < rhs.entry.capturedAt
                }
                if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt < rhs.publishedAt }
                if lhs.deviceID != rhs.deviceID { return lhs.deviceID < rhs.deviceID }
                if lhs.windowMinutes != rhs.windowMinutes { return lhs.windowMinutes < rhs.windowMinutes }
                if lhs.entry.resetsAt != rhs.entry.resetsAt {
                    return (lhs.entry.resetsAt ?? .distantPast) < (rhs.entry.resetsAt ?? .distantPast)
                }
                return lhs.entry.usedPercent < rhs.entry.usedPercent
            }
            var byCapture: [Date: PublishedUtilizationObservation] = [:]
            for observation in sorted {
                byCapture[observation.entry.capturedAt] = observation
            }
            guard let freshest = sorted.last else { continue }
            // Durations cannot be mixed: doing so reinterprets old reset
            // cycles as current ones. Keep the freshest observed lane duration.
            let entries = byCapture.values
                .filter { $0.windowMinutes == freshest.windowMinutes }
                .map(\.entry).sorted { $0.capturedAt < $1.capturedAt }
            result.append(SyncUtilizationSeries(
                name: name, windowMinutes: freshest.windowMinutes, entries: entries))
        }
        let order = ["session": 0, "weekly": 1, "opus": 2]
        result.sort { lhs, rhs in
            let left = order[lhs.name] ?? 99
            let right = order[rhs.name] ?? 99
            return left == right ? lhs.name < rhs.name : left < right
        }
        return result.isEmpty ? nil : result
    }
}

private struct MergeUnionFind {
    private var parent: [Int]

    init(count: Int) {
        self.parent = Array(0..<count)
    }

    mutating func find(_ x: Int) -> Int {
        if self.parent[x] != x {
            self.parent[x] = self.find(self.parent[x])
        }
        return self.parent[x]
    }

    mutating func union(_ a: Int, _ b: Int) {
        let ra = self.find(a)
        let rb = self.find(b)
        if ra != rb {
            self.parent[ra] = rb
        }
    }
}

extension ProviderUsageSnapshot {
    fileprivate func withCostWithdrawn() -> ProviderUsageSnapshot {
        var copy = ProviderUsageSnapshot(
            providerID: self.providerID,
            providerName: self.providerName,
            primary: self.primary,
            secondary: self.secondary,
            accountEmail: self.accountEmail,
            loginMethod: self.loginMethod,
            statusMessage: self.statusMessage,
            isError: self.isError,
            lastUpdated: self.lastUpdated,
            costSummary: nil,
            costSummaryCleared: true,
            budget: self.budget,
            subscriptionExpiresAt: self.subscriptionExpiresAt,
            subscriptionRenewsAt: self.subscriptionRenewsAt,
            subscriptionExpiresOn: self.subscriptionExpiresOn,
            subscriptionRenewsOn: self.subscriptionRenewsOn,
            rateWindows: self.rateWindows,
            utilizationHistory: self.utilizationHistory,
            perplexityCredits: self.perplexityCredits,
            accountIdentities: self.accountIdentities,
            quotaWarnings: self.quotaWarnings,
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
        copy.sourceReport = self.sourceReport
        return copy
    }
}

/// Linkages the cross-Mac merger actually applies: merge records that no
/// later "unmerge" record suppresses (unmerging appends an inverse record).
enum UsageCardLinkages {
    static func effective(_ linkages: [ProviderAccountLinkage]) -> [ProviderAccountLinkage] {
        let partition = ProviderSnapshotMerger.partitionLinkages(linkages)
        let suppressed = ProviderSnapshotMerger.suppressedEdges(unmergeLinkages: partition.unmerges)
        return partition.merges.filter { !ProviderSnapshotMerger.isLinkageSuppressed($0, by: suppressed) }
    }
}

extension ProviderUsageSnapshot {
    /// Macs before v0.87 also copied a weekly Grok quota into percentage-only billing. Judged
    /// against this record's own windows only, so another Mac's reading never hides billing.
    var monthlyGrokBilling: SyncGrokBilling? {
        guard let billing = self.grokBilling, billing.monthlySpendUSD == nil,
              let percent = billing.monthlyUsedPercent
        else { return self.grokBilling }
        let windows = self.rateWindows + [self.primary, self.secondary].compactMap(\.self)
        let copiesShortQuota = windows.contains { window in
            guard let minutes = window.windowMinutes, minutes < 28 * 24 * 60 else { return false }
            return window.usedPercent == percent
                && (billing.billingPeriodEndDate == nil || window.resetsAt == billing.billingPeriodEndDate)
        }
        return copiesShortQuota ? nil : billing
    }
}
