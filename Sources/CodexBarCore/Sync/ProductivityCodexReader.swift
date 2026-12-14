import Foundation

/// A cursor belongs to one local collection epoch. Unlike the remote ledger export, there is no
/// cap on the number of requests in a home. Commit a finite byte page only after enqueue succeeds.
struct ProductivityCodexReader {
    struct Pass {
        let range: CostUsageScanner.CostUsageDayRange
        var refused: [ProductivityNativeSources.Scope: ProductivityNativeSources.Refusals.Ticket] = [:]
        let accept: ([ProductivityFact]) -> Bool
        let check: CostUsageScanner.CancellationCheck
    }

    private struct Cursor {
        let stamp: CostUsageClaudeFileStamp
        let anchor: CostUsageCodexTokenIndexAnchor?
        let offset: Int64
        let model: String?
        let session: String?
        let turn: String?
        let fork: CostUsageScanner.CodexForkAccountingState?
        let leaf: CostUsageScanner.CodexSessionMetadata?
        let lineage: [URL: CostUsageClaudeFileStamp]?
        let ledger: CostUsageScanner.CodexRequestLedgerState?
        let subagent: Subagent?
        let unresolved: [CostUsageScanner.CodexBufferedFastLine]?
        let json: CostUsageJsonl.ResumeState?
        let deliveredWitness: Bool

        enum Continuation { case resume, restart, quarantine }

        func continuation(at file: URL, stamp: CostUsageClaudeFileStamp) throws -> Continuation {
            guard self.stamp != stamp else { return .resume }
            guard self.stamp.fileID == stamp.fileID else { return .restart }
            let append = stamp.size > self.stamp.size && self.anchor != nil && self.anchor ==
                CostUsageScanner.codexTokenIndexAnchor(fileURL: file, indexedBytes: self.offset)
            if self.fork != nil || self.subagent != nil {
                guard append, let leaf,
                      try CostUsageScanner.openingCodexLeaf(file) == leaf else { return .quarantine }
            }
            return append && self.unresolved == nil ? .resume : .restart
        }
    }

    /// The shared classifier can change its answer at a later EOF. Keep only typed evidence, not
    /// prompt/filler bytes; compare the new classification with what this cursor actually sent.
    private struct Subagent {
        var lines: [CostUsageScanner.CodexBufferedFastLine] = []
        var nextLine = 0
        var weight = 0
        var published: [String: ProductivityFact] = [:]
        var classified = false

        mutating func capture(
            _ lines: [CostUsageScanner.CodexBufferedFastLine],
            nextLine: Int,
            bytes: Int,
            limit: Int) -> Bool
        {
            // Charge retained source bytes plus overhead per typed observation (including facts).
            self.weight += bytes + (lines.count - self.lines.count) * 512
            guard self.weight <= limit else { return false }
            if lines.count != self.lines.count { self.classified = false }
            self.nextLine = nextLine
            self.lines = lines
            return true
        }

        mutating func delta(_ facts: [ProductivityFact]) -> [ProductivityFact] {
            let current = Dictionary(facts.map { ($0.id, $0) }, uniquingKeysWith: { $0.joined(with: $1) })
            // A missing observation in one rollout is never grounds to revoke another copy's ID.
            let changes = current.values.filter { self.published[$0.id] != $0 }
            self.published = current
            self.classified = true
            return changes.sorted { $0.id < $1.id }
        }
    }

    var subagentFileLimit = 64 * 1024 * 1024
    private var retainedWeight = 0
    private var cursors: [URL: Cursor] = [:]
    private var tickets: [URL: UUID] = [:]
    private var ambiguousFiles: [URL: String] = [:]

    private mutating func save(_ cursor: Cursor?, for file: URL) {
        self.retainedWeight -= self.cursors[file]?.subagent?.weight ?? 0
        self.cursors[file] = cursor
        self.retainedWeight += cursor?.subagent?.weight ?? 0
    }

    private static func contradictory(
        _ update: CostUsageScanner.CodexSessionMetadata,
        leaf: CostUsageScanner.CodexSessionMetadata) -> Bool
    {
        guard update.sessionId == leaf.sessionId, !leaf.isSubagentThread else { return false }
        return update.isSubagentThread || update.subagentHistoryStartOrdinal != nil ||
            (update.forkedFromId != nil && update.forkedFromId != leaf.forkedFromId) ||
            (update.requestSessionID != nil && update.requestSessionID != (leaf.requestSessionID ?? leaf.sessionId)) ||
            (update.historyBaseThreadId != nil && update.historyBaseThreadId != leaf.historyBaseThreadId)
    }

    mutating func consume(
        file: URL,
        resolver: CostUsageScanner.CodexInheritedTotalsResolver,
        pass: Pass,
        admitPage: () -> Bool = { true }) throws -> Bool
    {
        // Provider-specific by design: a new refusal restarts this Codex rollout, not every file in its session home.
        let ticket = pass.refused[.codex(file)]
        guard let stamp = try CostUsageClaudeFileStamp.readIfPresent(at: file) else { return false }
        guard self.ambiguousFiles[file] != stamp.fileID else { return ticket == nil }
        let cursor = self.cursors[file]
        let newTicket = ticket.map { self.tickets[file] != $0.id } ?? false
        if !newTicket, cursor?.stamp == stamp, cursor?.offset == stamp.size {
            return ticket == nil || cursor?.deliveredWitness == true
        }
        if let previous = cursor, previous.stamp.fileID == stamp.fileID, let lineage = previous.lineage,
           !lineage.allSatisfy({ CostUsageClaudeFileStamp.read(at: $0.key) == $0.value }) { return false }
        switch try cursor?.continuation(at: file, stamp: stamp) {
        case .quarantine:
            self.ambiguousFiles[file] = stamp.fileID
            self.save(nil, for: file)
            return ticket == nil
        case .restart: self.save(nil, for: file)
        case .resume, nil: break
        }
        if let ticket, newTicket {
            self.save(nil, for: file)
            self.tickets[file] = ticket.id
        }
        return try self.consumePages(
            file: file,
            stamp: stamp,
            resolver: resolver,
            pass: pass,
            admitPage: admitPage)
    }

    private mutating func consumePages(
        file: URL,
        stamp: CostUsageClaudeFileStamp,
        resolver: CostUsageScanner.CodexInheritedTotalsResolver,
        pass: Pass,
        admitPage: () -> Bool) throws -> Bool
    {
        // Provider-specific by design: reaching EOF does not clear a Codex refusal unless this rollout's pages
        // actually delivered the refused fact.
        let ticket = pass.refused[.codex(file)], range = pass.range
        var cursor = self.cursors[file]
        while (cursor?.offset ?? 0) < stamp.size {
            try pass.check()
            guard admitPage() else { return false }
            let start = cursor?.offset ?? 0
            var leaf = cursor?.leaf
            var ambiguous = false
            var subagent = cursor?.subagent
            let limit = min(
                self.subagentFileLimit,
                128 * 1024 * 1024 - self.retainedWeight +
                    (self.cursors[file]?.subagent?.weight ?? 0))
            // Subagent replay starts from its typed header, never the previous EOF's routing state.
            let routing = subagent == nil ? cursor : nil
            let page = try CostUsageScanner.parseCodexFileCancellable(
                fileURL: file,
                range: range,
                startOffset: start,
                initialModel: routing?.model,
                initialSessionID: routing?.session,
                initialCodexTurnID: routing?.turn,
                initialBufferedSubagentLines: subagent?.lines,
                initialPhysicalLineIndex: subagent?.nextLine,
                initialBufferedUnresolvedForkLines: cursor?.unresolved,
                initialJSONLResumeState: cursor?.json,
                initialForkAccountingState: cursor?.fork,
                initialRequestLedgerState: routing?.ledger,
                scanTargetSize: stamp.size,
                maxBytesToRead: 1024 * 1024,
                inheritedTotalsResolver: resolver.inheritedTotals(for:atOrBefore:),
                captureProductivityFacts: true,
                sessionMetadataObserver: { update in
                    guard let existing = leaf else { leaf = update; return }
                    ambiguous = ambiguous || Self.contradictory(update, leaf: existing)
                },
                subagentPageObserver: { lines, next, bytes in
                    if subagent == nil { subagent = Subagent() }
                    if subagent?.capture(lines, nextLine: next, bytes: bytes, limit: limit) != true {
                        ambiguous = true
                    }
                    return !ambiguous && subagent?.classified != true
                }, checkCancellation: pass.check)
            guard page.parsedBytes > start,
                  try CostUsageClaudeFileStamp.readIfPresent(at: file) == stamp else { return false }
            guard !ambiguous else {
                self.ambiguousFiles[file] = stamp.fileID
                self.save(nil, for: file)
                return ticket == nil
            }
            var lineage = cursor?.lineage
            // Ordinary forks can depend on parent totals. A publishable subagent row instead
            // has its own explicit ordinal proof; never wait on inferred parent cost accounting.
            if let parent = page.forkAccountingState?.metadata.forkedFromId {
                if lineage == nil { lineage = try resolver.resolvedLineageStamps(for: parent) }
                guard let lineage,
                      lineage.allSatisfy({ CostUsageClaudeFileStamp.read(at: $0.key) == $0.value })
                else { return false }
            }
            var facts = page.productivityFacts.filter {
                guard ticket == nil, let at = $0.at else { return true }
                return CostUsageScanner.CostUsageDayRange.isInRange(
                    dayKey: CostUsageScanner.CostUsageDayRange.dayKey(from: at, calendar: range.calendar),
                    since: range.sinceKey,
                    until: range.untilKey)
            }
            if subagent != nil {
                if subagent?.classified == true { facts.removeAll() } // Only ignored/filler rows were appended.
                else if page.parsedBytes == stamp.size {
                    facts = subagent?.delta(facts) ?? []
                } else {
                    facts.removeAll()
                }
            }
            try pass.check()
            guard pass.accept(facts) else { throw CancellationError() }
            // Productivity evidence is captured before cost deduplication. Carry only the
            // routing state, not the cost ledger's growing set of response IDs.
            var ownership = CostUsageScanner.CodexRequestLedgerState()
            ownership.sessionID = page.requestLedgerState?.sessionID
            ownership.activeTurnID = page.requestLedgerState?.activeTurnID
            ownership.turnModels = page.requestLedgerState?.turnModels ?? [:]
            cursor = Cursor(
                stamp: stamp,
                anchor: CostUsageScanner.codexTokenIndexAnchor(fileURL: file, indexedBytes: page.parsedBytes),
                offset: page.parsedBytes,
                model: page.lastModel,
                session: page.sessionId,
                turn: page.lastCodexTurnID,
                fork: page.forkAccountingState,
                leaf: leaf,
                lineage: lineage,
                ledger: ownership,
                subagent: subagent,
                unresolved: page.bufferedUnresolvedForkLines,
                json: page.jsonlResumeState,
                deliveredWitness: cursor?.deliveredWitness == true || facts.contains { $0.id == ticket?.witness })
            self.save(cursor, for: file)
        }
        return ticket == nil || cursor?.deliveredWitness == true
    }
}
