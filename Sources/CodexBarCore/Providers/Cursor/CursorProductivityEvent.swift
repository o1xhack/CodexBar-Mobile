#if os(macOS)
import Foundation

/// The spend report intentionally tolerates incomplete counters. Never use its zero defaults
/// or pagination position as evidence of a measured, identifiable request.
struct CursorProductivityEvent: Decodable, Hashable, Sendable {
    let usageEventId: String
    private let tokens: Int

    private enum CodingKeys: CodingKey { case usageEventId, tokenUsage }
    private enum Counter: CodingKey, CaseIterable { case inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens }

    private static let collectKey = CodingUserInfoKey(rawValue: "collectCursorProductivity")!

    static func decoder(collecting: Bool) -> JSONDecoder {
        let decoder = JSONDecoder()
        if collecting { decoder.userInfo[self.collectKey] = true }
        return decoder
    }

    static func read(from decoder: Decoder) -> Self? {
        guard decoder.userInfo[self.collectKey] as? Bool == true else { return nil }
        return try? Self(from: decoder)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.usageEventId = try container.decode(String.self, forKey: .usageEventId)
        let counts = try container.nestedContainer(keyedBy: Counter.self, forKey: .tokenUsage)
        let values = try Counter.allCases.map { key -> Int in
            // The source omits unused cache lanes; the pinned Tokscale parser accounts
            // input + output as the complete total in that shape. Require both base lanes,
            // and reject any present (even cache) counter that is null or malformed.
            if key == .cacheReadTokens || key == .cacheWriteTokens, !counts.contains(key) { return 0 }
            if let integer = try? counts.decode(Int.self, forKey: key), integer >= 0 { return integer }
            if let text = try? counts.decode(String.self, forKey: key), let integer = Int(text), integer >= 0 {
                return integer
            }
            throw DecodingError.dataCorruptedError(forKey: key, in: counts, debugDescription: "Unknown token count")
        }
        guard let sum = CheckedSum.integers(values) else {
            throw DecodingError.dataCorruptedError(forKey: .tokenUsage, in: container, debugDescription: "Overflow")
        }
        self.tokens = sum
    }

    func fact(at milliseconds: Int64?, since: Date?, until: Date, owner: String? = nil) -> ProductivityFact? {
        // Reject seconds mislabelled as milliseconds (or any date before Cursor existed).
        guard let milliseconds, (1_640_995_200_000...253_402_300_799_999).contains(milliseconds) else { return nil }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        guard date >= (since ?? .distantPast), date <= until else { return nil }
        let id = self.usageEventId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let key: [String]
        if let uuid = UUID(uuidString: id) {
            guard uuid.uuidString != "00000000-0000-0000-0000-000000000000" else { return nil }
            // Same provider UUID in the online response and on every Mac's cached copy.
            key = ["cursor-event-v1", uuid.uuidString.lowercased()]
        } else if let owner, owner.wholeMatch(of: /user_[A-Za-z0-9_-]+/) != nil {
            // Tokscale's anon-<token hash> fallback is session scoped, not a user ID.
            key = ["cursor-scoped-event-v1", owner, id]
        } else {
            return nil
        }
        guard let digest = try? CanonicalSyncJSON.hash(key) else { return nil }
        return .event(source: "cursor", id: digest, at: date, tokens: self.tokens)
    }
}

/// Refreshes reread the source. Start with the last refused batch and wrap around so large
/// windows can make progress even after older clean rows leave the outbox replay cache.
/// This in-memory position is only an ordering hint, never evidence that rows can be skipped.
final class CursorProductivityDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var retry: (generation: UUID, start: Int)?

    func submit<Row>(
        _ rows: [Row],
        collectionID: UUID,
        fact: (Row) -> ProductivityFact?,
        sink: ([ProductivityFact], UUID) -> Bool = ProductivityFeed.submit(_:ifCurrent:))
    {
        guard !rows.isEmpty else { return }
        let start = self.lock.withLock { self.retry.flatMap { $0.generation == collectionID ? $0.start : nil } ?? 0 }
        var batch: [ProductivityFact] = []
        var batchStart = 0
        for offset in rows.indices {
            let index = (start + offset) % rows.count
            if let value = fact(rows[index]) {
                if batch.isEmpty { batchStart = index }
                batch.append(value)
            }
            if batch.count == 250 || (offset == rows.count - 1 && !batch.isEmpty) {
                guard sink(batch, collectionID) else {
                    self.lock.withLock { self.retry = (collectionID, batchStart) }
                    return
                }
                batch.removeAll(keepingCapacity: true)
            }
        }
        self.lock.withLock { if self.retry?.generation == collectionID { self.retry = nil } }
    }
}
#endif
