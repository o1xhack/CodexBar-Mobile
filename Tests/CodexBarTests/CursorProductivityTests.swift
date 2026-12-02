#if os(macOS)
import Foundation
import Testing
@testable import CodexBarCore

struct CursorProductivityTests {
    private func decode(_ row: [String: Any], collecting: Bool = true) throws -> CursorUsageEvent {
        try CursorProductivityEvent.decoder(collecting: collecting)
            .decode(CursorUsageEvent.self, from: JSONSerialization.data(withJSONObject: row))
    }

    @Test
    func `provider UUID copies share an opaque identity across API and cache`() throws {
        let id = "C4DDA245-0218-4508-A0CB-61A02993CBC6"
        let event = try self.decode(CursorJSONTestFixtures.event(id: id))
        let observation = try #require(event.productivityEvent)
        let end = CursorJSONTestFixtures.now
        let live = try #require(observation.fact(at: event.timestampMS, since: nil, until: end))
        let cache = try CursorJSONTestFixtures.Cache()
        defer { cache.remove() }
        try cache.write(CursorJSONTestFixtures.document([
            CursorJSONTestFixtures.event(id: id.lowercased()), CursorJSONTestFixtures.event(id: nil),
        ]))
        let epoch = UUID()
        var cached: [ProductivityFact] = []
        _ = CursorLocalJSONReader
            .load(home: cache.home, since: .distantPast, until: end, collectionID: epoch) { facts, id in
                #expect(id == epoch)
                cached.append(contentsOf: facts)
                return true
            }
        #expect(cached == [live])
        #expect(live.tokens == 135)
        #expect(live.at == Date(timeIntervalSince1970: 1_794_564_000))
        #expect(live.isValid)
        #expect(observation.fact(at: 1_794_564_000, since: nil, until: end) == nil)
        #expect(observation.fact(at: event.timestampMS, since: end, until: end) == nil)
    }

    @Test
    func `non UUID event IDs need an owner and unknown counts never become zero`() throws {
        let fixture = CursorJSONTestFixtures.event()
        #expect(try self.decode(fixture, collecting: false).productivityEvent == nil)
        var row = fixture
        let event = try self.decode(row)
        let observation = try #require(event.productivityEvent)
        let end = CursorJSONTestFixtures.now
        #expect(observation.fact(at: event.timestampMS, since: nil, until: end) == nil)
        #expect(observation.fact(at: event.timestampMS, since: nil, until: end, owner: "anon-123456789abc") == nil)
        let first = try #require(observation.fact(at: event.timestampMS, since: nil, until: end, owner: "user_A"))
        let second = try #require(observation.fact(
            at: event.timestampMS,
            since: nil,
            until: end,
            owner: "user_B"))
        #expect(first.id != second.id)
        row["usageEventId"] = nil
        #expect(try self.decode(row).productivityEvent == nil)
        for bad: Any in [NSNull(), -1, 0.5, "invalid", Int.max] {
            row = fixture
            var counts = try #require(row["tokenUsage"] as? [String: Any])
            counts["inputTokens"] = bad
            row["tokenUsage"] = counts
            #expect(try self.decode(row).productivityEvent == nil)
        }
        row["tokenUsage"] = ["totalCents": 0]
        #expect(try self.decode(row).productivityEvent == nil)
        row["tokenUsage"] = ["inputTokens": 100, "outputTokens": 10]
        let sparse = try #require(try self.decode(row).productivityEvent)
        #expect(sparse.fact(at: event.timestampMS, since: nil, until: end, owner: "user_A")?.tokens == 110)
        row["tokenUsage"] = ["inputTokens": 0, "outputTokens": 0, "cacheReadTokens": 0, "cacheWriteTokens": 0]
        let zero = try #require(try self.decode(row).productivityEvent)
        #expect(zero.fact(at: event.timestampMS, since: nil, until: end, owner: "user_A")?.tokens == 0)
    }

    @Test
    func `large windows use bounded transactions and replay refused evidence at the next scan`() {
        let epoch = UUID()
        let delivery = CursorProductivityDelivery()
        let at = Date()
        let id = String(repeating: "a", count: 64)
        let window = Array(0..<50751)
        let fact: (Int) -> ProductivityFact? = { .event(source: "cursor", id: id, at: at, tokens: $0) }
        var accepted: [Int] = []
        delivery.submit(window, collectionID: epoch, fact: fact) { batch, captured in
            #expect(captured == epoch)
            accepted.append(batch.count)
            return accepted.count < 2
        }
        #expect(accepted == [250, 250])
        accepted.removeAll()
        delivery.submit(window, collectionID: epoch, fact: fact) { batch, _ in
            if accepted.isEmpty { #expect(batch.first?.tokens == 250) }
            accepted.append(batch.count)
            return true
        }
        #expect(accepted.reduce(0, +) == 50751 && accepted.max() == 250)
    }
}
#endif
