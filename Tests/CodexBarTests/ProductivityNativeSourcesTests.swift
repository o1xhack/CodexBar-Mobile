import Foundation
import Testing
@testable import CodexBarCore

struct ProductivityNativeSourcesTests {
    @Test
    func `Codex identities resist framing collisions and conflicting totals withdraw`() throws {
        let date = Date(timeIntervalSince1970: 1_793_012_345.123)
        func fact(_ thread: String, _ response: String, _ input: Int) throws -> ProductivityFact {
            try #require(ProductivityNativeSources.codex(
                thread: thread,
                response: response,
                at: date,
                input: input,
                output: 4))
        }
        let a = try fact("t\u{1f}r", "s", 20)
        let b = try fact("t", "r\u{1f}s", 20)
        #expect(a.isValid && a.id != b.id && a.tokens == 24)
        #expect(a.joined(with: a) == a)
        #expect(try a.joined(with: fact("t\u{1f}r", "s", 25)).kind == .revoked)
        #expect(try fact("t\u{1f}r", "s", .max).kind == .revoked)
        #expect(ProductivityNativeSources.codex(thread: "t", response: "", at: date, input: 1, output: 2) == nil)
    }

    @Test
    func `normal Codex scanner observes a conflicting replay before cost dedup and ignores copied requests`() throws {
        typealias Fixture = CostUsageCodexRequestLedgerTests
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let date = try #require(ISO8601DateFormatter().date(from: Fixture.timestampA))
        let first = [20, 10, 4, 2]
        let different = [22, 10, 4, 2]
        let lines = Fixture.header() + [
            Fixture.record(id: "one", usage: first, total: first),
            Fixture.record(id: "one", usage: first, total: first),
            Fixture.record(id: "foreign", owner: "another-thread", usage: first, total: first),
            Fixture.record(id: "changed", usage: first, total: first),
            Fixture.record(id: "changed", usage: different, total: different),
        ]
        _ = try env.writeCodexSessionFile(day: date, filename: "run.jsonl", contents: env.jsonl(lines))
        let sink = CostUsageScanExecutor.LockedState<[String: ProductivityFact]>([:])
        ProductivityNativeSources.$channel.withValue(.init(generation: UUID()) { facts, _ in
            sink.withLock { $0.merge(facts.map { ($0.id, $0) }, uniquingKeysWith: { $0.joined(with: $1) }) }
            return true
        }) {
            _ = CostUsageScanner.loadDailyReport(
                provider: .codex,
                since: date,
                until: date,
                now: date,
                options: .init(
                    codexSessionsRoot: env.codexSessionsRoot,
                    cacheRoot: env.cacheRoot))
        }
        let facts = sink.withLock { Array($0.values) }
        let live = try #require(ProductivityNativeSources.codex(
            thread: "synthetic-thread",
            response: "one",
            at: date,
            input: 20,
            output: 4))
        #expect(facts.count == 2 && facts.contains(live))
        #expect(facts.contains(.revoke(
            source: "codex",
            id: ProductivityNativeSources.digest(["codex", "synthetic-thread", "changed"]))))
    }

    @Test
    func `Claude final measured row survives cache encoding and malformed fields do not become zero`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let date = try env.makeLocalNoon(year: 2026, month: 9, day: 1)
        func row(_ message: String?, usage: [String: Any], stop: String? = "end_turn") -> [String: Any] {
            var msg: [String: Any] = ["usage": usage, "model": "claude-fiction"]
            msg["stop_reason"] = stop
            msg["id"] = message
            return [
                "type": "assistant",
                "timestamp": env.isoString(for: date),
                "sessionId": "private-session",
                "requestId": "private-request",
                "message": msg,
            ]
        }
        let valid = row("private-message", usage: [
            "input_tokens": 10,
            "cache_read_input_tokens": 5,
            "cache_creation_input_tokens": 8,
            "output_tokens": 2,
        ])
        _ = try env.writeClaudeProjectFile(relativePath: "project/run.jsonl", contents: env.jsonl([
            row("private-message", usage: ["input_tokens": 10, "output_tokens": 1], stop: nil),
        ]))
        let url = try env.writeClaudeProjectFile(relativePath: "project/run/subagents/a.jsonl", contents: env.jsonl([
            valid, valid, row(nil, usage: ["input_tokens": 1, "output_tokens": 2]),
            row("bad", usage: ["input_tokens": true, "output_tokens": 4]),
            row("missing", usage: ["input_tokens": 4]),
            row("msg_conflict", usage: ["input_tokens": 3, "output_tokens": 2]),
            row("msg_conflict", usage: ["input_tokens": 3, "output_tokens": 4]),
        ]))
        let parsed = try CostUsageScanner.parseClaudeFileCancellable(
            fileURL: url,
            range: .init(
                since: date,
                until: date,
                calendar: .current),
            providerFilter: .all,
            pricingResolver: .init(
                now: date,
                cacheRoot: env.cacheRoot),
            includeMeasurementProof: true)
        let facts = try #require(parsed.productivityFacts).values.sorted { $0.id < $1.id }
        #expect(facts.count == 2 && facts.contains { $0.tokens == 25 && $0.at == date })
        #expect(facts.contains(.revoke(
            source: "claude",
            id: ProductivityNativeSources.digest(["claude", "message", "msg_conflict"]))))
        let encoded = try JSONEncoder().encode(facts)
        #expect(try #require(String(data: encoded, encoding: .utf8)).contains("private-") == false)

        let live = CostUsageScanExecutor.LockedState<[ProductivityFact]>([])
        ProductivityNativeSources.$channel.withValue(.init(generation: UUID()) { batch, _ in
            live.withLock { $0.append(contentsOf: batch) }; return true
        }) {
            _ = CostUsageScanner.loadDailyReport(
                provider: .claude,
                since: date,
                until: date,
                now: date,
                options: .init(
                    claudeProjectsRoots: [env.claudeProjectsRoot],
                    cacheRoot: env.cacheRoot.appendingPathComponent("live")))
        }
        #expect(live.withLock { $0.sorted { $0.id < $1.id } } == facts)

        // A cost cache built with publishing off carries no measurement proof. Enabling
        // must recover it from the unchanged source, not from coerced legacy counters.
        _ = CostUsageScanner.loadDailyReport(
            provider: .claude,
            since: date,
            until: date,
            now: date,
            options: .init(claudeProjectsRoots: [env.claudeProjectsRoot], cacheRoot: env.cacheRoot))
        let cached = CostUsageClaudeCacheIO.load(provider: .claude, cacheRoot: env.cacheRoot)
        func replay() throws -> [ProductivityFact] {
            try ProductivityNativeSources.claudeBackfill(artifact: cached, since: date, until: date, check: {})
        }
        #expect(try replay().sorted { $0.id < $1.id } == facts)
        try FileManager.default.removeItem(at: url)
        #expect(try replay().isEmpty)
    }

    @Test
    func `Pi legacy cache replays mirrors once and retracts conflicts without editing cost history`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let date = try env.makeLocalNoon(year: 2026, month: 9, day: 1)
        func transcript(output: Int) throws -> String {
            func reply(_ id: String?, _ counters: [String: Any]) -> [String: Any] {
                var line: [String: Any] = ["type": "message", "message": [
                    "role": "assistant",
                    "model": "fiction",
                    "provider": "openai-codex",
                    "timestamp": Int64(date.timeIntervalSince1970 * 1000),
                    "usage": counters,
                ]]
                line["id"] = id
                return line
            }
            return try env.jsonl([
                ["type": "session", "id": "private-session"],
                reply("entry", ["input": 15, "cacheRead": 3, "output": output]),
                reply("partial", ["input": 8]),
                reply("fractional", ["totalTokens": 10.5]),
                reply(nil, ["totalTokens": 111]),
            ])
        }
        _ = try env.writePiSessionFile(relativePath: "Pi/run.jsonl", contents: transcript(output: 2))
        _ = try env.writePiSessionFile(relativePath: "Omp/copy.jsonl", contents: transcript(output: 2))
        func scan() throws {
            _ = try PiSessionCostScanner.loadDailyReportResultCancellable(
                provider: .codex,
                since: date,
                until: date,
                now: date,
                options: .init(
                    piSessionsRoot: env.piSessionsRoot,
                    cacheRoot: env.cacheRoot,
                    refreshMinIntervalSeconds: 0,
                    forceRescan: true),
                checkCancellation: nil)
        }
        func facts() throws -> [ProductivityFact] {
            try PiSessionCostScanner.productivityBackfill(
                since: date,
                until: date,
                cacheRoot: env.cacheRoot,
                checkCancellation: {})
        }
        try scan()
        let url = PiSessionCostCacheIO.cacheFileURL(cacheRoot: env.cacheRoot)
        let before = try Data(contentsOf: url)
        let replay = try facts()
        #expect(replay.count == 1 && replay.first?.tokens == 20 && replay.first?.source == "pi" && replay.first?
            .at == date)
        #expect(try facts() == replay)
        #expect(try Data(contentsOf: url) == before)
        _ = try env.writePiSessionFile(relativePath: "Omp/copy.jsonl", contents: transcript(output: 4))
        try scan()
        let corrected = try facts()
        #expect(corrected.count == 1 && corrected.first?.id == replay.first?.id && corrected.first?.kind == .revoked)
    }

    @Test
    func `timestamped Pi cache replays without reading logs and an absent root makes no tombstone`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let day = try env.makeLocalNoon(year: 2026, month: 9, day: 1)
        let entry = PiSessionEntryUsage(
            providerRawValue: "claude",
            dayKey: "2026-09-01",
            modelName: "fiction",
            usage: .init(totalTokens: 18),
            timestampUnixMs: Int64(day.timeIntervalSince1970 * 1000))
        let file = PiSessionFileUsage(
            mtimeUnixMs: 1,
            size: 10,
            parsedBytes: 10,
            sessionID: "private-session",
            lastModelContext: nil,
            contributions: [:],
            entryUsages: ["row": entry])
        var cache = PiSessionCostCache()
        cache.files[env.root.appendingPathComponent("not-mounted.jsonl").path] = file
        PiSessionCostCacheIO.save(cache: cache, cacheRoot: env.cacheRoot)
        let unexpectedParse: @Sendable () -> Void = { Issue.record("timestamped warm cache should not parse JSONL") }
        let facts = try PiSessionCostScanner.$sessionParseObserverForTesting.withValue(unexpectedParse) {
            try PiSessionCostScanner.productivityBackfill(
                since: day,
                until: day,
                cacheRoot: env.cacheRoot,
                checkCancellation: {})
        }
        #expect(facts.count == 1 && facts.first?.tokens == 18 && facts.first?.at == day)
        #expect(ProductivityNativeSources.piFacts(cache, changedFrom: cache).isEmpty)
        #expect(ProductivityNativeSources.piFacts(PiSessionCostCache(), changedFrom: cache).isEmpty)
        var conflict = entry
        conflict.usage.totalTokens = 19
        #expect(entry.merging(conflict).merging(entry).conflictingObservation == true)
    }
}
