import Foundation
import Testing
@testable import CodexBarCore

struct ProductivityNativeCollectorTests {
    typealias Rows = CostUsageCodexRequestLedgerTests

    @Test
    func `invalid managed registry leaves ambient and profiles available and retries after repair`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let registry = env.root.appendingPathComponent("managed.json")
        let store = FileManagedCodexAccountStore(fileURL: registry)
        let id = UUID(), managed = env.root.appendingPathComponent("managed", isDirectory: true)
        let profile = env.root.appendingPathComponent("profile", isDirectory: true)
        var plan = ProductivityNativeCollector.Plan()
        plan.normalCodexSource = .managedAccount(id: id)
        plan.profileHomes = [profile.path]
        try Data("broken".utf8).write(to: registry)
        func homes() throws -> Set<String> {
            try Set(ProductivityNativeCollector.codexHomes(ambient: env.codexHomeRoot, store: store, plan: &plan)
                .map(\.path))
        }
        #expect(try homes() == [env.codexHomeRoot.path, profile.path])
        #expect(plan.normalCodexHome == nil)
        let account = ManagedCodexAccount(
            id: id,
            email: "example@example.invalid",
            managedHomePath: managed.path,
            createdAt: 1,
            updatedAt: 1,
            lastAuthenticatedAt: nil)
        try JSONEncoder().encode(ManagedCodexAccountSet(version: 3, accounts: [account])).write(to: registry)
        #expect(try homes() == [env.codexHomeRoot.path, profile.path, managed.path])
        #expect(plan.normalCodexHome == managed.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    @Test
    func `cold old partition discovery retains its page budget and filters by request time`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let now = try #require(ISO8601DateFormatter().date(from: Rows.timestampA))
        let old = now.addingTimeInterval(-100 * 86400)
        let counts = [2, 0, 3, 0]
        for n in 0..<18 {
            let file = try env.writeCodexSessionFile(
                day: old,
                filename: "thread-\(n).jsonl",
                contents: env.jsonl(Rows.header() + [
                    Rows.record(id: "old-\(n)", timestamp: env.isoString(for: old), usage: counts, total: counts),
                    Rows.record(id: "recent-\(n)", usage: counts, total: counts),
                ]))
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        }
        let facts = CostUsageScanExecutor.LockedState<[ProductivityFact]>([])
        let generation = UUID(), collector = ProductivityNativeCollector()
        var plan = ProductivityNativeCollector.Plan()
        plan.normalCodexHome = env.codexHomeRoot.standardizedFileURL.resolvingSymlinksInPath().path
        plan.normalPi = true
        func tick(_ replay: Bool) throws {
            try ProductivityNativeSources.$channel.withValue(.init(generation: generation) { batch, _ in
                facts.withLock { $0.append(contentsOf: batch) }; return true
            }) {
                let inputs = ProductivityNativeCollector.Inputs(
                    now: now,
                    homes: [env.codexHomeRoot],
                    claudeRoots: [],
                    piOptions: .init(piSessionsRoot: env.piSessionsRoot),
                    normalCache: env.cacheRoot)
                try collector.collect(generation: generation, replay: replay, plan: plan, inputs: inputs, check: {})
            }
        }
        try tick(true)
        #expect(facts.withLock { $0.count } == 16)
        try tick(false)
        let delivered = facts.withLock { $0 }
        #expect(delivered.count == 18)
        #expect(Set(delivered.map(\.id)) == Set((0..<18).map { ProductivityNativeSources.digest([
            "codex",
            "synthetic-thread",
            "recent-\($0)",
        ]) }))
    }

    @Test
    func `cold feed collects appended native sources without cost scans and defers to normal owners`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let at = try #require(ISO8601DateFormatter().date(from: Rows.timestampA))
        let generation = UUID()
        let calls = CostUsageScanExecutor.LockedState<[ProductivityFact]>([])
        let channel = ProductivityNativeSources.Channel(generation: generation) { facts, pin in
            guard pin == generation else { return false }
            calls.withLock { $0.append(contentsOf: facts) }; return true
        }
        let collector = ProductivityNativeCollector()
        var plan = ProductivityNativeCollector.Plan()
        let inaccessible = env.root.appendingPathComponent("unreadable")
        try FileManager.default.createSymbolicLink(atPath: inaccessible.path, withDestinationPath: inaccessible.path)
        let roots = [inaccessible, env.claudeProjectsRoot]
        func tick(_ replay: Bool) throws -> [ProductivityFact] {
            calls.withLock { $0.removeAll() }
            try ProductivityNativeSources.$channel.withValue(channel) {
                try collector.collect(
                    generation: generation,
                    replay: replay,
                    plan: plan,
                    inputs: .init(
                        now: at,
                        homes: [env.codexHomeRoot],
                        claudeRoots: [roots],
                        piOptions: .init(piSessionsRoot: env.piSessionsRoot),
                        normalCache: env.cacheRoot),
                    check: {})
            }
            return calls.withLock { $0 }
        }
        func codex(_ id: String) -> [String: Any] { Rows.record(id: id, usage: [1, 0, 2, 0], total: [1, 0, 2, 0]) }
        func claude(_ id: String, streaming: Bool = false) -> [String: Any] {
            ["type": "assistant", "timestamp": Rows.timestampA, "message": [
                "id": "msg_\(id)",
                "model": "fiction",
                "usage": [
                    "input_tokens": 3,
                    "output_tokens": streaming ? 1 : 2,
                ],
                "stop_reason": streaming ? NSNull() as Any : "end_turn",
            ]]
        }
        func pi(_ id: String) -> [String: Any] {
            ["type": "message", "id": id, "message": [
                "role": "assistant",
                "model": "fiction",
                "provider": "anthropic",
                "timestamp": Int64(at.timeIntervalSince1970 * 1000),
                "usage": ["totalTokens": 7],
            ]]
        }
        let c = try env.writeCodexSessionFile(
            day: at,
            filename: "run.jsonl",
            contents: env.jsonl(Rows.header() + [codex("first")]))
        let a = try env.writeClaudeProjectFile(
            relativePath: "project/log.jsonl",
            contents: env.jsonl([claude("first")]))
        let p = try env.writePiSessionFile(
            relativePath: "Pi/run.jsonl",
            contents: env.jsonl([["type": "session", "id": "s"], pi("first")]))
        let inputs = ProductivityNativeCollector.Inputs(
            now: at,
            homes: [env.codexHomeRoot],
            claudeRoots: [roots],
            piOptions: .init(piSessionsRoot: env.piSessionsRoot),
            normalCache: env.cacheRoot)
        for refuse in [true, false] {
            calls.withLock { $0.removeAll() }
            ProductivityNativeSources.$channel.withValue(.init(generation: generation) { batch, _ in
                calls.withLock { $0.append(contentsOf: batch) }; return !refuse
            }) {
                #expect(throws: CancellationError.self) {
                    try ProductivityNativeCollector().collect(
                        generation: generation,
                        replay: true,
                        plan: plan,
                        inputs: inputs,
                        check: { if !refuse, calls.withLock({ !$0.isEmpty }) { throw CancellationError() } })
                }
            }
            #expect(calls.withLock { Set($0.map(\.source)) } == ["claude"])
        }
        #expect(try Set(tick(true).map(\.source)) == ["claude", "codex", "pi"])
        // Refresh after a nonzero cumulative chunk, then append the final row for the same ID.
        let stream = try FileHandle(forWritingTo: a)
        defer { try? stream.close() }
        try stream.seekToEnd()
        try stream.write(contentsOf: Data(env.jsonl([claude("second", streaming: true)]).utf8))
        let responseID = ProductivityNativeSources.digest(["claude", "message", "msg_second"])
        #expect(try tick(false).allSatisfy { $0.id != responseID })
        func append(_ id: String) throws {
            for (file, row) in [(c, codex(id)), (a, claude(id)), (p, pi(id))] {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: Data(env.jsonl([row]).utf8))
            }
        }
        try append("second")
        let appended = try tick(false)
        #expect(Set(appended.filter { $0.id == responseID }.map(\.tokens)) == [5])
        for (source, parts) in [
            ("codex", ["codex", "synthetic-thread", "second"]),
            ("claude", ["claude", "message", "msg_second"]),
            ("pi", ["pi", "s", "second"]),
        ] {
            #expect(appended.contains { $0.source == source && $0.id == ProductivityNativeSources.digest(parts) })
        }
        #expect(try tick(false).isEmpty)
        plan.normalCodexHome = env.codexHomeRoot.standardizedFileURL.resolvingSymlinksInPath().path
        plan.normalClaudeRoots = roots; plan.normalPi = true
        // Despite normal ownership, the failed group must be retried once its source is readable.
        try FileManager.default.removeItem(at: inaccessible)
        try FileManager.default.createDirectory(at: inaccessible, withIntermediateDirectories: true)
        try env.jsonl([claude("restored")]).write(
            to: inaccessible.appendingPathComponent("restored.jsonl"),
            atomically: true,
            encoding: .utf8)
        #expect(try tick(false).contains { $0.id == ProductivityNativeSources.digest([
            "claude",
            "message",
            "msg_restored",
        ]) })
        try append("handled-by-cost")
        #expect(try tick(false).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.cacheRoot.path).isEmpty)
    }

    @Test
    func `refused managed rollout is retried even after removal from configured homes`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let generation = UUID()
        let now = try #require(ISO8601DateFormatter().date(from: Rows.timestampA))
        let payload = try env.jsonl(Rows.header() + [Rows.record(
            id: "managed",
            usage: [2, 0, 3, 0],
            total: [2, 0, 3, 0])])
        let file = try env.writeCodexSessionFile(day: now, filename: "managed.jsonl", contents: payload)
        let scope = ProductivityNativeSources.Scope.codex(file)
        let witness = ProductivityNativeSources.digest(["codex", "synthetic-thread", "managed"])
        ProductivityNativeSources.refusals.withLock { $0.record(scope, generation: generation, witness: witness) }
        let collector = ProductivityNativeCollector()
        var plan = ProductivityNativeCollector.Plan(); plan.normalPi = true
        func tick(accept: Bool) throws {
            try ProductivityNativeSources.$channel
                .withValue(.init(generation: generation) { facts, _ in
                    accept && facts.contains { $0.id == witness }
                }) {
                    try collector.collect(
                        generation: generation,
                        replay: false,
                        plan: plan,
                        inputs: .init(
                            now: now,
                            homes: [],
                            claudeRoots: [],
                            piOptions: .init(piSessionsRoot: env.piSessionsRoot),
                            normalCache: env.cacheRoot),
                        check: {})
                }
        }
        #expect(throws: CancellationError.self) { try tick(accept: false) }
        #expect(ProductivityNativeSources.needsReplay(for: generation))
        try FileManager.default.removeItem(at: file)
        try tick(accept: true)
        #expect(ProductivityNativeSources.needsReplay(for: generation))
        try payload.write(to: file, atomically: true, encoding: .utf8)
        try tick(accept: true)
        #expect(!ProductivityNativeSources.needsReplay(for: generation))
    }

    @Test
    func `a single rollout exceeding the remote export cap advances across a refused page`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        let now = try #require(ISO8601DateFormatter().date(from: Rows.timestampA))
        let count = CodexRequestLedger.maximumRecords + 1
        let record = try env.jsonl([Rows.record(id: "UNIQUE_ID", usage: [2, 0, 3, 0], total: [2, 0, 3, 0])])
        var text = try env.jsonl(Rows.header())
        for i in 0..<count {
            text += record.replacingOccurrences(of: "UNIQUE_ID", with: "r\(i)")
        }
        let file = try env.writeCodexSessionFile(day: now, filename: "large.jsonl", contents: text)
        let index = CostUsageScanner.CodexSessionFileIndex(files: [file], roots: [env.codexSessionsRoot])
        let resolver = CostUsageScanner.CodexInheritedTotalsResolver(fileIndex: index, checkCancellation: nil)
        var reader = ProductivityCodexReader(), ids = Set<String>(), refuse = true
        func pass() throws -> Bool {
            try reader.consume(
                file: file,
                resolver: resolver,
                pass: .init(
                    range: .init(since: now, until: now, calendar: .current),
                    accept: { facts in
                        if refuse, ids.count > 10000 { return false }
                        #expect(facts.count < count)
                        let unique = Set(facts.map(\.id)); #expect(ids.isDisjoint(with: unique))
                        ids.formUnion(unique); return true
                    },
                    check: {}))
        }
        #expect(throws: CancellationError.self) { try pass() }
        #expect(ids.count > 10000 && ids.count < count)
        refuse = false
        #expect(try pass()); #expect(ids.count == count)
    }
}
