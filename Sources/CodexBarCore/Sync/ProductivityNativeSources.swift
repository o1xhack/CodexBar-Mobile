import CoreFoundation
import Crypto
import Foundation

/// These adapters consume source rows, never the provider reports (which also contain Pi mirrors).
public enum ProductivityNativeSources {
    struct Channel: Sendable {
        let generation: UUID
        let submit: @Sendable ([ProductivityFact], UUID) -> Bool
    }

    /// A collector pass pins nested incremental scanners to the generation captured by its host.
    @TaskLocal static var channel: Channel?
    static var collectionID: UUID? {
        self.channel?.generation ?? ProductivityFeed.collectionID
    }

    enum Scope: Hashable {
        case codex(URL)
        case claude(cache: URL?, roots: [URL], dashboard: Bool)
        case pi(URL?)
    }

    struct Refusals {
        struct Ticket {
            let id = UUID()
            let witness: String
        }

        var generation: UUID?
        var scopes: [Scope: Ticket] = [:]

        mutating func record(_ scope: Scope, generation: UUID, witness: String) {
            if self.generation != generation { self.scopes.removeAll(); self.generation = generation }
            self.scopes[scope] = Ticket(witness: witness)
        }

        mutating func accepted(_ scope: Scope, ticket: UUID) {
            if self.scopes[scope]?.id == ticket { self.scopes.removeValue(forKey: scope) }
        }
    }

    static let refusals = CostUsageScanExecutor.LockedState(Refusals())

    /// A native cost scanner may advance for its own report even while the optional outbox is
    /// full. The host retries a source replay rather than blocking ordinary token accounting.
    public static func needsReplay(for generation: UUID) -> Bool {
        self.refusals.withLock { $0.generation == generation && !$0.scopes.isEmpty }
    }

    static func digest(_ parts: [String]) -> String {
        let framed = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(framed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Only a provider-owned response is a Codex event. A turn, a cumulative token_count,
    /// an inferred time on a bare row, and copied fork prefixes are not request identities.
    static func codex(thread: String, response: String, at: Date?, input: Int, output: Int) -> ProductivityFact? {
        guard !thread.isEmpty, !response.isEmpty else { return nil }
        // Provider-specific by design: CodexRequestLedger identifies a response by its owning thread and response ID.
        let id = Self.digest(["codex", thread, response])
        guard let at, input >= 0, output >= 0, let total = CheckedSum.integers([input, output]) else {
            return .revoke(source: "codex", id: id)
        }
        return .event(source: "codex", id: id, at: at, tokens: total)
    }

    /// Cost accounting may infer a suffix from the current EOF. A durable fact cannot: another
    /// process may see appended history that disproves the inference. Only the leaf can pin it.
    static func codexSubagentBoundary(
        in lines: [CostUsageScanner.CodexBufferedFastLine], session: String?) -> Int?
    {
        guard let session, !session.isEmpty else { return nil }
        var boundary: Int?, parent: String?, base: String?, execution: String?
        func consistent<T: Equatable>(_ current: inout T?, _ next: T?) -> Bool {
            guard let next else { return true }
            if let current { return current == next }
            current = next
            return true
        }
        for line in lines {
            guard case let .sessionMeta(meta) = line.line, meta.sessionId == session else { continue }
            if execution == nil { execution = meta.requestSessionID ?? session }
            guard consistent(&boundary, meta.subagentHistoryStartOrdinal),
                  consistent(&parent, meta.forkedFromId), consistent(&base, meta.historyBaseThreadId),
                  consistent(&execution, meta.requestSessionID) else { return nil }
        }
        return boundary.flatMap { $0 >= 0 ? $0 : nil }
    }

    static func observeClaude(
        _ row: CostUsageScanner.ClaudeUsageRow,
        usage: ClaudeJSONObject,
        message: ClaudeJSONObject,
        enabled: Bool,
        facts: inout [String: ProductivityFact])
    {
        guard enabled, self.claudeFinalCountsValid(usage, message: message), let fact = claude(row) else { return }
        facts[fact.id] = facts[fact.id]?.joined(with: fact) ?? fact
    }

    private static func claudeFinalCountsValid(_ usage: ClaudeJSONObject, message: ClaudeJSONObject) -> Bool {
        // A nonzero output can still be an intermediate cumulative streaming count.
        guard CostUsageScanner.claudeTrimmedNonEmpty(message["stop_reason"] as? String) != nil else { return false }
        for key in ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"] {
            guard let value = usage[key] else {
                if key == "input_tokens" || key == "output_tokens" { return false }
                continue // Older Claude rows predate caches; absent cache classes do not add tokens.
            }
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let count = Int(number.stringValue), count >= 0 else { return false }
        }
        return true
    }

    private static func claude(_ row: CostUsageScanner.ClaudeUsageRow) -> ProductivityFact? {
        guard row.isIncomplete != true, let ms = row.timestampUnixMs,
              let message = row.messageId, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let key: [String]
        // Provider-specific by design: native Anthropic message IDs survive copies that lack request or session IDs.
        // A proxy's local message label is only usable with a request ID. Never mint a
        // second, fallback identity for a copy of that same message missing the request.
        if message.hasPrefix("msg_"), message.utf8.count > 4 {
            key = ["claude", "message", message]
        } else if let request = row.requestId, !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            key = ["claude", "request", request, message]
        } else { return nil }
        let counts = [row.input, row.cacheRead, row.cacheCreate, row.output]
        guard counts.allSatisfy({ $0 >= 0 }), let total = CheckedSum.integers(counts) else { return nil }
        return .event(
            source: "claude",
            id: Self.digest(key),
            at: Date(timeIntervalSince1970: Double(ms) / 1000),
            tokens: total)
    }

    static func claudeFacts(_ cache: CostUsageCache) -> [ProductivityFact] {
        // Cost reports prefer parent copies, which need not contain the completed response.
        var facts: [String: ProductivityFact] = [:]
        for file in cache.files.values {
            guard let measured = file.claudeProductivityFacts else { continue }
            facts.merge(measured) { $0.joined(with: $1) }
        }
        return Array(facts.values)
    }

    static func pi(session: String?, entry: String, usage: PiSessionEntryUsage) -> ProductivityFact? {
        guard let session, !session.isEmpty, !entry.isEmpty else { return nil }
        // Provider-specific by design: Pi entry IDs are session-scoped, including when a copy contradicts the original.
        let id = Self.digest(["pi", session, entry])
        if usage.conflictingObservation == true { return .revoke(source: "pi", id: id) }
        guard usage.unmeasured != true, let ms = usage.timestampUnixMs, usage.usage.totalTokens >= 0 else { return nil }
        return .event(
            source: "pi",
            id: id,
            at: Date(timeIntervalSince1970: Double(ms) / 1000),
            tokens: usage.usage.totalTokens)
    }

    static func piFacts(
        _ cache: PiSessionCostCache,
        changedFrom previous: PiSessionCostCache? = nil) -> [ProductivityFact]
    {
        var facts: [String: ProductivityFact] = [:]
        for (path, file) in cache.files {
            let old = previous?.files[path]
            for (entry, usage) in file.entryUsages {
                if old?.sessionID == file.sessionID, old?.entryUsages[entry] == usage { continue }
                // Provider-specific by design: use Pi's entry measurements, not the mirrored vendor report totals.
                guard let fact = Self.pi(session: file.sessionID, entry: entry, usage: usage) else { continue }
                facts[fact.id] = facts[fact.id]?.joined(with: fact) ?? fact
            }
        }
        return Array(facts.values)
    }

    @discardableResult
    static func send(_ facts: [ProductivityFact], collectionID: UUID, scope: Scope? = nil) -> Bool {
        for start in stride(from: 0, to: facts.count, by: 256) {
            let end = min(start + 256, facts.count)
            let batch = Array(facts[start..<end])
            let accepted = self.channel?.submit(batch, collectionID) ?? ProductivityFeed.submit(
                batch,
                ifCurrent: collectionID)
            guard accepted else {
                if let scope {
                    self.refusals.withLock {
                        if ProductivityFeed.collectionID == collectionID {
                            $0.record(scope, generation: collectionID, witness: facts[start].id)
                        }
                    }
                }
                return false
            }
        }
        return true
    }

    static func claudeBackfill(
        artifact: CostUsageClaudeCache,
        since: Date,
        until: Date,
        check: @escaping CostUsageScanner.CancellationCheck) throws -> [ProductivityFact]
    {
        var cache = artifact.usage
        let range = CostUsageScanner.CostUsageDayRange(since: since, until: until, calendar: .current)
        let resolver = CostUsagePricing.ClaudeResolver(now: until, cacheRoot: nil)
        for (path, file) in cache.files {
            try check()
            guard file.claudeProductivityFacts == nil, file.claudeRows?.isEmpty == false else { continue }
            let url = URL(fileURLWithPath: path)
            guard let stamp = CostUsageClaudeFileStamp.read(at: url), stamp.fileID == artifact.sourceFileIDs[path],
                  file.size == stamp.size, file.mtimeUnixMs == stamp.mtimeUnixMs else { continue }
            let parsed = try CostUsageScanner.parseClaudeFileCancellable(
                fileURL: url,
                range: range,
                providerFilter: .excludeVertexAI,
                pricingResolver: resolver,
                includeMeasurementProof: true,
                checkCancellation: check)
            guard parsed.parsedBytes == stamp.size, CostUsageClaudeFileStamp.read(at: url) == stamp else { continue }
            cache.files[path]?.claudeProductivityFacts = parsed.productivityFacts
        }
        return Self.claudeFacts(cache)
    }
}
