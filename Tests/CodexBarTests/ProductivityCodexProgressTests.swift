import Foundation
import Testing
@testable import CodexBarCore

struct ProductivityCodexProgressTests {
    typealias Rows = CostUsageCodexRequestLedgerTests

    private struct Harness {
        let env: CostUsageTestEnvironment
        let day: Date
        let generation = UUID()
        let collector = ProductivityNativeCollector()
        let ids = CostUsageScanExecutor.LockedState<[String]>([])

        init() throws {
            self.env = try CostUsageTestEnvironment()
            self.day = try #require(ISO8601DateFormatter().date(from: Rows.timestampA))
        }

        func tick(_ replay: Bool) throws -> [String] {
            self.ids.withLock { $0.removeAll() }
            let sink = self.ids
            var plan = ProductivityNativeCollector.Plan()
            plan.normalPi = true
            let inputs = ProductivityNativeCollector.Inputs(
                now: self.day,
                homes: [self.env.codexHomeRoot],
                claudeRoots: [],
                piOptions: .init(piSessionsRoot: self.env.piSessionsRoot),
                normalCache: self.env.cacheRoot)
            try ProductivityNativeSources.$channel.withValue(.init(generation: self.generation) { batch, _ in
                sink.withLock { $0 += batch.map(\.id) }; return true
            }) {
                try self.collector.collect(
                    generation: self.generation,
                    replay: replay,
                    plan: plan,
                    inputs: inputs,
                    check: {})
            }
            return self.ids.withLock { $0 }
        }

        func row(_ id: String, owner: String = "synthetic-thread", at: String = Rows.timestampA) -> [String: Any] {
            Rows.record(id: id, owner: owner, timestamp: at, usage: [2, 0, 3, 0], total: [2, 0, 3, 0])
        }

        func append(_ text: String, to url: URL) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }

        func id(_ name: String, owner: String = "synthetic-thread") -> String {
            ProductivityNativeSources.digest(["codex", owner, name])
        }
    }

    @Test
    func `automatic inventory finds appends to a partition and rollout both stale at opt in`() throws {
        let h = try Harness()
        defer { h.env.cleanup() }
        let old = h.day.addingTimeInterval(-100 * 86400)
        let file = try h.env.writeCodexSessionFile(day: old, filename: "old.jsonl", contents: h.env.jsonl(
            Rows.header() + [h.row("stale", at: h.env.isoString(for: old))]))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        #expect(try h.tick(true).isEmpty)
        #expect(try h.tick(false).isEmpty)
        try h.append(h.env.jsonl([h.row("fresh")]), to: file)
        #expect(try h.tick(false) == [h.id("fresh")])
        #expect(try h.tick(false).isEmpty)
    }

    @Test
    func `inventory shares a strict visit budget and resumes both roots`() throws {
        let h = try Harness()
        defer { h.env.cleanup() }
        let roots = [h.env.codexSessionsRoot, h.env.codexArchivedSessionsRoot]
        for root in roots {
            for n in 0..<5 {
                try Data().write(to: root.appendingPathComponent("\(n).jsonl"))
            }
        }
        var inventory = ProductivityCodexInventory(), seen = Set<URL>()
        let check: CostUsageScanner.CancellationCheck = {}
        for _ in 0..<6 {
            var page: [URL] = []
            try inventory.visit(roots: roots, since: nil, limit: 2, check: check) { _, file in page.append(file) }
            #expect(page.count <= 2)
            seen.formUnion(page)
        }
        #expect(seen.count == 10)
    }

    enum Change: CaseIterable { case appendOnly, rewrittenLeaf, rewrittenAnchor, lateOwnership, changedParent }

    enum SubagentChange: CaseIterable {
        case explicit, delayedBoundary, inferred, independent, contradiction, execution, rewrite
    }

    @Test(arguments: SubagentChange.allCases)
    func `growing subagent withholds copied history while reaching the owned tail exactly once`(
        _ change: SubagentChange) throws
    {
        let h = try Harness()
        defer { h.env.cleanup() }
        var header = Rows.header()
        var metadata: [String: Any] = [
            "id": "synthetic-thread",
            "source": ["subagent": ["thread_spawn": ["parent_thread_id": "parent"]]],
        ]
        if ![.delayedBoundary, .independent, .inferred].contains(change) {
            metadata["subagent_history_start_ordinal"] = 10
        }
        header[0]["payload"] = metadata
        var copied = h.row("copied", owner: change == .independent ? "parent" : "synthetic-thread")
        var owned = h.row("owned")
        copied["ordinal"] = 2
        owned["ordinal"] = 11
        let suffix: [[String: Any]] = change == .inferred ? [
            ["type": "session_meta", "payload": ["id": "parent"]],
            ["type": "turn_context", "timestamp": Rows.timestampA, "payload": ["model": "gpt-5"]],
            [
                "type": "inter_agent_communication_metadata",
                "timestamp": Rows.timestampA,
                "payload": ["trigger_turn": true],
            ],
            owned,
        ] : [owned]
        let padding = "{\"type\":\"filler\",\"pad\":\"" + String(repeating: "a", count: 16384) + "\"}\n"
        let file = try h.env.writeCodexSessionFile(
            day: h.day,
            filename: "subagent.jsonl",
            contents:
            h.env.jsonl(header + [copied]) + String(repeating: padding, count: 2240) + h.env.jsonl(suffix))
        #expect(try h.tick(true).isEmpty)
        if change == .rewrite {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seek(toOffset: 16 * 1024 * 1024 - 256)
            try handle.write(contentsOf: Data("modified".utf8))
            try handle.close()
        }
        if change == .delayedBoundary || change == .contradiction {
            metadata["subagent_history_start_ordinal"] = change == .delayedBoundary ? 10 : 1
            header[0]["payload"] = metadata
            try h.append(h.env.jsonl([header[0]]), to: file)
        }
        if change == .execution {
            metadata["session_id"] = "another-execution"
            header[0]["payload"] = metadata
            try h.append(h.env.jsonl([header[0]]), to: file)
        }
        var delivered: [String] = []
        for tick in 0..<5 {
            try h.append("{}\n", to: file)
            let ids = try h.tick(false)
            if tick == 0 { #expect(ids.isEmpty) } // The next 16 MiB are still only a prefix.
            delivered += ids
        }
        let valid = change == .explicit || change == .delayedBoundary
        #expect(delivered == (valid ? [h.id("owned")] : []))
        var newer = h.row("newer")
        newer["ordinal"] = 12
        try h.append(h.env.jsonl([newer]), to: file)
        #expect(try h.tick(false) == (valid ? [h.id("newer")] : []))
    }

    @Test
    func `a subagent exceeding its typed evidence budget releases its checkpoint without publishing`() throws {
        let h = try Harness()
        defer { h.env.cleanup() }
        var header = Rows.header()
        header[0]["payload"] = ["id": "synthetic-thread", "source": "subagent", "subagent_history_start_ordinal": 1]
        var owned = h.row("owned")
        owned["ordinal"] = 2
        let file = try h.env.writeCodexSessionFile(
            day: h.day,
            filename: "small.jsonl",
            contents:
            h.env.jsonl(header + [owned]))
        let sink = h.ids
        let pass = ProductivityCodexReader.Pass(
            range: .init(since: h.day, until: h.day, calendar: .current),
            accept: { facts in
                sink.withLock { $0 += facts.map(\.id) }; return true
            },
            check: {})
        let index = CostUsageScanner.CodexSessionFileIndex(files: [file], roots: [h.env.codexSessionsRoot])
        let resolver = CostUsageScanner.CodexInheritedTotalsResolver(fileIndex: index, checkCancellation: nil)
        var reader = ProductivityCodexReader()
        reader.subagentFileLimit = 1024
        #expect(try reader.consume(file: file, resolver: resolver, pass: pass))
        try h.append(h.env.jsonl([h.row("later")]), to: file)
        #expect(try reader.consume(file: file, resolver: resolver, pass: pass))
        #expect(sink.withLock { $0.isEmpty })
    }

    @Test(arguments: [false, true])
    func `a restarted reader and normal cost scanner publish only individually pinned subagent requests`(
        oversizedHeader: Bool) throws
    {
        let h = try Harness()
        defer { h.env.cleanup() }
        var header = Rows.header()
        header[0]["payload"] = ["id": "synthetic-thread", "source": "subagent"]
        if oversizedHeader {
            header[0]["padding"] = String(repeating: "x", count: 300 * 1024)
            header[0]["payload"] = [
                "id": "synthetic-thread",
                "source": "subagent",
                "subagent_history_start_ordinal": 10,
            ]
        }
        var prefix = h.row("prefix"), tail = h.row("tail")
        prefix["ordinal"] = 2
        tail["ordinal"] = 11
        let file = try h.env.writeCodexSessionFile(
            day: h.day,
            filename: "subagent.jsonl",
            contents:
            h.env.jsonl(header + [prefix]))
        let index = CostUsageScanner.CodexSessionFileIndex(files: [file], roots: [h.env.codexSessionsRoot])
        let resolver = CostUsageScanner.CodexInheritedTotalsResolver(fileIndex: index, checkCancellation: nil)
        let database = h.env.root.appendingPathComponent("outbox.sqlite")
        let parent = ProductivityFact.event(source: "codex", id: h.id("prefix"), at: h.day, tokens: 17)
        func consume(_ reader: inout ProductivityCodexReader, box: ProductivityOutbox, pin: String) throws -> Bool {
            let pass = ProductivityCodexReader.Pass(
                range: .init(since: h.day, until: h.day),
                accept: { facts in
                    do { try box.submit(facts, pin: pin); return true } catch { return false }
                },
                check: {})
            return try reader.consume(file: file, resolver: resolver, pass: pass)
        }
        func normalFacts() -> [ProductivityFact] {
            let sink = CostUsageScanExecutor.LockedState<[ProductivityFact]>([])
            var options = CostUsageScanner.Options(
                codexSessionsRoot: h.env.codexSessionsRoot,
                cacheRoot: h.env.cacheRoot)
            options.refreshMinIntervalSeconds = 0
            ProductivityNativeSources.$channel.withValue(.init(generation: UUID()) { batch, _ in
                sink.withLock { $0 += batch }; return true
            }) {
                _ = CostUsageScanner.loadDailyReport(
                    provider: .codex,
                    since: h.day,
                    until: h.day,
                    now: h.day,
                    options: options)
            }
            return sink.withLock { $0 }
        }
        do {
            let box = try ProductivityOutbox(url: database)
            try box.authorize("A")
            var reader = ProductivityCodexReader()
            #expect(try consume(&reader, box: box, pin: "A"))
            #expect(try box.batch().isEmpty)
            #expect(normalFacts().isEmpty)
            try box.submit([parent], pin: "A") // Proven event from another copy of this ID.
        }
        // Ownership evidence arrives while there is no live reader or database handle.
        header[0].removeValue(forKey: "padding")
        var update: [String: Any] = ["id": "synthetic-thread"]
        if !oversizedHeader { update["subagent_history_start_ordinal"] = 10 }
        header[0]["payload"] = update
        var invalid = prefix, fractional = h.row("fractional-ordinal")
        invalid["payload"] = ["thread_id": "synthetic-thread", "response_id": "prefix"]
        fractional["ordinal"] = 10.5
        try h.append(h.env.jsonl([header[0], tail, prefix, invalid, fractional, h.row("no-ordinal")]), to: file)
        if oversizedHeader {
            // A later readable header must not retroactively certify the skipped opening line.
            let box = try ProductivityOutbox(url: database)
            var reader = ProductivityCodexReader()
            #expect(try consume(&reader, box: box, pin: "A"))
            #expect(try box.batch() == [parent])
            #expect(normalFacts().isEmpty)
            return
        }
        let box = try ProductivityOutbox(url: database, capacity: 1)
        var reader = ProductivityCodexReader()
        #expect(throws: CancellationError.self) { try consume(&reader, box: box, pin: "A") }
        #expect(try box.batch() == [parent])
        try box.acknowledge([parent], pin: "A")
        #expect(try consume(&reader, box: box, pin: "A"))
        let event = ProductivityFact.event(source: "codex", id: h.id("tail"), at: h.day, tokens: 5)
        #expect(try box.batch() == [event])
        #expect(normalFacts() == [event])
        var corrected = Rows.record(id: "tail", usage: [7, 0, 3, 0], total: [7, 0, 3, 0])
        corrected["ordinal"] = 12
        try h.append(h.env.jsonl([corrected]), to: file)
        reader = ProductivityCodexReader()
        #expect(try consume(&reader, box: box, pin: "A"))
        let revoke = ProductivityFact.revoke(source: "codex", id: event.id)
        #expect(try box.batch() == [revoke])
        let correction = normalFacts()
        #expect(correction.allSatisfy { $0.id == event.id })
        #expect(correction.filter { $0.id == event.id }.reduce(event) { $0.joined(with: $1) } == revoke)
        try box.disable()
        try box.authorize("B")
        reader = ProductivityCodexReader()
        #expect(throws: CancellationError.self) { try consume(&reader, box: box, pin: "A") }
        #expect(try box.batch().isEmpty)
        #expect(try consume(&reader, box: box, pin: "B"))
        #expect(try box.batch() == [revoke])
    }

    @Test(arguments: Change.allCases)
    func `a growing resolved fork makes fair progress only with stable ownership`(_ change: Change) throws {
        let h = try Harness()
        defer { h.env.cleanup() }
        var parentHeader = Rows.header()
        parentHeader[0]["payload"] = ["id": "parent"]
        let parent = try h.env.writeCodexSessionFile(
            day: h.day,
            filename: "y-parent.jsonl",
            contents: h.env.jsonl(parentHeader))
        var forkHeader = Rows.header()
        forkHeader[0]["payload"] = ["id": "synthetic-thread", "forked_from_id": "parent"]
        let header = try h.env.jsonl(forkHeader)
        let padding = "{\"type\":\"filler\",\"pad\":\"" + String(repeating: "a", count: 16384) + "\"}\n"
        let fork = try h.env.writeCodexSessionFile(
            day: h.day,
            filename: "a-fork.jsonl",
            contents: header + h.env.jsonl([
                h.row("prefix"), h.row("copied", owner: "parent"),
            ]) + String(repeating: padding, count: 2112) + h.env.jsonl([h.row("tail")]))
        var siblingHeader = Rows.header()
        siblingHeader[0]["payload"] = ["id": "sibling"]
        _ = try h.env.writeCodexSessionFile(
            day: h.day,
            filename: "z-sibling.jsonl",
            contents: h.env.jsonl(siblingHeader + [h.row("sibling", owner: "sibling")]))
        #expect(try h.tick(true) == [h.id("prefix")])
        switch change {
        case .rewrittenLeaf:
            let handle = try FileHandle(forWritingTo: fork)
            defer { try? handle.close() }
            try handle.write(contentsOf: Data(header.replacingOccurrences(of: "parent", with: "absent").utf8))
        case .rewrittenAnchor:
            let handle = try FileHandle(forWritingTo: fork)
            defer { try? handle.close() }
            try handle.seek(toOffset: 16 * 1024 * 1024 - 1024)
            try handle.write(contentsOf: Data("modified".utf8))
        case .changedParent: try h.append("{}\n", to: parent)
        case .lateOwnership, .appendOnly: break
        }
        try h.append(h.env.jsonl([h.row("append")]), to: fork)
        let second = try h.tick(false)
        #expect(second == [h.id("sibling", owner: "sibling")])
        try h.append("{}\n", to: fork)
        let third = try h.tick(false)
        if change == .appendOnly || change == .lateOwnership {
            #expect(third == [h.id("tail"), h.id("append")])
        } else { #expect(third.isEmpty) }
        if change == .lateOwnership {
            forkHeader[0]["payload"] = ["id": "synthetic-thread", "forked_from_id": "another-parent"]
            try h.append(h.env.jsonl(forkHeader + [h.row("ambiguous")]), to: fork)
            #expect(try h.tick(false).isEmpty)
        }
    }
}
