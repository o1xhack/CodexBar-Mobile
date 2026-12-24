import Foundation

/// Runs on the existing serial cost-scan executor. Scratch artifacts are private to this
/// collection epoch; publishing must not replace the user's cost window, roots, or reports.
package final class ProductivityNativeCollector: @unchecked Sendable {
    package struct Plan: Sendable {
        package var normalCodexSource: CodexActiveSource?
        package var normalClaude = false
        package var normalClaudeDirectory: String?
        package var profileHomes: [String] = []
        var normalCodexHome: String?
        var normalClaudeRoots: [URL] = []
        package var normalPi = false
        package var claudeDirectories: [String] = []
        package init() {}
    }

    struct Inputs {
        let now: Date
        let homes: [URL]
        let claudeRoots: [[URL]]
        let piOptions: PiSessionCostScanner.Options
        var normalCache: URL?
    }

    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString,
        isDirectory: true)
    private var codex = ProductivityCodexReader()
    private var initializedHomes = Set<URL>()
    private var pendingFiles: [URL: [URL]] = [:] // File → owning session roots.
    private var inventory = ProductivityCodexInventory()
    private var lastReadPath = ""
    private var visitedClaude = Set<[URL]>()
    private var retryArtifacts = Set<ProductivityNativeSources.Scope>()
    private var retryPi = false
    private var replayAfter: [ProductivityNativeSources.Scope: (stamp: CostUsageClaudeFileStamp, id: String)] = [:]
    private var replayedArtifacts: [ProductivityNativeSources.Scope: CostUsageClaudeFileStamp] = [:]

    package init() {}
    deinit { try? FileManager.default.removeItem(at: self.scratch) }

    package func collect(generation: UUID, replay: Bool, plan: Plan) async throws {
        guard ProductivityFeed.collectionID == generation else { throw CancellationError() }
        let environment = ProcessInfo.processInfo.environment
        let contexts = replay || !plan.normalPi ? await LocalAgentSessionScanner()
            .piSessionProcessContexts(environment: environment) : []
        try await CostUsageScanExecutor.run { cancel in
            func check() throws {
                try cancel()
                guard ProductivityFeed.collectionID == generation else { throw CancellationError() }
            }
            try check()
            let ambient = CodexHomeScope.ambientHomeURL(env: environment)
            var resolved = plan
            let homes = try Self.codexHomes(ambient: ambient, store: FileManagedCodexAccountStore(), plan: &resolved)
            if plan.normalClaude {
                resolved.normalClaudeRoots = ClaudeConfigPaths.costProjectsRoots(
                    accountConfigDirectory: plan.normalClaudeDirectory,
                    environment: environment)
            }
            let roots = [ClaudeConfigPaths.costProjectsRoots(environment: environment)] + plan.claudeDirectories.map {
                ClaudeConfigPaths.costProjectsRoots(accountConfigDirectory: $0, environment: environment)
            }
            try self.collect(
                generation: generation,
                replay: replay,
                plan: resolved,
                inputs: Inputs(
                    now: Date(),
                    homes: homes,
                    claudeRoots: roots,
                    piOptions: .init(environment: environment, processContexts: contexts)),
                check: check)
        }
    }

    static func codexHomes(
        ambient: URL,
        store: any ManagedCodexAccountMetadataLoading,
        plan: inout Plan) throws -> [URL]
    {
        // A damaged registry cannot supply an owner or authorize a managed home. Retry its read next tick.
        let accounts = try Self.readScope { try store.loadAccountMetadata() }
        let owner: String? = switch plan.normalCodexSource {
        case .liveSystem: ambient.path
        case let .managedAccount(id): accounts?.account(id: id)?.managedHomePath
        case let .profileHome(path): path
        case nil: nil
        }
        plan.normalCodexHome = owner.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }
        return [ambient] + ((accounts?.accounts.map(\.managedHomePath) ?? []) + plan.profileHomes).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
    }

    private static func readScope<T>(_ read: () throws -> T) throws -> T? {
        do { return try read() } catch is CancellationError { throw CancellationError() } catch { return nil }
    }

    func collect(
        generation: UUID,
        replay: Bool,
        plan: Plan,
        inputs: Inputs,
        check: @escaping CostUsageScanner.CancellationCheck) throws
    {
        // Ordinary cost scanners can finish their own cache work after an outbox refusal. Inside
        // a feed-only pass, however, the same refusal must stop all subsequent scopes.
        let refused = CostUsageScanExecutor.LockedState(false)
        let submit = ProductivityNativeSources.channel?.submit ?? ProductivityFeed.submit(_:ifCurrent:)
        try ProductivityNativeSources.$channel.withValue(.init(generation: generation) { facts, epoch in
            let accepted = submit(facts, epoch)
            if !accepted { refused.withLock { $0 = true } }
            return accepted
        }) {
            let gate: CostUsageScanner.CancellationCheck = {
                try check()
                if refused.withLock({ $0 }) { throw CancellationError() }
            }
            try self.scan(generation: generation, replay: replay, plan: plan, inputs: inputs, check: gate)
            try gate()
        }
    }

    private func scan(
        generation: UUID,
        replay: Bool,
        plan: Plan,
        inputs: Inputs,
        check: @escaping CostUsageScanner.CancellationCheck) throws
    {
        let now = inputs.now
        let since = now.addingTimeInterval(-30 * 86400)
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: now, calendar: .current)
        let refused = ProductivityNativeSources.refusals.withLock { $0.generation == generation ? $0.scopes : [:] }
        try check()
        try FileManager.default.createDirectory(
            at: self.scratch,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        func send(_ facts: [ProductivityFact]) -> Bool { ProductivityNativeSources
            .send(facts, collectionID: generation)
        }

        // Provider-specific by design: Pi has one session cache, Claude has regular and dashboard manifests,
        // and Codex replays rollout files directly. Retained caches can cover currently unmounted sources.
        var cacheScopes = self.retryArtifacts
            .union(refused.keys.filter { if case .codex = $0 { return false }; return true })
        if replay {
            cacheScopes.insert(.pi(inputs.normalCache))
            for dashboard in [true, false] {
                cacheScopes.insert(.claude(
                    cache: inputs.normalCache,
                    roots: [],
                    dashboard: dashboard))
            }
        }
        var extraRoots = Set<[URL]>()
        for scope in cacheScopes {
            try check()
            let url = scope.evidenceURL
            // Provider-specific by design: a Claude ticket carries its project roots. Rescan them if the manifest
            // is missing or lacks the refused fact. Checking the stamp first avoids creating a lock directory.
            guard let stamp = CostUsageClaudeFileStamp.read(at: url) else {
                if case let .claude(_, roots, _) = scope, refused[scope] != nil { extraRoots.insert(roots) }
                continue
            }
            if refused[scope] == nil, self.replayedArtifacts[scope] == stamp { continue }
            let retained = try Self.readScope { try scope.retainedFacts(since: since, until: now, check: check) }
            if case let .claude(_, roots, _) = scope, let ticket = refused[scope],
               retained?.contains(where: { $0.id == ticket.witness }) != true { extraRoots.insert(roots) }
            guard let facts = retained else {
                self.retryArtifacts.insert(scope)
                continue
            }
            try self.replay(facts, scope: scope, stamp: stamp, accept: send)
            guard CostUsageClaudeFileStamp.read(at: url) == stamp else { continue }
            self.retryArtifacts.remove(scope)
            self.replayedArtifacts[scope] = stamp
            if let ticket = refused[scope], facts.contains(where: { $0.id == ticket.witness }) {
                ProductivityNativeSources.refusals.withLock { $0.accepted(scope, ticket: ticket.id) }
            }
        }

        for roots in Set(inputs.claudeRoots).union(extraRoots) where !roots.isEmpty {
            try check()
            guard replay || !self.visitedClaude.contains(roots) || roots != plan.normalClaudeRoots || extraRoots
                .contains(roots) else { continue }
            guard let cache = try self.scanClaude(roots, range: range, now: now, check: check) else {
                self.visitedClaude.remove(roots)
                continue
            }
            self.visitedClaude.insert(roots)
            if extraRoots.contains(roots) {
                // Provider-specific by design: a rebuilt Claude manifest can acknowledge only tickets for these
                // project roots whose refused fact is present in its fragments.
                let url = CostUsageClaudeCacheIO.cacheFileURL(provider: .claude, cacheRoot: cache)
                guard let stamp = CostUsageClaudeFileStamp.read(at: url) else { continue }
                let artifact = CostUsageClaudeCacheIO.load(provider: .claude, cacheRoot: cache)
                guard let facts = try Self.readScope({ try ProductivityNativeSources.claudeBackfill(
                    artifact: artifact, since: since, until: now, check: check) }) else { continue }
                for (scope, ticket) in refused {
                    guard case let .claude(_, failedRoots, _) = scope, failedRoots == roots,
                          facts.contains(where: { $0.id == ticket.witness }) else { continue }
                    try self.replay(facts, scope: scope, stamp: stamp, accept: send)
                    ProductivityNativeSources.refusals.withLock { $0.accepted(scope, ticket: ticket.id) }
                }
            }
        }
        if replay || self.retryPi || !plan.normalPi {
            try check()
            var options = inputs.piOptions
            options.cacheRoot = self.scratch
            options.refreshMinIntervalSeconds = 0
            // Provider-specific by design: scan Pi's own session entries, not the subset mirrored to a vendor report.
            self.retryPi = try Self.readScope { try PiSessionCostScanner.loadDailyReportResultCancellable(
                provider: .pi,
                since: since,
                until: now,
                now: now,
                options: options,
                checkCancellation: check) } == nil
        }
        try self.collectCodex(
            homes: inputs.homes,
            normalHome: plan.normalCodexHome,
            replay: replay,
            pass: .init(range: range, refused: refused, accept: send, check: check))
    }

    private func scanClaude(
        _ roots: [URL],
        range: CostUsageScanner.CostUsageDayRange,
        now: Date,
        check: @escaping CostUsageScanner.CancellationCheck) throws -> URL?
    {
        try check()
        let cache = self.scratch.appendingPathComponent(ProductivityNativeSources.digest(roots.map(\.path)))
        let result = try Self.readScope {
            // Provider-specific by design: Claude and Vertex share a log format; exclude Vertex rows from Claude facts.
            _ = try CostUsageScanner.loadClaudeReport(
                provider: .claude,
                range: range,
                now: now,
                options: .init(claudeProjectsRoots: roots, cacheRoot: cache, claudeLogProviderFilter: .excludeVertexAI),
                reportContext: .regular,
                checkCancellation: check)
            try check()
            return cache
        }
        // Do not certify an incomplete group, but let readable siblings contribute.
        if result == nil, roots.count > 1 {
            for root in roots {
                _ = try self.scanClaude([root], range: range, now: now, check: check)
            }
        }
        return result
    }

    private func collectCodex(
        homes: [URL],
        normalHome: String?,
        replay: Bool,
        pass: ProductivityCodexReader.Pass) throws
    {
        let homes = Set(homes.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
        self.initializedHomes.formIntersection(homes)
        var warmRoots: [URL: [URL]] = [:], activeRoots = Set<[URL]>()
        let cutoff = CostUsageScanner.localStartOfDay(pass.range.scanSinceKey, calendar: pass.range.calendar)
        for home in homes {
            try pass.check()
            let roots = CostUsageScanner
                .codexSessionsRoots(options: .init(codexSessionsRoot: home.appendingPathComponent(
                    "sessions",
                    isDirectory: true)))
            activeRoots.insert(roots)
            // Repeated recovery/forced passes in one epoch are not new cold starts.
            if !self.initializedHomes.contains(home) {
                for root in roots {
                    try pass.check()
                    let current = CostUsageScanner.listCodexSessionFiles(
                        root: root,
                        scanSinceKey: pass.range.scanSinceKey,
                        scanUntilKey: pass.range.scanUntilKey,
                        includeRecursive: true)
                    let recent = cutoff.map { CostUsageScanner.listCodexRecentlyModifiedFilesRecursive(
                        root: root,
                        modifiedSince: $0) } ?? []
                    for file in current + recent {
                        self.pendingFiles[file] = roots
                    }
                }
                self.initializedHomes.insert(home)
            } else if replay || normalHome != home.path {
                for root in roots {
                    warmRoots[root] = roots
                }
            }
        }
        self.pendingFiles = self.pendingFiles.filter { activeRoots.contains($0.value) }
        try self.inventory.visit(roots: Array(warmRoots.keys), since: cutoff, check: pass.check) { root, file in
            self.pendingFiles[file] = warmRoots[root]
        }
        for scope in pass.refused.keys {
            // Provider-specific by design: a refused Codex rollout needs its session roots to resolve inherited usage.
            guard case let .codex(file) = scope else { continue }
            self.pendingFiles[file] = activeRoots
                .first { roots in roots.contains { file.path.hasPrefix($0.path + "/") } }
                ?? [file.deletingLastPathComponent()]
        }
        try self.consume(pass: pass)
    }

    private func consume(pass: ProductivityCodexReader.Pass) throws {
        var pages = 16
        let files = self.pendingFiles.keys.sorted { $0.path < $1.path }
        let split = files.firstIndex { $0.path > self.lastReadPath } ?? files.endIndex
        let groups = Dictionary(grouping: files) { self.pendingFiles[$0]! }
        var resolvers: [[URL]: CostUsageScanner.CodexInheritedTotalsResolver] = [:]
        // Bound metadata-only attempts too: unavailable files should not turn a refresh into a
        // whole-corpus stat sweep. The next refresh starts after the last attempted file.
        for file in (files[split...] + files[..<split]).prefix(CostUsageScanner.codexCatchUpScanCandidateLimit) {
            guard pages > 0, let roots = self.pendingFiles[file] else { break }
            try pass.check()
            self.lastReadPath = file.path
            if resolvers[roots] == nil {
                let index = CostUsageScanner.CodexSessionFileIndex(
                    files: groups[roots] ?? [],
                    roots: roots,
                    checkCancellation: pass.check)
                resolvers[roots] = .init(fileIndex: index, checkCancellation: pass.check)
            }
            let scope = ProductivityNativeSources.Scope.codex(file)
            let ticket = pass.refused[scope]
            let complete = try Self.readScope { try self.codex.consume(
                file: file,
                resolver: resolvers[roots]!,
                pass: pass,
                admitPage: {
                    guard pages > 0 else { return false }; pages -= 1
                    return true
                }) } ?? false
            if complete { self.pendingFiles.removeValue(forKey: file) }
            if complete,
               let ticket { ProductivityNativeSources.refusals.withLock { $0.accepted(scope, ticket: ticket.id) } }
        }
    }

    private func replay(
        _ facts: [ProductivityFact],
        scope: ProductivityNativeSources.Scope,
        stamp: CostUsageClaudeFileStamp,
        accept: ([ProductivityFact]) -> Bool) throws
    {
        var byID: [String: ProductivityFact] = [:]
        for fact in facts {
            byID[fact.id] = byID[fact.id]?.joined(with: fact) ?? fact
        }
        // A replaced artifact may contain a new or corrected fact before the previously accepted ID.
        let after = self.replayAfter[scope].flatMap { $0.stamp == stamp ? $0.id : nil }
        let ids = byID.keys.filter { id in after.map { id > $0 } ?? true }.sorted()
        for start in stride(from: 0, to: ids.count, by: 256) {
            let page = ids[start..<min(start + 256, ids.count)]
            guard accept(page.compactMap { byID[$0] }) else { throw CancellationError() }
            self.replayAfter[scope] = page.last.map { (stamp, $0) }
        }
        self.replayAfter[scope] = nil
    }
}

extension ProductivityNativeSources.Scope {
    fileprivate func retainedFacts(
        since: Date, until: Date, check: @escaping CostUsageScanner.CancellationCheck) throws -> [ProductivityFact]
    {
        // Provider-specific by design: Claude stores facts in manifest fragments, Pi in its session cache;
        // Codex has no retained fact cache and must read the rollout itself.
        switch self {
        case let .claude(cache, _, dashboard):
            let artifact = CostUsageClaudeCacheIO.load(
                provider: .claude, cacheRoot: cache, reportContext: dashboard ? .spendDashboard : .regular)
            return try ProductivityNativeSources.claudeBackfill(
                artifact: artifact,
                since: since,
                until: until,
                check: check)
        case let .pi(cache):
            return try PiSessionCostScanner.productivityBackfill(
                since: since,
                until: until,
                cacheRoot: cache,
                checkCancellation: check)
        case .codex: return [] // Codex reads paged rollouts instead.
        }
    }

    fileprivate var evidenceURL: URL {
        switch self {
        case let .claude(cache, _, dashboard): CostUsageClaudeCacheIO.cacheFileURL(
                provider: .claude,
                cacheRoot: cache,
                reportContext: dashboard ? .spendDashboard : .regular)
        case let .pi(cache): PiSessionCostCacheIO.cacheFileURL(cacheRoot: cache)
        case let .codex(file): file
        }
    }
}
