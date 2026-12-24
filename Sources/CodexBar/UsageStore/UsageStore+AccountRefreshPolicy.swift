import CodexBarCore

extension UsageStore {
    static let tokenAccountMenuSnapshotLimit = 6

    @discardableResult
    func refreshProviderIncludingOverviewAccounts(
        _ provider: UsageProvider,
        coalesceIfRefreshing: Bool,
        includeOverviewAccounts: Bool) async -> ProviderSnapshotPublicationSource?
    {
        // Provider-specific by design: Codex Overview expands beyond the account-tab layout and batch cap.
        if includeOverviewAccounts, provider == .codex, self.settings.mergedOverviewAllAccounts,
           !self.shouldUseAmbientCodexPATForUsage()
        {
            let accounts = self.freshCodexVisibleAccountProjectionForAccountRefresh().visibleAccounts
            if accounts.count > 1 {
                let requestedIDs = Set(accounts.map(\.id))
                // Keep the whole batch scope after the UI has cleared its completed account IDs.
                let coalescedBatch = coalesceIfRefreshing ? self.codexAccountRefreshBatch : nil
                var canReuseBatch = true
                while !self.codexSettingsRefreshingAccountIDs.isEmpty ||
                    (coalesceIfRefreshing && self.providerRefreshCoordinator
                        .coalescingState(for: provider.instanceID) != nil)
                {
                    guard !Task.isCancelled else { return nil }
                    if let running = self.providerRefreshCoordinator.coalescingState(for: provider.instanceID) {
                        if await self.providerRefreshCoordinator.wait(for: provider.instanceID, state: running)
                            == .retryRequired
                        {
                            canReuseBatch = false
                        }
                    } else {
                        // The batch owner still needs to clear its IDs or start the next batch.
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }
                guard !Task.isCancelled else { return nil }
                if canReuseBatch, let coalescedBatch, coalescedBatch.completed,
                   requestedIDs.isSubset(of: coalescedBatch.accountIDs)
                {
                    return self.codexOverviewSnapshotPublication(for: coalescedBatch)
                }
                guard let batch = await self.refreshCodexAccounts(requestedIDs) else { return nil }
                return self.codexOverviewSnapshotPublication(for: batch)
            }
        }
        return await self.refreshProviderForSnapshotPublication(provider, coalesceIfRefreshing: coalesceIfRefreshing)
    }

    /// Overview refreshes every Codex account in bounded batches. Together they are one complete publication, but
    /// only when each account produced a current row.
    private func codexOverviewSnapshotPublication(
        for batch: CodexAccountRefreshBatch) -> ProviderSnapshotPublicationSource?
    {
        guard batch.completed, let generation = batch.generation,
              batch.accountIDs.allSatisfy({ id in
                  self.codexAccountSnapshots.contains { $0.id == id && $0.snapshot != nil && $0.error == nil }
              })
        else { return nil }
        // Provider-specific by design: only Codex has an all-account Overview batch.
        self.markProviderRefreshSuccessful(.codex, generation: generation)
        return self.completedProviderSnapshotPublication(for: .codex, generation: generation)
    }

    func freshCodexVisibleAccountsForSnapshotHydration() -> [CodexVisibleAccount] {
        self.freshCodexVisibleAccountProjectionForAccountRefresh().visibleAccounts
    }

    func tokenAccounts(for provider: UsageProvider) -> [ProviderTokenAccount] {
        guard let support = TokenAccountSupportCatalog.support(for: provider) else { return [] }
        let source = self.settings.providerConfig(for: provider)?.cookieSource
        return self.settings.tokenAccounts(for: provider).filter { !support.isPassive($0, cookieSource: source) }
    }

    func shouldFetchAllTokenAccounts(provider: UsageProvider, accounts: [ProviderTokenAccount]) -> Bool {
        guard TokenAccountSupportCatalog.support(for: provider) != nil else { return false }
        guard self.settings.effectiveSelectedTokenAccount(for: provider) != nil else { return false }
        guard accounts.count > 1 else { return false }
        // Phase G hotfix — Mac menu layout decides the LOCAL Mac UI
        // (stacked = 1 card per account; segmented = 1 card with
        // top tabs showing only active). But that layout choice MUST
        // NOT gate the CloudKit sync fan-out. If the user has iCloud
        // sync enabled, every token account snapshot needs to flow
        // through `accountSnapshots[provider]` → SyncCoordinator →
        // CloudKit → iPhone — otherwise the user with 2 OpenAI admin
        // keys sees the Mac segmented switcher locally but only 1
        // card on iPhone (Phase G regression discovered in dogfood).
        //
        // Performance note: iCloud sync users were already paying for
        // every provider's API calls every refresh cycle. Per-account
        // fan-out only adds N-1 extra calls per multi-account provider,
        // bounded by `limitedTokenAccounts` upstream.
        if self.settings.iCloudSyncEnabled || self.settings.accountWidgetsEnabled {
            return true
        }
        // Mac-only user (no iCloud sync): preserve upstream's intent
        // — only fan-out when stacked layout actually renders all
        // accounts; segmented layout doesn't need extra fetches.
        return self.settings.multiAccountMenuLayout == .stacked
    }

    func shouldFetchAllCodexVisibleAccounts() -> Bool {
        // PAT is not a per-visible-account credential. Fan-out would fetch the same token for
        // every row and then reject its whoami identity against other accounts.
        guard !self.shouldUseAmbientCodexPATForUsage() else { return false }
        let projection = self.freshCodexVisibleAccountProjectionForAccountRefresh()
        let needsRows = self.settings.multiAccountMenuLayout == .stacked || self.settings.accountWidgetsEnabled ||
            self.settings.iCloudSyncEnabled
        if needsRows, projection.visibleAccounts.count > 1 { return true }
        return !self.pinnedCodexAccountIDs(in: projection.visibleAccounts).isEmpty
    }

    func pinnedCodexAccountIDs(in accounts: [CodexVisibleAccount]) -> Set<String> {
        let pins = self.settings.activeCodexMenuBarPins
        guard !pins.isEmpty else { return [] }
        let unique = CodexMenuBarPin.uniqueAccounts(accounts)
        return Set(pins.compactMap { unique[$0.owner]?.id })
    }
}
